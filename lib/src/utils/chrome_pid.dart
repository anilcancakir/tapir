import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

/// Signature for the test-injectable `Process.run` hook.
///
/// Mirrors [Process.run] just enough for the POSIX `pgrep` / `ps` probes of
/// [captureChromePid]. Dart cannot mock top-level functions, so this typedef
/// is the seam.
typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

/// Hook for tests to inject a custom subprocess runner without touching the
/// real `pgrep` / `ps` binaries on the host. Defaults to [Process.run].
@visibleForTesting
ProcessRunner chromePidRunner = Process.run;

/// Hook for tests to override the host OS check. Defaults to
/// [Platform.isWindows], a host-runner constant, so flipping this flag is the
/// only way to exercise the Windows branch from a macOS / Linux test runner.
@visibleForTesting
bool chromePidIsWindows = Platform.isWindows;

/// Marker that disambiguates Flutter's Chrome from any other browser process
/// in the user's session.
const String _chromeProfileMarker = 'flutter_tools_chrome_device';

/// Captures the Chrome top-level PID spawned by a `flutter run -d chrome`
/// process whose PID is [parentPid].
///
/// Implementation:
///
///   1. `pgrep -P <parentPid>` enumerates Flutter's direct children.
///   2. For each child, `ps -p <child> -o command=` reads the full command
///      line. The first child whose command contains
///      [`flutter_tools_chrome_device`] is the Chrome top-level process; its
///      PID is returned.
///
/// Returns `null` when:
///
/// - [Platform.isWindows] is true (no `pgrep` on Windows).
/// - `pgrep -P` exits non-zero (no children, or `pgrep` is missing).
/// - No child command line carries the chrome profile marker.
/// - Any spawn throws: the error is swallowed and `null` returned so the
///   caller can degrade gracefully.
Future<int?> captureChromePid({required int parentPid}) async {
  if (chromePidIsWindows) return null;

  try {
    final ProcessResult result = await chromePidRunner('pgrep', <String>[
      '-P',
      '$parentPid',
    ]);
    if (result.exitCode != 0) return null;

    final List<int> children = const LineSplitter()
        .convert(result.stdout as String)
        .map((String s) => int.tryParse(s.trim()))
        .whereType<int>()
        .toList();

    for (final int child in children) {
      try {
        final ProcessResult ps = await chromePidRunner('ps', <String>[
          '-p',
          '$child',
          '-o',
          'command=',
        ]);
        if (ps.exitCode != 0) continue;
        final String command = (ps.stdout as String).trim();
        if (command.contains(_chromeProfileMarker)) return child;
      } catch (_) {
        // Per-child ps failure is non-fatal; keep scanning siblings.
      }
    }
    return null;
  } catch (_) {
    return null;
  }
}
