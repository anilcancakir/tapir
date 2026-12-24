import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';
import 'package:dowel/dowel.dart';

import '../ref_registry.dart';
import '../utils/actionability_gate.dart';
import '../utils/tapir_exceptions.dart';
import '../utils/tapir_register.dart';
import '../utils/tapir_response.dart';
import '../utils/error_envelope.dart';
import '../utils/frame_sync.dart';
import '../utils/perf_interaction.dart';
import '../utils/until.dart';
import 'ext_pointer.dart' show resolveRefForAction;
import 'ext_snapshot.dart' show snapshotForAction;
import 'ext_text_input.dart'
    show
        ResolvedTextRef,
        TextFieldTarget,
        gateTextRef,
        tapirClearHandler,
        tapirTypeHandler,
        refuseNonTextRef,
        resolveTextFieldTarget;

const String kTapirFillMcpName = 'tapir_fill';
const String kTapirFillMcpExtension = 'ext.tapir.fill';

/// Registers the `ext.tapir.fill` VM Service extension.
///
/// Idempotent: [registerExtensionIdempotent] swallows the [ArgumentError]
/// thrown on hot-restart duplicate registration. Call once from
/// [registerAllTapirExtensions].
void registerFillExtension() {
  registerTapirExtension(kTapirFillMcpExtension, tapirFillHandler);
}

/// Handler for `ext.tapir.fill`: the one-call "focus + clear + type + settle"
/// composition that replaces the manual dance agents otherwise re-discover.
///
/// Resolves the ref and its field once ([resolveTextFieldTarget]) and hands
/// both to the clear and type handlers, so they write the same editable, a
/// label that changes when the field is cleared does not lose it, and the
/// controller-write and snapshot semantics are never re-implemented. A ref
/// whose node is a non-text control is refused before anything is touched
/// ([refuseNonTextRef]):
/// 1. The actionability gate runs once, so a refused fill leaves the field's
///    value and the focus as they were.
/// 2. The resolved field's focus node takes keyboard focus.
/// 3. [tapirClearHandler] empties the backing [TextEditingController].
/// 4. [tapirTypeHandler] sets [params]['text'] via `userUpdateTextEditingValue`
///    (so `onChanged` fires and form validators run), awaits two frames and
///    reads the settled value back.
///
/// Stale-retry: the ref is re-resolved up front via [resolveRefForAction]
/// before each attempt. A `q<N>` handle whose stored predicates transiently
/// miss (mid-rebuild) throws [TapirStaleHandleException]; the handler retries
/// the whole resolve + focus + clear + type sequence ONCE so the second pass
/// re-walks the now-settled tree. A second stale outcome propagates a typed
/// `stale` envelope so the agent re-snaps or re-finds.
///
/// Params:
/// - `ref` (required): `e<N>` / `q<N>` token or `text=` / `key=` selector of
///   the target text field.
/// - `text` (required): the value to set (empty string clears the field).
/// - `checkStable` / `checkReceivesEvents` (optional, default `'true'`):
///   actionability-gate opt-outs.
/// - `includeSnapshot` (optional, default `'true'`): when `'false'`, skip the
///   post-fill accessibility snapshot.
/// - `snapshot` (optional, `full` | `diff` | `none`): overrides
///   `includeSnapshot`; see [snapshotForAction]. The clear and type steps run
///   with no snapshot of their own, so a `diff` is against the snapshot taken
///   before the fill.
/// - `until` / `untilTimeoutMs` (optional): wait for a text after the fill and
///   add `untilMatched` and `alreadyPresent`; see [UntilText]. A fill whose
///   `effect.verified` is false does not wait and carries neither key.
///
/// Response (success, default):
/// ```json
/// { "ref": "e3", "text": "typed value", "filled": true, "snapshot": "<yaml>" }
/// ```
Future<developer.ServiceExtensionResponse> tapirFillHandler(
  String method,
  Map<String, String> params,
) async {
  try {
    final String? ref = params['ref'];
    if (ref == null || ref.isEmpty) {
      return tapirError(
        'ext.tapir.fill: missing required param "ref"',
        TapirErrorEnvelope.missingParam('ref'),
      );
    }
    if (!params.containsKey('text')) {
      return tapirError(
        'ext.tapir.fill: missing required param "text"',
        TapirErrorEnvelope.missingParam('text'),
      );
    }

    // 1. Run the resolve + focus + clear + type sequence once. On a stale
    //    handle retry the whole sequence a single time; the second pass
    //    re-resolves the ref against the now-settled tree before the steps.
    //    One interaction spans both passes: the focus, clear and type steps
    //    join it rather than opening three. The `until` text is read before
    //    the first pass, since a retry may follow a partial write.
    final UntilText? until = UntilText.beforeAction(params);
    final developer.ServiceExtensionResponse? outcome =
        await runPerfInteraction(
          'fill',
          ref,
          () async => await _attemptFill(params) ?? await _attemptFill(params),
        );
    if (outcome == null) {
      // Two consecutive stale resolutions: the handle is genuinely gone.
      return tapirError(
        'ext.tapir.fill: ref "$ref" went stale during fill (retried once)',
        TapirErrorEnvelope.stale(ref),
      );
    }

    // 2. Any non-stale failure (gate, not-found, IME) propagates verbatim so
    //    the agent sees the original sub-step envelope.
    if (outcome.errorCode != null) {
      return outcome;
    }

    // 3. Decode the type step's payload (carries `text`) and surface the
    //    fill-shaped success envelope. Append the post-fill snapshot unless
    //    opted out; the type step already awaited two frames so the tree is
    //    settled.
    final Map<String, dynamic> typed =
        jsonDecode(outcome.result!) as Map<String, dynamic>;
    final Map<String, dynamic>? effect =
        typed['effect'] as Map<String, dynamic>?;
    final Map<String, dynamic> payload = <String, dynamic>{
      'ref': ref,
      'text': typed['text'] ?? params['text'],
      'filled': true,
      // The type step read the value back off the live controller; carry
      // that verdict up rather than restating `filled: true`, which only
      // says the sequence ran.
      'effect': ?effect,
      // What the gate could not confirm; dropping it made an indeterminate
      // receives-events check read as a clean pass.
      if (typed['checks'] != null) 'checks': typed['checks'],
    };

    // 4. A write that did not stick cannot bring the text up.
    if (until != null && effect?['verified'] != false) {
      payload.addAll(await until.afterAction());
    }
    try {
      payload.addAll(await snapshotForAction(params));
    } catch (e) {
      developer.log(
        '[tapir] ext.tapir.fill: post-fill snapshot build swallowed '
        'for ref "$ref": $e',
        name: 'tapir',
      );
    }
    return tapirResult(payload);
  } catch (e, stackTrace) {
    developer.log(
      '[tapir] ext.tapir.fill error: $e\n$stackTrace',
      name: 'tapir',
    );
    return tapirError(e.toString(), TapirErrorEnvelope.unexpected());
  }
}

/// Runs one resolve + gate + focus + clear + type pass.
///
/// Returns `null` when the ref resolves stale (so the caller can retry once),
/// the gate's refusal or the first failing sub-response (so its envelope is
/// preserved verbatim), or the successful type response (carrying the `text`
/// payload) on success. The clear and type steps run with
/// `includeSnapshot: 'false'`; only the final composed payload carries the
/// accessibility tree.
Future<developer.ServiceExtensionResponse?> _attemptFill(
  Map<String, String> params,
) async {
  final String ref = params['ref']!;

  // Re-resolve up front so a transiently-missing q-handle surfaces as a
  // retriable stale (null) rather than an opaque sub-handler failure.
  final RefEntry? entry;
  try {
    entry = resolveRefForAction(ref);
  } on TapirStaleHandleException {
    return null;
  } on TapirTargetException catch (e) {
    return tapirTargetError(e);
  }
  if (entry == null) {
    return tapirError(
      'ext.tapir.fill: ref "$ref" not found in registry',
      TapirErrorEnvelope.notFound(
        ref: ref,
        candidates: collectSnapshotCandidates(),
      ),
    );
  }

  // 1. Refuse a non-text control before anything is touched, then resolve
  //    the field ONCE. Clear and type each ranking the tree on their own
  //    is how a dropdown ref came to wipe and rewrite the nearest field.
  final developer.ServiceExtensionResponse? refusal = refuseNonTextRef(
    verb: 'fill',
    ref: ref,
    entry: entry,
  );
  if (refusal != null) return refusal;
  final TextFieldTarget? target = resolveTextFieldTarget(
    entry: entry,
    element: entry.element,
  );
  if (target == null) {
    return tapirError(
      'ext.tapir.fill: no EditableText under ref "$ref"',
      TapirErrorEnvelope.refused(widgetPath: ref),
    );
  }

  // 2. Gate before the first change: a refusal after the clear would have
  //    wiped a field the caller was told it could not write.
  final ActionabilityReport checks;
  try {
    checks = await gateTextRef(entry, params);
  } on TapirActionabilityException catch (e) {
    return tapirError(
      e.message,
      TapirErrorEnvelope.fromActionabilityReason(e.ref, e.reason),
    );
  }

  final ResolvedTextRef resolved = (
    entry: entry,
    field: target,
    checks: checks,
  );
  final Map<String, String> stepParams = <String, String>{
    'ref': ref,
    'includeSnapshot': 'false',
  };

  // 3. Focus the resolved field itself. The focus verb walks the ref's
  //    element, which for a snapshot-minted ref is the app root, so it would
  //    focus the first field on the form.
  target.state.widget.focusNode.requestFocus();
  await awaitFrameOrTimeout();

  // 4. Clear the existing value so the type below is a replace, not an append.
  final developer.ServiceExtensionResponse clear = await tapirClearHandler(
    'ext.tapir.clear',
    stepParams,
    resolved: resolved,
  );
  if (clear.errorCode != null) return clear;
  await awaitFrameOrTimeout();

  // 5. Type the new value. The type handler awaits two frames itself.
  return tapirTypeHandler('ext.tapir.type', <String, String>{
    ...stepParams,
    'text': params['text']!,
  }, resolved: resolved);
}
