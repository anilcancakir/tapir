import 'dart:convert';
import 'dart:io';

import 'package:dowel/dowel.dart';

/// The two lines a `flutter run` log announces the VM Service on. A copy of
/// dowel's `vmServiceUriPattern`, which its public library does not export.
final RegExp _announcement = RegExp(
  r'(?:Debug service listening on|Dart VM Service on .+? is available at:?)'
  r'\s+(\S+)',
);

/// The VM Service URI of the session [state]: the recorded one, or the last one
/// its run log announced, which is then written back to the state file.
///
/// A `start` cut short by its caller records the session without the URI, and
/// the connected commands recover it the same way. Null while the log has none.
/// Check `sessionOwnershipError` first: a recovery writes the state file.
Future<String?> sessionVmServiceUri(Map<String, dynamic> state) async {
  final Object? recorded = state['vmServiceUri'];
  if (recorded is String && recorded.isNotEmpty) return recorded;

  final File log = File('${File(StateFile.path).parent.path}/flutter-dev.log');
  if (!log.existsSync()) return null;

  // Malformed bytes are app output, not a reason to lose the announcement.
  String? announced;
  final String text = utf8.decode(log.readAsBytesSync(), allowMalformed: true);
  for (final String line in const LineSplitter().convert(text)) {
    final Match? match = _announcement.firstMatch(line);
    if (match != null) announced = match.group(1);
  }
  if (announced == null) return null;

  final String uri = _toWebSocket(announced);
  await StateFile.write(
    <String, dynamic>{...state, 'vmServiceUri': uri}..remove('booting'),
  );

  return uri;
}

/// `http://host:port/<token>/` as the `ws://host:port/<token>/ws` to dial.
String _toWebSocket(String announced) {
  final String uri = announced.replaceFirst(RegExp('^http'), 'ws');
  final String base = uri.endsWith('/')
      ? uri.substring(0, uri.length - 1)
      : uri;

  return base.endsWith('/ws') ? base : '$base/ws';
}
