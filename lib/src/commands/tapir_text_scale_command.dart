import 'package:dowel/dowel.dart';

import 'tapir_resize_viewport_command.dart';

/// `dowel tapir:text_scale --scale=<n>`: set the system text scale of a
/// `flutter-tester` app, or take it back with `--reset`.
///
/// The app applies it itself (`ext.tapir.view`): it lasts until `--reset` or the
/// end of the process, through a hot restart too. Any other device is refused,
/// Chrome included, which has no text scale override. [CommandBoot.none],
/// because it dials the app through [setFlutterTesterView].
final class TapirTextScaleCommand extends DowelCommand {
  @override
  String get name => 'tapir:text_scale';

  @override
  String get description =>
      'Set or reset the system text scale of a flutter-tester app, which stays.';

  @override
  CommandBoot get boot => CommandBoot.none;

  @override
  void configure(ArgParser parser) {
    parser
      ..addOption(
        'scale',
        help: 'System text scale (e.g. 1.3 or 2). Required unless --reset.',
      )
      ..addFlag(
        'reset',
        help: 'Return to the text scale of the start; size and platform stay.',
        defaultsTo: false,
        negatable: false,
      );
  }

  @override
  Future<int> handle(DowelContext ctx) async {
    // 1. One of the two. The MCP schema requires neither, so this refuses.
    final bool reset = (ctx.input.option('reset') as bool?) ?? false;
    final Object? scale = ctx.input.option('scale');
    if (!reset && scale == null) {
      ctx.output.error(
        'Pass --scale=<n> (e.g. 1.3), or --reset for the scale of the start.',
      );
      return 1;
    }

    // `reset` is the extension's keyword, so only a number goes on as a scale.
    final double? number = double.tryParse('$scale');
    if (!reset && (number == null || !number.isFinite || number <= 0)) {
      ctx.output.error('--scale must be a number above 0, got "$scale".');
      return 1;
    }

    // 2. Only a flutter-tester app can set its own user settings.
    final Map<String, dynamic>? state = await StateFile.read();
    if (state == null || !isFlutterTesterSession(state)) {
      ctx.output.error(
        'tapir:text_scale works only on flutter-tester. Run '
        '`dowel start --device=flutter-tester`; Chrome has no text scale '
        'override.',
      );
      return 1;
    }

    return setFlutterTesterView(
      ctx,
      state,
      params: <String, String>{'textScale': reset ? 'reset' : '$scale'},
      done: (Map<String, dynamic> view) => reset
          ? 'Text scale back to ${view['textScale']}.'
          : 'Text scale set to ${view['textScale']}. It stays, through a hot '
                'restart too, until --reset or the end of the app.',
    );
  }
}
