import 'package:flutter/foundation.dart' show TargetPlatform;

/// The web half of `tester_view_io.dart`: a browser is never the
/// `flutter-tester` device, so [isFlutterTester] keeps callers from the rest.
bool get isFlutterTester => false;

/// Never set on the web.
Future<void>? get pendingTesterView => null;

/// Nothing to apply on the web.
void restoreTesterView() {}

/// Never set on the web.
double? get testerTextScale => null;

/// Never reached on the web.
Future<void> setTesterView({
  required double width,
  required double height,
  required double dpr,
  TargetPlatform? platform,
  double? textScale,
}) => throw UnsupportedError('flutter-tester only');

/// Never reached on the web.
Future<void> setTesterTextScale(double textScale) =>
    throw UnsupportedError('flutter-tester only');

/// Never reached on the web.
Future<void> resetTesterTextScale() =>
    throw UnsupportedError('flutter-tester only');

/// Never reached on the web.
Future<void> resetTesterView() => throw UnsupportedError('flutter-tester only');
