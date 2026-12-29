import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A VM Service with one isolate that answers `ext.tapir.view` with
/// [viewAnswer] and records the parameters it was sent.
class FakeViewService {
  FakeViewService._(this._server);

  final HttpServer _server;
  final List<Map<String, dynamic>> viewCalls = <Map<String, dynamic>>[];

  String get uri => 'ws://127.0.0.1:${_server.port}/s3cr3t=/ws';

  static Future<FakeViewService> start(Map<String, Object?> viewAnswer) async {
    final service = FakeViewService._(await HttpServer.bind('127.0.0.1', 0));
    service._server.listen((HttpRequest request) async {
      final WebSocket socket = await WebSocketTransformer.upgrade(request);
      socket.listen((Object? message) {
        final call = jsonDecode(message! as String) as Map<String, dynamic>;
        final bool isView = call['method'] == 'ext.tapir.view';
        if (isView) {
          service.viewCalls.add(
            Map<String, dynamic>.of(call['params'] as Map<String, dynamic>)
              ..remove('isolateId'),
          );
        }
        socket.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': call['id'],
            if (isView)
              ...viewAnswer
            else
              'result': <String, Object?>{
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
              },
          }),
        );
      });
    });
    addTearDown(() => service._server.close(force: true));

    return service;
  }
}
