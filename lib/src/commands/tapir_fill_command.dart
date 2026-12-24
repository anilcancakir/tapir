import 'dart:convert';

import 'package:dowel/dowel.dart';

import 'frame_warning_output.dart';
import 'json_output.dart';
import 'ref_option.dart';
import 'until_option.dart';
import 'web_visibility.dart';

/// `dowel tapir:fill --ref=<eN|qN> --text=<value>` (or `--find=<label>`,
/// `--find-key=<key>`): focus, clear, type, and
/// settle a text field in one call (replaces the manual focus + clear + type +
/// settle + stale-retry dance). Routes through `ext.tapir.fill`, which composes
/// the gated focus / clear / type handlers and retries once on a stale handle.
class TapirFillCommand extends DowelCommand {
  @override
  String get name => 'tapir:fill';

  @override
  String get description =>
      'Focus, clear, and type into a text field (one-call fill).';

  @override
  CommandBoot get boot => CommandBoot.connected;

  @override
  void configure(ArgParser parser) {
    addJsonFlag(parser);
    addRefOptions(
      parser,
      refHelp: 'Text-field ref token (e.g. e5 or q3) from a prior tapir:snap.',
    );
    parser.addOption(
      'text',
      help: 'Value to set. Pass an empty string to clear the field.',
      mandatory: true,
    );
    parser.addFlag(
      'includeSnapshot',
      help: 'Embed the post-fill snapshot YAML in the response.',
      defaultsTo: false,
    );
    parser.addOption(
      'snapshot',
      allowed: <String>['full', 'diff', 'none'],
      help:
          'Print the post-fill snapshot after the summary: the whole tree, '
          'only the lines changed since the last snapshot, or nothing. '
          'Overrides --includeSnapshot.',
    );
    parser.addFlag(
      'checkStable',
      help: 'Run the Stable (2-frame rect-unchanged) actionability gate.',
      defaultsTo: true,
    );
    parser.addFlag(
      'checkReceivesEvents',
      help: 'Run the Receives-Events (front-most hit-test) actionability gate.',
      defaultsTo: true,
    );
    addUntilOptions(parser);
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    final ref = requireRefOption(ctx);
    if (ref == null) return 1;
    final text = ctx.input.option('text') as String?;
    if (text == null) {
      ctx.output.error('Missing --text=<value>.');
      return 1;
    }
    final snapshotMode = ctx.input.option('snapshot') as String?;
    final includeSnapshot =
        snapshotMode == null &&
        ((ctx.input.option('includeSnapshot') as bool?) ?? false);
    final checkStable = (ctx.input.option('checkStable') as bool?) ?? true;
    final checkReceivesEvents =
        (ctx.input.option('checkReceivesEvents') as bool?) ?? true;
    final params = <String, String>{
      'ref': ref,
      'text': text,
      if (snapshotMode != null)
        'snapshot': snapshotMode
      else
        'includeSnapshot': includeSnapshot.toString(),
      'checkStable': checkStable.toString(),
      'checkReceivesEvents': checkReceivesEvents.toString(),
      ...untilParams(ctx),
    };
    final response = await callExtensionVisible(ctx, 'ext.tapir.fill', params);
    reportFrameWarning(ctx, response);

    // `effect.verified` is read back from the live controller, so a formatter
    // that trimmed the write shows up here and a bare `✓ Filled e5` would
    // hide it.
    final effect = response['effect'] as Map<String, dynamic>?;
    final verified = effect?['verified'] != false;
    final envelope = printsEnvelope(ctx, includeSnapshot: includeSnapshot);

    void printResult() {
      if (envelope) {
        ctx.output.writeln(jsonEncode(response));
        return;
      }
      _reportNearestTarget(ctx, ref, effect);
      if (verified) {
        ctx.output.success('Filled $ref');
      } else {
        _reportUnverified(ctx, ref, text, effect);
      }
      final snapshot = response['snapshot'] as String?;
      if (snapshot != null) ctx.output.writeln(snapshot);
    }

    if (verified) {
      return finishWithUntil(
        ctx,
        response,
        verb: 'fill',
        printResult: printResult,
      );
    }

    // The app does not wait for `--until` after a write that did not stick, so
    // this failure is the verdict. An envelope alone exits 0, as ever.
    printResult();
    if (!envelope) return 1;
    if (!hasUntil(ctx)) return 0;
    _reportUnverified(ctx, ref, text, effect);
    return 1;
  }

  void _reportUnverified(
    DowelContext ctx,
    String ref,
    String text,
    Map<String, dynamic>? effect,
  ) {
    final actual = effect?['value'];
    ctx.output.error(
      actual == null
          ? 'Fill not verified: $ref does not hold the text that was typed '
                '("$text")'
          : 'Fill not verified: $ref holds "$actual", not the text that was '
                'typed ("$text")',
    );
  }

  /// Names the field that was written when the ref overlapped none, so a
  /// fill into a neighbouring field is visible rather than a bare tick.
  void _reportNearestTarget(
    DowelContext ctx,
    String ref,
    Map<String, dynamic>? effect,
  ) {
    final target = effect?['target'] as Map<String, dynamic>?;
    if (target?['matchKind'] != 'nearest') return;
    final rect = target!['rect'] as Map<String, dynamic>;
    final label = target['label'] as String?;
    final box = <Object?>[
      rect['x'],
      rect['y'],
      rect['width'],
      rect['height'],
    ].map((v) => _compact(v as num)).toList();
    ctx.output.warning(
      '$ref overlaps no text field; filled the nearest one'
      '${label == null ? '' : ', "$label",'} at '
      '(${box[0]}, ${box[1]}, ${box[2]}x${box[3]})',
    );
  }

  String _compact(num value) =>
      value == value.roundToDouble() ? '${value.round()}' : '$value';
}
