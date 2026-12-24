import 'dart:ui' show ErrorCallback, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/tapir_error_capture.dart';
import 'package:tapir/src/utils/tester_view_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TapirErrorCapture', () {
    setUp(resetCapturedExceptionsForTesting);
    tearDown(resetCapturedExceptionsForTesting);

    group('installErrorCapture()', () {
      testWidgets(
        'captures a RenderFlex overflow as a non-fatal entry and chains the '
        'prior handler',
        (tester) async {
          // 1. Save and restore the binding-installed handler around the test.
          final FlutterExceptionHandler? prior = FlutterError.onError;
          addTearDown(() => FlutterError.onError = prior);

          // 2. Spy on the prior handler so we can assert it is still invoked.
          bool priorInvoked = false;
          FlutterError.onError = (FlutterErrorDetails details) {
            priorInvoked = true;
          };

          installErrorCapture();
          addTearDown(uninstallErrorCapture);

          // 3. Trigger a real overflow via a narrow viewport.
          tester.view.physicalSize = const Size(50, 600);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            const Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                children: <Widget>[
                  SizedBox(width: 400, height: 100),
                  SizedBox(width: 400, height: 100),
                ],
              ),
            ),
          );

          final List<Map<String, dynamic>> captured =
              recentCapturedExceptions();

          expect(captured, isNotEmpty);
          final Map<String, dynamic> entry = captured.first;
          expect(entry['message'] as String, contains('overflowed by'));
          expect(entry['type'], equals('overflow'));
          expect(entry['fatal'], isFalse);
          expect(entry['library'], equals('rendering library'));
          expect(entry['stackHead'], isA<String>());
          expect(entry['time'], isA<String>());
          expect(priorInvoked, isTrue);
        },
      );
    });

    group('uninstallErrorCapture()', () {
      test('restores the prior handler', () {
        final FlutterExceptionHandler? prior = FlutterError.onError;
        addTearDown(() => FlutterError.onError = prior);

        installErrorCapture();
        expect(FlutterError.onError, isNot(equals(prior)));

        uninstallErrorCapture();
        expect(FlutterError.onError, equals(prior));
      });

      test('re-captures the prior handler on each install', () {
        final FlutterExceptionHandler? original = FlutterError.onError;
        addTearDown(() => FlutterError.onError = original);

        void firstPrior(FlutterErrorDetails _) {}
        FlutterError.onError = firstPrior;
        installErrorCapture();
        uninstallErrorCapture();
        expect(FlutterError.onError, equals(firstPrior));

        void secondPrior(FlutterErrorDetails _) {}
        FlutterError.onError = secondPrior;
        installErrorCapture();
        uninstallErrorCapture();
        expect(FlutterError.onError, equals(secondPrior));
      });
    });

    group('uncaught async errors', () {
      late ErrorCallback? original;
      late FlutterExceptionHandler? originalPresent;
      late List<String> printed;

      setUp(() {
        original = PlatformDispatcher.instance.onError;
        originalPresent = FlutterError.onError;
        printed = <String>[];
        FlutterError.presentError = (FlutterErrorDetails details) =>
            printed.add(details.exceptionAsString());
      });
      tearDown(() {
        resetCapturedExceptionsForTesting();
        debugIsFlutterTesterOverride = null;
        PlatformDispatcher.instance.onError = original;
        FlutterError.onError = originalPresent;
        FlutterError.presentError = FlutterError.dumpErrorToConsole;
      });

      test('on flutter-tester are recorded, printed and survived', () {
        debugIsFlutterTesterOverride = true;
        PlatformDispatcher.instance.onError = null;
        installErrorCapture();

        final bool handled = PlatformDispatcher.instance.onError!(
          StateError('lost'),
          StackTrace.fromString('frame#0'),
        );

        expect(handled, isTrue, reason: 'false ends the process');
        final Map<String, dynamic> entry = recentCapturedExceptions().single;
        expect(entry['message'], contains('lost'));
        expect(entry['type'], 'StateError');
        expect(printed.single, contains('lost'));
      });

      test("keep going to the app's own handler", () {
        debugIsFlutterTesterOverride = true;
        final List<Object> seen = <Object>[];
        PlatformDispatcher.instance.onError = (Object error, StackTrace _) {
          seen.add(error);
          return true;
        };
        installErrorCapture();

        PlatformDispatcher.instance.onError!('lost', StackTrace.empty);

        expect(seen, <Object>['lost']);
        expect(recentCapturedExceptions(), hasLength(1));
        expect(printed, isEmpty, reason: 'the app said it dealt with it');
      });

      test('survive an app handler that declines them', () {
        debugIsFlutterTesterOverride = true;
        PlatformDispatcher.instance.onError = (_, _) => false;
        installErrorCapture();

        expect(
          PlatformDispatcher.instance.onError!('lost', StackTrace.empty),
          isTrue,
        );
        expect(printed, hasLength(1));
      });

      test('leave a handler the app set later in place on uninstall', () {
        debugIsFlutterTesterOverride = true;
        installErrorCapture();
        bool appHandler(Object error, StackTrace stack) => true;
        PlatformDispatcher.instance.onError = appHandler;

        uninstallErrorCapture();

        expect(PlatformDispatcher.instance.onError, appHandler);
      });

      test('are left alone on every other target', () {
        bool appHandler(Object error, StackTrace stack) => false;
        PlatformDispatcher.instance.onError = appHandler;

        installErrorCapture();

        expect(PlatformDispatcher.instance.onError, appHandler);
      });
    });

    group('recentCapturedExceptions()', () {
      test('dedupes by message + stackHead', () {
        final FlutterExceptionHandler? prior = FlutterError.onError;
        addTearDown(() => FlutterError.onError = prior);

        installErrorCapture();
        addTearDown(uninstallErrorCapture);

        final FlutterErrorDetails details = FlutterErrorDetails(
          exception: FlutterError('A RenderFlex overflowed by 100 pixels.'),
          library: 'rendering library',
          stack: StackTrace.fromString('frame#0\nframe#1\nframe#2'),
        );

        FlutterError.onError!(details);
        FlutterError.onError!(details);

        expect(recentCapturedExceptions(), hasLength(1));
      });

      test('keeps pairs whose message and stackHead only join equal', () {
        final FlutterExceptionHandler? prior = FlutterError.onError;
        addTearDown(() => FlutterError.onError = prior);

        installErrorCapture();
        addTearDown(uninstallErrorCapture);

        FlutterError.onError!(
          FlutterErrorDetails(
            exception: 'ab',
            stack: StackTrace.fromString('c'),
          ),
        );
        FlutterError.onError!(
          FlutterErrorDetails(
            exception: 'a',
            stack: StackTrace.fromString('bc'),
          ),
        );

        expect(recentCapturedExceptions(), hasLength(2));
      });

      test('records an evicted error again when it recurs', () {
        final FlutterExceptionHandler? prior = FlutterError.onError;
        addTearDown(() => FlutterError.onError = prior);

        installErrorCapture();
        addTearDown(uninstallErrorCapture);

        FlutterErrorDetails detailsFor(int i) => FlutterErrorDetails(
          exception: ArgumentError('error number $i'),
          stack: StackTrace.fromString('frame for $i'),
        );

        for (int i = 0; i < 51; i++) {
          FlutterError.onError!(detailsFor(i));
        }
        FlutterError.onError!(detailsFor(0));

        expect(
          recentCapturedExceptions().first['message'] as String,
          contains('error number 0'),
        );
      });

      test('caps the buffer at 50 entries, newest-first', () {
        final FlutterExceptionHandler? prior = FlutterError.onError;
        addTearDown(() => FlutterError.onError = prior);

        installErrorCapture();
        addTearDown(uninstallErrorCapture);

        for (int i = 0; i < 60; i++) {
          FlutterError.onError!(
            FlutterErrorDetails(
              exception: ArgumentError('error number $i'),
              library: 'test library',
              stack: StackTrace.fromString('frame for $i'),
            ),
          );
        }

        final List<Map<String, dynamic>> all = recentCapturedExceptions(
          limit: 100,
        );
        expect(all, hasLength(50));
        // Newest-first: the last recorded error (59) is at the head.
        expect(all.first['message'] as String, contains('error number 59'));
        expect(all.last['message'] as String, contains('error number 10'));
      });

      test('honors the limit argument', () {
        final FlutterExceptionHandler? prior = FlutterError.onError;
        addTearDown(() => FlutterError.onError = prior);

        installErrorCapture();
        addTearDown(uninstallErrorCapture);

        for (int i = 0; i < 10; i++) {
          FlutterError.onError!(
            FlutterErrorDetails(
              exception: ArgumentError('error $i'),
              stack: StackTrace.fromString('frame $i'),
            ),
          );
        }

        expect(recentCapturedExceptions(limit: 3), hasLength(3));
      });
    });
  });
}
