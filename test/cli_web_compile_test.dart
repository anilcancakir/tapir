@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // An app that compiles its command providers in carries `cli.dart` into its
  // web build, where the compiler refuses what JavaScript cannot hold, such as
  // an integer literal above 2^53. Nothing on the VM notices.
  test('cli.dart compiles to JavaScript', () async {
    final Directory out = Directory.systemTemp.createTempSync('tapir_web_');
    addTearDown(() => out.deleteSync(recursive: true));
    final File entry = File('${out.path}/main.dart')
      ..writeAsStringSync('''
import 'package:tapir/cli.dart';

void main() => print(TapirDowelProvider());
''');

    final ProcessResult result = await Process.run('dart', <String>[
      'compile',
      'js',
      '--packages=.dart_tool/package_config.json',
      '-O0',
      '-o',
      '${out.path}/main.js',
      entry.path,
    ]);

    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
