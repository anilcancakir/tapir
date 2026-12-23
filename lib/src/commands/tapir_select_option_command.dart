import 'package:dowel/dowel.dart';

import 'frame_warning_output.dart';
import 'json_output.dart';
import 'ref_option.dart';

/// `dowel tapir:select_option --ref=<eN> --value=<string>` (or `--find=<label>`,
/// `--find-key=<key>`): pick an option from a DropdownButton. Mirrors the
/// `tapir_select_option` MCP tool surface.
class TapirSelectOptionCommand extends DowelCommand {
  @override
  String get name => 'tapir:select_option';

  @override
  String get description =>
      'Select an option in a DropdownButton named by label, key or ref token.';

  @override
  CommandBoot get boot => CommandBoot.connected;

  @override
  void configure(ArgParser parser) {
    addJsonFlag(parser);
    addRefOptions(
      parser,
      refHelp: 'Snapshot ref token of the parent dropdown / popup widget.',
    );
    parser.addOption(
      'value',
      help: 'Option value to select (must match the item\'s value).',
      mandatory: true,
    );
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    final ref = requireRefOption(ctx);
    if (ref == null) return 1;
    final value = ctx.input.option('value') as String?;
    if (value == null) {
      ctx.output.error('Missing --value=<string>.');
      return 1;
    }

    final response = await ctx.callExtension<Map<String, dynamic>>(
      'ext.tapir.select_option',
      {'ref': ref, 'value': value},
    );
    reportFrameWarning(ctx, response);
    emitEnvelope(
      ctx,
      response,
      () => ctx.output.success('Selected "$value" on $ref'),
    );
    return 0;
  }
}
