import 'dart:convert';
import 'dart:io';

import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_perf_cpu_command.dart';

/// A VM that answers from a script and records what was asked, in order.
final class _FakeVm {
  _FakeVm({required this.samples, this.extensions = const <String>[]});

  final Map<String, Object?> samples;
  final List<String> extensions;
  final List<String> calls = <String>[];
  final List<Map<String, dynamic>?> params = <Map<String, dynamic>?>[];
  Object? failure;
  bool closed = false;

  Future<CpuVmSession> connect() async => (
    call: (String method, [Map<String, dynamic>? args]) async {
      calls.add(method);
      params.add(args);
      if (method == 'getCpuSamples') {
        if (failure != null) throw failure!;
        // A fresh decode, as a real answer is: the command edits it.
        return jsonDecode(jsonEncode(samples)) as Map<String, dynamic>;
      }
      if (method == 'getIsolate') {
        return <String, dynamic>{'extensionRPCs': extensions};
      }
      return <String, dynamic>{'type': 'Success'};
    },
    close: () async => closed = true,
  );
}

/// A `getCpuSamples` answer with one busy run of [count] samples, 1 ms apart,
/// the first of them tagged [userTag].
Map<String, Object?> _samples({
  String userTag = 'AppStartUp',
  int count = 41,
}) => <String, Object?>{
  'type': 'CpuSamples',
  'samplePeriod': 1000,
  'sampleCount': count,
  'timeOriginMicros': 1000000,
  'timeExtentMicros': count == 0 ? 0 : (count - 1) * 1000,
  'functions': <Object?>[
    <String, Object?>{
      'kind': 'Dart',
      'resolvedUrl': 'package:shop/cart.dart',
      'function': <String, Object?>{
        'name': 'load',
        'owner': <String, Object?>{'type': '@Class', 'name': 'Cart'},
      },
    },
  ],
  'samples': <Object?>[
    for (int i = 0; i < count; i++)
      <String, Object?>{
        'timestamp': 1000000 + i * 1000,
        'userTag': i == 0 ? userTag : 'Default',
        'stack': <int>[0],
      },
  ],
};

void main() {
  late Directory temp;
  late BufferedOutput output;
  final List<Duration> pauses = <Duration>[];

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('tapir_perf_cpu_test_');
    output = BufferedOutput();
    pauses.clear();
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  Future<int> run(Map<String, dynamic> options, {_FakeVm? vm}) =>
      TapirPerfCpuCommand(
        connect: vm?.connect ?? () => fail('the app must not be dialled'),
        pause: (Duration d) async => pauses.add(d),
      ).handle(DowelContext.bare(MapInput(options), output));

  File file(String name, Object? content) =>
      File('${temp.path}/$name')..writeAsStringSync(jsonEncode(content));

  group('TapirPerfCpuCommand', () {
    test('name is tapir:perf_cpu and it boots without an app', () {
      expect(TapirPerfCpuCommand().name, 'tapir:perf_cpu');
      expect(TapirPerfCpuCommand().boot, CommandBoot.none);
    });

    for (final (String why, Map<String, dynamic> options)
        in <(String, Map<String, dynamic>)>[
          ('input with from-start', {'input': 'a.json', 'from-start': true}),
          ('input with duration', {'input': 'a.json', 'duration': '2'}),
          ('duration with from-start', {'duration': '2', 'from-start': true}),
          ('a zero duration', {'duration': '0'}),
          ('a duration that is no number', {'duration': 'soon'}),
          ('a zero budget', {'budget-ms': '0'}),
          ('a zero limit', {'limit': '0'}),
          ('a duration without end', {'duration': 'Infinity'}),
          ('a budget of NaN', {'budget-ms': 'NaN'}),
          ('a limit of NaN', {'limit': 'NaN'}),
        ]) {
      test('refuses $why before dialling', () async {
        expect(await run(options), 1);
      });
    }

    test('--input prints a table without an app', () async {
      final File input = file('cpu.json', _samples());

      final int code = await run(<String, dynamic>{'input': input.path});

      expect(code, 0, reason: output.content);
      expect(output.content, contains('41 samples at 1000 us'));
      expect(output.content, contains('blocks over 16.7 ms: 1'));
      expect(output.content, contains('shop:Cart.load 100%'));
      expect(output.content, contains('owners'));
    });

    test('--input with --json prints the result alone', () async {
      final File input = file('cpu.json', _samples());

      await run(<String, dynamic>{'input': input.path, 'json': true});

      final Map<String, dynamic> result =
          jsonDecode(output.content.trim()) as Map<String, dynamic>;
      expect(result['blockCount'], 1);
    });

    test('--input reports a missing file and a file that is not one', () async {
      expect(await run(<String, dynamic>{'input': '${temp.path}/no.json'}), 1);
      expect(output.content, contains('Cannot read'));

      final File other = file('other.json', <String, Object?>{'a': 1});
      expect(await run(<String, dynamic>{'input': other.path}), 1);
      expect(output.content, contains('not a getCpuSamples'));
    });

    test('a duration window clears the buffer, waits, then reads it', () async {
      final _FakeVm vm = _FakeVm(samples: _samples());

      final int code = await run(<String, dynamic>{
        'duration': 2,
        'json': true,
      }, vm: vm);

      expect(code, 0, reason: output.content);
      expect(vm.calls, <String>[
        'getIsolate',
        'clearCpuSamples',
        'getCpuSamples',
      ]);
      expect(pauses, <Duration>[const Duration(seconds: 2)]);
      expect(vm.closed, isTrue);
      expect(vm.params.last, <String, dynamic>{
        'timeOriginMicros': 0,
        'timeExtentMicros': 0x7fffffffffffffff,
      });
      final Map<String, dynamic> result =
          jsonDecode(output.content.trim()) as Map<String, dynamic>;
      // The window is the time asked for, idle included.
      expect(result['windowMs'], 2000.0);
      expect(result.containsKey('warnings'), isFalse);
    });

    test('the default window is 5 seconds', () async {
      await run(<String, dynamic>{}, vm: _FakeVm(samples: _samples()));

      expect(pauses, <Duration>[const Duration(seconds: 5)]);
    });

    test('--from-start reads the buffer without clearing it', () async {
      final _FakeVm vm = _FakeVm(samples: _samples());

      await run(<String, dynamic>{'from-start': true}, vm: vm);

      expect(vm.calls, <String>['getIsolate', 'getCpuSamples']);
      expect(pauses, isEmpty);
      expect(output.content, isNot(contains('dropped')));
    });

    test('--from-start says when the buffer dropped the start', () async {
      await run(<String, dynamic>{
        'from-start': true,
      }, vm: _FakeVm(samples: _samples(userTag: 'Default')));

      expect(output.content, contains('dropped'));
    });

    test('warns that a debug build misleads', () async {
      await run(
        <String, dynamic>{'duration': '1'},
        vm: _FakeVm(
          samples: _samples(),
          extensions: <String>['ext.flutter.debugPaint'],
        ),
      );

      expect(output.content, contains('debug build'));
    });

    test('--out saves a profile that --input reads the same way', () async {
      final String out = '${temp.path}/deep/cpu.json';

      await run(<String, dynamic>{
        'from-start': true,
        'out': out,
      }, vm: _FakeVm(samples: _samples(userTag: 'Default')));
      expect(output.content, contains(out));
      output = BufferedOutput();
      await run(<String, dynamic>{'input': out, 'json': true});

      final Map<String, dynamic> result =
          jsonDecode(output.content.trim()) as Map<String, dynamic>;
      expect(result['blockCount'], 1);
      expect('${result['warnings']}', contains('dropped'));
    });

    test(
      'refuses a window with no samples instead of printing zeros',
      () async {
        final int code = await run(<String, dynamic>{
          'duration': '1',
        }, vm: _FakeVm(samples: _samples(count: 0)));

        expect(code, 1);
        expect(output.content, contains('No CPU samples'));
        expect(output.content, isNot(contains('busy')));
      },
    );

    test('reports a VM that refuses, and closes the session', () async {
      final _FakeVm vm = _FakeVm(samples: _samples())
        ..failure = Exception('Feature is disabled');

      final int code = await run(<String, dynamic>{'duration': '1'}, vm: vm);

      expect(code, 1);
      expect(output.content, contains('Feature is disabled'));
      expect(vm.closed, isTrue);
    });
  });

  group('pubspecNameAt()', () {
    test('reads the package name, and answers null without a pubspec', () {
      File('${temp.path}/pubspec.yaml')
          .writeAsStringSync('description: x\nname: shop\n');

      expect(pubspecNameAt(temp.path), 'shop');
      expect(pubspecNameAt('${temp.path}/nowhere'), isNull);
    });
  });
}
