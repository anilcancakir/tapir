import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/utils/key_press.dart';

/// Tracks the key handlers registered on it, which [FocusManager] hides.
class _HandlerCountingFocusManager extends FocusManager {
  final List<OnKeyEventCallback> live = <OnKeyEventCallback>[];

  @override
  void addEarlyKeyEventHandler(OnKeyEventCallback handler) {
    live.add(handler);
    super.addEarlyKeyEventHandler(handler);
  }

  @override
  void removeEarlyKeyEventHandler(OnKeyEventCallback handler) {
    live.remove(handler);
    super.removeEarlyKeyEventHandler(handler);
  }

  @override
  void addLateKeyEventHandler(OnKeyEventCallback handler) {
    live.add(handler);
    super.addLateKeyEventHandler(handler);
  }

  @override
  void removeLateKeyEventHandler(OnKeyEventCallback handler) {
    live.remove(handler);
    super.removeLateKeyEventHandler(handler);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('deliverKeyPress', () {
    test('throws a StateError naming the key when the binding has no key data '
        'handler', () {
      final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
      final saved = dispatcher.onKeyData;
      dispatcher.onKeyData = null;
      addTearDown(() => dispatcher.onKeyData = saved);

      expect(
        () => deliverKeyPress(
          logical: LogicalKeyboardKey.escape,
          physical: PhysicalKeyboardKey.escape,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('Escape'),
          ),
        ),
      );
    });

    test('presses down then up, the character on the down half only', () {
      final List<KeyEvent> heard = <KeyEvent>[];
      bool handler(KeyEvent event) {
        heard.add(event);

        return false;
      }

      HardwareKeyboard.instance.addHandler(handler);
      addTearDown(() => HardwareKeyboard.instance.removeHandler(handler));

      deliverKeyPress(
        logical: LogicalKeyboardKey.keyG,
        physical: PhysicalKeyboardKey.keyG,
        character: 'g',
      );

      expect(heard.map((KeyEvent e) => e.runtimeType), <Type>[
        KeyDownEvent,
        KeyUpEvent,
      ]);
      expect(heard.first.character, 'g');
      expect(heard.last.character, isNull);
    });

    test('holds the modifiers while the key is delivered and releases them '
        'afterwards, in reverse', () {
      final List<(Type, LogicalKeyboardKey)> heard =
          <(Type, LogicalKeyboardKey)>[];
      bool? shiftHeldOnKey;
      bool? controlHeldOnKey;
      bool handler(KeyEvent event) {
        heard.add((event.runtimeType, event.logicalKey));
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.keyG) {
          shiftHeldOnKey = HardwareKeyboard.instance.isShiftPressed;
          controlHeldOnKey = HardwareKeyboard.instance.isControlPressed;
        }

        return false;
      }

      HardwareKeyboard.instance.addHandler(handler);
      addTearDown(() => HardwareKeyboard.instance.removeHandler(handler));

      deliverKeyPress(
        logical: LogicalKeyboardKey.keyG,
        physical: PhysicalKeyboardKey.keyG,
        modifiers: <KeyModifier>[KeyModifier.control, KeyModifier.shift],
      );

      expect(shiftHeldOnKey, isTrue);
      expect(controlHeldOnKey, isTrue);
      expect(heard, <(Type, LogicalKeyboardKey)>[
        (KeyDownEvent, LogicalKeyboardKey.controlLeft),
        (KeyDownEvent, LogicalKeyboardKey.shiftLeft),
        (KeyDownEvent, LogicalKeyboardKey.keyG),
        (KeyUpEvent, LogicalKeyboardKey.keyG),
        (KeyUpEvent, LogicalKeyboardKey.shiftLeft),
        (KeyUpEvent, LogicalKeyboardKey.controlLeft),
      ]);
      expect(HardwareKeyboard.instance.isShiftPressed, isFalse);
      expect(HardwareKeyboard.instance.isControlPressed, isFalse);
    });

    test('releases the modifiers even when the key delivery throws', () {
      final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
      final ui.KeyDataCallback saved = dispatcher.onKeyData!;
      dispatcher.onKeyData = (ui.KeyData data) {
        if (data.logical == LogicalKeyboardKey.keyG.keyId &&
            data.type == ui.KeyEventType.down) {
          throw StateError('key delivery failed');
        }

        return saved(data);
      };
      addTearDown(() => dispatcher.onKeyData = saved);

      expect(
        () => deliverKeyPress(
          logical: LogicalKeyboardKey.keyG,
          physical: PhysicalKeyboardKey.keyG,
          modifiers: <KeyModifier>[KeyModifier.shift],
        ),
        throwsStateError,
      );
      expect(HardwareKeyboard.instance.isShiftPressed, isFalse);
      expect(HardwareKeyboard.instance.physicalKeysPressed, isEmpty);
    });

    group('consumed', () {
      KeyPressReport pressG({
        List<KeyModifier> modifiers = const <KeyModifier>[],
      }) => deliverKeyPress(
        logical: LogicalKeyboardKey.keyG,
        physical: PhysicalKeyboardKey.keyG,
        modifiers: modifiers,
      );

      /// Mounts a focused node that answers the G key with [answer] and every
      /// other key with `handled`.
      Future<void> mount(WidgetTester tester, KeyEventResult answer) async {
        await tester.pumpWidget(
          Focus(
            autofocus: true,
            onKeyEvent: (FocusNode node, KeyEvent event) =>
                event.logicalKey == LogicalKeyboardKey.keyG
                ? answer
                : KeyEventResult.handled,
            child: const SizedBox.expand(),
          ),
        );
        await tester.pump();
      }

      testWidgets('is true when a focus node handles the key down', (
        WidgetTester tester,
      ) async {
        await mount(tester, KeyEventResult.handled);

        expect(pressG().consumed, isTrue);
      });

      testWidgets('is false when none does, whatever the modifier met', (
        WidgetTester tester,
      ) async {
        await mount(tester, KeyEventResult.ignored);

        expect(
          pressG(modifiers: <KeyModifier>[KeyModifier.shift]).consumed,
          isFalse,
        );
      });

      testWidgets('is false when a node only stops the propagation', (
        WidgetTester tester,
      ) async {
        await mount(tester, KeyEventResult.skipRemainingHandlers);

        expect(pressG().consumed, isFalse);
      });

      testWidgets('is true when an early handler of the app takes the key', (
        WidgetTester tester,
      ) async {
        await mount(tester, KeyEventResult.ignored);
        KeyEventResult early(KeyEvent event) => KeyEventResult.handled;
        FocusManager.instance.addEarlyKeyEventHandler(early);
        addTearDown(
          () => FocusManager.instance.removeEarlyKeyEventHandler(early),
        );

        expect(pressG().consumed, isTrue);
      });

      testWidgets('is null when the binding has not dispatched the key', (
        WidgetTester tester,
      ) async {
        await mount(tester, KeyEventResult.handled);
        final dispatcher = tester.binding.platformDispatcher;
        final ui.KeyDataCallback saved = dispatcher.onKeyData!;
        dispatcher.onKeyData = (ui.KeyData data) => false;
        addTearDown(() => dispatcher.onKeyData = saved);

        expect(pressG().consumed, isNull);
      });

      testWidgets('a throwing dispatch leaves no handler behind', (
        WidgetTester tester,
      ) async {
        final BuildOwner owner = tester.binding.buildOwner!;
        final FocusManager savedManager = owner.focusManager;
        final _HandlerCountingFocusManager manager =
            _HandlerCountingFocusManager();
        owner.focusManager = manager;
        addTearDown(() {
          owner.focusManager = savedManager;
          manager.dispose();
        });
        final dispatcher = tester.binding.platformDispatcher;
        final ui.KeyDataCallback saved = dispatcher.onKeyData!;
        int liveDuringDispatch = 0;
        dispatcher.onKeyData = (ui.KeyData data) {
          liveDuringDispatch = manager.live.length;
          throw StateError('key delivery failed');
        };
        addTearDown(() => dispatcher.onKeyData = saved);

        expect(pressG, throwsStateError);

        expect(liveDuringDispatch, greaterThan(0));
        expect(manager.live, isEmpty);
      });
    });
  });
}
