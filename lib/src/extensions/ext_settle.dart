import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../utils/error_envelope.dart';
import '../utils/tapir_register.dart';
import '../utils/tapir_response.dart';

/// How long the frame signals have to stay quiet. Below the 500 ms cursor
/// blink, so a blinking caret leaves room for a whole window.
const int _kQuietMs = 300;

/// How often the frame signals are sampled.
const int _kPollIntervalMs = 100;

/// How long the wait lasts when `timeoutMs` is not given.
const int _kDefaultTimeoutMs = 3000;

/// Registers the `ext.tapir.settle` VM Service extension.
///
/// Called once from `registerAllTapirExtensions`.
void registerSettleExtension() {
  registerTapirExtension('ext.tapir.settle', tapirSettleHandler);
}

/// Handler for `ext.tapir.settle`: waits until no frame is scheduled and no
/// transient callback runs for 300 ms, or until `timeoutMs` is used up.
///
/// Params: `timeoutMs` (optional, default 3000; a value that is not an integer
/// takes the default, as `wait_for` does).
///
/// Response: `{settled, elapsedMs, networkObserved: false, reason?}`, where
/// `reason` is `frames disabled` or `animation still running`.
///
/// `networkObserved` is always false: only frames are watched, so a request in
/// flight or a timer can still change a settled screen.
///
/// On iOS a focused text field animates its caret, and so schedules frames, for
/// as long as it has focus: a single transient callback beside such a caret
/// counts as quiet, two or more are a running animation.
///
/// `framesEnabled` is read before the frame signals, on every sample, because a
/// hidden app schedules nothing and would look quiet. The extension keeps the
/// frame wake (`ensureFrames: true`): a hidden app that tapir can wake then
/// answers for a screen that is really drawing, and one it cannot wake (web,
/// a `detached` app, `TAPIR_FORCE_FRAMES=false`) still answers
/// `frames disabled`, since the wake counts only when a frame ran.
///
/// The signals are sampled every 100 ms, so a rebuild that starts and ends
/// between two samples is not seen. A quiet sample never times out: a window
/// open at the deadline finishes, at most 300 ms late, so
/// `animation still running` is never said of a quiet screen.
Future<developer.ServiceExtensionResponse> tapirSettleHandler(
  String method,
  Map<String, String> params,
) async {
  try {
    final int timeoutMs =
        int.tryParse(params['timeoutMs'] ?? '') ?? _kDefaultTimeoutMs;
    final SchedulerBinding scheduler = SchedulerBinding.instance;
    int elapsedMs = 0;
    int? quietSinceMs;

    while (true) {
      // 1. A hidden app schedules nothing, so this comes before the signals.
      if (!scheduler.framesEnabled) {
        return _answer(elapsedMs, reason: 'frames disabled');
      }

      // 2. Any sample that is not quiet starts the window again from zero.
      if (_isQuiet(scheduler)) {
        quietSinceMs ??= elapsedMs;
        if (elapsedMs - quietSinceMs >= _kQuietMs) return _answer(elapsedMs);
      } else {
        quietSinceMs = null;
        if (elapsedMs >= timeoutMs) {
          return _answer(elapsedMs, reason: 'animation still running');
        }
      }

      // 3. Never `endOfFrame`: it schedules the frame this waits to see stop.
      await Future<void>.delayed(
        const Duration(milliseconds: _kPollIntervalMs),
      );
      elapsedMs += _kPollIntervalMs;
    }
  } catch (e, stackTrace) {
    developer.log(
      '[tapir] ext.tapir.settle error: $e\n$stackTrace',
      name: 'tapir',
    );
    return tapirError(e.toString(), TapirErrorEnvelope.unexpected());
  }
}

/// The response after [elapsedMs] of waiting; settled when [reason] is null.
developer.ServiceExtensionResponse _answer(int elapsedMs, {String? reason}) =>
    tapirResult(<String, dynamic>{
      'settled': reason == null,
      'elapsedMs': elapsedMs,
      'networkObserved': false,
      'reason': ?reason,
    });

bool _isQuiet(SchedulerBinding scheduler) =>
    switch (scheduler.transientCallbackCount) {
      0 => !scheduler.hasScheduledFrame,
      1 => _isCaretTicking(),
      _ => false,
    };

/// Whether primary focus is in a field whose caret fades in and out, which
/// keeps one ticker running.
bool _isCaretTicking() {
  final EditableTextState? field = FocusManager.instance.primaryFocus?.context
      ?.findAncestorStateOfType<EditableTextState>();
  if (field == null) return false;

  return field.widget.cursorOpacityAnimates &&
      field.widget.showCursor &&
      field.textEditingValue.selection.isCollapsed;
}
