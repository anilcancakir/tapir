import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/utils/chrome_pid.dart';

/// Records every invocation routed through [chromePidRunner] so tests can
/// assert on the (executable, arguments) tuples the probe produces.
class _RecordedRun {
  const _RecordedRun(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;
}

/// Builds a [chromePidRunner] stub that returns scripted [ProcessResult]
/// values keyed by `(executable, firstArgument)`; unknown lookups return an
/// exit-code-2 result so the production code can hit its no-match path.
ProcessRunner _stubRunner(
  Map<String, ProcessResult> table, {
  List<_RecordedRun>? recorder,
}) {
  return (
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) async {
    recorder?.add(_RecordedRun(executable, List<String>.of(arguments)));
    // 1. Build the lookup key from executable + first-argument flag.
    final String key = arguments.isEmpty
        ? executable
        : '$executable ${arguments.first}';
    return table[key] ??
        ProcessResult(0, 2, '', 'unmocked: $executable ${arguments.join(' ')}');
  };
}

/// Resets every static-injection seam exposed by `chrome_pid.dart`. Called
/// from `setUp` / `tearDown` so per-test overrides do not leak.
void _resetHooks() {
  chromePidRunner = Process.run;
  chromePidIsWindows = Platform.isWindows;
}

void main() {
  setUp(_resetHooks);
  tearDown(_resetHooks);

  group('captureChromePid', () {
    test(
      'returns Chrome PID on POSIX when pgrep -P + ps marker match',
      () async {
        chromePidIsWindows = false;
        final List<_RecordedRun> calls = <_RecordedRun>[];
        chromePidRunner = _stubRunner(<String, ProcessResult>{
          'pgrep -P': ProcessResult(0, 0, '12345\n67890\n', ''),
          'ps -p': ProcessResult(
            0,
            0,
            '/Applications/Chromium.app/Contents/MacOS/Chromium '
                '--user-data-dir=/tmp/flutter_tools.AAA/flutter_tools_chrome_device.BBB '
                '--remote-debugging-port=12345',
            '',
          ),
        }, recorder: calls);

        final int? pid = await captureChromePid(parentPid: 999);

        expect(pid, equals(12345));
        expect(calls.first.executable, equals('pgrep'));
        expect(calls.first.arguments, contains('-P'));
        expect(calls.first.arguments, contains('999'));
      },
    );

    test(
      'returns null on POSIX when pgrep -P exits non-zero (no children)',
      () async {
        chromePidIsWindows = false;
        chromePidRunner = _stubRunner(<String, ProcessResult>{
          'pgrep -P': ProcessResult(0, 1, '', ''),
        });

        final int? pid = await captureChromePid(parentPid: 999);

        expect(pid, isNull);
      },
    );

    test(
      'returns null on POSIX when no child command line carries the marker',
      () async {
        chromePidIsWindows = false;
        chromePidRunner = _stubRunner(<String, ProcessResult>{
          'pgrep -P': ProcessResult(0, 0, '5555\n', ''),
          'ps -p': ProcessResult(0, 0, '/usr/bin/some-other-tool --flag', ''),
        });

        final int? pid = await captureChromePid(parentPid: 999);

        expect(pid, isNull);
      },
    );

    test('returns null on Windows without spawning a subprocess', () async {
      chromePidIsWindows = true;
      final List<_RecordedRun> calls = <_RecordedRun>[];
      chromePidRunner = _stubRunner(<String, ProcessResult>{}, recorder: calls);

      final int? pid = await captureChromePid(parentPid: 1);

      expect(pid, isNull);
      expect(calls, isEmpty);
    });
  });
}
