import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';

import '../extensions/ext_find.dart' show visitActiveElements;

/// How long an `until` wait lasts when `untilTimeoutMs` is not given.
const int _kDefaultUntilTimeoutMs = 3000;

/// Poll cadence of an `until` wait.
const int _kUntilPollIntervalMs = 100;

/// The `until` text of one acting verb: whether it was on screen before the
/// action, and the wait for it afterwards.
///
/// Only the active route(s) count, as [visitActiveElements] walks them: a
/// [Text] on a covered route or under an [Offstage] is not what the action
/// brought up. `ext.tapir.wait_for` searches the whole tree instead.
final class UntilText {
  UntilText._(this._text, this._timeoutMs)
    : _alreadyPresent = _isOnActiveRoute(_text);

  final String _text;
  final int _timeoutMs;
  final bool _alreadyPresent;

  /// Reads the text before the action, or answers null when [params] carry no
  /// `until` (an empty one counts as none). Call it before anything is
  /// dispatched: afterwards the reading says nothing.
  static UntilText? beforeAction(Map<String, String> params) {
    final String? text = params['until'];
    if (text == null || text.isEmpty) return null;

    return UntilText._(
      text,
      int.tryParse(params['untilTimeoutMs'] ?? '') ?? _kDefaultUntilTimeoutMs,
    );
  }

  /// Waits for the text and answers the two keys the response carries.
  ///
  /// Never throws: the action has run, so an error here would invite the
  /// caller to repeat it. A tree that could not be read is logged and counts
  /// as a miss.
  Future<Map<String, dynamic>> afterAction() async {
    bool matched = false;
    try {
      final Map<String, dynamic> result = await pollCondition(
        () => _isOnActiveRoute(_text),
        timeoutMs: _timeoutMs,
        pollIntervalMs: _kUntilPollIntervalMs,
      );
      // The loop does not look again once the time is up, and the snapshot
      // built next would show a text this answer calls missing.
      matched = result['matched'] == true || _isOnActiveRoute(_text);
    } catch (e, stackTrace) {
      developer.log(
        '[tapir] until "$_text": the tree could not be read: $e\n$stackTrace',
        name: 'tapir',
      );
    }

    return <String, dynamic>{
      'untilMatched': matched,
      'alreadyPresent': _alreadyPresent,
    };
  }
}

bool _isOnActiveRoute(String text) {
  bool found = false;
  visitActiveElements((Element element) {
    found = found || isTextWidget(element, text);

    return !found;
  });

  return found;
}

/// Whether [element] is a [Text] whose data is exactly [text].
bool isTextWidget(Element element, String text) {
  final Widget widget = element.widget;

  return widget is Text && widget.data == text;
}

/// Polls [condition] every [pollIntervalMs] (at least 100, so the isolate is
/// not starved) until it holds or [timeoutMs] is used up.
///
/// Answers `{matched: true, elapsedMs: N}` or
/// `{matched: false, reason: 'timeout'}`. `elapsedMs` counts polls rather than
/// wall-clock time, which keeps it the same under a fake clock. A [timeoutMs]
/// of 0 is a timeout without a look. No frame is awaited: the tree can be read
/// between frames, and the delay lets pending rebuilds run.
Future<Map<String, dynamic>> pollCondition(
  bool Function() condition, {
  required int timeoutMs,
  required int pollIntervalMs,
}) async {
  assert(
    pollIntervalMs >= 100,
    'poll interval must be >= 100ms (CPU constraint)',
  );

  for (int elapsedMs = 0; elapsedMs < timeoutMs; elapsedMs += pollIntervalMs) {
    if (condition()) {
      return <String, dynamic>{'matched': true, 'elapsedMs': elapsedMs};
    }
    await Future<void>.delayed(Duration(milliseconds: pollIntervalMs));
  }

  return <String, dynamic>{'matched': false, 'reason': 'timeout'};
}
