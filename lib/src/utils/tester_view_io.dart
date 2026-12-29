import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show FlutterView, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'frame_sync.dart';

/// Logical size, device pixel ratio, target platform override and system text
/// scale of the view. A null `platform` or `textScale` means tapir was not asked
/// for one.
typedef _View = ({
  double width,
  double height,
  double dpr,
  TargetPlatform? platform,
  double? textScale,
});

/// How long one VM Service answer may take. The first `evaluate` after a
/// start compiles, which a loaded machine stretches to seconds.
const Duration _rpcTimeout = Duration(seconds: 20);

/// How often, and how many times, the view is read for the new size.
const Duration _metricsPoll = Duration(milliseconds: 10);
const int _metricsPolls = 500;

/// Replaces [isFlutterTester] for a test; null restores it.
@visibleForTesting
bool? debugIsFlutterTesterOverride;

/// Replaces the VM Service `evaluate` for a test; null restores it.
@visibleForTesting
Future<void> Function(String expression)? debugTesterEvaluate;

/// Replaces the file the view is remembered in, for a test; null restores it.
@visibleForTesting
File? debugTesterStateFile;

/// Whether this process is an app `flutter run -d flutter-tester` started.
bool get isFlutterTester =>
    kDebugMode &&
    (debugIsFlutterTesterOverride ??
        isTesterApp(
          arguments: Platform.executableArguments,
          dispatcher: WidgetsBinding.instance.platformDispatcher,
        ));

/// Whether a process started with [arguments], whose binding uses
/// [dispatcher], is an app on the `flutter-tester` device.
///
/// `flutter test` runs the same binary with the same `FLUTTER_TEST`, so
/// neither tells them apart. `--run-forever` is passed to a device app only,
/// and a test that runs on the device (`integration_test`) has a
/// `TestWidgetsFlutterBinding`, whose dispatcher is always a
/// `TestPlatformDispatcher`. An app binding, a custom one included, keeps the
/// real dispatcher.
@visibleForTesting
bool isTesterApp({
  required List<String> arguments,
  required PlatformDispatcher dispatcher,
}) =>
    arguments.contains('--run-forever') &&
    identical(dispatcher, PlatformDispatcher.instance);

File get _stateFile =>
    debugTesterStateFile ?? testerStateFile(Platform.executableArguments);

/// The file that carries the view of the process with these [arguments] over a
/// hot restart. It sits in the asset directory `flutter run` creates for each
/// run and deletes at its end, so no other run ever reads it.
@visibleForTesting
File testerStateFile(List<String> arguments) {
  const String option = '--flutter-assets-dir=';
  final String argument = arguments.firstWhere(
    (String argument) => argument.startsWith(option),
  );

  return File('${argument.substring(option.length)}/tapir_view.json');
}

/// The view as the engine sent it, from the first change to the reset.
_View? _boot;

/// The view tapir last set; null while the boot view stands.
_View? _current;

/// The change in progress. The next one waits for it, so a call that arrives
/// while a hot restart is still restoring the view is not overwritten.
Future<void>? _pending;

/// Ends, never with an error, when the view change in progress does; null
/// when there is none.
Future<void>? get pendingTesterView => _pending;

/// Applies the view a hot restart lost: the engine sends the boot size again
/// and every static is gone, but the process and its file remain.
///
/// The platform is in effect when this returns, before `runApp` builds. The
/// size follows on its own, about a second later; a failure goes to
/// [FlutterError.reportError] and never to the caller, which is `main()`.
void restoreTesterView() {
  if (!isFlutterTester) return;

  unawaited(
    _afterPending(_restore).then(
      (_) {},
      onError: (Object error, StackTrace stack) => FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'tapir',
          context: ErrorDescription(
            'while applying the view size again after a hot restart',
          ),
        ),
      ),
    ),
  );
}

/// The text scale tapir last set; null while the one of the start stands.
double? get testerTextScale => _current?.textScale;

/// Sets the logical size and [dpr] of the view, the target platform when
/// [platform] is given and the system text scale when [textScale] is, and
/// remembers them for a hot restart. What is not given stays as it was.
///
/// Completes once the view reports the new values and a frame has run. Throws
/// [StateError] when the VM Service refuses or the view does not follow.
Future<void> setTesterView({
  required double width,
  required double height,
  required double dpr,
  TargetPlatform? platform,
  double? textScale,
}) => _change(
  (_View last) => (
    width: width,
    height: height,
    dpr: dpr,
    platform: platform ?? last.platform,
    textScale: textScale ?? last.textScale,
  ),
);

/// Sets the system text scale and leaves size and platform as they are. Fails
/// like [setTesterView].
Future<void> setTesterTextScale(double textScale) => _change(
  (_View last) => (
    width: last.width,
    height: last.height,
    dpr: last.dpr,
    platform: last.platform,
    textScale: textScale,
  ),
);

/// Returns to the text scale the process started with and keeps size and
/// platform. Fails like [setTesterView]; a no-op while none was set.
Future<void> resetTesterTextScale() => _afterPending(() async {
  final _View? boot = _boot;
  final _View? current = _current;
  if (boot == null || current == null || current.textScale == null) return;

  await _applyTextScale(boot.textScale!);
  await awaitFrameOrTimeout(timeout: const Duration(seconds: 2));

  _remember(boot, (
    width: current.width,
    height: current.height,
    dpr: current.dpr,
    platform: current.platform,
    textScale: null,
  ));
});

/// Returns to the size, ratio, platform and text scale the process started with.
/// Fails like [setTesterView]; a no-op while nothing was changed.
Future<void> resetTesterView() => _afterPending(() async {
  final _View? boot = _boot;
  final _View? current = _current;
  if (boot == null || current == null) return;

  await _apply((
    width: boot.width,
    height: boot.height,
    dpr: boot.dpr,
    platform: boot.platform,
    textScale: current.textScale == null ? null : boot.textScale,
  ), clearPlatform: current.platform != null);

  _boot = _current = null;
  if (_stateFile.existsSync()) _stateFile.deleteSync();
});

/// Applies the view [next] makes of the one in effect, then remembers it.
Future<void> _change(_View Function(_View last) next) =>
    _afterPending(() async {
      final _View boot = _boot ??= _readView();
      final _View last =
          _current ??
          (
            width: boot.width,
            height: boot.height,
            dpr: boot.dpr,
            platform: null,
            textScale: null,
          );
      final _View view = next(last);

      // 1. Size and platform first, remembered at once: a reset then finds
      //    them also when the text scale step below fails.
      final _View sized = (
        width: view.width,
        height: view.height,
        dpr: view.dpr,
        platform: view.platform,
        textScale: last.textScale,
      );
      await _apply(sized);
      _remember(boot, sized);

      // 2. A new text scale.
      final double? textScale = view.textScale;
      if (textScale == null || textScale == last.textScale) return;

      await _applyTextScale(textScale);
      await awaitFrameOrTimeout(timeout: const Duration(seconds: 2));
      _remember(boot, view);
    });

void _remember(_View boot, _View view) {
  _current = view;
  _stateFile.writeAsStringSync(
    jsonEncode(<String, Object?>{'boot': _toJson(boot), 'view': _toJson(view)}),
  );
}

Future<void> _afterPending(Future<void> Function() change) {
  final Future<void>? before = _pending;
  final Future<void> run = before == null
      ? change()
      : before.then((_) => change());

  // The caller holds [run] and its error; the queue only needs the end.
  late final Future<void> settled;
  void settle([Object? _]) {
    if (identical(_pending, settled)) _pending = null;
  }

  settled = run.then(settle, onError: settle);
  _pending = settled;

  return run;
}

Future<void> _restore() async {
  final File file = _stateFile;
  if (!file.existsSync()) return;

  final Map<String, dynamic> saved =
      jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  _boot = _fromJson(saved['boot'] as Map<String, dynamic>);
  final _View view = _current = _fromJson(
    saved['view'] as Map<String, dynamic>,
  );
  debugDefaultTargetPlatformOverride =
      view.platform ?? debugDefaultTargetPlatformOverride;

  await _apply(view);
}

/// Puts [view] into effect. A null platform leaves the override as it is,
/// unless [clearPlatform] says that null is what to go back to.
Future<void> _apply(_View view, {bool clearPlatform = false}) async {
  final Size physical = Size(view.width * view.dpr, view.height * view.dpr);

  // 1. Only `dart:ui` itself can set the metrics, hence the evaluate. On a
  //    timer, because an evaluate can land in the middle of a build, where the
  //    metrics callback would mark widgets dirty.
  final String size = 'Size(${physical.width}, ${physical.height})';
  await (debugTesterEvaluate ?? _evaluate)(
    'Timer.run(() => PlatformDispatcher.instance._updateWindowMetrics('
    'PlatformDispatcher.instance.implicitView!.viewId, '
    '_ViewConfiguration(devicePixelRatio: ${view.dpr}, size: $size, '
    'viewConstraints: ViewConstraints.tight($size))))',
  );

  // 2. The evaluate only queued the change, so read it back.
  for (int polls = 0; !_viewIs(physical, view.dpr); polls++) {
    if (polls == _metricsPolls) {
      throw StateError(
        'the view did not take the size ${view.width}x${view.height} @ '
        '${view.dpr}x; tapir:exceptions may say why',
      );
    }
    await Future<void>.delayed(_metricsPoll);
  }

  // 3. What `ext.flutter.platformOverride` does.
  if ((view.platform != null || clearPlatform) &&
      debugDefaultTargetPlatformOverride != view.platform) {
    debugDefaultTargetPlatformOverride = view.platform;
    await WidgetsBinding.instance.reassembleApplication();
  }

  // 4. The text scale, when one was asked for.
  if (view.textScale case final double textScale) {
    await _applyTextScale(textScale);
  }

  // 5. The caller's next screenshot must show the result.
  await awaitFrameOrTimeout(timeout: const Duration(seconds: 2));
}

/// Hands the engine the user settings again, with [textScale] in them.
Future<void> _applyTextScale(double textScale) async {
  final PlatformDispatcher dispatcher =
      WidgetsBinding.instance.platformDispatcher;

  // 1. The call replaces every setting, so the others go back as they are.
  final String settings = jsonEncode(<String, Object?>{
    'textScaleFactor': textScale,
    'alwaysUse24HourFormat': dispatcher.alwaysUse24HourFormat,
    'platformBrightness': dispatcher.platformBrightness.name,
    'nativeSpellCheckServiceDefined': dispatcher.nativeSpellCheckServiceDefined,
    'supportsShowingSystemContextMenu':
        dispatcher.supportsShowingSystemContextMenu,
    'systemFontFamily': dispatcher.systemFontFamily,
  });
  // A JSON string is a Dart string literal too, once `$` cannot interpolate.
  final String literal = jsonEncode(settings).replaceAll(r'$', r'\$');
  await (debugTesterEvaluate ?? _evaluate)(
    'Timer.run(() => PlatformDispatcher.instance._updateUserSettingsData('
    '$literal))',
  );

  // 2. Queued like the size, so read it back.
  for (int polls = 0; dispatcher.textScaleFactor != textScale; polls++) {
    if (polls == _metricsPolls) {
      throw StateError(
        'the app did not take the text scale $textScale; tapir:exceptions may '
        'say why',
      );
    }
    await Future<void>.delayed(_metricsPoll);
  }
}

FlutterView get _flutterView =>
    WidgetsBinding.instance.platformDispatcher.implicitView!;

bool _viewIs(Size physical, double dpr) =>
    _flutterView.physicalSize == physical &&
    _flutterView.devicePixelRatio == dpr;

_View _readView() {
  final FlutterView view = _flutterView;

  return (
    width: view.physicalSize.width / view.devicePixelRatio,
    height: view.physicalSize.height / view.devicePixelRatio,
    dpr: view.devicePixelRatio,
    platform: debugDefaultTargetPlatformOverride,
    textScale: WidgetsBinding.instance.platformDispatcher.textScaleFactor,
  );
}

Map<String, Object?> _toJson(_View view) => <String, Object?>{
  'width': view.width,
  'height': view.height,
  'dpr': view.dpr,
  'platform': view.platform?.name,
  'textScale': view.textScale,
};

_View _fromJson(Map<String, dynamic> json) => (
  width: (json['width'] as num).toDouble(),
  height: (json['height'] as num).toDouble(),
  dpr: (json['dpr'] as num).toDouble(),
  platform: TargetPlatform.values.asNameMap()[json['platform']],
  textScale: (json['textScale'] as num?)?.toDouble(),
);

Future<void> _evaluate(String expression) async {
  final developer.ServiceProtocolInfo info = await developer.Service.getInfo();
  final Uri? uri = info.serverWebSocketUri;
  final String? isolateId = developer.Service.getIsolateId(Isolate.current);
  if (uri == null || isolateId == null) {
    throw StateError('this app runs without a VM Service');
  }

  await evaluateInDartUi(
    serviceUri: uri,
    isolateId: isolateId,
    expression: expression,
  );
}

/// Evaluates [expression] inside the `dart:ui` library of [isolateId], where
/// private names resolve.
///
/// Throws [StateError] with the VM Service's own message when it answers an
/// error, such as a Flutter that renamed what [expression] calls. No message
/// ever holds [serviceUri], whose path is the authentication code. The
/// connection and each answer may take [timeout].
@visibleForTesting
Future<void> evaluateInDartUi({
  required Uri serviceUri,
  required String isolateId,
  required String expression,
  Duration timeout = _rpcTimeout,
}) async {
  // 1. A client of its own: an app's HttpOverrides (a logger, a proxy) would
  //    otherwise see the URI.
  final HttpClient client = HttpOverrides.runWithHttpOverrides(
    HttpClient.new,
    _PlainHttp(),
  )..findProxy = (Uri _) => 'DIRECT';
  final WebSocket socket;
  try {
    socket = await WebSocket.connect(
      '$serviceUri',
      customClient: client,
    ).timeout(timeout);
  } on Exception catch (error) {
    client.close(force: true);
    throw StateError(
      'the app could not reach its own VM Service (${error.runtimeType})',
    );
  }

  try {
    final Stream<Map<String, dynamic>> answers = socket
        .map(
          (Object? message) =>
              jsonDecode(message! as String) as Map<String, dynamic>,
        )
        .asBroadcastStream();
    Future<Map<String, dynamic>> call(
      String method,
      Map<String, String> params,
    ) async {
      final Future<Map<String, dynamic>> answer = answers.firstWhere(
        (Map<String, dynamic> message) => message['id'] == method,
        orElse: () => throw StateError('the VM Service hung up'),
      );
      socket.add(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': method,
          'method': method,
          'params': params,
        }),
      );

      return _resultOf(await answer.timeout(timeout));
    }

    // 2. `evaluate` wants the service's id of the library.
    final Map<String, dynamic> isolate = await call(
      'getIsolate',
      <String, String>{'isolateId': isolateId},
    );
    final Map<String, dynamic> library = (isolate['libraries'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .firstWhere(
          (Map<String, dynamic> library) => library['uri'] == 'dart:ui',
        );

    await call('evaluate', <String, String>{
      'isolateId': isolateId,
      'targetId': library['id'] as String,
      'expression': expression,
    });
  } finally {
    await socket.close();
    client.close(force: true);
  }
}

/// The result of a JSON-RPC [answer], or a [StateError] when it is an error,
/// be it of the protocol, of the evaluated code or of an isolate that is gone.
Map<String, dynamic> _resultOf(Map<String, dynamic> answer) {
  if (answer['error'] case final Map<String, dynamic> error) {
    final Object? data = error['data'];
    final Object? details = data is Map<String, dynamic>
        ? data['details']
        : null;
    throw StateError('${error['message']}: ${details ?? error['code']}');
  }

  final Map<String, dynamic> result = answer['result'] as Map<String, dynamic>;
  return switch (result['type']) {
    '@Error' || 'Error' => throw StateError('${result['message']}'),
    'Sentinel' => throw StateError('${result['valueAsString']}'),
    _ => result,
  };
}

/// The SDK's own client, whatever `HttpOverrides.global` says.
final class _PlainHttp extends HttpOverrides {}

/// Forgets what a hot restart would, and leaves the file behind.
@visibleForTesting
void resetTesterViewForTesting() {
  _boot = _current = null;
  _pending = null;
}
