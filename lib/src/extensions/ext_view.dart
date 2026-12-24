import 'dart:developer' as developer;

import 'package:dowel/dowel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../utils/error_envelope.dart';
import '../utils/tapir_register.dart';
import '../utils/tapir_response.dart';
// `dart:io` does not exist on the web.
import '../utils/tester_view.dart'
    if (dart.library.io) '../utils/tester_view_io.dart';

/// Registers `ext.tapir.view`. Idempotent via [registerExtensionIdempotent].
void registerViewExtension() {
  registerTapirExtension('ext.tapir.view', tapirViewHandler);
}

/// Handler for `ext.tapir.view`: the size, pixel ratio and target platform of
/// an app on the `flutter-tester` device, which has no window and no browser
/// to resize. Any other target answers a refusal.
///
/// Params (all string-valued):
/// - `width`, `height`: logical pixels, required unless `reset`.
/// - `dpr` (optional, default 1): device pixel ratio.
/// - `platform` (optional): a [TargetPlatform] name; absent leaves the
///   platform as it is.
/// - `reset` (optional): `true` returns to the view the process started with
///   and ignores the rest.
///
/// The answer comes once the view is in effect, and the view then lasts until
/// `reset` or the end of the process, through a hot restart too.
///
/// Response JSON:
/// ```json
/// {"width": 375.0, "height": 812.0, "dpr": 2.0, "platform": "iOS"}
/// ```
Future<developer.ServiceExtensionResponse> tapirViewHandler(
  String method,
  Map<String, String> params,
) async {
  if (!isFlutterTester) {
    return tapirError(
      'ext.tapir.view works only in an app started with '
      '`dowel start --device=flutter-tester`. In Chrome, start with '
      '`dowel start --cdp-port=9222` and run tapir:resize_viewport.',
      TapirErrorEnvelope.refused(),
    );
  }

  try {
    if (params['reset'] == 'true') {
      await resetTesterView();
      return _currentView();
    }

    // 1. Everything here ends up in an evaluated expression, so only parsed
    //    values go on.
    final Map<String, double> numbers = <String, double>{'dpr': 1};
    for (final String name in <String>['width', 'height', 'dpr']) {
      final String? raw = params[name];
      if (raw == null) {
        if (numbers.containsKey(name)) continue;
        return tapirError(
          'missing required param "$name" (logical pixels); only reset=true '
          'goes without it',
          TapirErrorEnvelope.missingParam(name),
        );
      }
      final double? value = double.tryParse(raw);
      if (value == null || !value.isFinite || value <= 0) {
        return tapirError(
          'param "$name" must be a number above 0, got "$raw"',
          TapirErrorEnvelope.invalidParam(name),
        );
      }
      numbers[name] = value;
    }

    final String? platformName = params['platform'];
    final TargetPlatform? platform = TargetPlatform.values
        .asNameMap()[platformName];
    if (platformName != null && platform == null) {
      return tapirError(
        'param "platform" must be one of '
        '${TargetPlatform.values.asNameMap().keys.join(', ')}, '
        'got "$platformName"',
        TapirErrorEnvelope.invalidParam('platform'),
      );
    }

    // 2. Returns with the size in effect, or throws.
    await setTesterView(
      width: numbers['width']!,
      height: numbers['height']!,
      dpr: numbers['dpr']!,
      platform: platform,
    );

    return _currentView();
  } catch (e, st) {
    developer.log('[tapir] ext.tapir.view: $e\n$st', name: 'tapir');
    return tapirError('ext.tapir.view: $e', TapirErrorEnvelope.unexpected());
  }
}

/// The view as the app has it now, not as it was asked for.
developer.ServiceExtensionResponse _currentView() {
  final view = WidgetsBinding.instance.platformDispatcher.implicitView!;

  return tapirResult(<String, dynamic>{
    'width': view.physicalSize.width / view.devicePixelRatio,
    'height': view.physicalSize.height / view.devicePixelRatio,
    'dpr': view.devicePixelRatio,
    'platform': defaultTargetPlatform.name,
  });
}
