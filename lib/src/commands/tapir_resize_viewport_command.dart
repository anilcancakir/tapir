import 'dart:async';
import 'dart:io';

import 'package:dowel/dowel.dart';

import '../cdp/cdp_client.dart';
import '../utils/session_vm_service.dart';

/// How often a held session checks that Chrome is still there.
const Duration _kHoldPoll = Duration(milliseconds: 250);

/// Whether the session [state] is an app on Flutter's headless
/// `flutter-tester` device, which has no Chrome to talk CDP to.
bool isFlutterTesterSession(Map<String, dynamic>? state) =>
    state?['device'] == 'flutter-tester';

/// Calls `ext.tapir.view` with [params] in the `flutter-tester` app of
/// [state], prints [done] of the view it answered and returns the exit code.
///
/// The verbs that call this run without a connection of their own
/// ([CommandBoot.none]), so the checks dowel makes for a connected command are
/// made here: a session of another project is refused, and an app that is
/// still building or starting is [DowelCommand.exitTryAgain]. The VM Service
/// URI holds an authentication code and is never printed.
Future<int> setFlutterTesterView(
  DowelContext ctx,
  Map<String, dynamic> state, {
  required Map<String, String> params,
  required String Function(Map<String, dynamic> view) done,
}) async {
  // 1. Never drive somebody else's app.
  final String? ownership = sessionOwnershipError(
    state: state,
    workingDirectory: Directory.current.path,
    explicitStatePath: StateFile.explicitPath(),
  );
  if (ownership != null) {
    ctx.output.error(ownership);
    return 1;
  }

  final String? uri = await sessionVmServiceUri(state);
  if (uri == null) {
    ctx.output.error(
      'The session has no vmServiceUri yet. Run `dowel status`: retry while '
      'the app is building, otherwise run '
      '`dowel start --device=flutter-tester`.',
    );
    final Object? pid = state['pid'];
    final bool building =
        state['booting'] == true && pid is int && processAlive(pid);
    return building ? DowelCommand.exitTryAgain : 1;
  }

  // 2. Dial and call.
  final VmServiceClient client = VmServiceClient(uri);
  try {
    await client.connect();
    final Map<String, dynamic> view = await client
        .callServiceExtension<Map<String, dynamic>>(
          'ext.tapir.view',
          isolateId: await client.getMainIsolateId(),
          params: params,
        );
    ctx.output.success(done(view));
    return 0;
  } on ExtensionNotRegisteredException catch (e) {
    ctx.output.error(e.message);
    return DowelCommand.exitTryAgain;
  } on IOException catch (e) {
    ctx.output.error(
      'Could not reach the app (${e.runtimeType}). If `dowel status` says it '
      'is gone, run `dowel start --device=flutter-tester`.',
    );
    return 1;
  } on Exception catch (e) {
    ctx.output.error('The view change did not finish: $e');
    return 1;
  } finally {
    await client.disconnect();
  }
}

/// `375x812 @ 2.0x (iOS)` for a view `ext.tapir.view` answered, followed by
/// `, text scale 1.3` when it answered one.
String describeFlutterTesterView(Map<String, dynamic> view) {
  final Object? textScale = view['textScale'];

  return '${_pixels(view['width'])}x${_pixels(view['height'])} @ '
      '${view['dpr']}x (${view['platform']})'
      '${textScale == null ? '' : ', text scale $textScale'}';
}

String _pixels(Object? value) =>
    (value! as num).toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

/// `dowel tapir:resize_viewport --width=<px> --height=<px>`: resize the running
/// Flutter web app viewport via Chrome DevTools Protocol Emulation methods.
///
/// On the `flutter-tester` device there is no Chrome: the app sets its own
/// view (`ext.tapir.view`), which lasts until `--reset` or the end of the
/// process. The rest of this comment is about Chrome.
///
/// Reads the CDP port from `~/.dowel/state.json` (written by
/// `dowel start --cdp-port=<port>`). Does not require a VM Service
/// connection; [CommandBoot.none] is correct.
///
/// The override belongs to the DevTools session that sent it: Chrome drops it
/// when that session detaches, whatever its parameters. Without `--hold` the
/// override therefore ends the moment this command exits, and a page read
/// afterwards is back at its own size. `--hold` keeps the session open, and
/// so the override, until Chrome goes away or the command is interrupted; run
/// it in the background and drive the app meanwhile.
final class TapirResizeViewportCommand extends DowelCommand {
  @override
  String get name => 'tapir:resize_viewport';

  @override
  String get description =>
      'Resize the running Flutter web app viewport via Chrome DevTools '
      'Protocol, for as long as the CDP session lasts (--hold keeps it), or '
      'the view of a flutter-tester app, which stays.';

  @override
  CommandBoot get boot => CommandBoot.none;

  @override
  void configure(ArgParser parser) {
    parser
      ..addOption(
        'width',
        help:
            'Viewport width in CSS pixels (e.g. 375). Required unless '
            '--reset.',
      )
      ..addOption(
        'height',
        help:
            'Viewport height in CSS pixels (e.g. 812). Required unless '
            '--reset.',
      )
      ..addOption(
        'dpr',
        help:
            'Device pixel ratio (e.g. 3.0). Default 1.0; pass actual device '
            'DPR for Retina simulation.',
        defaultsTo: '1.0',
      )
      ..addOption(
        'text-scale',
        help:
            'System text scale (e.g. 1.3), flutter-tester only. Without it the '
            'scale stays as it is; tapir:text_scale changes it alone.',
      )
      ..addFlag(
        'mobile',
        help:
            'Enable mobile device profile (touch + viewport meta + text '
            'autosizing). Chrome only.',
        defaultsTo: false,
      )
      ..addFlag(
        'touch',
        help: 'Enable touch event synthesis. Chrome only.',
        defaultsTo: false,
      )
      ..addFlag(
        'hold',
        help:
            'Keep the CDP session open so the override outlives this '
            'command: it lasts until Ctrl-C or until Chrome exits. Run it in '
            'the background. A flutter-tester view stays without it.',
        defaultsTo: false,
        negatable: false,
      )
      ..addFlag(
        'reset',
        help:
            'Clear all emulation overrides (metrics + touch + user agent); on '
            'flutter-tester, return to the size, platform and text scale of '
            'the start.',
        defaultsTo: false,
        negatable: false,
      );
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    // 0. A resize needs a size. The MCP schema leaves width and height
    //    optional so that a bare `{"reset": true}` is callable, which makes
    //    this the place that refuses a resize naming none: parsed as 0 they
    //    would otherwise reach Chrome as a 0x0 override.
    final bool resetOnly = (ctx.input.option('reset') as bool?) ?? false;
    if (!resetOnly &&
        (_readInt(ctx.input.option('width')) <= 0 ||
            _readInt(ctx.input.option('height')) <= 0)) {
      ctx.output.error(
        'A resize needs a positive --width and --height (CSS pixels), or '
        '--reset to clear the overrides.',
      );
      return 1;
    }

    // 1. Read StateFile; fail fast when cdpPort is absent. A flutter-tester
    //    app has no Chrome and sizes itself.
    final Map<String, dynamic>? state = await StateFile.read();
    if (state != null && isFlutterTesterSession(state)) {
      return _resizeFlutterTester(ctx, state, reset: resetOnly);
    }
    if (!resetOnly && ctx.input.option('text-scale') != null) {
      ctx.output.error(
        '--text-scale works only on flutter-tester: Chrome has no text scale '
        'override. Run `dowel start --device=flutter-tester`, or drop it.',
      );
      return 1;
    }
    if (state == null || state['cdpPort'] == null) {
      ctx.output.error(
        'CDP not enabled. Run `dowel start --cdp-port=9222` first to '
        'relaunch Chrome with debug port.',
      );
      return 1;
    }

    final int cdpPort = state['cdpPort'] as int;

    // 2. Connect via CdpClient. Surface TapirCdpException as a user-facing
    //    error so the agent receives an actionable message.
    final CdpClient client;
    try {
      client = await CdpClient.connect(port: cdpPort);
    } on TapirCdpException catch (e) {
      ctx.output.error('Failed to connect to Chrome CDP on port $cdpPort: $e');
      return 1;
    }

    try {
      // 3. --reset path: clear all emulation overrides in the required order
      //    (user-agent first, touch second, metrics last).
      final bool isReset = (ctx.input.option('reset') as bool?) ?? false;
      if (isReset) {
        await client.send('Emulation.setUserAgentOverride', <String, dynamic>{
          'userAgent': '',
        });
        await client.send(
          'Emulation.setTouchEmulationEnabled',
          <String, dynamic>{'enabled': false},
        );
        await client.send('Emulation.clearDeviceMetricsOverride');
        ctx.output.success('Viewport reset to defaults.');
        return 0;
      }

      // 4. Normal resize path: parse flags, send setDeviceMetricsOverride and
      //    optionally setTouchEmulationEnabled.
      //
      // CLI passes options as strings via ArgParser, but MCP `tools/call`
      // dispatches typed JSON (`width: 390` as int, `mobile: true` as bool).
      // Accept both via runtime type sniffing so the same command surface
      // works from both surfaces without per-route casts at the boundary.
      final int width = _readInt(ctx.input.option('width'));
      final int height = _readInt(ctx.input.option('height'));
      final double dpr = _readDouble(ctx.input.option('dpr'), fallback: 1.0);
      final bool mobile = _readBool(ctx.input.option('mobile'));
      final bool touch = _readBool(ctx.input.option('touch'));
      final bool hold = _readBool(ctx.input.option('hold'));

      await client.send('Emulation.setDeviceMetricsOverride', <String, dynamic>{
        'width': width,
        'height': height,
        'deviceScaleFactor': dpr,
        'mobile': mobile,
      });

      if (touch) {
        await client.send(
          'Emulation.setTouchEmulationEnabled',
          <String, dynamic>{'enabled': true},
        );
      }

      ctx.output.success(
        'Viewport override sent: ${width}x$height @ ${dpr}x '
        '(mobile=$mobile touch=$touch). It lasts only as long as this '
        "command's CDP session.",
      );
      if (!hold) {
        ctx.output.warning(
          'Chrome drops this override when the command exits. Pass --hold '
          '(in the background) to keep it while you drive the app.',
        );
        return 0;
      }

      ctx.output.info(
        'Holding the override; Ctrl-C or closing Chrome ends it.',
      );
      await _holdWhileConnected(client);
      return 0;
    } on TapirCdpException catch (e) {
      ctx.output.error('CDP command failed: $e');
      return 1;
    } finally {
      // 5. Always close the CDP connection regardless of success or failure.
      await client.close();
    }
  }

  Future<int> _resizeFlutterTester(
    DowelContext ctx,
    Map<String, dynamic> state, {
    required bool reset,
  }) async {
    if (reset) {
      return setFlutterTesterView(
        ctx,
        state,
        params: const <String, String>{'reset': 'true'},
        done: (Map<String, dynamic> view) =>
            'View back to ${describeFlutterTesterView(view)}.',
      );
    }

    final int exit = await setFlutterTesterView(
      ctx,
      state,
      params: <String, String>{
        'width': '${ctx.input.option('width')}',
        'height': '${ctx.input.option('height')}',
        'dpr': '${ctx.input.option('dpr') ?? '1.0'}',
        if (ctx.input.option('text-scale') case final Object textScale)
          'textScale': '$textScale',
      },
      done: (Map<String, dynamic> view) =>
          'View set to ${describeFlutterTesterView(view)}. It stays, through a '
          'hot restart too, until --reset or the end of the app.',
    );
    final bool chromeFlags = <String>[
      'mobile',
      'touch',
      'hold',
    ].any((String flag) => _readBool(ctx.input.option(flag)));
    if (exit == 0 && chromeFlags) {
      ctx.output.info(
        '--mobile, --touch and --hold are for Chrome and change nothing on '
        'flutter-tester.',
      );
    }

    return exit;
  }

  /// Returns once [client] loses its session (Chrome exited) or the process
  /// is interrupted, which is what ends a held override.
  Future<void> _holdWhileConnected(CdpClient client) async {
    final Completer<void> released = Completer<void>();
    void release([Object? _]) {
      if (!released.isCompleted) released.complete();
    }

    final StreamSubscription<ProcessSignal> interrupt = ProcessSignal.sigint
        .watch()
        .listen(release);
    final Timer poll = Timer.periodic(_kHoldPoll, (Timer _) {
      if (!client.isConnected) release();
    });
    try {
      await released.future;
    } finally {
      poll.cancel();
      await interrupt.cancel();
    }
  }

  /// Reads an `int` from a value that may arrive as an `int` (MCP `tools/call`
  /// JSON), a numeric `String` (ArgParser CLI), or `null` / empty.
  int _readInt(Object? raw, {int fallback = 0}) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw) ?? fallback;
    return fallback;
  }

  /// Reads a `double` from a value that may arrive as a `num` (MCP) or a
  /// numeric `String` (CLI).
  double _readDouble(Object? raw, {double fallback = 1.0}) {
    if (raw is double) return raw;
    if (raw is num) return raw.toDouble();
    if (raw is String) return double.tryParse(raw) ?? fallback;
    return fallback;
  }

  /// Reads a `bool` from a value that may arrive as `bool` (MCP / ArgParser
  /// flag) or `String` (legacy stringified flag).
  bool _readBool(Object? raw) {
    if (raw is bool) return raw;
    if (raw is String) return raw.toLowerCase() == 'true' || raw == '1';
    return false;
  }
}
