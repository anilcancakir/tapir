import 'dart:convert';
import 'dart:io';

import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_text_scale_command.dart';

import '../../_support/fake_view_service.dart';

const Map<String, Object?> _answer = <String, Object?>{
  'result': <String, Object?>{
    'width': 375.0,
    'height': 812.0,
    'dpr': 2.0,
    'platform': 'android',
    'textScale': 1.3,
  },
};

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tapir_text_scale_');
    StateFile.debugHomeOverride = temp.path;
  });

  tearDown(() {
    StateFile.debugHomeOverride = null;
    temp.deleteSync(recursive: true);
  });

  Future<(int, String)> run(
    Map<String, Object?> input,
    Map<String, dynamic>? state,
  ) async {
    if (state != null) {
      File('${temp.path}/.dowel/state.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(state));
    }
    final BufferedOutput output = BufferedOutput();
    final int exit = await TapirTextScaleCommand().handle(
      DowelContext.bare(MapInput(input), output),
    );

    return (exit, output.content);
  }

  test('needs no running app to be configured', () {
    final ArgParser parser = ArgParser();
    TapirTextScaleCommand().configure(parser);

    expect(TapirTextScaleCommand().name, 'tapir:text_scale');
    expect(TapirTextScaleCommand().boot, CommandBoot.none);
    expect(parser.options.keys, containsAll(<String>['scale', 'reset']));
  });

  test('sets the scale over the VM Service', () async {
    final FakeViewService service = await FakeViewService.start(_answer);

    final (int exit, String said) = await run(
      <String, Object?>{'scale': 1.3},
      <String, dynamic>{
        'device': 'flutter-tester',
        'vmServiceUri': service.uri,
      },
    );

    expect(exit, 0, reason: said);
    expect(service.viewCalls.single, <String, dynamic>{'textScale': '1.3'});
    expect(said, contains('Text scale set to 1.3'));
  });

  test(
    '--reset asks for the scale of the start, whatever --scale says',
    () async {
      final FakeViewService service = await FakeViewService.start(_answer);

      final (int exit, String said) = await run(
        <String, Object?>{'reset': true, 'scale': '2'},
        <String, dynamic>{
          'device': 'flutter-tester',
          'vmServiceUri': service.uri,
        },
      );

      expect(exit, 0, reason: said);
      expect(service.viewCalls.single, <String, dynamic>{'textScale': 'reset'});
      expect(said, contains('Text scale back to 1.3'));
    },
  );

  test('needs --scale or --reset', () async {
    final (int exit, String said) = await run(<String, Object?>{}, null);

    expect(exit, 1);
    expect(said, contains('--scale'));
  });

  for (final String scale in <String>['reset', 'large', '0', '-1', 'NaN']) {
    test('refuses --scale=$scale without calling the app', () async {
      final FakeViewService service = await FakeViewService.start(_answer);

      final (int exit, String said) = await run(
        <String, Object?>{'scale': scale},
        <String, dynamic>{
          'device': 'flutter-tester',
          'vmServiceUri': service.uri,
        },
      );

      expect(exit, 1);
      expect(said, contains('number above 0'));
      expect(service.viewCalls, isEmpty);
    });
  }

  for (final Map<String, dynamic>? state in <Map<String, dynamic>?>[
    null,
    <String, dynamic>{'device': 'chrome', 'cdpPort': 9222},
  ]) {
    test('refuses any session but flutter-tester: $state', () async {
      final (int exit, String said) = await run(<String, Object?>{
        'scale': '1.3',
      }, state);

      expect(exit, 1);
      expect(said, contains('works only on flutter-tester'));
    });
  }
}
