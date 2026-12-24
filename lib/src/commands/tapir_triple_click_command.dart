import 'dart:convert';

import 'package:dowel/dowel.dart';

import 'frame_warning_output.dart';
import 'json_output.dart';
import 'ref_option.dart';

/// `dowel tapir:triple_click --ref=<eN>` (or `--find=<label>`,
/// `--find-key=<key>`): three primary clicks with 100ms inter-click delay.
/// Playwright parity: locator.click({ clickCount: 3 }).
class TapirTripleClickCommand extends DowelCommand {
  @override
  String get name => 'tapir:triple_click';

  @override
  String get description =>
      'Fire three primary clicks (~100ms apart) at the target widget.';

  @override
  CommandBoot get boot => CommandBoot.connected;

  @override
  void configure(ArgParser parser) {
    addJsonFlag(parser);
    addRefOptions(parser, refHelp: 'Widget ref token (e.g. e5).');
    parser.addFlag(
      'includeSnapshot',
      help: 'Embed the post-action snapshot in the response.',
      defaultsTo: false,
    );
    parser.addFlag(
      'checkStable',
      help: 'Run the Stable actionability gate.',
      defaultsTo: true,
    );
    parser.addFlag(
      'checkReceivesEvents',
      help: 'Run the Receives-Events actionability gate.',
      defaultsTo: true,
    );
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    final ref = requireRefOption(ctx);
    if (ref == null) return 1;
    final includeSnapshot =
        (ctx.input.option('includeSnapshot') as bool?) ?? false;
    final checkStable = (ctx.input.option('checkStable') as bool?) ?? true;
    final checkReceivesEvents =
        (ctx.input.option('checkReceivesEvents') as bool?) ?? true;
    final response = await ctx.callExtension<Map<String, dynamic>>(
      'ext.tapir.triple_click',
      {
        'ref': ref,
        'includeSnapshot': includeSnapshot.toString(),
        'checkStable': checkStable.toString(),
        'checkReceivesEvents': checkReceivesEvents.toString(),
      },
    );
    reportFrameWarning(ctx, response);
    if (includeSnapshot) {
      ctx.output.writeln(jsonEncode(response));
    } else {
      emitEnvelope(
        ctx,
        response,
        () => ctx.output.success('Triple-clicked $ref'),
      );
    }
    return 0;
  }
}
