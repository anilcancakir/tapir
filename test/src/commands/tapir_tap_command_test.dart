import 'dart:convert';
import 'dart:io';

import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_tap_command.dart';

import '../cdp/fake_cdp_server.dart';

class _StubContext extends DowelContext {
  _StubContext({
    required DowelInput input,
    required DowelOutput output,
    this._response = const {},
  }) : super.bare(input, output);

  final Map<String, dynamic> _response;
  String? lastMethod;
  Map<String, dynamic>? lastParams;
  int calls = 0;

  @override
  Future<T> callExtension<T>(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    lastMethod = method;
    lastParams = params;
    calls++;
    return _response as T;
  }
}

void main() {
  group('TapirTapCommand on a hidden web tab', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('tapir_tap_web_');
    });

    tearDown(() async {
      StateFile.debugHomeOverride = null;
      await tempDir.delete(recursive: true);
    });

    test('brings the page to front once and never repeats the tap', () async {
      final List<String> frames = <String>[];
      final FakeCdpServer server = await FakeCdpServer.start(
        pageUrl: 'http://localhost:5123/',
        handlers: {
          'Page.bringToFront': (Map<String, dynamic> _) async {
            frames.add('Page.bringToFront');
            return <String, dynamic>{};
          },
        },
      );
      addTearDown(server.stop);
      final Directory stateDir = Directory('${tempDir.path}/.dowel');
      await stateDir.create(recursive: true);
      await File('${stateDir.path}/state.json')
          .writeAsString(jsonEncode({'cdpPort': server.port, 'webPort': 5123}));
      StateFile.debugHomeOverride = tempDir.path;

      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: output,
        response: const {
          'ref': 'e7',
          'warnings': {
            'framesEnabled': false,
            'lifecycleState': 'hidden',
            'platform': 'web',
          },
        },
      );

      final exit = await TapirTapCommand().handle(ctx);

      expect(exit, equals(0));
      expect(frames, equals(<String>['Page.bringToFront']));
      expect(ctx.calls, equals(1));
      expect(output.content, contains('Tapped e7'));
      expect(output.content, contains('not repeated'));
    });
  });

  group('TapirTapCommand', () {
    test('name is tapir:tap', () {
      expect(TapirTapCommand().name, equals('tapir:tap'));
    });

    test('boot is CommandBoot.connected', () {
      expect(TapirTapCommand().boot, equals(CommandBoot.connected));
    });

    test('configure declares --ref option', () {
      final parser = ArgParser();
      TapirTapCommand().configure(parser);
      expect(parser.options.keys, contains('ref'));
    });

    test('handle forwards --ref to ext.tapir.tap', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e5'}),
        output: BufferedOutput(),
      );
      final exit = await TapirTapCommand().handle(ctx);
      expect(exit, equals(0));
      expect(ctx.lastMethod, equals('ext.tapir.tap'));
      expect(ctx.lastParams, containsPair('ref', 'e5'));
    });

    test('handle accepts q-shape refs (Playwright Locator path)', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'q3'}),
        output: BufferedOutput(),
      );
      await TapirTapCommand().handle(ctx);
      expect(ctx.lastParams, containsPair('ref', 'q3'));
    });

    test('configure declares --until and --untilTimeoutMs options', () {
      final parser = ArgParser();
      TapirTapCommand().configure(parser);
      expect(
        parser.options.keys,
        containsAll(<String>['until', 'untilTimeoutMs']),
      );
    });

    test(
      'handle forwards --until and --untilTimeoutMs to ext.tapir.tap',
      () async {
        final ctx = _StubContext(
          input: MapInput(const {
            'ref': 'e5',
            'until': 'Welcome back',
            'untilTimeoutMs': '5000',
          }),
          output: BufferedOutput(),
          response: const {'ref': 'e5', 'untilMatched': true},
        );
        final exit = await TapirTapCommand().handle(ctx);
        expect(exit, equals(0));
        expect(ctx.lastParams, containsPair('until', 'Welcome back'));
        expect(ctx.lastParams, containsPair('untilTimeoutMs', '5000'));
      },
    );

    group('--until verdict', () {
      Future<(int, String)> tap(
        Map<String, Object?> options,
        Map<String, dynamic> response,
      ) async {
        final output = BufferedOutput();
        final exit = await TapirTapCommand().handle(
          _StubContext(
            input: MapInput({'ref': 'e5', 'until': 'Saved', ...options}),
            output: output,
            response: response,
          ),
        );
        return (exit, output.content);
      }

      test('a hit exits 0 with the summary line alone', () async {
        final (exit, content) = await tap(const {}, const {
          'ref': 'e5',
          'untilMatched': true,
          'alreadyPresent': false,
        });

        expect(exit, equals(0));
        expect(content.trim().split('\n'), hasLength(1));
        expect(content, contains('Tapped e5'));
        expect(content, isNot(contains('untilMatched')));
      });

      test('a miss exits 1 and says not to repeat the tap', () async {
        final (exit, content) = await tap(const {}, const {
          'ref': 'e5',
          'untilMatched': false,
        });

        expect(exit, equals(1));
        expect(
          content.trim().split('\n').last,
          '[ERROR] tap done, but "Saved" did not appear; '
          'do not repeat the action, take a snapshot',
        );
      });

      test('a match that was there before the tap exits 0 and warns', () async {
        final (exit, content) = await tap(const {}, const {
          'ref': 'e5',
          'untilMatched': true,
          'alreadyPresent': true,
        });

        expect(exit, equals(0));
        // First, so the digest of a tapir:run step carries it.
        expect(content.split('\n').first, startsWith('[ERROR] ⚠ "Saved" was'));
        expect(content, contains('proves nothing'));
        expect(content, isNot(contains('did not appear')));
      });

      test('a response without untilMatched is a miss from an older '
          'tapir', () async {
        final (exit, content) = await tap(const {}, const {'ref': 'e5'});

        expect(exit, equals(1));
        expect(content, contains('did not appear'));
        expect(content, contains('older tapir'));
      });

      test('--json keeps the envelope and exits 1 on a miss', () async {
        final (exit, content) = await tap(
          const {'json': true},
          const {'ref': 'e5', 'untilMatched': false},
        );

        expect(exit, equals(1));
        expect(
          jsonDecode(content.split('\n').first),
          equals({'ref': 'e5', 'untilMatched': false}),
        );
        expect(content, contains('did not appear'));
      });

      test('--includeSnapshot prints the tree after the summary', () async {
        final (exit, content) = await tap(
          const {'includeSnapshot': true},
          const {
            'ref': 'e5',
            'untilMatched': true,
            'alreadyPresent': false,
            'snapshot': '- text "Saved"',
          },
        );

        expect(exit, equals(0));
        expect(content.trim().split('\n').last, equals('- text "Saved"'));
        expect(content, isNot(contains('"untilMatched"')));
      });

      test('an empty --until counts as not given', () async {
        final (exit, content) = await tap(
          const {'until': ''},
          const {'ref': 'e5'},
        );

        expect(exit, equals(0));
        expect(content, isNot(contains('did not appear')));
      });
    });

    test('handle omits until params when --until is absent', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e5'}),
        output: BufferedOutput(),
      );
      await TapirTapCommand().handle(ctx);
      expect(ctx.lastParams!.containsKey('until'), isFalse);
      expect(ctx.lastParams!.containsKey('untilTimeoutMs'), isFalse);
    });

    test('handle returns 1 when --ref is missing', () async {
      final ctx = _StubContext(
        input: MapInput(const {}),
        output: BufferedOutput(),
      );
      final exit = await TapirTapCommand().handle(ctx);
      expect(exit, equals(1));
      expect(ctx.lastMethod, isNull);
    });

    test('handle returns 1 when --ref is empty', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': ''}),
        output: BufferedOutput(),
      );
      final exit = await TapirTapCommand().handle(ctx);
      expect(exit, equals(1));
      expect(ctx.lastMethod, isNull);
    });

    test('--find and --find-key reach the extension as selectors', () async {
      for (final (Map<String, Object?> options, String ref) in [
        ({'find': 'Sign in'}, 'text=Sign in'),
        ({'find-key': 'save'}, 'key=save'),
      ]) {
        final ctx = _StubContext(
          input: MapInput(options),
          output: BufferedOutput(),
        );

        final exit = await TapirTapCommand().handle(ctx);

        expect(exit, equals(0), reason: ref);
        expect(ctx.lastParams, containsPair('ref', ref));
      }
    });

    test('--find beside --find-key is refused without a call', () async {
      final ctx = _StubContext(
        input: MapInput(const {'find': 'Save', 'find-key': 'save'}),
        output: BufferedOutput(),
      );

      final exit = await TapirTapCommand().handle(ctx);

      expect(exit, equals(1));
      expect(ctx.lastMethod, isNull);
    });

    test('--json prints the envelope instead of the summary', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7', 'json': true}),
        output: output,
        response: const {
          'ref': 'e7',
          'effect': {'kind': 'treeChanged', 'changed': true},
        },
      );

      final exit = await TapirTapCommand().handle(ctx);

      expect(exit, equals(0));
      expect(output.content, contains('"kind":"treeChanged"'));
      expect(output.content, isNot(contains('Tapped e7')));
    });

    test('the summary names a tap that left its target unchanged', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: output,
        response: const {
          'ref': 'e7',
          'effect': {'kind': 'treeChanged', 'changed': false},
        },
      );

      await TapirTapCommand().handle(ctx);

      expect(output.content, contains('Tapped e7 (target unchanged)'));
      expect(output.content, isNot(contains('no observable change')));
    });

    test('the summary points at snap when only the route changed', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e9'}),
        output: output,
        response: const {
          'ref': 'e9',
          'effect': {
            'kind': 'treeChanged',
            'changed': false,
            'routeChanged': true,
          },
        },
      );

      await TapirTapCommand().handle(ctx);

      expect(
        output.content,
        contains('Tapped e9 (route changed; run tapir:snap to see it)'),
      );
    });

    test('the summary names a route change beside a target change', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e9'}),
        output: output,
        response: const {
          'ref': 'e9',
          'effect': {
            'kind': 'treeChanged',
            'changed': true,
            'routeChanged': true,
          },
        },
      );

      await TapirTapCommand().handle(ctx);

      expect(
        output.content,
        contains('Tapped e9 (route changed; run tapir:snap to see it)'),
      );
    });

    test('the summary stays bare when the target changed', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: output,
        response: const {
          'ref': 'e7',
          'effect': {'kind': 'treeChanged', 'changed': true},
        },
      );

      await TapirTapCommand().handle(ctx);

      expect(output.content.trim(), endsWith('Tapped e7'));
    });

    test(
      'handle surfaces the frame-production banner beside the success line',
      () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e7'}),
          output: output,
          response: const {
            'ref': 'e7',
            'warnings': {
              'framesEnabled': false,
              'lifecycleState': 'hidden',
              'hint': 'The engine is not producing frames...',
            },
          },
        );

        final exit = await TapirTapCommand().handle(ctx);

        expect(exit, equals(0));
        // The default path prints `✓ Tapped e7` and discards the envelope, so
        // a tap that could not possibly land would otherwise read as a success.
        expect(output.content, contains('Tapped e7'));
        expect(output.content, contains('not producing frames'));
      },
    );

    test('a tap point outside the control prints one warning line', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: output,
        response: const {
          'ref': 'e7',
          'tapPointOutsideOwner': {
            'ownerRect': {
              'left': 216.0,
              'top': 80.0,
              'width': 72.0,
              'height': 28.0,
            },
            'point': {'x': 150.0, 'y': 60.0},
          },
        },
      );

      final exit = await TapirTapCommand().handle(ctx);

      expect(exit, equals(0));
      expect(output.content, contains('Tapped e7'));
      expect(output.content, contains('(150.0, 60.0)'));
      expect(output.content, contains('outside the control'));
      expect(output.content, contains('216.0, 80.0, 72.0x28.0'));
    });

    test(
      'a retargeted tap says it went to the control, not the centre',
      () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e7'}),
          output: output,
          response: const {
            'ref': 'e7',
            'retargeted': {
              'from': {'x': 400.0, 'y': 300.0},
              'to': {'x': 716.0, 'y': 556.0},
              'ownerRect': {
                'left': 656.0,
                'top': 536.0,
                'width': 120.0,
                'height': 40.0,
              },
            },
          },
        );

        final exit = await TapirTapCommand().handle(ctx);

        expect(exit, equals(0));
        expect(output.content, contains('Tapped e7 on its control'));
        expect(output.content, contains('(716.0, 556.0)'));
        expect(output.content, contains('(400.0, 300.0)'));
        expect(output.content, isNot(contains('outside the control')));
      },
    );

    test('a retargeted tap over a handled centre names the opt-out', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: output,
        response: const {
          'ref': 'e7',
          'retargeted': {
            'from': {'x': 400.0, 'y': 300.0},
            'to': {'x': 716.0, 'y': 556.0},
            'ownerRect': {
              'left': 656.0,
              'top': 536.0,
              'width': 120.0,
              'height': 40.0,
            },
            'centreHandled': true,
          },
        },
      );

      await TapirTapCommand().handle(ctx);

      expect(output.content, contains('--no-retarget'));
    });

    test('--no-retarget reaches the extension as retarget: false', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7', 'retarget': false}),
        output: BufferedOutput(),
        response: const {'ref': 'e7'},
      );

      await TapirTapCommand().handle(ctx);

      expect(ctx.lastParams, containsPair('retarget', 'false'));
    });

    test('a default tap sends no retarget param', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: BufferedOutput(),
        response: const {'ref': 'e7'},
      );

      await TapirTapCommand().handle(ctx);

      expect(ctx.lastParams, isNot(contains('retarget')));
    });

    test('a tap inside the control prints no warning', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e7'}),
        output: output,
        response: const {'ref': 'e7'},
      );

      await TapirTapCommand().handle(ctx);

      expect(output.content, isNot(contains('outside the control')));
    });

    group('--snapshot', () {
      test('configure offers full, diff and none', () {
        final parser = ArgParser();
        TapirTapCommand().configure(parser);
        expect(parser.options['snapshot']!.allowed, <String>[
          'full',
          'diff',
          'none',
        ]);
      });

      test('passes the mode through and drops includeSnapshot', () async {
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e5', 'snapshot': 'diff'}),
          output: BufferedOutput(),
        );

        await TapirTapCommand().handle(ctx);

        expect(ctx.lastParams, containsPair('snapshot', 'diff'));
        expect(ctx.lastParams!.containsKey('includeSnapshot'), isFalse);
      });

      test('prints the summary, then the snapshot text', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e5', 'snapshot': 'diff'}),
          output: output,
          response: const {
            'ref': 'e5',
            'snapshot':
                '- - button "Counter: 0" [ref=e5]\n'
                '+ - button "Counter: 1" [ref=e5]\n'
                '(2 of 9 lines changed)',
            'snapshotMode': 'diff',
          },
        );

        final exit = await TapirTapCommand().handle(ctx);

        expect(exit, equals(0));
        final String content = output.content;
        expect(content, isNot(contains('"snapshotMode"')));
        expect(content.indexOf('Tapped e5'), greaterThanOrEqualTo(0));
        expect(
          content.indexOf('Tapped e5'),
          lessThan(content.indexOf('- - button "Counter: 0" [ref=e5]')),
        );
        expect(content, contains('(2 of 9 lines changed)'));
      });

      test('--snapshot=none prints the summary alone', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e5', 'snapshot': 'none'}),
          output: output,
          response: const {'ref': 'e5'},
        );

        await TapirTapCommand().handle(ctx);

        expect(ctx.lastParams, containsPair('snapshot', 'none'));
        expect(output.content.trim().split('\n'), hasLength(1));
      });
    });
  });
}
