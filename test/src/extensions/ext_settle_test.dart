import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:tapir/src/extensions/ext_settle.dart';

/// Runs the handler under the fake clock, one 100 ms pump at a time, calling
/// [afterPump] after each so a test can move the screen mid-wait.
Future<Map<String, dynamic>> _settle(
  WidgetTester tester, {
  Map<String, String> params = const <String, String>{},
  void Function(int pumps)? afterPump,
}) async {
  bool done = false;
  final Future<developer.ServiceExtensionResponse> call = tapirSettleHandler(
    'ext.tapir.settle',
    params,
  )..whenComplete(() => done = true);

  for (int pumps = 1; !done && pumps <= 100; pumps++) {
    await tester.pump(const Duration(milliseconds: 100));
    afterPump?.call(pumps);
  }
  expect(done, isTrue, reason: 'the wait did not end');

  return jsonDecode((await call).result!) as Map<String, dynamic>;
}

Widget _app(Widget body) => MaterialApp(home: Scaffold(body: body));

/// Drives the app lifecycle the way the engine does.
Future<void> _setLifecycle(WidgetTester tester, AppLifecycleState state) {
  return tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/lifecycle',
    const StringCodec().encodeMessage(state.toString()),
    (_) {},
  );
}

/// A screen with nothing left to draw.
Future<void> _pumpStill(WidgetTester tester) async {
  await tester.pumpWidget(_app(const Text('Still')));
  await tester.pumpAndSettle();
}

/// Lets the focus animations of a field finish; `pumpAndSettle` would not end
/// beside an animating caret or a spinner.
Future<void> _pumpPastDecorations(WidgetTester tester) async {
  for (int i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  group('ext.tapir.settle', () {
    testWidgets('settles on a still screen after the quiet window', (
      WidgetTester tester,
    ) async {
      await _pumpStill(tester);

      final Map<String, dynamic> result = await _settle(tester);

      expect(result, <String, dynamic>{
        'settled': true,
        'elapsedMs': 300,
        'networkObserved': false,
      });
    });

    testWidgets('reports a repeating animation, then settles once it is gone', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app(const CircularProgressIndicator()));

      final Map<String, dynamic> busy = await _settle(
        tester,
        params: <String, String>{'timeoutMs': '1000'},
      );

      expect(busy, <String, dynamic>{
        'settled': false,
        'elapsedMs': 1000,
        'networkObserved': false,
        'reason': 'animation still running',
      });

      await tester.pumpWidget(_app(const Text('Done')));
      final Map<String, dynamic> idle = await _settle(tester);

      expect(idle['settled'], isTrue);
      expect(idle.containsKey('reason'), isFalse);
    });

    testWidgets('restarts the quiet window when an animation starts in it', (
      WidgetTester tester,
    ) async {
      await _pumpStill(tester);
      final AnimationController controller = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 200),
      );
      addTearDown(controller.dispose);

      // Three quiet samples are in by the second pump; the animation then runs
      // past the point where the first window would have completed.
      final Map<String, dynamic> result = await _settle(
        tester,
        afterPump: (int pumps) {
          if (pumps == 2) controller.forward();
        },
      );

      expect(result['settled'], isTrue);
      expect(result['elapsedMs'], greaterThanOrEqualTo(800));
    });

    testWidgets('answers frames disabled for a hidden app that looks quiet', (
      WidgetTester tester,
    ) async {
      await _pumpStill(tester);
      addTearDown(() => _setLifecycle(tester, AppLifecycleState.resumed));
      await _setLifecycle(tester, AppLifecycleState.hidden);
      expect(tester.binding.hasScheduledFrame, isFalse);

      final Map<String, dynamic> result = await _settle(tester);

      expect(result['settled'], isFalse);
      expect(result['reason'], 'frames disabled');
      expect(result['elapsedMs'], 0);
      expect(result['networkObserved'], isFalse);
    });

    testWidgets('waits the default 3000 ms on an unreadable timeoutMs', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app(const CircularProgressIndicator()));

      final Map<String, dynamic> result = await _settle(
        tester,
        params: <String, String>{'timeoutMs': 'soon'},
      );

      expect(result['settled'], isFalse);
      expect(result['elapsedMs'], 3000);
    });

    testWidgets('lets a quiet window that is open at the deadline finish', (
      WidgetTester tester,
    ) async {
      await _pumpStill(tester);

      final Map<String, dynamic> result = await _settle(
        tester,
        params: <String, String>{'timeoutMs': '100'},
      );

      expect(result['settled'], isTrue);
      expect(result['elapsedMs'], 300);
    });

    testWidgets('treats the animating iOS caret of a focused field as quiet', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app(const TextField(autofocus: true)));
      await _pumpPastDecorations(tester);
      // Precondition: the caret is the one thing still ticking.
      expect(tester.binding.transientCallbackCount, 1);
      expect(tester.binding.hasScheduledFrame, isTrue);

      final Map<String, dynamic> result = await _settle(tester);

      expect(result['settled'], isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('does not settle while a spinner runs beside the iOS caret', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const Column(
            children: <Widget>[
              TextField(autofocus: true),
              CircularProgressIndicator(),
            ],
          ),
        ),
      );
      await _pumpPastDecorations(tester);

      final Map<String, dynamic> result = await _settle(
        tester,
        params: <String, String>{'timeoutMs': '1000'},
      );

      expect(result['settled'], isFalse);
      expect(result['reason'], 'animation still running');
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });
}
