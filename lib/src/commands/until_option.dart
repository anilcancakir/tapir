import 'package:dowel/dowel.dart';

import 'json_output.dart';

/// Declares `--until` and `--untilTimeoutMs` on a verb that acts.
void addUntilOptions(ArgParser parser) {
  parser
    ..addOption(
      'until',
      help:
          'After the action, wait for a Text with exactly this value on the '
          'active route; exit 1 when it does not appear.',
    )
    ..addOption(
      'untilTimeoutMs',
      help: 'Timeout in milliseconds for --until (default 3000).',
    );
}

/// Whether `--until` names a text; an empty one counts as not given.
bool hasUntil(DowelContext ctx) => _untilText(ctx) != null;

/// The extension params the two options stand for, empty when neither is set.
Map<String, String> untilParams(DowelContext ctx) {
  final String? timeoutMs = ctx.input.option('untilTimeoutMs') as String?;

  return <String, String>{
    'until': ?_untilText(ctx),
    if (timeoutMs != null && timeoutMs.isNotEmpty) 'untilTimeoutMs': timeoutMs,
  };
}

/// Whether the verb prints the raw envelope: with `--json`, and with
/// `--includeSnapshot` unless `--until` asks for the summary.
bool printsEnvelope(DowelContext ctx, {required bool includeSnapshot}) =>
    wantsJson(ctx) || (includeSnapshot && !hasUntil(ctx));

/// Runs [printResult] and answers the exit code: 0, or 1 when `--until` was
/// given and [response] does not say the text appeared.
///
/// The verdict goes to stderr, so stdout stays the summary or the envelope.
/// [verb] is the action as the miss names it. The action has already run by
/// then, so the message tells the caller not to repeat it.
int finishWithUntil(
  DowelContext ctx,
  Map<String, dynamic> response, {
  required String verb,
  required void Function() printResult,
}) {
  final String? text = _untilText(ctx);
  final Object? matched = response['untilMatched'];

  // 1. Before the summary: tapir:run shows only a step's first line.
  if (text != null && matched == true && response['alreadyPresent'] == true) {
    ctx.output.error(
      '⚠ "$text" was on screen before the action, so the match proves '
      'nothing.',
    );
  }

  // 2. What the verb itself has to say.
  printResult();
  if (text == null || matched == true) return 0;

  // 3. A missing key is no proof either.
  final String unread = matched == null
      ? '\nThe response has no untilMatched: the app runs an older tapir that '
            'does not check --until on this verb.'
      : '';
  ctx.output.error(
    '$verb done, but "$text" did not appear; do not repeat the action, take '
    'a snapshot$unread',
  );
  return 1;
}

String? _untilText(DowelContext ctx) {
  final String? text = ctx.input.option('until') as String?;

  return text == null || text.isEmpty ? null : text;
}
