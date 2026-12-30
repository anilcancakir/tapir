/// Reads a `getCpuSamples` answer as busy blocks and owners: which code kept
/// the UI isolate busy, when, and for how long. Pure, so a saved profile reads
/// the same as a live one.
library;

/// A gap between samples longer than this ends a busy block.
const int kCpuBlockGapMicros = 3000;

/// Packages listed under owners; the rest are counted in `packagesOmitted`.
const int _kPackageLimit = 8;

/// Functions listed per package, and frames listed per block.
const int _kFunctionLimit = 5;

const String _kFramework = 'framework';
const String _kNative = 'engine or native';

/// What the VM's own functions that answer a tool's request start with. Other
/// `dart::Service::` functions, such as posting an event, serve the app.
const List<String> _kToolRequests = <String>[
  'dart::Service::InvokeMethod',
  'dart::Service::HandleIsolateMessage',
];

/// The version or commit a pub cache directory carries after its name.
final RegExp _kCacheSuffix = RegExp(r'-(\d+\.\d+\.\d+.*|[0-9a-f]{40})$');

/// Analyses [profile], a raw `getCpuSamples` answer.
///
/// A block is a run of samples with no gap over [kCpuBlockGapMicros], reported
/// when it is longer than [budgetMs]; the [limit] longest are listed, and all
/// of them are counted. A sample belongs to its innermost package frame: not
/// the Flutter framework, `dart:*` or native code. [packageNameOf] names a
/// package directory (its pubspec); without one the directory's name stands.
///
/// Samples of the VM service answering a tool are left out: it runs on the UI
/// isolate, and one `getCpuSamples` answer holds it for over a second, which
/// would lead the list of blocks though the app did nothing. `busyPct` is over
/// the window less that time, and never above 100.
///
/// Returns `{samplePeriodUs, windowMs, samples, busyPct, budgetMs, blockCount,
/// blockSumMs, worstBlockMs, blocks, owners}`, with `vmServiceMs` (the time
/// left out), `packagesOmitted` and `warnings` (from the profile's
/// `tapirWarnings`) only when there are any.
///
/// Throws [FormatException] when [profile] is not a `getCpuSamples` answer, or
/// holds no sample with a stack: a table of zeros would read as fast.
Map<String, Object?> analyseCpuProfile(
  Map<String, Object?> profile, {
  required double budgetMs,
  required int limit,
  String? Function(String directory)? packageNameOf,
}) {
  final Object? period = profile['samplePeriod'];
  final Object? functions = profile['functions'];
  final Object? raw = profile['samples'];
  if (profile['type'] != 'CpuSamples' ||
      period is! int ||
      functions is! List<Object?> ||
      raw is! List<Object?>) {
    throw const FormatException('This is not a getCpuSamples answer.');
  }

  // 1. Samples arrive unordered, and one without a stack says nothing.
  final _Frames frames = _Frames(functions, packageNameOf);
  final List<_Sample> sampled = <_Sample>[
    for (final Object? entry in raw)
      if (entry
          case {'timestamp': final int at, 'stack': final List<Object?> stack}
          when stack.isNotEmpty)
        _Sample(at, stack.cast<int>()),
  ];
  final List<_Sample> samples =
      sampled.where((_Sample s) => !_answersTool(s, frames)).toList()
        ..sort((_Sample a, _Sample b) => a.at.compareTo(b.at));
  if (samples.isEmpty) {
    throw const FormatException(
      'No CPU samples: the profiler is off, the buffer is empty, the isolate '
      'ran nothing in the window, or the target (a web session) has no '
      'sampling profiler.',
    );
  }

  final int answering = sampled.length - samples.length;
  final int busyMicros = samples.length * period;
  final int origin = switch (profile['timeOriginMicros']) {
    final int value => value,
    _ => samples.first.at,
  };
  final int span = samples.last.at - samples.first.at + period;
  final int window = switch (profile['timeExtentMicros']) {
    final int value when value > 0 => value,
    _ => span,
  };
  final int measured = window - answering * period;

  // 2. Cut the run of samples into blocks.
  final List<List<_Sample>> runs = <List<_Sample>>[];
  for (final _Sample sample in samples) {
    if (runs.isEmpty || sample.at - runs.last.last.at > kCpuBlockGapMicros) {
      runs.add(<_Sample>[]);
    }
    runs.last.add(sample);
  }
  final List<List<_Sample>> blocks =
      runs.where((List<_Sample> r) => _length(r) > budgetMs * 1000).toList()
        ..sort((a, b) => _length(b).compareTo(_length(a)));

  // 3. Owners over every sample, not only the ones inside a block.
  final Map<String, int> owned = <String, int>{};
  final Map<String, Map<String, int>> inclusive = <String, Map<String, int>>{};
  for (final _Sample sample in samples) {
    String? owner;
    bool dart = false;
    final Set<(String, String)> seen = <(String, String)>{};
    for (final int index in sample.stack) {
      final _Frame frame = frames[index];
      dart = dart || frame.isDart;
      final String? package = frame.package;
      if (package == null) continue;
      owner ??= package;
      seen.add((package, frame.function));
    }
    _count(owned, owner ?? (dart ? _kFramework : _kNative));
    for (final (String package, String function) in seen) {
      _count(inclusive.putIfAbsent(package, () => <String, int>{}), function);
    }
  }

  double ms(int micros) => _round(micros / 1000);
  double pct(int part, int whole) => _round(part * 100 / whole);

  final List<String> packages = <String>{...inclusive.keys}.toList()
    ..sort((String a, String b) {
      final int byOwner = (owned[b] ?? 0).compareTo(owned[a] ?? 0);
      if (byOwner != 0) return byOwner;
      final int byTop = _top(inclusive[b]!).compareTo(_top(inclusive[a]!));
      return byTop != 0 ? byTop : a.compareTo(b);
    });
  final List<String> listed = <String>[
    ...packages.take(_kPackageLimit),
    if (owned.containsKey(_kFramework)) _kFramework,
    if (owned.containsKey(_kNative)) _kNative,
  ]..sort((String a, String b) => (owned[b] ?? 0).compareTo(owned[a] ?? 0));

  final Object? warnings = profile['tapirWarnings'];

  return <String, Object?>{
    'samplePeriodUs': period,
    'windowMs': ms(window),
    'samples': samples.length,
    'busyPct': switch (busyMicros) {
      0 => 0.0,
      _ when busyMicros < measured => pct(busyMicros, measured),
      _ => 100.0,
    },
    'budgetMs': budgetMs,
    'blockCount': blocks.length,
    'blockSumMs': ms(
      blocks.fold<int>(0, (int sum, List<_Sample> b) => sum + _length(b)),
    ),
    'worstBlockMs': blocks.isEmpty ? 0.0 : ms(_length(blocks.first)),
    'blocks': <Object?>[
      for (final List<_Sample> block in blocks.take(limit))
        <String, Object?>{
          'startMs': ms(block.first.at - origin),
          'lengthMs': ms(_length(block)),
          'frames': _blockFrames(block, frames),
        },
    ],
    'owners': <Object?>[
      for (final String name in listed)
        <String, Object?>{
          'package': name,
          'ms': ms((owned[name] ?? 0) * period),
          'pct': pct(owned[name] ?? 0, samples.length),
          'functions': <Object?>[
            for (final MapEntry<String, int> e in _ranked(inclusive[name]))
              <String, Object?>{
                'function': e.key,
                'ms': ms(e.value * period),
                'pct': pct(e.value, samples.length),
              },
          ],
        },
    ],
    if (answering > 0) 'vmServiceMs': ms(answering * period),
    if (packages.length > _kPackageLimit)
      'packagesOmitted': packages.length - _kPackageLimit,
    if (warnings is List<Object?> && warnings.isNotEmpty) 'warnings': warnings,
  };
}

/// Whether [sample] is the VM service at work for a tool, with no package frame
/// on top of it. The VM can run a request from an interrupt check, so the app
/// frames under the service are what it interrupted, not what called it.
bool _answersTool(_Sample sample, _Frames frames) {
  for (final int index in sample.stack) {
    final _Frame frame = frames[index];
    if (frame.package != null) return false;
    if (!frame.isDart && _kToolRequests.any(frame.function.startsWith)) {
      return true;
    }
  }

  return false;
}

/// The package frames under most samples of [block]; on a tie the inner one
/// first, which is closer to the work than a wrapper around the whole stack.
List<Object?> _blockFrames(List<_Sample> block, _Frames frames) {
  final Map<(String, String), int> counts = <(String, String), int>{};
  final Map<(String, String), int> depths = <(String, String), int>{};
  for (final _Sample sample in block) {
    final Set<(String, String)> seen = <(String, String)>{};
    for (int depth = 0; depth < sample.stack.length; depth++) {
      final _Frame frame = frames[sample.stack[depth]];
      final String? package = frame.package;
      if (package == null) continue;
      final (String, String) key = (package, frame.function);
      if (depth < (depths[key] ?? depth + 1)) depths[key] = depth;
      if (seen.add(key)) counts[key] = (counts[key] ?? 0) + 1;
    }
  }
  final List<(String, String)> keys = counts.keys.toList()
    ..sort((a, b) {
      final int byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : depths[a]!.compareTo(depths[b]!);
    });
  return <Object?>[
    for (final (String, String) key in keys.take(_kFunctionLimit))
      <String, Object?>{
        'package': key.$1,
        'function': key.$2,
        'pct': _round(counts[key]! * 100 / block.length),
      },
  ];
}

int _length(List<_Sample> run) => run.last.at - run.first.at;

void _count(Map<String, int> counts, String key) =>
    counts[key] = (counts[key] ?? 0) + 1;

/// The [_kFunctionLimit] highest entries, none for a bucket with no functions.
Iterable<MapEntry<String, int>> _ranked(Map<String, int>? counts) =>
    (<MapEntry<String, int>>[
      ...?counts?.entries,
    ]..sort((a, b) => b.value.compareTo(a.value))).take(_kFunctionLimit);

int _top(Map<String, int> counts) =>
    counts.values.fold<int>(0, (int top, int n) => n > top ? n : top);

double _round(double value) => (value * 10).roundToDouble() / 10;

final class _Sample {
  const _Sample(this.at, this.stack);

  /// On the VM timeline clock, in microseconds.
  final int at;

  /// Indexes into the function table, innermost first.
  final List<int> stack;
}

final class _Frame {
  const _Frame(this.function, this.package, {required this.isDart});

  final String function;

  /// Null for the framework, the SDK, native code and files outside a `lib/`.
  final String? package;

  final bool isDart;
}

/// The function table, read entry by entry as samples name them: a profile
/// lists tens of thousands of functions and samples a fraction of them.
final class _Frames {
  _Frames(this._table, this._nameOf);

  final List<Object?> _table;
  final String? Function(String directory)? _nameOf;
  final Map<int, _Frame> _frames = <int, _Frame>{};
  final Map<String, String> _directories = <String, String>{};

  _Frame operator [](int index) => _frames[index] ??= _read(index);

  _Frame _read(int index) {
    final Map<String, Object?> entry = _table[index]! as Map<String, Object?>;
    final Object? url = entry['resolvedUrl'];
    final bool isDart = entry['kind'] == 'Dart';
    final String? package = isDart && url is String ? _packageOf(url) : null;

    return _Frame(
      _qualifiedName(entry['function']),
      package == 'flutter' ? null : package,
      isDart: isDart,
    );
  }

  String? _packageOf(String url) {
    if (url.startsWith('package:')) {
      return url.substring('package:'.length).split('/').first;
    }
    if (!url.startsWith('file:')) return null;
    final int lib = url.lastIndexOf('/lib/');
    if (lib < 0) return null;
    final String root = url.substring(0, lib);

    return _directories[root] ??= _directoryName(Uri.parse(root));
  }

  String _directoryName(Uri directory) =>
      _nameOf?.call(directory.toFilePath()) ??
      directory.pathSegments.last.replaceFirst(_kCacheSuffix, '');
}

/// `Class.method`, or `Class.method.<anonymous closure>`: a function's owner
/// is a function, a class or a library, and only the first two name it.
///
/// A tear-off is a function of the same name owned by the function, so it keeps
/// one name. A mixin application (`_Base&Mixin`) holds the members of its last
/// mixin, and the whole chain would push the method out of a table column.
String _qualifiedName(Object? function) {
  if (function is! Map<String, Object?>) return '?';
  String name = '${function['name']}';
  String innermost = name;
  Object? owner = function['owner'];
  while (owner is Map<String, Object?> &&
      (owner['type'] == '@Function' || owner['type'] == '@Class')) {
    final String ownerName = '${owner['name']}';
    if (owner['type'] == '@Class') {
      name = '${ownerName.split('&').last}.$name';
    } else if (ownerName != innermost) {
      name = '$ownerName.$name';
    }
    innermost = ownerName;
    owner = owner['owner'] ?? owner['library'];
  }

  return name;
}
