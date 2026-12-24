import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;

const String _coreAudio =
    '/System/Library/Frameworks/CoreAudio.framework/CoreAudio';

/// `kAudioHardwarePropertyProcessIsAudible`, the four characters `pmut`.
const int _processIsAudible = 0x706D7574;

/// `kAudioObjectPropertyScopeGlobal`, the four characters `glob`.
const int _scopeGlobal = 0x676C6F62;

/// `kAudioObjectPropertyElementMain`.
const int _elementMain = 0;

/// `kAudioObjectSystemObject`.
const int _systemObject = 1;

typedef _SetNative = Int32 Function(
  Uint32,
  Pointer<Uint32>,
  Uint32,
  Pointer<Void>,
  Uint32,
  Pointer<Uint32>,
);
typedef _Set = int Function(
  int,
  Pointer<Uint32>,
  int,
  Pointer<Void>,
  int,
  Pointer<Uint32>,
);
typedef _GetNative = Int32 Function(
  Uint32,
  Pointer<Uint32>,
  Uint32,
  Pointer<Void>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _Get = int Function(
  int,
  Pointer<Uint32>,
  int,
  Pointer<Void>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);

/// Replaces the process environment [muteProcessIfAsked] reads, for a test;
/// null restores it.
@visibleForTesting
Map<String, String>? debugMuteEnvironment;

/// On macOS, stops Core Audio from playing this process when `dowel start`
/// put `DOWEL_MUTED=1` in its environment; any other value, or none, leaves
/// the sound on. Only this process is touched, never the output device.
///
/// A library that cannot be loaded or a non-zero `OSStatus` is logged once
/// and the app goes on with its sound.
void muteProcessIfAsked({
  @visibleForTesting String coreAudioPath = _coreAudio,
}) {
  final Map<String, String> environment =
      debugMuteEnvironment ?? Platform.environment;
  if (!Platform.isMacOS || environment['DOWEL_MUTED'] != '1') return;

  try {
    final int status = setProcessAudible(
      audible: false,
      coreAudioPath: coreAudioPath,
    );
    if (status != 0) _logFailure('OSStatus $status');
  } on ArgumentError catch (error) {
    _logFailure('$error');
  }
}

void _logFailure(String reason) => developer.log(
  '[tapir] DOWEL_MUTED=1 but the app could not be muted: $reason',
  name: 'tapir',
);

/// Sets whether Core Audio plays this process and returns the `OSStatus`,
/// 0 on success. Throws [ArgumentError] when [coreAudioPath] or a symbol
/// cannot be loaded.
@visibleForTesting
int setProcessAudible({
  required bool audible,
  String coreAudioPath = _coreAudio,
}) {
  final _Set set = DynamicLibrary.open(coreAudioPath)
      .lookupFunction<_SetNative, _Set>('AudioObjectSetPropertyData');

  return _withProperty((Pointer<Uint32> address, Pointer<Uint32> value) {
    value.value = audible ? 1 : 0;

    return set(_systemObject, address, 0, nullptr, sizeOf<Uint32>(), value);
  });
}

/// 1 when Core Audio plays this process, 0 when it is muted.
@visibleForTesting
int readProcessAudible() {
  final _Get get = DynamicLibrary.open(_coreAudio)
      .lookupFunction<_GetNative, _Get>('AudioObjectGetPropertyData');

  return _withProperty((Pointer<Uint32> address, Pointer<Uint32> value) {
    final Pointer<Uint32> size = value + 1;
    size.value = sizeOf<Uint32>();
    final int status = get(_systemObject, address, 0, nullptr, size, value);
    if (status != 0) {
      throw StateError('AudioObjectGetPropertyData: OSStatus $status');
    }

    return value.value;
  });
}

/// Runs [body] with the property's `AudioObjectPropertyAddress` and two free
/// `UInt32` after it, in one block that is freed when [body] returns or
/// throws.
int _withProperty(
  int Function(Pointer<Uint32> address, Pointer<Uint32> value) body,
) {
  final DynamicLibrary process = DynamicLibrary.process();
  final Pointer<Uint32> block = process
      .lookupFunction<
        Pointer<Uint32> Function(Size),
        Pointer<Uint32> Function(int)
      >('malloc')(5 * sizeOf<Uint32>());
  final void Function(Pointer<Uint32>) free = process
      .lookupFunction<
        Void Function(Pointer<Uint32>),
        void Function(Pointer<Uint32>)
      >('free');

  try {
    block[0] = _processIsAudible;
    block[1] = _scopeGlobal;
    block[2] = _elementMain;

    return body(block, block + 3);
  } finally {
    free(block);
  }
}
