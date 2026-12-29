import 'dart:developer';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:tapir/src/extensions/ext_checkbox.dart';
import 'package:tapir/src/extensions/ext_pointer.dart';
import 'package:tapir/src/ref_registry.dart';

/// Pumps frames until [future] ends. Ten milliseconds a step, so a frame runs
/// inside the 50ms a synthetic pointer is held down.
Future<T> _pumping<T>(WidgetTester tester, Future<T> future) async {
  for (int i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  return future;
}

Future<void> _tapAt(WidgetTester tester, Finder finder) async {
  final Offset point = tester.getCenter(finder);
  final ServiceExtensionResponse response = await _pumping(
    tester,
    tapirTapHandler('ext.tapir.tap', <String, String>{
      'x': '${point.dx}',
      'y': '${point.dy}',
    }),
  );
  expect(response.errorDetail, isNull);
}

/// Every pointer event the framework routes until the test ends.
List<PointerEvent> _recordPointers() {
  final List<PointerEvent> events = <PointerEvent>[];
  GestureBinding.instance.pointerRouter.addGlobalRoute(events.add);
  addTearDown(
    () => GestureBinding.instance.pointerRouter.removeGlobalRoute(events.add),
  );
  return events;
}

/// The pointer id of each Down to Up sequence in [events], after checking that
/// every event between the two carries it.
List<int> _sequenceIds(List<PointerEvent> events) {
  final List<int> ids = <int>[];
  int? open;
  for (final PointerEvent event in events) {
    if (event is PointerDownEvent) {
      expect(open, isNull, reason: 'a Down inside a sequence');
      ids.add(open = event.pointer);
    } else if (event is PointerMoveEvent || event is PointerUpEvent) {
      expect(event.pointer, open, reason: '${event.runtimeType} changed id');
      if (event is PointerUpEvent) open = null;
    }
  }
  expect(open, isNull, reason: 'a Down with no Up');
  return ids;
}

/// An overlay that closes on a press outside it and holds a tappable row, next
/// to a button that opens it and one that lies outside.
class _Overlay extends StatefulWidget {
  const _Overlay();

  @override
  State<_Overlay> createState() => _OverlayState();
}

class _OverlayState extends State<_Overlay> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        TextButton(
          onPressed: () => setState(() => _open = true),
          child: const Text('Open'),
        ),
        TextButton(
          onPressed: () {},
          onLongPress: () {},
          child: const Text('Outside'),
        ),
        if (_open)
          TapRegion(
            onTapOutside: (_) => setState(() => _open = false),
            child: GestureDetector(onTap: () {}, child: const Text('Row')),
          ),
      ],
    );
  }
}

void main() {
  setUp(RefRegistry.resetForTesting);
  tearDown(RefRegistry.resetForTesting);

  testWidgets('a tap that unmounts an earlier tapped widget breaks nothing', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: _Overlay())),
    );

    await _tapAt(tester, find.text('Open'));
    await _tapAt(tester, find.text('Row'));
    await _tapAt(tester, find.text('Outside'));

    expect(tester.takeException(), isNull);
    expect(find.text('Row'), findsNothing);

    await _tapAt(tester, find.text('Open'));
    expect(find.text('Row'), findsOneWidget);
  });

  testWidgets('every Down to Up sequence has an id of its own', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: Text('host'))),
      ),
    );
    final String ref = registerRefForTesting(
      rect: const Rect.fromLTWH(50, 50, 50, 50),
      element: tester.element(find.text('host')),
      groupId: 'g',
      isTextField: false,
    );
    final Map<String, String> ungated = <String, String>{
      'ref': ref,
      'startRef': ref,
      'endRef': ref,
      'checkStable': 'false',
      'checkReceivesEvents': 'false',
      'includeSnapshot': 'false',
    };
    final List<PointerEvent> events = _recordPointers();

    for (final handler
        in <
          Future<ServiceExtensionResponse> Function(String, Map<String, String>)
        >[
          tapirTapHandler,
          tapirTapHandler,
          tapirDoubleClickHandler,
          tapirRightClickHandler,
          tapirDragHandler,
          tapirDragHandler,
        ]) {
      final ServiceExtensionResponse response = await _pumping(
        tester,
        handler('ext.tapir.test', ungated),
      );
      expect(response.errorDetail, isNull);
    }

    final List<int> ids = _sequenceIds(events);
    // Two taps, two of the double click, one right click, two drags.
    expect(ids, hasLength(7));
    expect(ids.toSet(), hasLength(7));
    expect(events.whereType<PointerMoveEvent>(), isNotEmpty);
    // The engine numbers its own pointers from 1 upwards.
    expect(ids, everyElement(greaterThanOrEqualTo(1 << 30)));
  });

  testWidgets('set_checkbox takes a new id for each tap', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    try {
      bool dark = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) => Scaffold(
              body: SwitchListTile(
                key: const Key('dark'),
                title: const Text('Dark mode'),
                value: dark,
                onChanged: (bool v) => setState(() => dark = v),
              ),
            ),
          ),
        ),
      );
      final List<PointerEvent> events = _recordPointers();

      for (final String value in <String>['true', 'false']) {
        await _pumping(
          tester,
          tapirSetCheckboxHandler('ext.tapir.set_checkbox', <String, String>{
            'ref': 'key=dark',
            'value': value,
            'includeSnapshot': 'false',
          }),
        );
      }

      final List<int> ids = _sequenceIds(events);
      expect(ids, hasLength(2));
      expect(ids.toSet(), hasLength(2));
      expect(ids, everyElement(greaterThanOrEqualTo(1 << 30)));
    } finally {
      // flutter_test checks for a leaked handle before any addTearDown runs.
      handle.dispose();
    }
  });
}
