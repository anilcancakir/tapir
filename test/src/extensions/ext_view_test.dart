import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/extensions/ext_view.dart';
import 'package:tapir/src/utils/tester_view_io.dart';

final RegExp _metrics = RegExp(
  r'devicePixelRatio: ([\d.]+), size: Size\(([\d.]+), ([\d.]+)\)',
);

/// Runs the handler to its end under the fake clock.
Future<developer.ServiceExtensionResponse> _view(
  WidgetTester tester,
  Map<String, String> params,
) async {
  bool done = false;
  final Future<developer.ServiceExtensionResponse> call = tapirViewHandler(
    'ext.tapir.view',
    params,
  )..whenComplete(() => done = true);
  for (int pumps = 0; !done && pumps < 1000; pumps++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done, isTrue, reason: 'the call did not end');

  return call;
}

Map<String, dynamic> _payload(developer.ServiceExtensionResponse response) =>
    jsonDecode(response.result!) as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tapir_ext_view_');
    debugTesterStateFile = File('${temp.path}/view.json');
    debugIsFlutterTesterOverride = true;
  });

  tearDown(() {
    resetTesterViewForTesting();
    debugIsFlutterTesterOverride = null;
    debugTesterEvaluate = null;
    debugTesterStateFile = null;
    temp.deleteSync(recursive: true);
  });

  /// Applies what the handler evaluates to the test view.
  void fakeEngine(WidgetTester tester) {
    addTearDown(tester.view.reset);
    debugTesterEvaluate = (String expression) async {
      final RegExpMatch match = _metrics.firstMatch(expression)!;
      tester.view.devicePixelRatio = double.parse(match[1]!);
      tester.view.physicalSize = Size(
        double.parse(match[2]!),
        double.parse(match[3]!),
      );
    };
  }

  testWidgets('answers the view once it is in effect', (tester) async {
    fakeEngine(tester);

    final response = await _view(tester, <String, String>{
      'width': '375',
      'height': '812',
      'dpr': '2.0',
      'platform': 'iOS',
    });

    expect(_payload(response), <String, dynamic>{
      'width': 375.0,
      'height': 812.0,
      'dpr': 2.0,
      'platform': 'iOS',
    });
    expect(tester.view.physicalSize, const Size(750, 1624));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('reset answers the boot view', (tester) async {
    fakeEngine(tester);
    await _view(tester, <String, String>{'width': '375', 'height': '812'});
    expect(tester.view.devicePixelRatio, 1);

    final response = await _view(tester, <String, String>{'reset': 'true'});

    expect(_payload(response), <String, dynamic>{
      'width': 800.0,
      'height': 600.0,
      'dpr': 3.0,
      'platform': 'android',
    });
  });

  testWidgets('refuses every other target and says what to run', (
    tester,
  ) async {
    debugIsFlutterTesterOverride = null;

    final response = await _view(tester, <String, String>{
      'width': '375',
      'height': '812',
    });

    expect(response.errorCode, -32001);
    expect(response.errorDetail, contains('"type":"refused"'));
    expect(response.errorDetail, contains('--device=flutter-tester'));
    expect(response.errorDetail, contains('--cdp-port'));
  });

  for (final Map<String, String> params in <Map<String, String>>[
    <String, String>{},
    <String, String>{'width': '375'},
    <String, String>{'height': '812'},
  ]) {
    testWidgets('names the missing size for $params', (tester) async {
      final response = await _view(tester, params);

      expect(response.errorCode, -32602);
      expect(response.errorDetail, contains('"type":"missing_param"'));
    });
  }

  for (final MapEntry<String, String> bad in <MapEntry<String, String>>[
    const MapEntry<String, String>('width', '0'),
    const MapEntry<String, String>('height', 'tall'),
    const MapEntry<String, String>('height', 'Infinity'),
    const MapEntry<String, String>('dpr', '-1'),
    const MapEntry<String, String>('dpr', 'NaN'),
    const MapEntry<String, String>('platform', 'beos'),
  ]) {
    testWidgets('refuses ${bad.key}=${bad.value}', (tester) async {
      final response = await _view(tester, <String, String>{
        'width': '375',
        'height': '812',
        bad.key: bad.value,
      });

      expect(response.errorCode, -32602);
      expect(response.errorDetail, contains('"type":"invalid_param"'));
      expect(response.errorDetail, contains(bad.key));
    });
  }

  testWidgets('reports what the VM Service answered, never a success', (
    tester,
  ) async {
    debugTesterEvaluate = (_) async =>
        throw StateError("Method not found: '_updateWindowMetrics'");

    final response = await _view(tester, <String, String>{
      'width': '375',
      'height': '812',
    });

    expect(response.result, isNull);
    expect(response.errorDetail, contains('_updateWindowMetrics'));
  });
}
