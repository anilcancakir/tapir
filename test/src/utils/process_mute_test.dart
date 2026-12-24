import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/tapir_plugin.dart';
import 'package:tapir/src/utils/process_mute_io.dart';

/// Core Audio is asked about the test process itself, so every test puts the
/// process back to audible.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('muteProcessIfAsked', () {
    setUp(() => setProcessAudible(audible: true));
    tearDown(() {
      debugMuteEnvironment = null;
      setProcessAudible(audible: true);
      resetTapirSemanticsForTesting();
    });

    test('silences the process when DOWEL_MUTED is 1', () {
      debugMuteEnvironment = <String, String>{'DOWEL_MUTED': '1'};

      muteProcessIfAsked();

      expect(readProcessAudible(), 0);
    });

    for (final String? value in <String?>[null, '', '0', 'true']) {
      test('keeps the sound when DOWEL_MUTED is ${value ?? 'absent'}', () {
        debugMuteEnvironment = <String, String>{'DOWEL_MUTED': ?value};

        muteProcessIfAsked();

        expect(readProcessAudible(), 1);
      });
    }

    test('returns when Core Audio cannot be loaded, and mutes nothing', () {
      debugMuteEnvironment = <String, String>{'DOWEL_MUTED': '1'};

      muteProcessIfAsked(coreAudioPath: '/nonexistent/CoreAudio');

      expect(readProcessAudible(), 1);
    });

    test('runs as part of TapirPlugin.install()', () {
      debugMuteEnvironment = <String, String>{'DOWEL_MUTED': '1'};

      TapirPlugin.install();

      expect(readProcessAudible(), 0);
    });
  }, skip: Platform.isMacOS ? false : 'Core Audio exists on macOS only');
}
