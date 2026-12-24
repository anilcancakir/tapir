import 'dart:convert';
import 'dart:io';

import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_device_profile_command.dart';
import 'package:tapir/src/cdp/device_presets.dart';

import '../cdp/fake_cdp_server.dart';

// ---------------------------------------------------------------------------
// Test-only stubs
// ---------------------------------------------------------------------------

/// Minimal [DowelContext] that records no VM extension calls.
///
/// TapirDeviceProfileCommand uses [CommandBoot.none] and reads StateFile directly;
/// it never calls [callExtension]. This stub satisfies the constructor
/// contract without needing a live VM Service connection.
class _StubContext extends DowelContext {
  _StubContext({required DowelInput input, required DowelOutput output})
    : super.bare(input, output);

  @override
  Future<T> callExtension<T>(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    throw UnsupportedError(
      'TapirDeviceProfileCommand must not call ext.* methods',
    );
  }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Writes a minimal state.json under [home]/.dowel/ with the given [cdpPort].
///
/// Omit [cdpPort] to simulate a state file where CDP was not enabled.
Future<void> _writeStateJson(String home, {int? cdpPort}) async {
  final dir = Directory('$home/.dowel');
  await dir.create(recursive: true);
  final file = File('$home/.dowel/state.json');
  final sb = StringBuffer('{');
  sb.write('"pid": 12345, ');
  sb.write('"vmServiceUri": "ws://127.0.0.1:8181/ws", ');
  sb.write('"webPort": 3100, ');
  sb.write('"startedAt": "2026-01-01T00:00:00.000Z", ');
  sb.write('"profile": "debug", ');
  sb.write('"projectRoot": "/tmp/test", ');
  sb.write('"device": "chrome"');
  if (cdpPort != null) sb.write(', "cdpPort": $cdpPort');
  sb.write('}');
  await file.writeAsString(sb.toString());
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tapir_device_cmd_test_');
  });

  tearDown(() async {
    StateFile.debugHomeOverride = null;
    await tempDir.delete(recursive: true);
  });

  // (a) --list prints all 8 preset names with dimensions.
  test('--list prints all 8 presets with dimensions', () async {
    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'list': true}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    expect(exit, equals(0));
    final content = output.content;
    for (final name in presetNames) {
      expect(content, contains(name));
    }
    // Spot-check the format: "<name>: <w>x<h> @ <dpr>x (mobile=<bool> touch=<bool>)"
    expect(content, contains('iphone-x: 375x812 @ 3.0x'));
    expect(content, contains('desktop-1440: 1440x900 @ 1.0x'));
    expect(content, contains('mobile=true'));
    expect(content, contains('mobile=false'));
  });

  group('on flutter-tester', () {
    late List<Map<String, dynamic>> viewCalls;

    /// Runs the command against a VM Service that echoes `ext.tapir.view`.
    Future<(int, String)> profile(Map<String, Object?> input) async {
      viewCalls = <Map<String, dynamic>>[];
      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        final WebSocket socket = await WebSocketTransformer.upgrade(request);
        socket.listen((Object? message) {
          final call = jsonDecode(message! as String) as Map<String, dynamic>;
          Map<String, Object?> result = <String, Object?>{
            'type': 'VM',
            'isolates': <Map<String, Object?>>[
              <String, Object?>{
                'type': '@Isolate',
                'id': 'isolates/1',
                'name': 'main',
                'number': '1',
                'isSystemIsolate': false,
                'isolateGroupId': 'isolateGroups/1',
              },
            ],
          };
          if (call['method'] == 'ext.tapir.view') {
            final params = Map<String, dynamic>.of(
              call['params'] as Map<String, dynamic>,
            )..remove('isolateId');
            viewCalls.add(params);
            result = <String, Object?>{
              'width': double.parse('${params['width'] ?? 800}'),
              'height': double.parse('${params['height'] ?? 600}'),
              'dpr': double.parse('${params['dpr'] ?? 3}'),
              'platform': params['platform'] ?? 'android',
            };
          }
          socket.add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': call['id'],
              'result': result,
            }),
          );
        });
      });

      final dir = await Directory('${tempDir.path}/.dowel')
          .create(recursive: true);
      await File('${dir.path}/state.json').writeAsString(
        jsonEncode(<String, Object?>{
          'device': 'flutter-tester',
          'vmServiceUri': 'ws://127.0.0.1:${server.port}/s3cr3t=/ws',
        }),
      );
      StateFile.debugHomeOverride = tempDir.path;
      final output = BufferedOutput();
      final int exit = await TapirDeviceProfileCommand().handle(
        _StubContext(input: MapInput(input), output: output),
      );

      return (exit, output.content);
    }

    test('sets the size, the ratio and the platform of a preset', () async {
      final (int exit, String said) = await profile(<String, Object?>{
        'preset': 'iphone-x',
      });

      expect(said, contains('375x812 @ 3.0x'));
      expect(said, contains('iOS'));
      expect(said, contains('--reset'));
      expect(exit, 0);
      expect(viewCalls.single, <String, dynamic>{
        'width': '375',
        'height': '812',
        'dpr': '3.0',
        'platform': 'iOS',
      });
    });

    test('every preset names the platform of its device', () async {
      final Map<String, Object?> platforms = <String, Object?>{};
      for (final String name in presetNames) {
        await profile(<String, Object?>{'preset': name});
        platforms[name] = viewCalls.single['platform'];
      }

      expect(platforms, <String, Object?>{
        'iphone-x': 'iOS',
        'iphone-13': 'iOS',
        'iphone-15-pro': 'iOS',
        'pixel-5': 'android',
        'pixel-8': 'android',
        'ipad-pro-12.9': 'iOS',
        'desktop-1440': 'macOS',
        'desktop-1920': 'macOS',
      });
    });

    test('--reset asks for the boot view', () async {
      final (int exit, _) = await profile(<String, Object?>{'reset': true});

      expect(exit, 0);
      expect(viewCalls.single, <String, dynamic>{'reset': 'true'});
    });

    test('an unknown preset is refused before the app is called', () async {
      final (int exit, String said) = await profile(<String, Object?>{
        'preset': 'nokia',
      });

      expect(exit, 1);
      expect(said, contains("Unknown preset 'nokia'"));
      expect(viewCalls, isEmpty);
    });
  });

  // (f) missing cdpPort in state.json exits 1 with hint.
  test('exits 1 with hint when state.json has no cdpPort', () async {
    StateFile.debugHomeOverride = tempDir.path;
    await _writeStateJson(tempDir.path);

    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'preset': 'iphone-x'}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    expect(exit, equals(1));
    expect(output.content, contains('CDP not enabled'));
    expect(output.content, contains('dowel start --cdp-port'));
  });

  // (f) absent state.json exits 1 with hint.
  test('exits 1 with hint when state.json is absent', () async {
    StateFile.debugHomeOverride = tempDir.path;
    // No state.json written.

    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'preset': 'iphone-x'}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    expect(exit, equals(1));
    expect(output.content, contains('CDP not enabled'));
  });

  // (d) unknown preset exits 1 with actionable hint.
  test('unknown preset exits 1 with actionable hint', () async {
    final server = await FakeCdpServer.start(handlers: {});
    StateFile.debugHomeOverride = tempDir.path;
    await _writeStateJson(tempDir.path, cdpPort: server.port);

    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'preset': 'super-phone-9000'}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    await server.stop();

    expect(exit, equals(1));
    expect(output.content, contains('super-phone-9000'));
    expect(output.content, contains('tapir:device_profile --list'));
  });

  // (b) valid mobile preset sends the 3-call chain in the correct order.
  test('valid mobile preset sends setDeviceMetricsOverride + setTouchEmulationEnabled + setUserAgentOverride', () async {
    final List<String> methodOrder = [];
    Map<String, dynamic>? capturedMetrics;
    Map<String, dynamic>? capturedTouch;
    Map<String, dynamic>? capturedUA;

    final server = await FakeCdpServer.start(
      handlers: {
        'Emulation.setDeviceMetricsOverride': (params) async {
          methodOrder.add('Emulation.setDeviceMetricsOverride');
          capturedMetrics = params;
          return {};
        },
        'Emulation.setTouchEmulationEnabled': (params) async {
          methodOrder.add('Emulation.setTouchEmulationEnabled');
          capturedTouch = params;
          return {};
        },
        'Emulation.setUserAgentOverride': (params) async {
          methodOrder.add('Emulation.setUserAgentOverride');
          capturedUA = params;
          return {};
        },
        ..._browserWindowHandlers(),
      },
    );
    StateFile.debugHomeOverride = tempDir.path;
    await _writeStateJson(tempDir.path, cdpPort: server.port);

    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'preset': 'iphone-x'}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    await server.stop();

    expect(exit, equals(0));
    expect(
      methodOrder,
      equals([
        'Emulation.setDeviceMetricsOverride',
        'Emulation.setTouchEmulationEnabled',
        'Emulation.setUserAgentOverride',
      ]),
    );
    // Params must match the iphone-x preset values exactly.
    expect(capturedMetrics, containsPair('width', 375));
    expect(capturedMetrics, containsPair('height', 812));
    expect(capturedMetrics, containsPair('deviceScaleFactor', 3.0));
    expect(capturedMetrics, containsPair('mobile', true));
    expect(capturedTouch, containsPair('enabled', true));
    expect(capturedUA, isNotNull);
    final ua = capturedUA!['userAgent'] as String;
    expect(ua, isNotEmpty);
    // Success message includes preset name and dimensions.
    expect(output.content, contains('iphone-x'));
    expect(output.content, contains('375x812'));
    // The emulation dies with this command's CDP session; only the window
    // bounds outlive it.
    expect(output.content, contains('only as long as'));
    expect(output.content, contains('CDP session'));
  });

  // (c) desktop-1440 has no touch: setTouchEmulationEnabled must be skipped.
  test('desktop-1440 preset skips setTouchEmulationEnabled', () async {
    final List<String> methodOrder = [];

    final server = await FakeCdpServer.start(
      handlers: {
        'Emulation.setDeviceMetricsOverride': (params) async {
          methodOrder.add('Emulation.setDeviceMetricsOverride');
          return {};
        },
        'Emulation.setTouchEmulationEnabled': (params) async {
          methodOrder.add('Emulation.setTouchEmulationEnabled');
          return {};
        },
        'Emulation.setUserAgentOverride': (params) async {
          methodOrder.add('Emulation.setUserAgentOverride');
          return {};
        },
        ..._browserWindowHandlers(),
      },
    );
    StateFile.debugHomeOverride = tempDir.path;
    await _writeStateJson(tempDir.path, cdpPort: server.port);

    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'preset': 'desktop-1440'}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    await server.stop();

    expect(exit, equals(0));
    expect(
      methodOrder,
      equals([
        'Emulation.setDeviceMetricsOverride',
        'Emulation.setUserAgentOverride',
      ]),
    );
    expect(methodOrder, isNot(contains('Emulation.setTouchEmulationEnabled')));
  });

  // (e) --reset delegates to the 3-call clear chain.
  test('--reset sends setUserAgentOverride + setTouchEmulationEnabled(false) + clearDeviceMetricsOverride', () async {
    final List<String> methodOrder = [];
    Map<String, dynamic>? resetUA;
    Map<String, dynamic>? resetTouch;

    final server = await FakeCdpServer.start(
      handlers: {
        'Emulation.setUserAgentOverride': (params) async {
          methodOrder.add('Emulation.setUserAgentOverride');
          resetUA = params;
          return {};
        },
        'Emulation.setTouchEmulationEnabled': (params) async {
          methodOrder.add('Emulation.setTouchEmulationEnabled');
          resetTouch = params;
          return {};
        },
        'Emulation.clearDeviceMetricsOverride': (params) async {
          methodOrder.add('Emulation.clearDeviceMetricsOverride');
          return {};
        },
        ..._browserWindowHandlers(),
      },
    );
    StateFile.debugHomeOverride = tempDir.path;
    await _writeStateJson(tempDir.path, cdpPort: server.port);

    final output = BufferedOutput();
    final ctx = _StubContext(
      input: MapInput(const {'reset': true}),
      output: output,
    );

    final exit = await TapirDeviceProfileCommand().handle(ctx);

    await server.stop();

    expect(exit, equals(0));
    expect(
      methodOrder,
      equals([
        'Emulation.setUserAgentOverride',
        'Emulation.setTouchEmulationEnabled',
        'Emulation.clearDeviceMetricsOverride',
      ]),
    );
    expect(resetUA, containsPair('userAgent', ''));
    expect(resetTouch, containsPair('enabled', false));
    expect(output.content, contains('reset'));
  });
}

/// Returns Browser.* CDP handlers that the device command's
/// `_resizeChromeWindow` step calls after every preset / reset apply.
/// Without these, the FakeCdpServer returns `Method not found` and the
/// command exits with code 1 even though the Emulation chain succeeded.
Map<String, Future<Map<String, dynamic>> Function(Map<String, dynamic>)>
_browserWindowHandlers() {
  return <String, Future<Map<String, dynamic>> Function(Map<String, dynamic>)>{
    'Browser.getWindowForTarget': (Map<String, dynamic> _) async =>
        <String, dynamic>{'windowId': 1, 'bounds': <String, dynamic>{}},
    'Browser.setWindowBounds': (Map<String, dynamic> _) async =>
        <String, dynamic>{},
  };
}
