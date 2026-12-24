import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:tapir/src/tapir_error_capture.dart';
import 'package:tapir/src/utils/tapir_register.dart';
import 'package:tapir/src/utils/tapir_response.dart';
import 'package:tapir/src/utils/tester_view_io.dart';

final RegExp _metrics = RegExp(
  r'devicePixelRatio: ([\d.]+), size: Size\(([\d.]+), ([\d.]+)\)',
);

/// Stands in for the VM Service: applies the size the expression names to the
/// test view, the way `_updateWindowMetrics` does to the real one.
void _applyTo(WidgetTester tester, String expression) {
  final RegExpMatch match = _metrics.firstMatch(expression)!;
  tester.view.devicePixelRatio = double.parse(match[1]!);
  tester.view.physicalSize = Size(
    double.parse(match[2]!),
    double.parse(match[3]!),
  );
}

/// Runs [change] to its end under the fake clock and returns its error.
Future<Object?> _errorOf(WidgetTester tester, Future<void> change) async {
  bool done = false;
  Object? failure;
  change.then<void>(
    (_) => done = true,
    onError: (Object error) {
      failure = error;
      done = true;
    },
  );
  for (int pumps = 0; !done && pumps < 1000; pumps++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done, isTrue, reason: 'the change did not end');

  return failure;
}

/// Runs [change] to its successful end under the fake clock.
Future<void> _finish(WidgetTester tester, Future<void> change) async {
  expect(await _errorOf(tester, change), isNull);
}

/// A VM Service that answers `getIsolate` with one `dart:ui` library and
/// `evaluate` with [evaluated]; records every request in [requests].
Future<HttpServer> _vmService(
  Map<String, Object?> evaluated,
  List<Map<String, dynamic>> requests,
) async {
  final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((HttpRequest request) async {
    final WebSocket socket = await WebSocketTransformer.upgrade(request);
    socket.listen((Object? message) {
      final Map<String, dynamic> call =
          jsonDecode(message! as String) as Map<String, dynamic>;
      requests.add(call);
      socket.add(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': call['id'],
          if (call['method'] == 'getIsolate')
            'result': <String, Object?>{
              'type': 'Isolate',
              'libraries': <Map<String, String>>[
                <String, String>{'id': 'libraries/1', 'uri': 'dart:core'},
                <String, String>{'id': 'libraries/2', 'uri': 'dart:ui'},
              ],
            }
          else
            ...evaluated,
        }),
      );
    });
  });

  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tapir_tester_view_');
    debugTesterStateFile = File('${temp.path}/view.json');
  });

  tearDown(() {
    resetTesterViewForTesting();
    debugIsFlutterTesterOverride = null;
    debugTesterEvaluate = null;
    debugTesterStateFile = null;
    temp.deleteSync(recursive: true);
  });

  group('isFlutterTester', () {
    test('is false under flutter test, which runs the same binary', () {
      expect(isFlutterTester, isFalse);
    });

    test('is an app `flutter run` started, on the real dispatcher', () {
      expect(
        isTesterApp(
          arguments: <String>['--run-forever', '--non-interactive'],
          dispatcher: PlatformDispatcher.instance,
        ),
        isTrue,
      );
    });

    test('is not a test on the device, whose binding fakes the dispatcher', () {
      expect(
        isTesterApp(
          arguments: <String>['--run-forever'],
          dispatcher: TestWidgetsFlutterBinding.instance.platformDispatcher,
        ),
        isFalse,
      );
    });

    test('is not any other process on the real dispatcher', () {
      expect(
        isTesterApp(
          arguments: <String>[],
          dispatcher: PlatformDispatcher.instance,
        ),
        isFalse,
      );
    });
  });

  group('setTesterView()', () {
    testWidgets('applies the size, the ratio and the platform', (tester) async {
      addTearDown(tester.view.reset);
      debugTesterEvaluate = (String e) async => _applyTo(tester, e);
      late Size logical;
      late TargetPlatform platform;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              logical = MediaQuery.sizeOf(context);
              platform = defaultTargetPlatform;
              return const SizedBox();
            },
          ),
        ),
      );

      await _finish(
        tester,
        setTesterView(
          width: 375,
          height: 812,
          dpr: 2,
          platform: TargetPlatform.iOS,
        ),
      );

      // The widget tree already shows both when the call ends.
      expect(tester.view.physicalSize, const Size(750, 1624));
      expect(logical, const Size(375, 812));
      expect(platform, TargetPlatform.iOS);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('leaves the platform alone when none is named', (tester) async {
      addTearDown(tester.view.reset);
      debugTesterEvaluate = (String e) async => _applyTo(tester, e);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      await _finish(tester, setTesterView(width: 375, height: 812, dpr: 2));

      expect(defaultTargetPlatform, TargetPlatform.linux);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('fails, and remembers nothing, when the evaluate fails', (
      tester,
    ) async {
      debugTesterEvaluate = (_) async => throw StateError('no such method');

      final Object? error = await _errorOf(
        tester,
        setTesterView(width: 375, height: 812, dpr: 2),
      );

      expect('$error', contains('no such method'));
      expect(debugTesterStateFile!.existsSync(), isFalse);
    });

    testWidgets('fails when the view never takes the size', (tester) async {
      debugTesterEvaluate = (_) async {};

      final Object? error = await _errorOf(
        tester,
        setTesterView(width: 375, height: 812, dpr: 2),
      );

      expect('$error', contains('did not take the size'));
      expect(debugTesterStateFile!.existsSync(), isFalse);
    });
  });

  group('restoreTesterView()', () {
    testWidgets('brings size and platform back after a hot restart', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      debugIsFlutterTesterOverride = true;
      debugTesterEvaluate = (String e) async => _applyTo(tester, e);
      await _finish(
        tester,
        setTesterView(
          width: 390,
          height: 844,
          dpr: 3,
          platform: TargetPlatform.iOS,
        ),
      );
      // A plain resize after the preset keeps the platform in the record.
      await _finish(tester, setTesterView(width: 375, height: 812, dpr: 2));

      // What a hot restart does: the engine sends the boot size again and
      // every static is gone.
      resetTesterViewForTesting();
      debugDefaultTargetPlatformOverride = null;
      tester.view.reset();

      restoreTesterView();
      expect(
        defaultTargetPlatform,
        TargetPlatform.iOS,
        reason: 'the platform has to be there before runApp builds',
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.view.physicalSize, const Size(750, 1624));

      // The boot view survived too, so a reset still finds it.
      await _finish(tester, resetTesterView());
      expect(tester.view.physicalSize, const Size(2400, 1800));
      expect(tester.view.devicePixelRatio, 3);
      expect(debugDefaultTargetPlatformOverride, isNull);
      expect(debugTesterStateFile!.existsSync(), isFalse);
    });

    test('keeps the file where flutter deletes it with the run', () {
      expect(
        testerStateFile(<String>[
          '--run-forever',
          '--flutter-assets-dir=/tmp/flutter_tester.x/build',
        ]).path,
        '/tmp/flutter_tester.x/build/tapir_view.json',
      );
    });

    testWidgets('does nothing in any other process', (tester) async {
      debugTesterStateFile!.writeAsStringSync('not even JSON');

      restoreTesterView();
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
    });

    testWidgets('reports a failure and lets main() go on', (tester) async {
      debugIsFlutterTesterOverride = true;
      debugTesterStateFile!.writeAsStringSync('not even JSON');
      final FlutterExceptionHandler? prior = FlutterError.onError;
      FlutterError.onError = (_) {};
      resetCapturedExceptionsForTesting();
      installErrorCapture();

      restoreTesterView();
      await tester.pump(const Duration(milliseconds: 100));

      final List<Map<String, dynamic>> captured = recentCapturedExceptions();
      resetCapturedExceptionsForTesting();
      FlutterError.onError = prior;
      expect(captured.single['library'], 'tapir');
    });

    testWidgets('makes a change wait for it', (tester) async {
      addTearDown(tester.view.reset);
      debugIsFlutterTesterOverride = true;
      debugTesterEvaluate = (String e) async => _applyTo(tester, e);
      await _finish(tester, setTesterView(width: 375, height: 812, dpr: 2));
      resetTesterViewForTesting();
      tester.view.reset();

      restoreTesterView();
      await _finish(tester, setTesterView(width: 1440, height: 900, dpr: 1));

      expect(tester.view.physicalSize, const Size(1440, 900));
    });
  });

  testWidgets(
    'a verb called right after a hot restart sees the restored view',
    (tester) async {
      addTearDown(tester.view.reset);
      debugIsFlutterTesterOverride = true;
      debugTesterEvaluate = (String e) async => _applyTo(tester, e);
      await _finish(tester, setTesterView(width: 375, height: 812, dpr: 2));
      resetTesterViewForTesting();
      tester.view.reset();

      // The real one takes most of a second after a hot restart.
      debugTesterEvaluate = (String e) async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        _applyTo(tester, e);
      };
      Size? seen;
      restoreTesterView();
      await _finish(
        tester,
        wrapTapirHandler((_, _) async {
          seen = tester.view.physicalSize;
          return tapirResult(<String, dynamic>{});
        })('ext.tapir.test', <String, String>{}),
      );

      expect(seen, const Size(750, 1624));
    },
  );

  group('resetTesterView()', () {
    testWidgets('is a no-op while nothing was changed', (tester) async {
      debugTesterEvaluate = (_) async => fail('nothing to evaluate');

      await _finish(tester, resetTesterView());
    });
  });

  group('evaluateInDartUi()', () {
    test('gives up on a service that never answers the connection', () async {
      final ServerSocket server = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(server.close);
      server.listen((Socket socket) => addTearDown(socket.destroy));

      await expectLater(
        evaluateInDartUi(
          serviceUri: Uri.parse('ws://127.0.0.1:${server.port}/s3cr3t=/ws'),
          isolateId: 'isolates/7',
          expression: 'probe()',
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => '$e',
            'text',
            allOf(contains('TimeoutException'), isNot(contains('s3cr3t'))),
          ),
        ),
      );
    });

    late List<Map<String, dynamic>> requests;
    setUp(() => requests = <Map<String, dynamic>>[]);

    Future<void> evaluateAgainst(Map<String, Object?> answer) async {
      final HttpServer server = await _vmService(answer, requests);
      addTearDown(() => server.close(force: true));
      await evaluateInDartUi(
        serviceUri: Uri.parse('ws://127.0.0.1:${server.port}/s3cr3t=/ws'),
        isolateId: 'isolates/7',
        expression: 'probe()',
      );
    }

    // The test binding refuses every HttpClient the app would use, so these
    // also prove that an app's own HttpOverrides never see the connection.
    test('evaluates in the dart:ui library of the isolate', () async {
      await evaluateAgainst(<String, Object?>{
        'result': <String, Object?>{'type': '@Instance'},
      });

      expect(requests.last['method'], 'evaluate');
      expect(requests.last['params'], <String, Object?>{
        'isolateId': 'isolates/7',
        'targetId': 'libraries/2',
        'expression': 'probe()',
      });
    });

    test('throws the compiler message of a renamed method', () async {
      await expectLater(
        evaluateAgainst(<String, Object?>{
          'error': <String, Object?>{
            'code': 113,
            'message': 'Expression compilation error',
            'data': <String, Object?>{
              'details': "Method not found: '_updateWindowMetrics'",
            },
          },
        }),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains("Method not found: '_updateWindowMetrics'"),
          ),
        ),
      );
    });

    test('throws an error the expression itself raised', () async {
      await expectLater(
        evaluateAgainst(<String, Object?>{
          'result': <String, Object?>{'type': '@Error', 'message': 'boom'},
        }),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('boom'),
          ),
        ),
      );
    });

    test('keeps the authentication code out of a connection error', () async {
      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) {
        request.response.statusCode = HttpStatus.forbidden;
        request.response.close();
      });

      await expectLater(
        evaluateInDartUi(
          serviceUri: Uri.parse('ws://127.0.0.1:${server.port}/s3cr3t=/ws'),
          isolateId: 'isolates/7',
          expression: 'probe()',
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => '$e',
            'text',
            isNot(contains('s3cr3t')),
          ),
        ),
      );
    });
  });
}
