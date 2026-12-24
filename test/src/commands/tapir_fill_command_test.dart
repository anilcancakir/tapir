import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_fill_command.dart';

class _StubContext extends DowelContext {
  _StubContext({
    required DowelInput input,
    required DowelOutput output,
    this._response = const {},
  }) : super.bare(input, output);

  final Map<String, dynamic> _response;
  String? lastMethod;
  Map<String, dynamic>? lastParams;

  @override
  Future<T> callExtension<T>(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    lastMethod = method;
    lastParams = params;
    return _response as T;
  }
}

void main() {
  group('TapirFillCommand', () {
    test('name is tapir:fill', () {
      expect(TapirFillCommand().name, equals('tapir:fill'));
    });

    test('boot is CommandBoot.connected', () {
      expect(TapirFillCommand().boot, equals(CommandBoot.connected));
    });

    test('configure declares --ref and --text options', () {
      final parser = ArgParser();
      TapirFillCommand().configure(parser);
      expect(parser.options.keys, containsAll(<String>['ref', 'text']));
    });

    test('handle forwards --ref and --text to ext.tapir.fill', () async {
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e5', 'text': 'hello'}),
        output: BufferedOutput(),
      );
      final exit = await TapirFillCommand().handle(ctx);
      expect(exit, equals(0));
      expect(ctx.lastMethod, equals('ext.tapir.fill'));
      expect(ctx.lastParams, containsPair('ref', 'e5'));
      expect(ctx.lastParams, containsPair('text', 'hello'));
    });

    test('handle returns 1 when --ref is missing', () async {
      final ctx = _StubContext(
        input: MapInput(const {'text': 'hello'}),
        output: BufferedOutput(),
      );
      final exit = await TapirFillCommand().handle(ctx);
      expect(exit, equals(1));
      expect(ctx.lastMethod, isNull);
    });

    test('--find names the field while --text stays the value', () async {
      final parser = ArgParser();
      TapirFillCommand().configure(parser);
      final ctx = _StubContext(
        input: ArgvInput.parse(parser, ['--find=Email', '--text=a@b.c']),
        output: BufferedOutput(),
      );

      final exit = await TapirFillCommand().handle(ctx);

      expect(exit, equals(0));
      expect(ctx.lastMethod, equals('ext.tapir.fill'));
      expect(ctx.lastParams, containsPair('ref', 'text=Email'));
      expect(ctx.lastParams, containsPair('text', 'a@b.c'));
    });

    test('--ref beside --find is refused without a call', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {'ref': 'e1', 'find': 'Save', 'text': 'x'}),
        output: output,
      );

      final exit = await TapirFillCommand().handle(ctx);

      expect(exit, equals(1));
      expect(ctx.lastMethod, isNull);
      expect(output.content, contains('--find-key'));
    });

    group('.handle() outcome summary', () {
      test(
        'unverified effect prints what the field holds and exits 1',
        () async {
          final output = BufferedOutput();
          final ctx = _StubContext(
            input: MapInput(const {'ref': 'e5', 'text': 'hello'}),
            output: output,
            response: const {
              'effect': {'kind': 'text', 'verified': false, 'value': 'hel'},
            },
          );

          final exit = await TapirFillCommand().handle(ctx);

          expect(exit, equals(1));
          expect(output.content, contains('[ERROR]'));
          expect(output.content, contains('e5'));
          expect(output.content, contains('"hel"'));
          expect(output.content, contains('"hello"'));
          expect(output.content, isNot(contains('Filled')));
        },
      );

      test('verified effect keeps the plain summary and exits 0', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e5', 'text': 'hello'}),
          output: output,
          response: const {
            'effect': {'kind': 'text', 'verified': true, 'value': 'hello'},
          },
        );

        final exit = await TapirFillCommand().handle(ctx);

        expect(exit, equals(0));
        expect(output.content, contains('Filled e5'));
      });

      test('a nearest-match target names the field that was written', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e5', 'text': 'hello'}),
          output: output,
          response: const {
            'effect': {
              'kind': 'text',
              'verified': true,
              'value': 'hello',
              'target': {
                'matchKind': 'nearest',
                'label': null,
                'rect': {'x': 10.5, 'y': 48.0, 'width': 200.0, 'height': 24.0},
              },
            },
          },
        );

        final exit = await TapirFillCommand().handle(ctx);

        expect(exit, equals(0));
        expect(output.content, contains('nearest'));
        expect(output.content, contains('(10.5, 48, 200x24)'));
        expect(output.content, contains('Filled e5'));
      });

      test('an overlapping target keeps the plain summary', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'ref': 'e5', 'text': 'hello'}),
          output: output,
          response: const {
            'effect': {
              'kind': 'text',
              'verified': true,
              'value': 'hello',
              'target': {
                'matchKind': 'overlap',
                'label': 'Name',
                'rect': {'x': 0.0, 'y': 0.0, 'width': 200.0, 'height': 24.0},
              },
            },
          },
        );

        await TapirFillCommand().handle(ctx);

        expect(output.content, isNot(contains('nearest')));
      });

      test(
        '--json prints the envelope untouched for an unverified effect',
        () async {
          final output = BufferedOutput();
          final ctx = _StubContext(
            input: MapInput(const {'ref': 'e5', 'text': 'hello', 'json': true}),
            output: output,
            response: const {
              'effect': {'kind': 'text', 'verified': false, 'value': 'hel'},
            },
          );

          final exit = await TapirFillCommand().handle(ctx);

          expect(exit, equals(0));
          expect(output.content, contains('"verified":false'));
          expect(output.content, isNot(contains('[ERROR]')));
        },
      );
    });

    group('--until', () {
      const Map<String, dynamic> verified = {
        'effect': {'kind': 'text', 'verified': true, 'value': 'hello'},
      };
      const Map<String, dynamic> unverified = {
        'effect': {'kind': 'text', 'verified': false, 'value': 'hel'},
      };

      Future<(int, String)> fill(
        Map<String, dynamic> response, {
        bool json = false,
      }) async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput({
            'ref': 'e5',
            'text': 'hello',
            'until': 'Looks good',
            'untilTimeoutMs': '800',
            'json': json,
          }),
          output: output,
          response: response,
        );
        final exit = await TapirFillCommand().handle(ctx);
        expect(ctx.lastParams, containsPair('until', 'Looks good'));
        expect(ctx.lastParams, containsPair('untilTimeoutMs', '800'));
        return (exit, output.content);
      }

      test('a hit exits 0 and a miss exits 1 after the summary', () async {
        final hit = await fill(const {...verified, 'untilMatched': true});
        final miss = await fill(const {...verified, 'untilMatched': false});

        expect(hit.$1, equals(0));
        expect(hit.$2, contains('Filled e5'));
        expect(miss.$1, equals(1));
        expect(miss.$2, contains('fill done, but "Looks good" did not appear'));
      });

      test('an unverified fill keeps its own error alone', () async {
        for (final bool json in [false, true]) {
          final (exit, content) = await fill(unverified, json: json);

          expect(exit, equals(1));
          expect(content, contains('Fill not verified: e5 holds "hel"'));
          expect(content, isNot(contains('did not appear')));
          expect(content, isNot(contains('older tapir')));
        }
      });
    });

    test(
      '--snapshot passes the mode through and prints the text after',
      () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {
            'ref': 'e5',
            'text': 'hi',
            'snapshot': 'diff',
          }),
          output: output,
          response: const {
            'ref': 'e5',
            'filled': true,
            'snapshot':
                '+ - textbox "Name": "hi" [ref=e5]\n'
                '(1 of 4 lines changed)',
            'snapshotMode': 'diff',
          },
        );

        final exit = await TapirFillCommand().handle(ctx);

        expect(exit, equals(0));
        expect(ctx.lastParams, containsPair('snapshot', 'diff'));
        expect(ctx.lastParams!.containsKey('includeSnapshot'), isFalse);
        final String content = output.content;
        expect(content, isNot(contains('"snapshotMode"')));
        expect(
          content.indexOf('Filled e5'),
          lessThan(content.indexOf('(1 of 4 lines changed)')),
        );
        expect(content.indexOf('Filled e5'), greaterThanOrEqualTo(0));
      },
    );
  });
}
