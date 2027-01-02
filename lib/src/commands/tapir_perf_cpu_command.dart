import 'dart:convert';
import 'dart:io';

import 'package:dowel/dowel.dart';

import '../perf/cpu_profile.dart';
import '../perf/perf_run_driver.dart' show PerfRunException;
import 'json_output.dart';

/// Window of a live capture when `--duration` is not given.
const int _kDefaultSeconds = 5;

/// A 60 Hz frame: a longer block makes the next frame late.
const double _kDefaultBudgetMs = 16.7;

const int _kDefaultLimit = 10;

/// The extent that reads the whole sample buffer, in microseconds: the largest
/// JavaScript holds exactly, since an app's web build compiles this file too.
const int _kWholeBuffer = 0x1fffffffffffff;

/// Registered by the rendering library inside an `assert`, so debug builds only.
const String _kDebugOnlyExtension = 'ext.flutter.debugPaint';

/// The tag the engine puts on the root isolate at start; every non-release
/// Flutter build changes it back after the first frame.
const String _kStartUpTag = 'AppStartUp';

/// Column width of a function name in the table.
const int _kNameWidth = 60;

final RegExp _kPubspecName = RegExp(
  r'^name:\s*([A-Za-z0-9_]+)',
  multiLine: true,
);

/// A VM Service method call on the app's main isolate.
typedef CpuVmCall = Future<Map<String, dynamic>> Function(
  String method, [
  Map<String, dynamic>? params,
]);

/// A connection to the running app's VM, closed by the command when done.
typedef CpuVmSession = ({CpuVmCall call, Future<void> Function() close});

/// `dowel tapir:perf_cpu [--duration=<s> | --from-start | --input=<file>]`:
/// which code kept the UI isolate busy, when and for how long, from the VM's
/// CPU samples. Frame timings cannot say it: work between frames (a database
/// read in a timer or a response callback) makes the next frame late and shows
/// in no frame's build time.
///
/// A `--duration` window clears the VM's sample buffer first, so read
/// `--from-start` before it. Boots without an app, so `--input` needs none.
class TapirPerfCpuCommand extends DowelCommand {
  TapirPerfCpuCommand({this.connect = connectCpuVm, this.pause = _delay});

  final Future<CpuVmSession> Function() connect;

  /// Waits out a `--duration` window.
  final Future<void> Function(Duration duration) pause;

  @override
  String get name => 'tapir:perf_cpu';

  @override
  String get description =>
      'Report what blocked the UI isolate, from the VM CPU samples: busy '
      'blocks over a frame budget and the packages that own the time.';

  @override
  CommandBoot get boot => CommandBoot.none;

  @override
  void configure(ArgParser parser) {
    addJsonFlag(parser);
    parser
      ..addOption(
        'duration',
        help:
            'Sample the running app for this many seconds (default '
            '$_kDefaultSeconds). Clears the VM sample buffer first.',
      )
      ..addFlag(
        'from-start',
        negatable: false,
        help: 'Read everything still in the sample buffer since process start.',
      )
      ..addOption(
        'input',
        help: 'Analyse a profile saved with --out, or a raw getCpuSamples.',
      )
      ..addOption('out', help: 'Save the raw profile to this file.')
      ..addOption(
        'budget-ms',
        help:
            'Report blocks longer than this (default $_kDefaultBudgetMs, '
            'one frame at 60 Hz).',
      )
      ..addOption(
        'limit',
        help: 'Blocks to list, longest first (default $_kDefaultLimit).',
      );
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    // 1. Refuse bad options before touching the app.
    final String? input = _option(ctx, 'input');
    final String? out = _option(ctx, 'out');
    final bool fromStart = ctx.input.option('from-start') == true;
    final Object? duration = ctx.input.option('duration');
    final num? seconds = _number(duration ?? _kDefaultSeconds);
    final num? budget = _number(
      ctx.input.option('budget-ms') ?? _kDefaultBudgetMs,
    );
    final num? limit = _number(ctx.input.option('limit') ?? _kDefaultLimit);
    final String? problem = switch ((input, fromStart, duration)) {
      (final String _, true, _) || (final String _, _, final Object _) =>
        '--input reads a saved profile; it takes neither --from-start nor '
            '--duration.',
      (_, true, final Object _) =>
        '--from-start and --duration are two different windows; pass one.',
      _ when seconds == null || seconds <= 0 =>
        '--duration must be a positive number of seconds.',
      _ when budget == null || budget <= 0 =>
        '--budget-ms must be a positive number.',
      _ when limit == null || limit < 1 || limit != limit.truncate() =>
        '--limit must be a positive whole number.',
      _ => null,
    };
    if (problem != null) {
      ctx.output.error(problem);
      return 1;
    }

    // 2. Get the profile, save it, then analyse: a saved refusal is evidence.
    final Map<String, Object?> result;
    String? saved;
    try {
      final Map<String, Object?> profile = input != null
          ? await _read(input)
          : await _capture(
              fromStart: fromStart,
              window: Duration(microseconds: (seconds! * 1000000).round()),
            );
      if (out != null) {
        final File file = File(out).absolute;
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode(profile));
        saved = file.path;
      }
      result = analyseCpuProfile(
        profile,
        budgetMs: budget!.toDouble(),
        limit: limit!.toInt(),
        packageNameOf: pubspecNameAt,
      );
    } on FormatException catch (e) {
      ctx.output.error(e.message);
      return 1;
    } on FileSystemException catch (e) {
      ctx.output.error(
        'Cannot ${e.path == input ? 'read' : 'write'} ${e.path}: ${e.message}',
      );
      return 1;
    } on PerfRunException catch (e) {
      ctx.output.error(e.message);
      return 1;
    } on Exception catch (e) {
      ctx.output.error(
        'Cannot read CPU samples from the app: $e. The VM profiler is off, or '
        'the target (a web session) has none.',
      );
      return 1;
    }

    // 3. Report.
    emitEnvelope(ctx, <String, Object?>{...result, 'out': ?saved}, () {
      for (final Object? warning
          in result['warnings'] as List<Object?>? ?? const <Object?>[]) {
        ctx.output.warning('$warning');
      }
      _printTable(ctx, result);
      if (saved != null) ctx.output.writeln('saved: $saved');
    });
    return 0;
  }

  /// One window of samples from the running app, with the warnings about it
  /// under `tapirWarnings`, so `--out` keeps them.
  Future<Map<String, Object?>> _capture({
    required bool fromStart,
    required Duration window,
  }) async {
    final CpuVmSession session = await connect();
    try {
      final List<String> warnings = <String>[];
      final Object? extensions = (await session.call(
        'getIsolate',
      ))['extensionRPCs'];
      if (extensions is List && extensions.contains(_kDebugOnlyExtension)) {
        warnings.add(
          'This is a debug build: JIT code and debug checks, so the numbers '
          'mislead. Measure a profile build.',
        );
      }

      // 1. Emptying the buffer makes it the window, with no VM clock to read:
      //    dowel's client only reaches methods that take an isolate.
      if (!fromStart) {
        await session.call('clearCpuSamples');
        await pause(window);
      }
      final Map<String, dynamic> profile = await session.call(
        'getCpuSamples',
        <String, dynamic>{
          'timeOriginMicros': 0,
          'timeExtentMicros': _kWholeBuffer,
        },
      );

      // 2. A --duration window is the time asked for, idle included; the
      //    samples that landed while the request travelled can stretch it.
      if (fromStart) {
        if (!_hasStartUpSample(profile)) {
          warnings.add(
            'The VM sample buffer dropped the start: no sample from before '
            'the first frame is left, so this covers only the latest part of '
            'the run. Read --from-start sooner, or before any --duration run, '
            'which clears the buffer.',
          );
        }
      } else {
        final Object? span = profile['timeExtentMicros'];
        profile['timeExtentMicros'] =
            span is int && span > window.inMicroseconds
            ? span
            : window.inMicroseconds;
      }

      return <String, Object?>{
        ...profile,
        if (warnings.isNotEmpty) 'tapirWarnings': warnings,
      };
    } finally {
      await session.close();
    }
  }
}

/// Dials the session `dowel start` recorded, as `tapir:resize_viewport` does:
/// the command boots without an app, so dowel connects nothing for it.
///
/// Throws [PerfRunException] when there is no session to dial.
Future<CpuVmSession> connectCpuVm() async {
  final Map<String, dynamic>? state = await StateFile.read();
  if (state == null) {
    throw PerfRunException(
      'No running app. Run `dowel start` first, or pass --input=<file>.',
    );
  }
  final String? ownership = sessionOwnershipError(
    state: state,
    workingDirectory: Directory.current.path,
    explicitStatePath: StateFile.explicitPath(),
  );
  if (ownership != null) throw PerfRunException(ownership);
  final String? uri = await recoverVmServiceUri(state);
  if (uri == null) {
    throw PerfRunException(
      'The session has no vmServiceUri yet. Run `dowel status`, and retry '
      'once the app is up.',
    );
  }

  final VmServiceClient client = VmServiceClient(uri);
  await client.connect();
  final String isolateId = await client.getMainIsolateId();

  return (
    call: (String method, [Map<String, dynamic>? params]) =>
        client.callServiceExtension<Map<String, dynamic>>(
          method,
          isolateId: isolateId,
          params: params,
        ),
    close: client.disconnect,
  );
}

/// The `name:` of the pubspec in [directory], or null without one: how a
/// profile's file paths become package names on the machine that built the app.
String? pubspecNameAt(String directory) {
  final File pubspec = File('$directory/pubspec.yaml');
  if (!pubspec.existsSync()) return null;

  return _kPubspecName.firstMatch(pubspec.readAsStringSync())?.group(1);
}

bool _hasStartUpSample(Map<String, dynamic> profile) {
  final Object? samples = profile['samples'];
  return samples is List &&
      samples.any((Object? s) => s is Map && s['userTag'] == _kStartUpTag);
}

Future<void> _delay(Duration duration) => Future<void>.delayed(duration);

String? _option(DowelContext ctx, String name) {
  final Object? value = ctx.input.option(name);
  return value is String && value.isNotEmpty ? value : null;
}

/// CLI options arrive as strings, MCP arguments as typed JSON. Null for what
/// is no finite number: `num.tryParse` reads `NaN` and `Infinity`.
num? _number(Object? raw) {
  final num? value = raw is num ? raw : num.tryParse('$raw');

  return value != null && value.isFinite ? value : null;
}

Future<Map<String, Object?>> _read(String path) async {
  final Object? decoded = jsonDecode(await File(path).readAsString());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('$path is not a getCpuSamples answer.');
  }
  return decoded;
}

void _printTable(DowelContext ctx, Map<String, Object?> result) {
  final List<Map<String, Object?>> blocks = (result['blocks']! as List<Object?>)
      .cast<Map<String, Object?>>();
  ctx.output.writeln(
    'perf_cpu: ${result['samples']} samples at ${result['samplePeriodUs']} us '
    'over ${result['windowMs']} ms, busy ${result['busyPct']}%',
  );
  ctx.output.writeln(
    'blocks over ${result['budgetMs']} ms: ${result['blockCount']}'
    '${result['blockCount'] == 0 ? '' : ', ${result['blockSumMs']} ms in '
              'total, worst ${result['worstBlockMs']} ms'}',
  );
  if (blocks.isNotEmpty) {
    ctx.output.writeln(
      '${'start ms'.padLeft(10)}${'length ms'.padLeft(10)}  package frames '
      '(share of the block\'s samples)',
    );
  }
  for (final Map<String, Object?> block in blocks) {
    final String frames = (block['frames']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map(
          (f) =>
              '${f['package']}:${_fit('${f['function']}')} '
              '${(f['pct']! as double).round()}%',
        )
        .join(' | ');
    ctx.output.writeln(
      '${'+${block['startMs']}'.padLeft(10)}'
      '${'${block['lengthMs']}'.padLeft(10)}  '
      '${frames.isEmpty ? '(framework or native only)' : frames}',
    );
  }
  if ((result['blockCount']! as int) > blocks.length) {
    ctx.output.writeln(
      '${(result['blockCount']! as int) - blocks.length} more blocks; raise '
      '--limit.',
    );
  }

  ctx.output.writeln(
    'owners (innermost package frame; share of busy samples, functions by '
    'inclusive time)',
  );
  for (final Map<String, Object?> owner
      in (result['owners']! as List<Object?>).cast<Map<String, Object?>>()) {
    ctx.output.writeln(
      '${'${owner['pct']}%'.padLeft(7)}${'${owner['ms']} ms'.padLeft(12)}  '
      '${owner['package']}',
    );
    for (final Map<String, Object?> function
        in (owner['functions']! as List<Object?>)
            .cast<Map<String, Object?>>()) {
      ctx.output.writeln(
        '${' ' * 9}${'${function['pct']}%'.padLeft(7)}'
        '${'${function['ms']} ms'.padLeft(12)}  '
        '${_fit('${function['function']}')}',
      );
    }
  }
  final Object? answering = result['vmServiceMs'];
  if (answering != null) {
    ctx.output.writeln(
      'left out: $answering ms of the VM service answering tools.',
    );
  }
  final Object? omitted = result['packagesOmitted'];
  if (omitted != null) ctx.output.writeln('$omitted more packages not listed.');
}

String _fit(String text) => text.length <= _kNameWidth
    ? text
    : '${text.substring(0, _kNameWidth - 1)}~';
