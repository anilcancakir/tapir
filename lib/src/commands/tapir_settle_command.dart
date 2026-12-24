import 'package:dowel/dowel.dart';

import 'frame_warning_output.dart';
import 'json_output.dart';
import 'web_visibility.dart';

/// `dowel tapir:settle [--timeoutMs=<ms>]`: wait until the running app stops
/// drawing frames.
///
/// Exits 1 when it does not, with `--json` too. Only frames are watched, so a
/// request in flight or a timer can still change the screen; `--until` and
/// `tapir:wait_for` are the checks when the expected text is known.
final class TapirSettleCommand extends DowelCommand {
  @override
  String get name => 'tapir:settle';

  @override
  String get description =>
      'Wait until the running app stops drawing frames (requests and timers '
      'are not watched).';

  @override
  CommandBoot get boot => CommandBoot.connected;

  @override
  void configure(ArgParser parser) {
    addJsonFlag(parser);
    parser.addOption(
      'timeoutMs',
      help: 'Maximum wait time in milliseconds (default 3000).',
      defaultsTo: '3000',
    );
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    final String? timeoutMs = ctx.input.option('timeoutMs') as String?;

    // A read, so a hidden web tab brought to front is asked again.
    final Map<String, dynamic> response = await callExtensionVisible(
      ctx,
      'ext.tapir.settle',
      <String, dynamic>{
        if (timeoutMs != null && timeoutMs.isNotEmpty) 'timeoutMs': timeoutMs,
      },
      retry: true,
    );
    reportFrameWarning(ctx, response);

    // A wait that gives up comes back as a success carrying `settled: false`,
    // so the exit code is read off the verdict.
    final Object? elapsed = response['elapsedMs'];
    if (response['settled'] != true) {
      emitEnvelope(ctx, response, () {
        ctx.output.error(
          'Not settled after $elapsed ms: ${response['reason']}. The screen '
          'may still be changing.',
        );
      });
      return 1;
    }

    emitEnvelope(
      ctx,
      response,
      () => ctx.output.success(
        'Settled after $elapsed ms (frames only, not requests or timers)',
      ),
    );
    return 0;
  }
}
