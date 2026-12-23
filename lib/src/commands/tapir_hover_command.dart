import 'dart:convert';

import 'package:dowel/dowel.dart';

import 'frame_warning_output.dart';
import 'json_output.dart';
import 'ref_option.dart';

/// `dowel tapir:hover --ref=<eN>` (or `--find=<label>`, `--find-key=<key>`):
/// hover the pointer over a widget.
class TapirHoverCommand extends DowelCommand {
  @override
  String get name => 'tapir:hover';

  @override
  String get description =>
      'Hover the pointer over a widget named by label, key or ref token.';

  @override
  CommandBoot get boot => CommandBoot.connected;

  @override
  void configure(ArgParser parser) {
    addJsonFlag(parser);
    addRefOptions(parser, refHelp: 'Snapshot ref token (e.g. e1).');
    parser.addFlag(
      'includeSnapshot',
      help: 'Embed the post-hover snapshot in the response.',
      defaultsTo: false,
    );
    parser.addFlag(
      'checkStable',
      help: 'Run the Stable (2-frame rect-unchanged) actionability gate.',
      defaultsTo: true,
    );
    parser.addFlag(
      'checkReceivesEvents',
      help: 'Run the Receives-Events (front-most hit-test) gate.',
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
      'ext.tapir.hover',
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
      emitEnvelope(ctx, response, () => ctx.output.success('Hovered $ref'));
    }
    return 0;
  }
}
