import 'dart:ui' as ui;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'semantics_name.dart';

/// A modifier key [deliverKeyPress] can hold across a press, as its left-hand
/// key: the logical and physical halves pair, because the keyboard state
/// releases a key by its physical half.
enum KeyModifier {
  control(LogicalKeyboardKey.controlLeft, PhysicalKeyboardKey.controlLeft),
  shift(LogicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.shiftLeft),
  alt(LogicalKeyboardKey.altLeft, PhysicalKeyboardKey.altLeft),
  meta(LogicalKeyboardKey.metaLeft, PhysicalKeyboardKey.metaLeft);

  const KeyModifier(this.logical, this.physical);

  final LogicalKeyboardKey logical;

  final PhysicalKeyboardKey physical;
}

/// Where a press from [deliverKeyPress] went and what became of it.
@immutable
final class KeyPressReport {
  const KeyPressReport({
    required this.focusNode,
    required this.restored,
    required this.consumed,
  });

  /// [focusNodeLabel] of the node that had primary focus when the key went
  /// down, read before the key could move it. Null in an app where nothing
  /// has asked for focus yet: Flutter drops a key then.
  final String? focusNode;

  /// Whether focus was parked and this press gave it back to a widget's node.
  ///
  /// False when only a scope came back, or nothing did: then no widget had
  /// focus before it was parked either.
  final bool restored;

  /// Whether something stopped the main key's down event before it had passed
  /// every focus node.
  ///
  /// True when a node from the focused one up to the root, or an early key
  /// handler of the app, answered `handled`; also when one of them threw, for
  /// Flutter reports that error and drops the event. False when all of them
  /// let it pass or a node only stopped the propagation
  /// (`skipRemainingHandlers`, which a text field answers for the characters
  /// it takes from the text input channel), and when nothing has focus. False
  /// is not "nothing happened": a handler can act and still answer `ignored`,
  /// and `HardwareKeyboard` and late key handlers are not counted. Null when
  /// the event was not seen at the focus tree: an early handler registered
  /// before this press threw, or the binding holds it
  /// back behind a real key it is still waiting on.
  final bool? consumed;

  /// The `focus` block of a response.
  Map<String, dynamic> get focusJson => <String, dynamic>{
    'node': focusNode,
    'restored': restored,
  };
}

/// The node a key press would give parked focus back to, or null when focus
/// is not parked or no widget had it.
///
/// While the app is not `resumed`, Flutter on desktop and web moves primary
/// focus to the root scope, which remembers its focused descendant. A scope at
/// the end of that chain is an app where no widget was focused, or one that
/// called `unfocus()`, and does not count.
FocusNode? parkedFocusNode() {
  final FocusManager manager = FocusManager.instance;
  if (manager.primaryFocus != manager.rootScope) return null;

  FocusNode? node = manager.rootScope;
  while (node is FocusScopeNode) {
    node = node.focusedChild;
  }

  return node != null && node.canRequestFocus ? node : null;
}

/// A name for [node] a reader can match to the screen: the semantics label
/// its widget contributes to, else its `debugLabel` (set in debug builds
/// only), else the type of its widget.
///
/// A scope skips the semantics label: it spans many controls, so the label
/// found there would name something else.
String focusNodeLabel(FocusNode node) {
  final BuildContext? context = node.context;
  final RenderObject? renderObject =
      node is! FocusScopeNode && context != null && context.mounted
      ? context.findRenderObject()
      : null;
  final String? semanticsLabel = renderObject == null
      ? null
      : semanticsLabelFor(renderObject);

  return semanticsLabel ??
      node.debugLabel ??
      '${context?.widget.runtimeType ?? node.runtimeType}';
}

/// The name ([mergedSemanticsName]) of the semantics node [renderObject]
/// contributes to, climbing to the node a merge folds it into; null when it
/// has none.
String? semanticsLabelFor(RenderObject renderObject) {
  RenderObject? current = renderObject;
  while (current != null) {
    SemanticsNode? node = current.debugSemantics;
    if (node != null) {
      while (node!.isMergedIntoParent && node.parent != null) {
        node = node.parent;
      }
      final String label = mergedSemanticsName(node.getSemanticsData());

      return label.isEmpty ? null : label;
    }
    current = current.parent;
  }

  return null;
}

/// Presses a key down and lets it up again, the way a keyboard does.
///
/// Focus parked on the root scope (see [parkedFocusNode]) is given back first,
/// or the key would reach no widget. Only focus moves: a text field keeps its
/// caret and selection, no lifecycle state is sent, and the next real
/// lifecycle change parks or restores focus as usual.
/// Focus the user cleared with `unfocus()` sits on an enclosing scope, not on
/// the root, and stays there.
///
/// Both halves enter through the binding's `onKeyData`, the handler the
/// platform delivers real key data to, so they reach [HardwareKeyboard] AND
/// the focus tree, where `Focus.onKeyEvent` and `Shortcuts` listen. Handing
/// them to [HardwareKeyboard.handleKeyEvent] directly reaches only the
/// keyboard's global handlers, and no focused widget ever hears the key. They
/// are marked synthesized, which is what makes the binding dispatch each at
/// once rather than hold it for a raw event that never follows.
///
/// Two limits come with the route. A real key whose raw message has not
/// arrived yet holds both halves back until the next real key. And on an
/// embedder that sends only raw key messages (none of Flutter's own; a third
/// party such as flutter-tizen may), a press made before the first real key
/// fixes the binding's transit mode to key data, so `handleRawKeyMessage`
/// never attaches its converter and the app's real keys stop reaching
/// [HardwareKeyboard] and the focus tree until it restarts; made after the
/// first real key, the press asserts in a debug build and is dropped in a
/// release one. Do not drive such an embedder with this helper.
///
/// [character] rides on the down half only, as a real press carries it; a
/// text field takes its text from the text input channel, not from here.
///
/// [modifiers] go down in order before the key and come up in reverse after
/// it, so a `Shortcuts` binding that matches modifiers exactly sees them held
/// when the key goes down. They come up even when delivering the key throws.
///
/// Throws [StateError] when the binding has no key data handler; nothing is
/// pressed then, and focus is left as it was.
KeyPressReport deliverKeyPress({
  required LogicalKeyboardKey logical,
  required PhysicalKeyboardKey physical,
  String? character,
  List<KeyModifier> modifiers = const <KeyModifier>[],
}) {
  final ui.KeyDataCallback? deliver =
      ServicesBinding.instance.platformDispatcher.onKeyData;

  if (deliver == null) {
    throw StateError(
      '[tapir] the binding has no key data handler to deliver '
      '${logical.debugName ?? logical.keyLabel} to',
    );
  }

  final FocusManager manager = FocusManager.instance;
  final bool parked = manager.primaryFocus == manager.rootScope;
  if (parked) {
    // A single-line field on desktop and web selects all its text when it
    // gains focus, except on a real resume, so the key would replace it.
    final TextEditingController? text = parkedFocusNode()?.context
        ?.findAncestorStateOfType<EditableTextState>()
        ?.widget
        .controller;
    final TextSelection? selection = text?.selection;
    manager.rootScope.requestFocus();
    manager.applyFocusChangesIfNeeded();
    if (selection != null && selection.isValid) text!.selection = selection;
  }
  final FocusNode? focused = manager.primaryFocus;
  final String? focusNode = focused == null ? null : focusNodeLabel(focused);
  final bool restored = parked && focused != null && focused is! FocusScopeNode;

  final Duration now = Duration(
    microseconds: DateTime.now().microsecondsSinceEpoch,
  );
  final Duration later = now + const Duration(milliseconds: 16);

  ui.KeyData half(
    ui.KeyEventType type,
    Duration timeStamp, {
    required LogicalKeyboardKey logical,
    required PhysicalKeyboardKey physical,
    String? character,
  }) => ui.KeyData(
    timeStamp: timeStamp,
    type: type,
    physical: physical.usbHidUsage,
    logical: logical.keyId,
    character: type == ui.KeyEventType.down ? character : null,
    synthesized: true,
  );

  // The late handler alone cannot tell a consumed event from one the binding
  // never dispatched, so an early handler records that it arrived.
  bool arrived = false;
  bool passedEveryNode = false;
  bool isMainKeyDown(KeyEvent event) =>
      event is KeyDownEvent && event.physicalKey == physical;
  KeyEventResult onEarly(KeyEvent event) {
    if (isMainKeyDown(event)) arrived = true;

    return KeyEventResult.ignored;
  }

  KeyEventResult onLate(KeyEvent event) {
    if (isMainKeyDown(event)) passedEveryNode = true;

    return KeyEventResult.ignored;
  }

  // A modifier counts as held only once its down half went through, so the
  // release below never lets up a key the keyboard state never saw go down.
  final List<KeyModifier> held = <KeyModifier>[];

  manager
    ..addEarlyKeyEventHandler(onEarly)
    ..addLateKeyEventHandler(onLate);
  try {
    for (final KeyModifier modifier in modifiers) {
      deliver(
        half(
          ui.KeyEventType.down,
          now,
          logical: modifier.logical,
          physical: modifier.physical,
        ),
      );
      held.add(modifier);
    }

    deliver(
      half(
        ui.KeyEventType.down,
        now,
        logical: logical,
        physical: physical,
        character: character,
      ),
    );
    deliver(
      half(ui.KeyEventType.up, later, logical: logical, physical: physical),
    );
  } finally {
    // First, so that a modifier release that throws cannot leave them behind.
    manager
      ..removeEarlyKeyEventHandler(onEarly)
      ..removeLateKeyEventHandler(onLate);

    // A modifier left down would ride on every later key the app hears, real
    // or synthesized, until a real press of it comes along.
    for (final KeyModifier modifier in held.reversed) {
      deliver(
        half(
          ui.KeyEventType.up,
          later,
          logical: modifier.logical,
          physical: modifier.physical,
        ),
      );
    }
  }

  return KeyPressReport(
    focusNode: focusNode,
    restored: restored,
    consumed: switch ((focused, arrived)) {
      (null, _) => false,
      (_, true) => !passedEveryNode,
      (_, false) => null,
    },
  );
}
