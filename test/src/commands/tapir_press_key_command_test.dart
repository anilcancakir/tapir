import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_press_key_command.dart';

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
  group('TapirPressKeyCommand', () {
    test('name is tapir:press_key', () {
      expect(TapirPressKeyCommand().name, equals('tapir:press_key'));
    });

    test('boot is CommandBoot.connected', () {
      expect(TapirPressKeyCommand().boot, equals(CommandBoot.connected));
    });

    test('configure declares --key and --modifiers', () {
      final parser = ArgParser();
      TapirPressKeyCommand().configure(parser);
      expect(parser.options.keys, containsAll(<String>['key', 'modifiers']));
    });

    test('handle forwards --key only when modifiers omitted', () async {
      final ctx = _StubContext(
        input: MapInput(const {'key': 'Enter'}),
        output: BufferedOutput(),
      );
      await TapirPressKeyCommand().handle(ctx);
      expect(ctx.lastMethod, equals('ext.tapir.press_key'));
      expect(ctx.lastParams, containsPair('key', 'Enter'));
    });

    test('handle forwards --key + --modifiers when both present', () async {
      final ctx = _StubContext(
        input: MapInput(const {'key': 'a', 'modifiers': 'ctrl,shift'}),
        output: BufferedOutput(),
      );
      await TapirPressKeyCommand().handle(ctx);
      expect(
        ctx.lastParams,
        allOf(
          containsPair('key', 'a'),
          containsPair('modifiers', 'ctrl,shift'),
        ),
      );
    });

    test('handle returns 1 when --key is missing', () async {
      final ctx = _StubContext(
        input: MapInput(const {}),
        output: BufferedOutput(),
      );
      final exit = await TapirPressKeyCommand().handle(ctx);
      expect(exit, equals(1));
      expect(ctx.lastMethod, isNull);
    });

    test('--until exits 1 on a miss and keeps the focus report', () async {
      final output = BufferedOutput();
      final ctx = _StubContext(
        input: MapInput(const {
          'key': 'Enter',
          'until': 'Saved',
          'includeSnapshot': true,
        }),
        output: output,
        response: const {
          'focus': {'node': null, 'restored': false},
          'consumed': false,
          'untilMatched': false,
          'snapshot': '- text "Draft"',
        },
      );

      final exit = await TapirPressKeyCommand().handle(ctx);

      expect(exit, equals(1));
      expect(ctx.lastParams, containsPair('until', 'Saved'));
      final List<String> lines = output.content.trim().split('\n');
      expect(lines, hasLength(3));
      expect(lines[0], contains('Pressed Enter (no widget consumed the key'));
      expect(lines[1], equals('- text "Draft"'));
      expect(lines[2], contains('press_key done, but "Saved" did not appear'));
    });

    group('.handle() outcome summary', () {
      test('--modifiers presses without a not-applied notice', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'key': 'a', 'modifiers': 'ctrl,shift'}),
          output: output,
        );

        final exit = await TapirPressKeyCommand().handle(ctx);

        expect(exit, equals(0));
        expect(output.content, isNot(contains('[ERROR]')));
        expect(output.content, isNot(contains('not applied')));
        expect(output.content, contains('Pressed a'));
      });

      test('--modifiers help names every accepted modifier', () {
        final parser = ArgParser();
        TapirPressKeyCommand().configure(parser);

        expect(
          parser.options['modifiers']!.help,
          allOf(
            contains('control'),
            contains('ctrl'),
            contains('shift'),
            contains('alt'),
            contains('meta'),
          ),
        );
      });

      Future<String> summary(Map<String, dynamic> response) async {
        final output = BufferedOutput();
        final exit = await TapirPressKeyCommand().handle(
          _StubContext(
            input: MapInput(const {'key': 'Enter'}),
            output: output,
            response: response,
          ),
        );
        expect(exit, equals(0));

        return output.content;
      }

      test('a consumed press on a focused node prints as before', () async {
        final healthy = await summary(const {
          'ok': true,
          'focus': {'node': 'Email', 'restored': false},
          'consumed': true,
        });

        expect(healthy, equals(await summary(const {'ok': true})));
      });

      test('says when focus was given back', () async {
        expect(
          await summary(const {
            'focus': {'node': 'Email', 'restored': true},
            'consumed': true,
          }),
          contains('Pressed Enter (gave focus back to "Email")'),
        );
      });

      test('says when no widget consumed the key, and where it went', () async {
        final content = await summary(const {
          'focus': {'node': 'Root Focus Scope', 'restored': false},
          'consumed': false,
        });

        expect(
          content,
          contains(
            'Pressed Enter (no widget consumed the key; '
            'it went to "Root Focus Scope")',
          ),
        );
        expect(
          await summary(const {
            'focus': {'node': null, 'restored': false},
            'consumed': false,
          }),
          contains('(no widget consumed the key; nothing has focus)'),
        );
        expect(content, isNot(contains('nothing happened')));
      });

      test('says when the key has not reached the focus tree', () async {
        expect(
          await summary(const {
            'focus': {'node': 'Email', 'restored': false},
            'consumed': null,
          }),
          contains('the key has not reached the focus tree yet'),
        );
      });

      test('no notice without --modifiers', () async {
        final output = BufferedOutput();
        final ctx = _StubContext(
          input: MapInput(const {'key': 'Enter'}),
          output: output,
        );

        await TapirPressKeyCommand().handle(ctx);

        expect(output.content, isNot(contains('not applied')));
      });
    });
  });
}
