import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/perf/cpu_profile.dart';

/// Builds a `getCpuSamples` answer: functions are named once, and a sample's
/// stack lists them innermost first.
final class _Samples {
  static const int periodMicros = 1000;
  static const int originMicros = 1000000;

  final List<Map<String, Object?>> _functions = <Map<String, Object?>>[];
  final List<Map<String, Object?>> _samples = <Map<String, Object?>>[];

  /// A Dart function at [url]; [owners] is outermost last, each
  /// `('@Class' | '@Function' | '@Library', name)`. Returns its index.
  int dart(
    String name,
    String url, {
    List<(String, String)> owners = const [],
  }) {
    Map<String, Object?>? owner;
    for (final (String type, String ownerName) in owners.reversed) {
      owner = <String, Object?>{
        'type': type,
        'name': ownerName,
        'owner': ?owner,
      };
    }
    _functions.add(<String, Object?>{
      'kind': 'Dart',
      'resolvedUrl': url,
      'function': <String, Object?>{
        'type': '@Function',
        'name': name,
        'owner': ?owner,
      },
    });
    return _functions.length - 1;
  }

  int native(String name) {
    _functions.add(<String, Object?>{
      'kind': 'Native',
      'resolvedUrl': '',
      'function': <String, Object?>{'type': 'NativeFunction', 'name': name},
    });
    return _functions.length - 1;
  }

  /// One sample [atMs] after the origin.
  void sample(num atMs, List<int> stack, {String userTag = 'Default'}) {
    _samples.add(<String, Object?>{
      'timestamp': originMicros + (atMs * 1000).round(),
      'userTag': userTag,
      'stack': stack,
    });
  }

  /// A busy run: one sample per period from [fromMs] for [lengthMs].
  void busy(int fromMs, int lengthMs, List<int> stack) {
    for (int ms = fromMs; ms <= fromMs + lengthMs; ms++) {
      sample(ms, stack);
    }
  }

  Map<String, Object?> build({int? extentMicros}) => <String, Object?>{
    'type': 'CpuSamples',
    'samplePeriod': periodMicros,
    'sampleCount': _samples.length,
    'timeOriginMicros': originMicros,
    'timeExtentMicros': extentMicros ?? _lastMicros - originMicros,
    'functions': _functions,
    'samples': _samples,
  };

  int get _lastMicros => _samples.fold<int>(
    originMicros,
    (int last, Map<String, Object?> s) =>
        (s['timestamp']! as int) > last ? s['timestamp']! as int : last,
  );
}

const String _widgets =
    'file:///sdk/flutter/packages/flutter/lib/src/widgets/framework.dart';
const String _dartAsync =
    'org-dartlang-sdk:///flutter/third_party/dart/sdk/lib/async/zone.dart';
const String _store =
    'file:///home/u/.pub-cache/hosted/pub.dev/store-3.9.3/lib/src/db.dart';
const String _app = 'file:///home/u/projects/shop/lib/app/cart.dart';

Map<String, Object?> _analyse(
  Map<String, Object?> profile, {
  double budgetMs = 16.7,
  int limit = 10,
  String? Function(String directory)? packageNameOf,
}) => analyseCpuProfile(
  profile,
  budgetMs: budgetMs,
  limit: limit,
  packageNameOf: packageNameOf,
);

List<Map<String, Object?>> _list(Object? raw) =>
    (raw! as List<Object?>).cast<Map<String, Object?>>();

Map<String, Object?> _owner(Map<String, Object?> result, String package) =>
    _list(result['owners']).firstWhere((o) => o['package'] == package);

void main() {
  group('analyseCpuProfile() blocks', () {
    test('a gap over 3 ms ends a block; only blocks over budget count', () {
      final _Samples b = _Samples();
      final int f = b.dart('load', _app);
      b.busy(0, 20, <int>[f]); // 20 ms
      b.busy(30, 10, <int>[f]); // 10 ms, under budget
      b.busy(100, 40, <int>[f]); // 40 ms
      b.sample(143, <int>[f]); // a 3 ms gap stays inside the block
      b.sample(147, <int>[f]); // a 4 ms gap does not

      final Map<String, Object?> result = _analyse(b.build());

      expect(result['blockCount'], 2);
      expect(result['worstBlockMs'], 43.0);
      expect(result['blockSumMs'], 63.0);
      expect(
        _list(result['blocks']).map((x) => (x['startMs'], x['lengthMs'])),
        <(Object?, Object?)>[(100.0, 43.0), (0.0, 20.0)],
      );
    });

    test('lists at most limit blocks, longest first, and counts them all', () {
      final _Samples b = _Samples();
      final int f = b.dart('load', _app);
      b.busy(0, 20, <int>[f]);
      b.busy(100, 30, <int>[f]);
      b.busy(200, 25, <int>[f]);

      final Map<String, Object?> result = _analyse(b.build(), limit: 2);

      expect(result['blockCount'], 3);
      expect(result['blockSumMs'], 75.0);
      expect(_list(result['blocks']).map((x) => x['lengthMs']), <double>[
        30,
        25,
      ]);
    });

    test('the VM answering a tool is no block, and is told apart', () {
      final _Samples b = _Samples();
      final int json = b.native('dart::Script::PrintJSONImpl(...)');
      final int service = b.native('dart::Service::InvokeMethod(...)');
      final int event = b.native('dart::Service::HandleEvent(...)');
      final int log = b.dart('log', _app);
      b.busy(0, 1299, <int>[json, service]);
      b.busy(2000, 29, <int>[event, log]); // the app's own log call

      final Map<String, Object?> result = _analyse(
        b.build(extentMicros: 3000000),
      );

      expect(result['vmServiceMs'], 1300.0);
      expect(result['samples'], 30);
      // 30 ms of the 1,700 the window keeps once the service is left out.
      expect(result['busyPct'], 1.8);
      expect(_list(result['blocks']).map((x) => x['startMs']), <double>[2000]);
      expect(_owner(result, 'shop')['pct'], 100.0);
    });

    test('a message the service handles is a tool answered too, an event it '
        'posts is not', () {
      final _Samples b = _Samples();
      final int message = b.native('dart::Service::HandleIsolateMessage(...)');
      final int event = b.native('dart::Service::HandleEvent(...)');
      b.busy(0, 39, <int>[message]);
      b.busy(100, 29, <int>[event]);

      final Map<String, Object?> result = _analyse(b.build());

      expect(result['vmServiceMs'], 40.0);
      expect(result['samples'], 30);
      expect(_owner(result, 'engine or native')['pct'], 100.0);
    });

    test('a tool answered from an interrupt is left out with the app frames '
        'under it', () {
      final _Samples b = _Samples();
      final int json = b.native('dart::Script::PrintJSONImpl(...)');
      final int service = b.native('dart::Service::InvokeMethod(...)');
      final int load = b.dart('load', _app);
      b.busy(0, 9, <int>[load]);
      b.busy(10, 1299, <int>[json, service, load]);

      final Map<String, Object?> result = _analyse(b.build());

      expect(result['vmServiceMs'], 1300.0);
      expect(result['samples'], 10);
      expect(result['blockCount'], 0);
      expect(_owner(result, 'shop')['ms'], 10.0);
    });

    test('a profile without such samples does not mention them', () {
      final _Samples b = _Samples()..busy(0, 20, <int>[0]);
      b.dart('load', _app);

      expect(_analyse(b.build()), isNot(contains('vmServiceMs')));
    });

    test('unsorted samples are read in time order', () {
      final _Samples b = _Samples();
      final int f = b.dart('load', _app);
      for (int ms = 30; ms >= 0; ms--) {
        b.sample(ms, <int>[f]);
      }

      expect(_analyse(b.build())['worstBlockMs'], 30.0);
    });

    test('a block names the package frames under most of its samples, the '
        'inner one first on a tie', () {
      final _Samples b = _Samples();
      final int outer = b.dart('onTick', _app);
      final int inner = b.dart(
        'query',
        _store,
        owners: <(String, String)>[('@Class', 'Database')],
      );
      final int rare = b.dart('log', _app);
      final int zone = b.dart('run', _dartAsync);
      for (int ms = 0; ms <= 19; ms++) {
        b.sample(ms, <int>[zone, inner, outer, zone]);
      }
      b.sample(20, <int>[rare, outer, zone]);

      final Map<String, Object?> block = _list(_analyse(b.build())['blocks'])
          .single;

      expect(
        _list(block['frames']).map((f) => (f['function'], f['pct'])),
        <(Object?, Object?)>[
          ('onTick', 100.0),
          ('Database.query', 95.2),
          ('log', 4.8),
        ],
      );
      expect(_list(block['frames'])[1]['package'], 'store');
    });
  });

  group('analyseCpuProfile() owners', () {
    test('a sample belongs to its innermost package frame', () {
      final _Samples b = _Samples();
      final int build = b.dart('build', _widgets);
      final int zone = b.dart('run', _dartAsync);
      final int cart = b.dart('total', _app);
      final int query = b.dart('query', _store);
      final int memcpy = b.native('memcpy');
      // Native and dart:* frames on top of a package frame are its cost.
      b.sample(0, <int>[memcpy, zone, query, cart]);
      b.sample(1, <int>[memcpy, zone, query, cart]);
      b.sample(2, <int>[build, cart]);
      b.sample(3, <int>[memcpy, build, zone]);
      b.sample(4, <int>[memcpy]);
      b.sample(5, <int>[]);

      final Map<String, Object?> result = _analyse(b.build());

      expect(result['samples'], 5);
      expect(_owner(result, 'store')['ms'], 2.0);
      expect(_owner(result, 'store')['pct'], 40.0);
      expect(_owner(result, 'shop')['ms'], 1.0);
      expect(_owner(result, 'framework')['ms'], 1.0);
      expect(_owner(result, 'engine or native')['ms'], 1.0);
      expect(_owner(result, 'framework')['functions'], isEmpty);
    });

    test('functions are ranked by inclusive time, per package', () {
      final _Samples b = _Samples();
      final int cart = b.dart('total', _app);
      final int sum = b.dart('sum', _app);
      final int query = b.dart('query', _store);
      b.sample(0, <int>[query, cart]);
      b.sample(1, <int>[query, cart]);
      // A recursive function counts a sample once.
      b.sample(2, <int>[sum, sum, cart]);

      final Map<String, Object?> result = _analyse(b.build());

      expect(
        _list(_owner(result, 'shop')['functions'])
            .map((f) => (f['function'], f['ms'])),
        <(Object?, Object?)>[('total', 3.0), ('sum', 1.0)],
      );
    });

    test('keeps at most 8 packages and says how many it dropped', () {
      final _Samples b = _Samples();
      for (int i = 0; i < 11; i++) {
        final int f = b.dart('f', 'package:p$i/a.dart');
        for (int n = 0; n <= i; n++) {
          b.sample(i * 20 + n, <int>[f]);
        }
      }

      final Map<String, Object?> result = _analyse(b.build());

      expect(_list(result['owners']), hasLength(8));
      expect(_list(result['owners']).first['package'], 'p10');
      expect(result['packagesOmitted'], 3);
    });
  });

  group('analyseCpuProfile() packages and names', () {
    Map<String, Object?> owners(
      List<String> urls, {
      String? Function(String directory)? packageNameOf,
    }) {
      final _Samples b = _Samples();
      for (int i = 0; i < urls.length; i++) {
        b.sample(i, <int>[b.dart('f', urls[i])]);
      }
      return _analyse(b.build(), packageNameOf: packageNameOf);
    }

    List<Object?> names(Map<String, Object?> result) =>
        _list(result['owners']).map((o) => o['package']).toList();

    test('reads the package from every url shape', () {
      expect(
        names(
          owners(<String>[
            'package:alpha/src/a.dart',
            'file:///h/.pub-cache/hosted/pub.dev/beta-1.2.0-dev.1/lib/b.dart',
            'file:///h/.pub-cache/git/gamma-'
                '0123456789012345678901234567890123456789/lib/g.dart',
            'file:///h/work/app/packages/delta/lib/src/d.dart',
            'file:///h/work/shop/lib/main.dart',
          ]),
        ),
        containsAll(<String>['alpha', 'beta', 'gamma', 'delta', 'shop']),
      );
    });

    test('the pubspec name of the package directory wins over its name', () {
      final List<String> asked = <String>[];

      final Map<String, Object?> result = owners(
        <String>[
          'file:///h/work/shop%20copy/lib/a.dart',
          'file:///h/work/shop%20copy/lib/b.dart',
        ],
        packageNameOf: (String directory) {
          asked.add(directory);
          return 'shop';
        },
      );

      expect(names(result), <String>['shop']);
      expect(asked, <String>['/h/work/shop copy']);
    });

    test('a file url outside lib and an sdk url are not packages', () {
      expect(
        names(
          owners(<String>[
            'file:///h/work/shop/.dart_tool/flutter_build/registrant.dart',
            _dartAsync,
          ]),
        ),
        <String>['framework'],
      );
    });

    test('a function is named with its class, or with what encloses it', () {
      final _Samples b = _Samples();
      final int method = b.dart(
        'save',
        _app,
        owners: <(String, String)>[('@Class', 'Cart')],
      );
      final int closure = b.dart(
        '<anonymous closure>',
        _app,
        owners: <(String, String)>[('@Function', 'save'), ('@Class', 'Cart')],
      );
      final int top = b.dart(
        'main',
        _app,
        owners: <(String, String)>[('@Library', 'cart.dart')],
      );
      b.sample(0, <int>[closure, method, top]);

      expect(
        _list(_owner(_analyse(b.build()), 'shop')['functions'])
            .map((f) => f['function']),
        containsAll(<String>[
          'Cart.save',
          'Cart.save.<anonymous closure>',
          'main',
        ]),
      );
    });
  });

  group('analyseCpuProfile() synthetic names', () {
    test('a mixin application is named by the mixin that declares the '
        'method', () {
      final _Samples b = _Samples();
      final int reload = b.dart(
        'reload',
        _app,
        owners: <(String, String)>[
          ('@Class', '_MixinApplication12&Controller&Timers&ReadsCart'),
        ],
      );
      b.sample(0, <int>[reload]);

      expect(
        _list(_owner(_analyse(b.build()), 'shop')['functions'])
            .map((f) => f['function']),
        <String>['ReadsCart.reload'],
      );
    });

    test('a tear-off is the function it tears off, not a closure in it', () {
      final _Samples b = _Samples();
      final int tearOff = b.dart(
        'redact',
        _app,
        owners: <(String, String)>[('@Function', 'redact'), ('@Class', 'Text')],
      );
      final int method = b.dart(
        'redact',
        _app,
        owners: <(String, String)>[('@Class', 'Text')],
      );
      b.sample(0, <int>[method, tearOff]);

      expect(
        _list(_owner(_analyse(b.build()), 'shop')['functions'])
            .map((f) => (f['function'], f['ms'])),
        <(Object?, Object?)>[('Text.redact', 1.0)],
      );
    });
  });

  group('analyseCpuProfile() summary', () {
    test('busy share is sampled time over the window', () {
      final _Samples b = _Samples();
      final int f = b.dart('load', _app);
      b.busy(0, 24, <int>[f]);

      final Map<String, Object?> result = _analyse(
        b.build(extentMicros: 100000),
      );

      expect(result['windowMs'], 100.0);
      expect(result['busyPct'], 25.0);
      expect(result['samplePeriodUs'], 1000);
      expect(result.containsKey('warnings'), isFalse);
      expect(result.containsKey('packagesOmitted'), isFalse);
    });

    test('the time left out comes off the window the busy share is over', () {
      final _Samples b = _Samples();
      final int f = b.dart('load', _app);
      final int service = b.native('dart::Service::InvokeMethod(...)');
      b.busy(0, 24, <int>[f]);
      b.busy(30, 49, <int>[service]);

      expect(_analyse(b.build(extentMicros: 100000))['busyPct'], 50.0);
      // A window shorter than what was sampled in it is full, never over.
      expect(_analyse(b.build(extentMicros: 60000))['busyPct'], 100.0);
    });

    test('a window with nothing but a tool in it is not busy', () {
      final _Samples b = _Samples();
      b.busy(0, 49, <int>[b.native('dart::Service::InvokeMethod(...)')]);

      expect(_analyse(b.build(extentMicros: 50000))['busyPct'], 0.0);
    });

    test('warnings saved with the profile come back', () {
      final _Samples b = _Samples();
      b.sample(0, <int>[b.dart('load', _app)]);
      final Map<String, Object?> profile = b.build()
        ..['tapirWarnings'] = <String>['debug build'];

      expect(_analyse(profile)['warnings'], <String>['debug build']);
    });

    test('refuses a profile with no sample that has a stack', () {
      final _Samples b = _Samples();
      b.sample(0, <int>[]);

      expect(
        () => _analyse(b.build()),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('No CPU samples'),
          ),
        ),
      );
    });

    test('refuses a file that is not a getCpuSamples answer', () {
      expect(
        () => _analyse(<String, Object?>{'summary': <String, Object?>{}}),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
