import 'package:dowel/dowel.dart';

/// Declares the three ways a verb names its target: `--ref`, `--find` and
/// `--find-key`. [refHelp] is the verb's own wording for `--ref`.
void addRefOptions(ArgParser parser, {required String refHelp}) {
  parser
    ..addOption('ref', help: refHelp)
    ..addOption(
      'find',
      help: 'Target the widget with exactly this label, instead of --ref.',
    )
    ..addOption(
      'find-key',
      help: 'Target the widget with this Key, instead of --ref.',
    );
}

/// What the three options name. `ref` is the value the extension takes, both
/// fields are null when no target was given, and `error` is set when the
/// options cannot name exactly one.
typedef RefOption = ({String? ref, String? error});

/// Reads the target, spelling `--find` and `--find-key` as the `text=` and
/// `key=` selectors the app resolves; nothing is resolved on the host.
///
/// An empty `--ref` counts as not given. An empty `--find` or `--find-key` is
/// an error: it would name a selector with no value.
RefOption readRefOption(DowelContext ctx) {
  final String? ref = ctx.input.option('ref') as String?;
  final String? find = ctx.input.option('find') as String?;
  final String? findKey = ctx.input.option('find-key') as String?;
  final bool hasRef = ref != null && ref.isNotEmpty;

  if ((hasRef ? 1 : 0) + (find != null ? 1 : 0) + (findKey != null ? 1 : 0) >
      1) {
    return (ref: null, error: 'Pass only one of --ref, --find and --find-key.');
  }
  if (find != null) {
    return find.isEmpty
        ? (ref: null, error: 'Empty --find: pass --find=<label>.')
        : (ref: 'text=$find', error: null);
  }
  if (findKey != null) {
    return findKey.isEmpty
        ? (ref: null, error: 'Empty --find-key: pass --find-key=<key>.')
        : (ref: 'key=$findKey', error: null);
  }
  return (ref: hasRef ? ref : null, error: null);
}

/// The target of a verb that cannot run without one. Prints why and returns
/// null when the options do not name exactly one.
String? requireRefOption(DowelContext ctx) {
  final (:ref, :error) = readRefOption(ctx);
  if (ref == null) {
    ctx.output.error(
      error ??
          'Missing a target: pass --ref=<eN|qN> (from tapir:snap), '
              '--find=<label> or --find-key=<key>.',
    );
  }
  return ref;
}
