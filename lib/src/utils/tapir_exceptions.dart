/// Typed exception hierarchy for Tapir runtime errors.
///
/// Action tools (tap, type, scroll, ...) throw [TapirException] subclasses
/// when they detect a precondition violation that the agent should know
/// about. Catching [TapirException] in the VM Service extension boundary lets
/// each tool translate the failure into its tool-specific error payload
/// without leaking generic `Exception` / `StateError` instances to the wire.
library;

/// Marker base class for every exception raised by the Tapir runtime.
///
/// Implementations carry a human-readable [message] suitable for surfacing
/// directly to the agent. Subclasses MAY expose additional structured
/// fields (e.g. `ref`, `reason`) when the agent benefits from machine-
/// readable context.
abstract class TapirException implements Exception {
  /// Creates a [TapirException] with the supplied [message].
  const TapirException(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Thrown by [ensureActionable] when a registered ref cannot accept an
/// action because the underlying widget fails one of the 5 Playwright-parity
/// gates: not enabled, zero-area rect, off-viewport, unstable bounding box,
/// or obscured by another widget.
///
/// [ref] is the `eN` token that triggered the check; [reason] is one of:
///
/// * `"not enabled"` — semantics flag `isEnabled` is `Tristate.isFalse`.
/// * `"zero rect"` — rect width or height is 0.
/// * `"off-viewport (rect=..., viewport=...)"` — rect does not overlap the
///   logical viewport.
/// * `"not stable (rect changed by Xpx)"` — bounding box drifted more than
///   0.5 logical pixels between two consecutive frames (animated widget).
/// * `"obscured by other widget (top=<runtimeType>)"` — hit-test at
///   `rect.center` resolved a non-descendant target (overlay, modal scrim,
///   stacked widget).
///
/// Agents branch on substring of [reason] (`"not enabled"`, `"zero rect"`,
/// `"off-viewport"`, `"not stable"`, `"obscured by"`); the substrings are a
/// load-bearing public contract — see `lib/src/utils/actionability_gate.dart`
/// off-limits notes.
///
/// [message] is the pre-formatted string action handlers can surface
/// verbatim back to the agent.
class TapirActionabilityException extends TapirException {
  /// Creates a [TapirActionabilityException] for the supplied [ref] and
  /// [reason]; the [message] is composed in the canonical
  /// `"Widget ref=$ref is not actionable: $reason"` shape.
  const TapirActionabilityException({required this.ref, required this.reason})
    : super('Widget ref=$ref is not actionable: $reason');

  /// The `eN` token whose underlying widget failed the actionability check.
  final String ref;

  /// Short, machine-readable cause. Substring is the agent-parseable
  /// contract: one of `"not enabled"`, `"zero rect"`, `"off-viewport"`,
  /// `"not stable"`, or `"obscured by"`.
  final String reason;
}

/// Why a `ref` param did not resolve to one widget to act on.
///
/// `resolveRefForAction` throws one of the subclasses; a handler answers it
/// with `tapirTargetError`, which gives each its envelope type.
sealed class TapirTargetException extends TapirException {
  /// Creates a refusal for [ref] with the [message] the agent reads.
  const TapirTargetException(super.message, {required this.ref});

  /// The `ref` param as the caller sent it.
  final String ref;
}

/// Thrown for a `ref` shaped like a selector (it contains `=`) that is not
/// one: an unknown prefix, or no value after the `=`.
final class TapirInvalidSelectorException extends TapirTargetException {
  /// Creates the refusal; [problem] completes "ref ... ".
  const TapirInvalidSelectorException({
    required super.ref,
    required String problem,
  }) : super(
         'ref "$ref" $problem. Use text=<label> or key=<value>, or an e<N> '
         'or q<N> ref.',
       );
}

/// Thrown when a selector matches no widget on the active route.
final class TapirNoMatchException extends TapirTargetException {
  /// Creates the refusal; [label] is the value of a `text=` selector.
  const TapirNoMatchException({required super.ref, this.label})
    : super(
        '$ref matches nothing on the active route. Run tapir:snap to see what '
        'is there; a list row that is not built yet needs a tapir:scroll '
        'first.',
      );

  /// The label that was looked for, compared with the live labels to suggest
  /// near misses; null for a `key=` selector.
  final String? label;
}

/// Thrown when a selector matches several widgets and nothing singles one
/// out: several interactive ones, or several with none interactive.
///
/// Picking one would be a guess that reports success on the wrong widget.
final class TapirAmbiguousTargetException extends TapirTargetException {
  /// Creates the refusal; [candidates] describes each match by label and
  /// rect. The text is one line, because an error message is cut at ten.
  TapirAmbiguousTargetException({
    required super.ref,
    required List<String> candidates,
  }) : super(
         '$ref matches ${candidates.length} widgets and none was acted on. '
         'Pass the ref of one from tapir:snap or tapir:find, or a unique '
         'key=<value>. Matches: ${candidates.take(_maxListed).join('; ')}'
         '${candidates.length > _maxListed ? '; and '
                   '${candidates.length - _maxListed} more' : ''}',
       );

  static const int _maxListed = 10;
}

/// Thrown when an action handler resolves a `q<N>` query handle whose stored
/// predicates no longer match any node in the live Semantics tree.
///
/// Unlike `eN` snapshot refs (which fail with a generic
/// `"ref not found in registry"` when the snapshot group is disposed),
/// `qN` refs survive snapshot disposal but lose their target when the UI
/// changes such that the original predicates no longer match. The agent
/// should re-snap or re-find rather than retrying with the same handle.
///
/// [ref] is the `qN` token that resolved to zero live matches.
final class TapirStaleHandleException extends TapirTargetException {
  /// Creates a [TapirStaleHandleException] for the supplied [ref]; the
  /// [message] is composed in the canonical
  /// `"Query handle ref=$ref is stale: no live match for stored predicates"`
  /// shape.
  const TapirStaleHandleException({required super.ref})
    : super(
        'Query handle ref=$ref is stale: no live match for stored predicates',
      );
}
