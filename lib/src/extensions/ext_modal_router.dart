import 'dart:developer' as developer;
import 'dart:ui' show FlutterView, SemanticsFlags, Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:dowel/dowel.dart';

import '../utils/pointer_id.dart';
import '../utils/actionability_gate.dart'
    show resolveViewFor, visibleViewportOf;
import '../utils/tapir_register.dart';
import '../utils/tapir_response.dart';
import '../utils/error_envelope.dart';
import '../utils/frame_sync.dart';
import '../utils/key_press.dart';
import '../utils/perf_interaction.dart';
import '../utils/viewport_visibility.dart';

// ---------------------------------------------------------------------------
// Self-registration entry point
// ---------------------------------------------------------------------------

/// Registers the `ext.tapir.dismiss_modals` VM Service extension.
///
/// This extension pops any modal routes (bottom sheets, dialogs, popups) that
/// are sitting above the current page route without disturbing the underlying
/// navigation stack.
///
/// Idempotent: [registerExtensionIdempotent] swallows the [ArgumentError]
/// thrown on hot-restart duplicate registration.
///
/// Called once from `registerAllTapirExtensions`
/// (`register_tapir_extensions.dart`).
void registerModalRouterExtension() {
  registerTapirExtension('ext.tapir.dismiss_modals', tapirDismissModalsHandler);
  registerTapirExtension('ext.tapir.reset_overlays', tapirResetOverlaysHandler);
}

// ---------------------------------------------------------------------------
// Modal-dismissal helper (exported for reuse in ext_navigation.dart)
// ---------------------------------------------------------------------------

/// Returns `true` when [route] is a modal overlay that should be dismissed.
///
/// Matches any [PopupRoute] subclass — this covers [ModalBottomSheetRoute],
/// [RawDialogRoute] (and therefore [DialogRoute] / [AlertDialog]), and
/// [PopupMenuRouteLayout]. [PopupRoute] is Flutter's canonical base class for
/// overlays that sit above page routes without forming part of the navigation
/// stack.
///
/// Does NOT match [MaterialPageRoute], [CupertinoPageRoute], or GoRouter page
/// routes — those are real navigation entries that must never be auto-popped.
bool isModalRoute(Route<dynamic> route) => route is PopupRoute;

/// Walks the element tree rooted at [root] depth-first and collects ALL
/// [NavigatorState] instances found.
///
/// [Navigator.maybeOf] requires an element that is already a descendant of the
/// [Navigator] in question. [WidgetsBinding.instance.rootElement] sits above
/// all navigators, so `maybeOf` always returns null from there. Walking the
/// tree directly finds every [Navigator] widget regardless of nesting depth.
///
/// The list is returned in DFS discovery order: the root navigator (outermost)
/// appears first, nested navigators appear later. Callers that want to dismiss
/// modals innermost-first should reverse the list before processing.
List<NavigatorState> _collectNavigatorsInTree(Element root) {
  final List<NavigatorState> found = [];

  void visit(Element element) {
    if (element is StatefulElement && element.state is NavigatorState) {
      found.add(element.state as NavigatorState);
    }
    element.visitChildren(visit);
  }

  visit(root);
  return found;
}

/// How many frames a modal whose pop was refused gets to leave on its own.
///
/// A router that guards a route's exit (go_router's `GoRoute.onExit`) refuses
/// the pop synchronously, decides in a microtask and removes an allowed route
/// when it rebuilds its pages on the next frame. Three frames cover that with
/// room for a slower rebuild; a guard that refuses, or an async exit that
/// never lands, costs at most three [awaitFrameOrTimeout] waits.
const int _kGuardedExitFrames = 3;

/// Dismisses all modal routes above the current page route across ALL
/// [NavigatorState] instances in the widget tree, and returns the total count
/// of routes popped.
///
/// Steps:
/// 1. Walk the element tree from [WidgetsBinding.instance.rootElement] to
///    collect every [NavigatorState]. The walk is necessary because
///    [Navigator.maybeOf] requires a descendant context of the navigator, which
///    is not available from the root element.
/// 2. Process each navigator newest-scope-first (reversed DFS order), popping
///    its top [PopupRoute] one at a time until a page route is on top. This
///    dismisses [ModalBottomSheetRoute] (nearest navigator, the default for
///    [showModalBottomSheet]) and [RawDialogRoute]/[DialogRoute] (root
///    navigator, the default for [showDialog]). A plain modal leaves inside
///    its pop, so no frame is awaited for it.
/// 3. Count each [PopupRoute] that left across all navigators and return the
///    sum.
///
/// A modal whose exit is guarded (a go_router `onExit` route) is popped once
/// and given [_kGuardedExitFrames] frames to leave. One that leaves counts and
/// dismissal carries on below it; one that is still there (the guard refused,
/// or its exit never landed) stays open, is not counted, and ends dismissal on
/// that navigator. The call never pops a route twice and always returns.
///
/// A call that arrives while another traversal is waiting on a guarded modal
/// joins it and answers the same count: two traversals would read the same top
/// route and pop it twice, which asks a "discard changes?" guard twice and
/// counts the route once per caller.
///
/// Returns the total number of routes popped (0 when no modals are open or
/// when the widget tree is not yet initialised). The page navigation stack is
/// never touched: only [PopupRoute] subclasses are popped.
Future<int> dismissAllModals() =>
    _dismissInFlight ??= _dismissEveryNavigator().whenComplete(() {
      _dismissInFlight = null;
    });

/// The traversal [dismissAllModals] callers share while it is running.
Future<int>? _dismissInFlight;

Future<int> _dismissEveryNavigator() async {
  // 1. Locate the root element. If the binding is not initialised yet (e.g.
  //    very early in startup) return 0 — nothing to dismiss.
  final Element? root = WidgetsBinding.instance.rootElement;
  if (root == null) return 0;

  // 2. Collect all NavigatorStates. Return early when none exist.
  final List<NavigatorState> navigators = _collectNavigatorsInTree(root);
  if (navigators.isEmpty) return 0;

  int popped = 0;

  // 3. Process navigators newest-scope-first (innermost first) so that a
  //    nested navigator's modals are dismissed before the root navigator's
  //    modals. The DFS walk finds the root navigator first, so reversing gives
  //    us innermost-first order.
  for (final NavigatorState navigator in navigators.reversed) {
    popped += await _dismissModalsOn(navigator);
  }

  return popped;
}

/// Pops the [PopupRoute]s on top of [navigator] one at a time and returns how
/// many left.
///
/// Never loops over a pop that did not advance: a synchronous `popUntil` over
/// a guarded route re-pops a route that cannot leave until a microtask runs,
/// and the microtask never gets to run, so the main thread spins forever.
Future<int> _dismissModalsOn(NavigatorState navigator) async {
  int popped = 0;

  while (navigator.mounted) {
    final Route<dynamic>? top = topRouteOf(navigator);
    if (top is! PopupRoute) return popped;

    // 1. A route holding local history entries spends this pop on its newest
    //    entry and stays; the entries are finite, so pop again on the next
    //    pass without counting.
    final bool popsInternally = top.willHandlePopInternally;
    navigator.pop();
    if (popsInternally) continue;

    // 2. A plain modal has already left; a guarded one gets a few frames for
    //    its exit to land.
    for (int frame = 0; frame < _kGuardedExitFrames && top.isActive; frame++) {
      await awaitFrameOrTimeout();
    }

    // 3. Still there: the guard refused or the exit never landed. Leave it
    //    open rather than popping it again.
    if (top.isActive) return popped;
    popped++;
  }

  return popped;
}

/// The route on top of [navigator], or `null` when its history is empty.
///
/// Inspect only: the `popUntil` predicate accepts the first route, so nothing
/// is popped. Must not be called while [navigator] is mid-update (its history
/// is locked during a push or pop).
Route<dynamic>? topRouteOf(NavigatorState navigator) {
  Route<dynamic>? top;
  navigator.popUntil((Route<dynamic> route) {
    top = route;
    return true; // inspect only; never pop here.
  });

  return top;
}

// ---------------------------------------------------------------------------
// VM Service extension handler
// ---------------------------------------------------------------------------

/// Handler for `ext.tapir.dismiss_modals`.
///
/// Params: none.
///
/// On success: `{ "popped": N }` where N is the number of modal routes removed.
/// The underlying page navigation stack is never touched.
///
/// Use this before [extTapirNavigateHandler] navigates to a new route so that
/// stuck modal sheets do not block the new page from rendering.
Future<developer.ServiceExtensionResponse> tapirDismissModalsHandler(
  String method,
  Map<String, String> params,
) async {
  try {
    final int popped = await runPerfInteraction(
      'dismiss_modals',
      null,
      dismissAllModals,
    );

    return tapirResult(<String, dynamic>{'popped': popped});
  } catch (e, st) {
    developer.log(
      '[tapir] tapirDismissModalsHandler error: $e\n$st',
      name: 'tapir',
    );
    return tapirError(e.toString(), TapirErrorEnvelope.unexpected());
  }
}

// ---------------------------------------------------------------------------
// ext.tapir.reset_overlays
// ---------------------------------------------------------------------------

/// Common Cancel / Dismiss button labels tried (in order) by the
/// reset-overlays fallback tap. Matched case-insensitively against the
/// SemanticsNode label of tappable nodes.
const List<String> _kDismissLabels = <String>[
  'Cancel',
  'Dismiss',
  'Close',
  'OK',
  'Done',
];

/// Handler for `ext.tapir.reset_overlays` — the one-call "get back to a known
/// clean screen" composition that promotes the manual dismiss + Escape +
/// Cancel-tap dance into a first-class command.
///
/// Idempotent: safe to call when nothing is open (returns `popped: 0`,
/// `escaped: false`, `dismissTapped: false`). Three escalating layers run in
/// order, each a no-op when the prior already cleared the overlays:
/// 1. [dismissAllModals] pops every [PopupRoute] (dialogs, bottom sheets,
///    popups) across every navigator without touching the page stack.
/// 2. An `Escape` key press handles overlays that listen for the dismiss
///    shortcut but are NOT [PopupRoute]s (custom `OverlayEntry` panels,
///    dropdown menus closed via `Shortcuts`).
/// 3. A Cancel / Dismiss / Close / OK / Done labelled tap handles modal
///    barriers that require an explicit affordance to close. This layer fires
///    only for a [PopupRoute] that is still open after layers 1-2, and only
///    on a button inside it (see [_openModals]); it is deliberately not
///    attempted for fully-custom [OverlayEntry] overlays, since tapping such a
///    label on a clean screen would hit a legitimate page button.
///
/// Params: none.
///
/// Response: `{ "popped": N, "escaped": bool, "dismissTapped": bool }`.
Future<developer.ServiceExtensionResponse> tapirResetOverlaysHandler(
  String method,
  Map<String, String> params,
) async {
  try {
    // The three layers are one gesture to the app, so one interaction spans
    // them.
    final (
      int popped,
      bool escaped,
      bool dismissTapped,
    ) = await runPerfInteraction('reset_overlays', null, () async {
      // 1. Pop every PopupRoute. This alone clears the common cases
      //    (showDialog, showModalBottomSheet, showMenu) and is fully
      //    idempotent.
      final int popped = await dismissAllModals();
      await _settleFrame();

      // 2. Escape key: dismisses overlays driven by the dismiss shortcut
      //    that are not PopupRoutes. Best-effort: a no-op when nothing
      //    listens.
      final bool escaped = _pressEscape();
      await _settleFrame();

      // 3. Cancel / Dismiss labelled tap: the last-resort affordance for
      //    modal barriers that require an explicit button. Only attempted
      //    inside a PopupRoute that still persists (see [_openModals]) so a
      //    page never has a legitimate Cancel/OK/Done button tapped by
      //    accident.
      final bool dismissTapped = _openModals().any(_tapDismissAffordance);
      if (dismissTapped) await _settleFrame();
      return (popped, escaped, dismissTapped);
    });

    return tapirResult(<String, dynamic>{
      'popped': popped,
      'escaped': escaped,
      'dismissTapped': dismissTapped,
    });
  } catch (e, st) {
    developer.log(
      '[tapir] tapirResetOverlaysHandler error: $e\n$st',
      name: 'tapir',
    );
    return tapirError(e.toString(), TapirErrorEnvelope.unexpected());
  }
}

/// Awaits the next frame, falling through after a short timeout when no frame
/// is scheduled (mirrors the actionability gate's frame-or-timeout guard so
/// the handler never hangs a `flutter_test` fake clock with no pending frame).
Future<void> _settleFrame() {
  return WidgetsBinding.instance.endOfFrame.timeout(
    const Duration(milliseconds: 200),
    onTimeout: () {},
  );
}

/// Presses `Escape` through [deliverKeyPress], so a focused `Shortcuts` or
/// `Focus.onKeyEvent` hears it as it would a real press, also while the
/// window is inactive and its focus is parked. Returns `true` when
/// the press was delivered; `false` only when the binding has no key data
/// handler, which is logged rather than raised because this layer is
/// best-effort.
bool _pressEscape() {
  try {
    deliverKeyPress(
      logical: LogicalKeyboardKey.escape,
      physical: PhysicalKeyboardKey.escape,
    );
    return true;
  } on StateError catch (e) {
    return _escapeNotDelivered(e);
  } on AssertionError catch (e) {
    // An embedder that sends only raw key messages: a debug build asserts in
    // `KeyEventManager.handleKeyData`, and this layer stays best-effort.
    return _escapeNotDelivered(e);
  }
}

/// Logs why [_pressEscape] could not press, and reports it as not pressed.
bool _escapeNotDelivered(Object reason) {
  developer.log(
    '[tapir] reset_overlays: Escape press not delivered: $reason',
    name: 'tapir',
  );
  return false;
}

/// The [PopupRoute] on top of each navigator, outermost navigator first: the
/// modals the layers before did not clear.
///
/// Detection is [PopupRoute]-based only: a fully-custom [OverlayEntry] overlay
/// with no backing [PopupRoute] is NOT detected here. Such overlays are left to
/// the Escape layer (2); the Cancel/Dismiss tap layer (3) is intentionally not
/// fired for them, because tapping a Cancel/Close/OK/Done label on an otherwise
/// clean screen would hit a legitimate page button. This is the deliberate
/// trade-off behind gating layer 3 on a precise [PopupRoute] check.
List<PopupRoute<dynamic>> _openModals() {
  final List<PopupRoute<dynamic>> open = <PopupRoute<dynamic>>[];
  final Element? root = WidgetsBinding.instance.rootElement;
  if (root == null) return open;
  for (final NavigatorState navigator in _collectNavigatorsInTree(root)) {
    navigator.popUntil((Route<dynamic> route) {
      if (route is PopupRoute) open.add(route);
      return true; // inspect only; never pop here.
    });
  }
  return open;
}

/// Taps the enabled button inside [modal] named by the first of
/// [_kDismissLabels] it has, so "Cancel" goes before an "OK" that is drawn
/// first. Returns whether one was tapped.
///
/// A button the pointer would not reach (scrolled away, or under something
/// else) is passed over: a tap at its place would press what is there instead.
bool _tapDismissAffordance(PopupRoute<dynamic> modal) {
  final BuildContext? content = modal.subtreeContext;
  if (content == null) return false;

  // 1. Name the buttons of the modal.
  final Map<String, List<RenderBox>> buttons = <String, List<RenderBox>>{};
  final Set<RenderObject> seen = <RenderObject>{};
  void visit(Element element) {
    final RenderObject? render = element.renderObject;
    if (render is RenderBox &&
        render.attached &&
        render.hasSize &&
        seen.add(render)) {
      final SemanticsData? data = render.debugSemantics?.getSemanticsData();
      if (data != null && _isPressable(data)) {
        buttons
            .putIfAbsent(data.label.trim().toLowerCase(), () => <RenderBox>[])
            .add(render);
      }
    }
    element.visitChildElements(visit);
  }

  content.visitChildElements(visit);

  // 2. Tap the first one, in label order, that a pointer reaches.
  final FlutterView view = resolveViewFor(content as Element);
  final Rect viewport = visibleViewportOf(view);
  for (final String label in _kDismissLabels) {
    for (final RenderBox button in buttons[label.toLowerCase()] ?? const []) {
      final Rect rect = MatrixUtils.transformRect(
        button.getTransformTo(null),
        Offset.zero & button.size,
      );
      if (!rect.overlaps(viewport)) continue;
      final Offset point = rect.intersect(viewport).center;
      final HitVerdict verdict = probeHitAt(
        target: button,
        point: point,
        viewId: view.viewId,
      ).verdict;
      // The platform can swallow the probe on the web, which says nothing
      // against the button; the actionability gate goes on there too.
      if (verdict == HitVerdict.reached || verdict == HitVerdict.platformOnly) {
        _tapAt(point, view.viewId);
        return true;
      }
    }
  }
  return false;
}

/// Whether [data] is a button that is enabled and not scrolled out of view.
bool _isPressable(SemanticsData data) {
  final SemanticsFlags flags = data.flagsCollection;

  return (flags.isButton || data.hasAction(SemanticsAction.tap)) &&
      flags.isEnabled != Tristate.isFalse &&
      !flags.isHidden;
}

/// Presses and releases at [center], in logical pixels of view [viewId].
void _tapAt(Offset center, int viewId) {
  final int pointerId = nextSyntheticPointerId();
  WidgetsBinding.instance.handlePointerEvent(
    PointerDownEvent(
      pointer: pointerId,
      position: center,
      viewId: viewId,
      timeStamp: Duration.zero,
      kind: PointerDeviceKind.touch,
    ),
  );
  WidgetsBinding.instance.handlePointerEvent(
    PointerUpEvent(
      pointer: pointerId,
      position: center,
      viewId: viewId,
      timeStamp: const Duration(milliseconds: 16),
    ),
  );
}
