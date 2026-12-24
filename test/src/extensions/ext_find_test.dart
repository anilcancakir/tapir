import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/extensions/ext_find.dart';
import 'package:tapir/src/extensions/ext_pointer.dart';
import 'package:tapir/src/ref_registry.dart';
import 'package:tapir/src/utils/actionability_gate.dart';
import 'package:tapir/src/utils/tapir_exceptions.dart';
import 'package:tapir/src/utils/error_envelope.dart';

/// Tests for the Playwright-Locator-style query handles introduced in
/// Step 16.
///
/// The contract:
///
/// 1. `extTapirFindHandler` mints a `q<N>` token when at least one
///    predicate (`text`, `semanticsLabel`, `key`) resolves to a live
///    Semantics + Element tree node.
/// 2. `qN` handles re-execute the stored predicates on every action call
///    (tap / hover / drag / type) — they survive widget rebuilds and
///    snapshot disposal.
/// 3. When the predicates no longer match anything live, action handlers
///    surface [TapirStaleHandleException] verbatim. They do NOT retry.
/// 4. `eN` snapshot refs continue to resolve via [RefRegistry.lookup] —
///    backward compat is non-negotiable.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('extTapirFindHandler — predicate gating', () {
    setUp(RefRegistry.resetForTesting);

    test('(a) zero predicates returns extensionError', () async {
      final response = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{},
      );
      expect(response.result, isNull);
      expect(
        parseMessageFromErrorDetail(response.errorDetail ?? ''),
        contains(
          'at least one of "text", "contains", "semanticsLabel", or "key"',
        ),
      );
    });

    test('(a) empty predicate values are treated as missing', () async {
      final response = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{'text': '', 'semanticsLabel': ''},
      );
      expect(response.result, isNull);
      expect(response.errorDetail ?? '', contains('at least one of'));
    });
  });

  group('extTapirFindHandler — match shape', () {
    setUp(RefRegistry.resetForTesting);

    testWidgets('(b) text predicate returns a q-shape ref when match exists', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Center(child: Text('Submit'))),
        ),
      );

      final response = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{'text': 'Submit'},
      );

      expect(response.result, isNotNull);
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      expect(decoded['matched'], isTrue);
      expect(decoded['ref'], startsWith('q'));
    });

    testWidgets('(b) contains predicate matches Text.data via substring', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: Text('You have pushed the button 5 times')),
          ),
        ),
      );

      final response = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{'contains': 'pushed the button'},
      );

      expect(response.result, isNotNull);
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      expect(decoded['matched'], isTrue);
      expect(decoded['ref'], startsWith('q'));
    });

    testWidgets(
      '(b) contains predicate matches SemanticsNode.label via substring',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Semantics(
                  label: 'Sign in to your account now',
                  button: true,
                  container: true,
                  child: const SizedBox(width: 100, height: 100),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final response = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'contains': 'Sign in'},
        );

        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['matched'], isTrue);
        expect(decoded['ref'], startsWith('q'));
      },
    );

    testWidgets(
      '(b) contains predicate returns matched:false when no substring hits',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: Center(child: Text('Cancel'))),
          ),
        );

        final response = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'contains': 'pushed the button'},
        );

        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['matched'], isFalse);
        expect(decoded['ref'], isNull);
      },
    );

    testWidgets(
      '(b) no match returns ref:null + matched:false (no q-token minted)',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: Center(child: Text('Cancel'))),
          ),
        );

        final response = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'text': 'Submit'},
        );

        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['matched'], isFalse);
        expect(decoded['ref'], isNull);
      },
    );

    testWidgets(
      '(b) semanticsLabel predicate matches accessibility-only labels',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Semantics(
                  label: 'AccessibleOnly',
                  button: true,
                  child: const SizedBox(width: 100, height: 100),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final response = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'AccessibleOnly'},
        );

        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['matched'], isTrue);
        expect(decoded['ref'], startsWith('q'));
      },
    );

    testWidgets('(b) key predicate resolves a ValueKey via toString match', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              key: ValueKey<String>('monitor-row-7'),
              width: 200,
              height: 50,
            ),
          ),
        ),
      );

      final response = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{'key': 'monitor-row-7'},
      );

      expect(response.result, isNotNull);
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      expect(decoded['matched'], isTrue);
      expect(decoded['ref'], startsWith('q'));
    });
  });

  group('q-ref action re-resolution', () {
    setUp(RefRegistry.resetForTesting);

    testWidgets('(c) q-ref tap re-resolves the query at action time', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      int taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GestureDetector(
                onTap: () => taps += 1,
                child: Semantics(
                  label: 'tap-target',
                  button: true,
                  container: true,
                  child: Container(
                    width: 100,
                    height: 100,
                    color: const Color(0xFF000000),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final findResponse = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{'semanticsLabel': 'tap-target'},
      );
      final String qRef =
          (jsonDecode(findResponse.result!) as Map<String, dynamic>)['ref']
              as String;
      expect(qRef, startsWith('q'));

      // Opt out of the Step 3.1 stable + receives-events gates: the
      // q-ref rect is freshly resolved from the live semantics so
      // stable would normally pass, but the test scheduler does not
      // settle the gate's extra `await endOfFrame` deterministically.
      // Production callers leave the defaults.
      final future = tapirTapHandler('ext.tapir.tap', <String, String>{
        'ref': qRef,
        'checkStable': 'false',
        'checkReceivesEvents': 'false',
      });
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump();
      final response = await future;

      expect(response.errorDetail, isNull);
      expect(response.result, isNotNull);
      expect(taps, equals(1));
    });

    testWidgets(
      '(c) q-ref tap dispatches at the target, not the viewport center '
      '(off-center target)',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // A 120x60 target pinned to the top-left corner: its center (60, 30)
        // is far from the 800x600 viewport center (400, 300). A q-ref that
        // anchored its RefEntry at the ROOT element resolved its live dispatch
        // rect (`dispatchRectOf` = `_liveRectOf(entry.element)`) to the whole
        // viewport, so the tap fired at (400, 300) and missed the target. This
        // is the exact defect that made real buttons (Sign In, checkbox) ignore
        // q-ref taps while a centered target coincidentally still worked.
        int taps = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: GestureDetector(
                  onTap: () => taps += 1,
                  child: Semantics(
                    label: 'corner-target',
                    button: true,
                    container: true,
                    child: Container(
                      width: 120,
                      height: 60,
                      color: const Color(0xFF000000),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final findResponse = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'corner-target'},
        );
        final String qRef =
            (jsonDecode(findResponse.result!) as Map<String, dynamic>)['ref']
                as String;
        expect(qRef, startsWith('q'));

        // The entry anchors on the owning element, so the live dispatch rect
        // is the target's top-left box, NOT the whole viewport.
        final RefEntry? entry = resolveRefForAction(qRef);
        expect(entry, isNotNull);
        final Rect dispatchRect = dispatchRectOf(entry!)!;
        expect(dispatchRect.center.dx, lessThan(200));
        expect(dispatchRect.center.dy, lessThan(120));

        final future = tapirTapHandler('ext.tapir.tap', <String, String>{
          'ref': qRef,
          'checkStable': 'false',
          'checkReceivesEvents': 'false',
        });
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        await tester.pump();
        final response = await future;

        expect(response.errorDetail, isNull);
        expect(taps, equals(1));
      },
    );

    testWidgets('(c) q-ref tap fires onTap for an excludeSemantics button '
        '(WAnchor semanticLabel / WSwitch pattern)', (
      WidgetTester tester,
    ) async {
      // DPR=2 mirrors the live web run (retina); logical stays 800x600.
      tester.view.physicalSize = const Size(1600, 1200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Mirrors WAnchor's `semanticLabel != null` branch (used by WSwitch and
      // icon-only buttons): a Semantics(button, onTap, excludeSemantics: true)
      // wrapping the real gesture. The exclusion drops the descendant
      // GestureDetector's node from the semantics tree, so the ONLY semantics
      // node is this annotation node. A q-ref must still resolve to the
      // owning element (not fall back to the root) and its pointer tap must
      // reach the underlying GestureDetector. This reproduces the live bug
      // where MSSwitch toggles (notification prefs, status-page monitor
      // assignment) ignored tapir taps.
      int taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Semantics(
                // Outer boundary the real WSwitch wraps around WAnchor:
                // Semantics(container, toggled) -> MergeSemantics -> WAnchor's
                // Semantics(button, onTap, excludeSemantics: true). This is the
                // full live structure the earlier bare reproduction omitted.
                container: true,
                toggled: false,
                child: MergeSemantics(
                  child: Semantics(
                    button: true,
                    label: 'toggle-x',
                    onTap: () => taps += 1,
                    excludeSemantics: true,
                    child: MouseRegion(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => taps += 1,
                        child: const SizedBox(width: 80, height: 40),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final findResponse = await extTapirFindHandler(
        'ext.tapir.find',
        <String, String>{'semanticsLabel': 'toggle-x'},
      );
      final String qRef =
          (jsonDecode(findResponse.result!) as Map<String, dynamic>)['ref']
              as String;
      expect(qRef, startsWith('q'));

      // The entry must anchor on the switch box (top-left), NOT the viewport:
      // a root fallback here is exactly what made the live MSSwitch taps miss.
      final RefEntry? entry = resolveRefForAction(qRef);
      expect(entry, isNotNull);
      final Rect dispatchRect = dispatchRectOf(entry!)!;
      expect(dispatchRect.center.dx, lessThan(200));
      expect(dispatchRect.center.dy, lessThan(120));

      final future = tapirTapHandler('ext.tapir.tap', <String, String>{
        'ref': qRef,
        'checkStable': 'false',
        'checkReceivesEvents': 'false',
      });
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump();
      final response = await future;

      expect(response.errorDetail, isNull);
      expect(taps, greaterThan(0));
    });

    testWidgets(
      '(c) find prefers the interactive node when a label collides with text',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // A visible label Text and the control it names share a label (the
        // settings-toggle / MSSwitch pattern, and the login heading-vs-button
        // pattern). The plain Text sits FIRST in tree order. find must resolve
        // the interactive control, not the inert text, so the tap lands on the
        // control.
        int taps = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const Text('Email'),
                  Semantics(
                    button: true,
                    label: 'Email',
                    onTap: () => taps += 1,
                    excludeSemantics: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => taps += 1,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final findResponse = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'Email'},
        );
        final decoded =
            jsonDecode(findResponse.result!) as Map<String, dynamic>;
        final String qRef = decoded['ref'] as String;
        // Both the Text and the button carry the label.
        expect(decoded['matchCount'], 2);

        final future = tapirTapHandler('ext.tapir.tap', <String, String>{
          'ref': qRef,
          'checkStable': 'false',
          'checkReceivesEvents': 'false',
        });
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        await tester.pump();
        await future;
        // The button's onTap fired, not the inert Text.
        expect(taps, greaterThan(0));
      },
    );

    testWidgets(
      '(c) find prefers a tappable non-button node over colliding inert text',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // A tappable navigation row (a ListTile-style control) exposes
        // SemanticsAction.tap WITHOUT the button flag, so the interactive
        // preference must fall past isButton/isTextField to the tap-action
        // check. An inert Text sharing the label sits first in tree order.
        int taps = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const Text('Monitors'),
                  Semantics(
                    label: 'Monitors',
                    onTap: () => taps += 1,
                    excludeSemantics: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => taps += 1,
                      child: const SizedBox(width: 120, height: 44),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final findResponse = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'Monitors'},
        );
        final decoded =
            jsonDecode(findResponse.result!) as Map<String, dynamic>;
        final String qRef = decoded['ref'] as String;
        // Both the Text and the tappable row carry the label.
        expect(decoded['matchCount'], 2);

        final future = tapirTapHandler('ext.tapir.tap', <String, String>{
          'ref': qRef,
          'checkStable': 'false',
          'checkReceivesEvents': 'false',
        });
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        await tester.pump();
        await future;
        // The tappable row fired, not the inert Text: the tap-action branch of
        // the interactive check selected it despite the absent button flag.
        expect(taps, greaterThan(0));
      },
    );

    testWidgets(
      '(c) q-ref survives a widget rebuild that would invalidate an eN',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        int taps = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: GestureDetector(
                  onTap: () => taps += 1,
                  child: Semantics(
                    label: 'persistent-target',
                    button: true,
                    container: true,
                    child: Container(
                      width: 100,
                      height: 100,
                      color: const Color(0xFF111111),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final findResponse = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'persistent-target'},
        );
        final String qRef =
            (jsonDecode(findResponse.result!) as Map<String, dynamic>)['ref']
                as String;

        // Rebuild the entire tree — the original SemanticsNode id changes
        // but the label stays put. An e-ref would now be stale; q-ref
        // should still resolve via the live tree walk.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(title: const Text('After rebuild')),
              body: Center(
                child: GestureDetector(
                  onTap: () => taps += 1,
                  child: Semantics(
                    label: 'persistent-target',
                    button: true,
                    container: true,
                    child: Container(
                      width: 100,
                      height: 100,
                      color: const Color(0xFF222222),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final future = tapirTapHandler('ext.tapir.tap', <String, String>{
          'ref': qRef,
          'checkStable': 'false',
          'checkReceivesEvents': 'false',
        });
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        await tester.pump();
        final response = await future;

        expect(response.errorDetail, isNull);
        expect(taps, equals(1));
      },
    );

    testWidgets(
      '(d) q-ref with no live match throws TapirStaleHandleException',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Semantics(
                  label: 'will-vanish',
                  button: true,
                  child: const SizedBox(width: 100, height: 100),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final findResponse = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'will-vanish'},
        );
        final String qRef =
            (jsonDecode(findResponse.result!) as Map<String, dynamic>)['ref']
                as String;

        // Replace the entire tree with something the predicate does not
        // match. The stored TapirQuery now resolves to zero live nodes.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: Center(child: Text('something else'))),
          ),
        );

        final response = await tapirTapHandler(
          'ext.tapir.tap',
          <String, String>{'ref': qRef},
        );

        expect(response.result, isNull);
        expect(
          response.errorDetail ?? '',
          contains('Query handle ref=$qRef is stale'),
        );

        // Sanity: the typed exception is the one we declared.
        expect(
          () => throw const TapirStaleHandleException(ref: 'q9'),
          throwsA(isA<TapirStaleHandleException>()),
        );
      },
    );
  });

  group('backward compat — e-shape refs', () {
    setUp(RefRegistry.resetForTesting);

    testWidgets(
      '(e) e-shape ref still resolves via RefRegistry.lookup (no regression)',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: Center(child: Text('hello'))),
          ),
        );

        final Element element = tester.element(find.byType(Scaffold));
        final String eRef = registerRefForTesting(
          rect: const Rect.fromLTWH(100, 100, 50, 50),
          element: element,
          groupId: 'g',
          isTextField: false,
        );
        expect(eRef, startsWith('e'));

        final future = tapirTapHandler('ext.tapir.tap', <String, String>{
          'ref': eRef,
          'checkStable': 'false',
          'checkReceivesEvents': 'false',
        });
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        await tester.pump();
        final response = await future;

        expect(response.errorDetail, isNull);
        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['ref'], equals(eRef));
      },
    );
  });

  group('multi-match semanticsLabel diagnostic', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    testWidgets(
      '(f) two nodes sharing a semanticsLabel produce a multi-match diagnostic',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // Two distinct semantics nodes with the same label — models the
        // "Password" over-match scenario from REPORT #15.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  Semantics(
                    label: 'Password',
                    textField: true,
                    container: true,
                    child: const SizedBox(width: 200, height: 50),
                  ),
                  Semantics(
                    label: 'Password',
                    textField: true,
                    container: true,
                    child: const SizedBox(width: 200, height: 50),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final response = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'Password'},
        );

        // Still resolves (backward-compatible); a q-handle is minted.
        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['matched'], isTrue);
        expect(decoded['ref'], startsWith('q'));

        // Multi-match diagnostic is present.
        expect(decoded['matchCount'], equals(2));
        expect(
          decoded['diagnostic'] as String? ?? '',
          contains("label 'Password' matched 2 nodes"),
        );
      },
    );

    testWidgets(
      '(f) single-match semanticsLabel carries no multi-match diagnostic',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Semantics(
                  label: 'UniqueLabel',
                  button: true,
                  container: true,
                  child: const SizedBox(width: 100, height: 100),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final response = await extTapirFindHandler(
          'ext.tapir.find',
          <String, String>{'semanticsLabel': 'UniqueLabel'},
        );

        expect(response.result, isNotNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['matched'], isTrue);
        expect(decoded['matchCount'], equals(1));
        // No diagnostic key present on single match.
        expect(decoded.containsKey('diagnostic'), isFalse);
      },
    );
  });

  group('matchIndex picks among the nodes a label matched', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    testWidgets(
      '(n) each index names its own node and overrides the interactive '
      'preference',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // A plain node first, then two buttons, all carrying one label. The
        // unindexed resolver prefers the first INTERACTIVE match, so it
        // answers the second node; an index names whichever one it says,
        // including the inert first, because the caller counted the same
        // walk.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  Semantics(
                    label: 'Favourite',
                    container: true,
                    child: const SizedBox(width: 100, height: 40),
                  ),
                  Semantics(
                    label: 'Favourite',
                    button: true,
                    container: true,
                    child: const SizedBox(width: 100, height: 40),
                  ),
                  Semantics(
                    label: 'Favourite',
                    button: true,
                    container: true,
                    child: const SizedBox(width: 100, height: 40),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final List<double> tops = <double>[
          for (int index = 0; index < 3; index++)
            resolveQuery(
              TapirQuery(semanticsLabel: 'Favourite', matchIndex: index),
            )!.rect.top,
        ];

        expect(tops, <double>[0, 40, 80]);
        expect(
          resolveQuery(const TapirQuery(semanticsLabel: 'Favourite'))!.rect.top,
          40,
          reason: 'an unindexed query still prefers the first interactive node',
        );
      },
    );

    testWidgets(
      '(o) an index past the last match reports no match rather than the '
      'first one',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Semantics(
                label: 'Favourite',
                button: true,
                container: true,
                child: const SizedBox(width: 100, height: 40),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          resolveQuery(
            const TapirQuery(semanticsLabel: 'Favourite', matchIndex: 1),
          ),
          isNull,
        );
      },
    );

    testWidgets(
      '(p) an indexed text query does not fall through to the Element tree',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // The `text` leg searches labels first and then the Element tree for a
        // `Text` whose data reads the same. That second walk answers the first
        // hit and cannot honour an index, so an indexed query that missed the
        // label walk has to stop rather than be handed a widget that merely
        // reads alike.
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('Favourite'))),
        );
        await tester.pumpAndSettle();

        expect(
          resolveQuery(const TapirQuery(text: 'Favourite')),
          isNotNull,
          reason: 'the unindexed query still reaches the Element-tree leg',
        );
        expect(
          resolveQuery(const TapirQuery(text: 'Favourite', matchIndex: 1)),
          isNull,
        );
      },
    );
  });

  group('resolveRefForAction selectors', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    /// The refusal [ref] resolves to, which must be a [TapirException].
    TapirException refusalOf(String ref) {
      try {
        resolveRefForAction(ref);
      } on TapirException catch (e) {
        return e;
      }
      fail('"$ref" resolved instead of being refused');
    }

    testWidgets('a title and a button that read the same pick the button', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(title: const Text('Delete')),
            body: Center(
              child: ElevatedButton(
                onPressed: () {},
                child: const Text('Delete'),
              ),
            ),
          ),
        ),
      );

      final RefEntry entry = resolveRefForAction('text=Delete')!;

      expect(entry.rect, tester.getRect(find.byType(ElevatedButton)));
      expect(entry.node, isNotNull);
      expect(activeRefTokens(), isEmpty, reason: 'a selector mints no ref');
    });

    testWidgets('a tile whose subtitle joins its label still beats a title', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(title: const Text('Settings')),
            body: ListTile(
              title: const Text('Settings'),
              subtitle: const Text('Account and privacy'),
              onTap: () {},
            ),
          ),
        ),
      );

      expect(
        resolveRefForAction('text=Settings')!.rect,
        tester.getRect(find.byType(ListTile)),
      );
    });

    testWidgets('two "Save" buttons are refused with labels and rects', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                ElevatedButton(onPressed: () {}, child: const Text('Save')),
                ElevatedButton(onPressed: () {}, child: const Text('Save')),
              ],
            ),
          ),
        ),
      );

      final String message = refusalOf('text=Save').message;

      for (int i = 0; i < 2; i++) {
        final Rect rect = tester.getRect(find.byType(ElevatedButton).at(i));
        expect(
          message,
          contains(
            '"Save" at ${rect.left.round()},${rect.top.round()} '
            '${rect.width.round()}x${rect.height.round()}',
          ),
        );
      }
      expect(message, contains('tapir:snap'));
      expect(message, contains('key='));
      expect(activeRefTokens(), isEmpty);
    });

    testWidgets('several matches with none interactive are refused', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(children: <Widget>[Text('Total'), Text('Total')]),
          ),
        ),
      );

      expect(refusalOf('text=Total').message, contains('matches 2 widgets'));
    });

    testWidgets('one control with nested semantics is counted once', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Semantics(
              container: true,
              explicitChildNodes: true,
              button: true,
              label: 'Save',
              child: ElevatedButton(
                key: const Key('save'),
                onPressed: () {},
                child: const Text('Save', key: Key('save')),
              ),
            ),
          ),
        ),
      );

      final Rect button = tester.getRect(find.byType(ElevatedButton));
      expect(resolveRefForAction('text=Save')!.rect, button);
      expect(resolveRefForAction('key=save')!.rect, button);
    });

    testWidgets('a covered route with the same key and label is skipped', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
      Widget page(double top) => Scaffold(
        body: Padding(
          padding: EdgeInsets.only(top: top),
          child: ElevatedButton(
            key: const Key('save'),
            onPressed: () {},
            child: const Text('Save'),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: page(0)),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (BuildContext context) => page(200)),
      );
      await tester.pumpAndSettle();

      expect(resolveRefForAction('key=save')!.rect.top, 200);
      expect(resolveRefForAction('text=Save')!.rect.top, 200);
    });

    testWidgets(
      'Offstage, IndexedStack and maintained Visibility are skipped',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  Offstage(child: Text('Hidden', key: Key('offstage'))),
                  Visibility(
                    visible: false,
                    maintainState: true,
                    child: Text('Hidden', key: Key('visibility')),
                  ),
                  IndexedStack(
                    index: 1,
                    children: <Widget>[
                      Text('Hidden', key: Key('stacked')),
                      Text('Shown', key: Key('shown')),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        expect(resolveRefForAction('key=shown'), isNotNull);
        for (final String ref in <String>[
          'text=Hidden',
          'key=offstage',
          'key=visibility',
          'key=stacked',
        ]) {
          expect(refusalOf(ref).message, contains('matches nothing'));
        }
      },
    );

    testWidgets('a match under a dialog stays one; the dialog wins a tie', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(
            body: Column(
              children: <Widget>[
                ElevatedButton(onPressed: () {}, child: const Text('Edit')),
                ElevatedButton(onPressed: () {}, child: const Text('Delete')),
              ],
            ),
          ),
        ),
      );
      final Rect edit = tester.getRect(find.byType(ElevatedButton).first);
      showDialog<void>(
        context: navigator.currentContext!,
        builder: (BuildContext context) => AlertDialog(
          title: const Text('Delete'),
          actions: <Widget>[
            TextButton(onPressed: () {}, child: const Text('Delete')),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(resolveRefForAction('text=Edit')!.rect, edit);
      expect(
        resolveRefForAction('text=Delete')!.rect,
        tester.getRect(find.byType(TextButton)),
      );
    });

    testWidgets(
      'a dialog tile found by its title wins over a button under it',
      (WidgetTester tester) async {
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigator,
            home: Scaffold(
              body: ElevatedButton(
                onPressed: () {},
                child: const Text('Email'),
              ),
            ),
          ),
        );
        showDialog<void>(
          context: navigator.currentContext!,
          builder: (BuildContext context) => Dialog(
            child: Column(
              children: <Widget>[
                for (final String title in <String>['Email', 'Phone'])
                  ListTile(
                    title: Text(title),
                    subtitle: const Text('Work'),
                    onTap: () {},
                  ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          resolveRefForAction('text=Email')!.rect,
          tester.getRect(find.byType(ListTile).first),
        );
      },
    );

    testWidgets('a label may contain "="', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('a=b'))),
      );

      expect(resolveRefForAction('text=a=b'), isNotNull);
    });

    testWidgets(
      'a miss, an empty value and an unknown prefix say what failed',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('Submit'))),
        );

        expect(refusalOf('text=Gone').message, contains('matches nothing'));
        expect(refusalOf('text=').message, contains('needs a value'));
        expect(refusalOf('key=').message, contains('needs a value'));
        expect(
          refusalOf('foo=bar').message,
          contains('unknown selector "foo="'),
        );
      },
    );
  });

  group('tooltip names', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    Widget iconButton(String tooltip, {String? iconLabel}) => IconButton(
      tooltip: tooltip,
      onPressed: () {},
      icon: Icon(Icons.add, semanticLabel: iconLabel),
    );

    Widget screen(List<Widget> children) => MaterialApp(
      home: Scaffold(body: Column(children: children)),
    );

    testWidgets('semanticsLabel, text and contains find an icon button', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(screen(<Widget>[iconButton('Add one Cake')]));
      final Rect button = tester.getRect(find.byType(IconButton));

      for (final TapirQuery query in const <TapirQuery>[
        TapirQuery(semanticsLabel: 'Add one Cake'),
        TapirQuery(text: 'Add one Cake'),
        TapirQuery(containsText: 'one Cake'),
      ]) {
        expect(resolveQuery(query)?.rect, button);
      }
    });

    testWidgets('a text= selector names an icon button by its tooltip', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(screen(<Widget>[iconButton('Add one Cake')]));

      expect(
        resolveRefForAction('text=Add one Cake')!.rect,
        tester.getRect(find.byType(IconButton)),
      );
    });

    testWidgets('a match index counts namesake icon buttons', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        screen(<Widget>[
          iconButton('Add one Cake'),
          iconButton('Add one Cake'),
          iconButton('Add one Cake'),
        ]),
      );

      final (RefEntry? entry, int count, _) = resolveQueryWithCount(
        const TapirQuery(semanticsLabel: 'Add one Cake', matchIndex: 2),
      );

      expect(count, 3);
      expect(entry!.rect, tester.getRect(find.byType(IconButton).at(2)));
    });

    testWidgets('a tooltip behind a label is not matched', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        screen(<Widget>[iconButton('Add one Cake', iconLabel: 'Plus')]),
      );

      expect(
        resolveQuery(const TapirQuery(semanticsLabel: 'Add one Cake')),
        isNull,
      );
      expect(resolveQuery(const TapirQuery(containsText: 'one Cake')), isNull);
      expect(
        () => resolveRefForAction('text=Add one Cake'),
        throwsA(isA<TapirNoMatchException>()),
      );
    });

    testWidgets('a tooltip the merged label hides is not matched', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        screen(<Widget>[
          MergeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Semantics(
                  container: true,
                  tooltip: 'Hidden hint',
                  child: const SizedBox(width: 40, height: 40),
                ),
                Semantics(
                  container: true,
                  label: 'Shown',
                  child: const SizedBox(width: 40, height: 40),
                ),
              ],
            ),
          ),
        ]),
      );

      expect(
        resolveQuery(const TapirQuery(semanticsLabel: 'Hidden hint')),
        isNull,
      );
    });

    testWidgets('a near miss suggests the tooltip name', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(screen(<Widget>[iconButton('Add one Cake')]));

      try {
        resolveRefForAction('text=Add one Cak');
        fail('resolved');
      } on TapirNoMatchException catch (e) {
        expect(
          TapirErrorEnvelope.fromTarget(e).suggestions,
          contains('Add one Cake'),
        );
      }
    });

    testWidgets('an ambiguous text= lists the tooltip names', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        screen(<Widget>[
          iconButton('Add one Cake'),
          iconButton('Add one Cake'),
        ]),
      );

      expect(
        () => resolveRefForAction('text=Add one Cake'),
        throwsA(
          isA<TapirAmbiguousTargetException>().having(
            (TapirAmbiguousTargetException e) => e.message,
            'message',
            contains('"Add one Cake" at '),
          ),
        ),
      );
    });
  });

  group('visitActiveElements', () {
    /// The [Text.data] of every text the walk visits, in order.
    List<String> visitedTexts() {
      final List<String> texts = <String>[];
      visitActiveElements((Element element) {
        final Widget widget = element.widget;
        if (widget is Text) texts.add(widget.data!);
        return true;
      });
      return texts;
    }

    testWidgets('keeps rows built below the viewport, drops hidden slivers', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CustomScrollView(
            slivers: <Widget>[
              const SliverOffstage(
                sliver: SliverToBoxAdapter(child: Text('hidden')),
              ),
              SliverFixedExtentList(
                itemExtent: 100,
                delegate: SliverChildBuilderDelegate(
                  (BuildContext context, int i) => Text('row $i'),
                ),
              ),
            ],
          ),
        ),
      );

      final List<String> texts = visitedTexts();

      expect(find.text('row 7'), findsNothing, reason: 'below the viewport');
      expect(texts, containsAllInOrder(<String>['row 0', 'row 7']));
      expect(texts, isNot(contains('hidden')));
    });

    testWidgets('drops a tab page that only its keep-alive holds', (
      WidgetTester tester,
    ) async {
      final PageController pages = PageController();
      addTearDown(pages.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PageView(
            controller: pages,
            children: const <Widget>[
              _KeptAlive(child: Text('first')),
              _KeptAlive(child: Text('second')),
            ],
          ),
        ),
      );
      pages.jumpToPage(1);
      await tester.pumpAndSettle();
      expect(find.text('first', skipOffstage: false), findsOneWidget);

      expect(visitedTexts(), <String>['second']);
    });

    testWidgets('keeps what is laid out but not painted', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Visibility.maintain(visible: false, child: Text('sized')),
        ),
      );

      expect(visitedTexts(), <String>['sized']);
    });

    testWidgets('false stops the walk at that element', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Column(
            children: <Widget>[
              Center(child: Text('inside')),
              Text('beside'),
            ],
          ),
        ),
      );
      final List<String> texts = <String>[];

      visitActiveElements((Element element) {
        final Widget widget = element.widget;
        if (widget is Text) texts.add(widget.data!);
        return widget is! Center;
      });

      expect(texts, <String>['beside']);
    });
  });

  group('RefRegistry query store', () {
    setUp(RefRegistry.resetForTesting);

    test('registerQuery mints q-shape tokens; lookupQuery round-trips', () {
      final String first = RefRegistry.registerQuery(
        const TapirQuery(text: 'Submit'),
      );
      final String second = RefRegistry.registerQuery(
        const TapirQuery(semanticsLabel: 'Cancel'),
      );

      expect(first, equals('q1'));
      expect(second, equals('q2'));

      expect(RefRegistry.lookupQuery(first)?.text, equals('Submit'));
      expect(RefRegistry.lookupQuery(second)?.semanticsLabel, equals('Cancel'));

      // e-shape lookup never hits the queries map.
      expect(RefRegistry.lookupQuery('e1'), isNull);
      // Unknown q-token returns null.
      expect(RefRegistry.lookupQuery('q99'), isNull);
    });

    test('resetForTesting clears both q and e tokens', () {
      RefRegistry.registerQuery(const TapirQuery(text: 'a'));
      RefRegistry.resetForTesting();
      expect(RefRegistry.lookupQuery('q1'), isNull);
      // Counter resets — next mint is q1 again.
      final String next = RefRegistry.registerQuery(
        const TapirQuery(text: 'b'),
      );
      expect(next, equals('q1'));
    });
  });

  group('globalRectFromSemantics (transform + DPR fallback)', () {
    // This fallback fires only for a synthetic / non-RenderBox-owned node.
    // Every node matched through extTapirFindHandler with a real widget tree
    // resolves to its owning RenderBox (proven across scroll/merge/link/list
    // structures), so the fallback is unreachable via the public handler. Its
    // transform-composition + DPR-correction math is verified directly here.

    testWidgets('composes the node transform and divides the rect by the DPR', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetDevicePixelRatio);

      final SemanticsNode node = SemanticsNode()
        ..rect = const Rect.fromLTWH(0, 0, 200, 100)
        ..transform = Matrix4.identity();

      // Semantics rects fold in the DPR (physical px); the fallback divides
      // it back to the logical space tapir dispatches pointers in.
      expect(globalRectFromSemantics(node), const Rect.fromLTWH(0, 0, 100, 50));
    });

    testWidgets('leaves the rect untouched at DPR 1 and with no transform', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);

      final SemanticsNode node = SemanticsNode()
        ..rect = const Rect.fromLTWH(10, 20, 60, 40);

      expect(
        globalRectFromSemantics(node),
        const Rect.fromLTWH(10, 20, 60, 40),
      );
    });
  });
}

/// A page that asks its [PageView] to keep it mounted once it is off screen,
/// as the pages of a tab bar view do.
class _KeptAlive extends StatefulWidget {
  const _KeptAlive({required this.child});

  final Widget child;

  @override
  State<_KeptAlive> createState() => _KeptAliveState();
}

class _KeptAliveState extends State<_KeptAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
