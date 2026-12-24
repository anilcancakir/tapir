import 'dart:convert';
import 'dart:developer' as developer;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/extensions/ext_pointer.dart';
import 'package:tapir/src/extensions/ext_snapshot.dart';
import 'package:tapir/src/ref_registry.dart';

import '../../_support/merged_stage.dart';

const String _unbalancedLabel = 'Container Sample (MP4, H.264';

Widget _button(String label) {
  return Semantics(
    container: true,
    button: true,
    label: label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: const SizedBox(width: 160, height: 40),
    ),
  );
}

/// An 800x600 view holding a normal button, one pushed 5000px off the right
/// edge, and one with an opaque layer stacked above it.
Widget _visibilityScreen() {
  return MaterialApp(
    home: Scaffold(
      body: Stack(
        children: <Widget>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[_button('Visible'), _button('Covered')],
          ),
          Align(
            alignment: Alignment.bottomLeft,
            child: Transform.translate(
              offset: const Offset(5000, 0),
              child: _button('Away'),
            ),
          ),
          Positioned(
            left: 0,
            top: 40,
            width: 160,
            height: 40,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: const SizedBox.expand(),
            ),
          ),
        ],
      ),
    ),
  );
}

void _useSmallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

String _lineFor(String snapshot, String label) {
  return snapshot
      .split('\n')
      .firstWhere((String line) => line.contains('"$label"'));
}

Future<String> _snapshotText() async =>
    (await tapirSnapBuild())['snapshot'] as String;

/// The ref-bearing lines of [snapshot], in order.
List<String> _refLines(String snapshot) => snapshot
    .split('\n')
    .where((String line) => line.contains('[ref='))
    .toList();

String _refIn(String line) =>
    RegExp(r'\[ref=(\w+)\]').firstMatch(line)!.group(1)!;

Widget _iconButton({String tooltip = 'Add one Cake'}) =>
    IconButton(tooltip: tooltip, onPressed: () {}, icon: const Icon(Icons.add));

/// A switch and a checkbox whose taps flip their own state, under an icon
/// button that only a tooltip names.
Widget _controls() {
  bool on = false;
  bool checked = false;
  return MaterialApp(
    home: Scaffold(
      body: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) => Column(
          children: <Widget>[
            _iconButton(),
            Switch(
              value: on,
              onChanged: (bool value) => setState(() => on = value),
            ),
            Checkbox(
              value: checked,
              onChanged: (bool? value) => setState(() => checked = value!),
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('tooltip names and control state', () {
    setUp(() {
      RefRegistry.resetForTesting();
      resetSnapshotBaselineForTesting();
    });
    tearDown(() {
      RefRegistry.resetForTesting();
      resetSnapshotBaselineForTesting();
    });

    testWidgets('an icon button is named by its tooltip', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_controls());

      final String snapshot = await _snapshotText();

      expect(
        _refLines(snapshot).first,
        matches(r'^\s*- button "Add one Cake" \[ref=e\d+\]$'),
      );
    });

    testWidgets('a switch and a checkbox show their state after the ref', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_controls());

      final List<String> lines = _refLines(await _snapshotText());

      expect(lines[1], matches(r'- button "" \[ref=e\d+\] \[off\]$'));
      expect(lines[2], matches(r'- checkbox "" \[ref=e\d+\] \[unchecked\]$'));
    });

    testWidgets('a tap on the switch flips [off] to [on]', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_controls());
      final String before = _refLines(await _snapshotText())[1];

      final Future<dynamic> pending = tapirTapHandler(
        'ext.tapir.tap',
        <String, String>{
          'ref': _refIn(before),
          'checkStable': 'false',
          'includeSnapshot': 'false',
        },
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump();
      await pending;
      await tester.pumpAndSettle();

      final String after = _refLines(await _snapshotText())[1];

      expect(after, contains('[ref=${_refIn(before)}] [on]'));
    });

    testWidgets('a checkbox prints mixed and checked, a radio its own', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                Checkbox(tristate: true, value: null, onChanged: (_) {}),
                const Checkbox(value: true, onChanged: null),
                RadioGroup<int>(
                  groupValue: 1,
                  onChanged: (_) {},
                  child: const Column(
                    children: <Widget>[
                      Radio<int>(value: 1),
                      Radio<int>(value: 2),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final List<String> lines = _refLines(await _snapshotText());

      expect(lines[0], endsWith('[mixed]'));
      expect(lines[1], endsWith('[checked]'));
      expect(lines[2], endsWith('[checked]'));
      expect(lines[3], endsWith('[unchecked]'));
    });

    testWidgets('the state comes before the focus marker', (
      WidgetTester tester,
    ) async {
      final FocusNode node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Checkbox(focusNode: node, value: false, onChanged: (_) {}),
          ),
        ),
      );
      node.requestFocus();
      await tester.pump();

      final String line = _refLines(await _snapshotText()).single;

      expect(line, matches(r'\[ref=e\d+\] \[unchecked\] \[focused\]$'));
    });

    testWidgets('a node with a label keeps it and ignores its tooltip', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IconButton(
              tooltip: 'Add one Cake',
              onPressed: () {},
              icon: const Icon(Icons.add, semanticLabel: 'Plus'),
            ),
          ),
        ),
      );

      final String snapshot = await _snapshotText();

      expect(_refLines(snapshot).single, contains('- button "Plus" [ref='));
      expect(snapshot, isNot(contains('Add one Cake')));
    });

    testWidgets('grep matches a tooltip name', (WidgetTester tester) async {
      await tester.pumpWidget(_controls());

      final String grepped =
          (await tapirSnapBuild(grep: 'one Cake'))['snapshot'] as String;

      expect(_refLines(grepped).single, contains('"Add one Cake"'));
    });

    testWidgets('a tooltip on inert content prints as text', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Tooltip(message: 'Synced', child: Icon(Icons.cloud_done)),
          ),
        ),
      );

      expect(await _snapshotText(), contains('- text "Synced"'));
    });

    testWidgets('namesake icon buttons bind by index and count', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[for (int i = 0; i < 3; i++) _iconButton()],
            ),
          ),
        ),
      );

      final List<String> lines = _refLines(await _snapshotText());

      for (int i = 0; i < 3; i++) {
        final RefBinding binding = RefRegistry.lookupBinding(_refIn(lines[i]))!;
        expect(binding.query.semanticsLabel, 'Add one Cake');
        expect(binding.query.matchIndex, i);
        expect(binding.matchCount, 3);
      }
    });

    testWidgets('the ref of an icon button is found again after a rebuild', (
      WidgetTester tester,
    ) async {
      int generation = 0;
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                rebuild = setState;
                // The Padding's render object keeps the ref on an element
                // below the key, so changing the key unmounts it.
                return Padding(
                  padding: EdgeInsets.zero,
                  child: KeyedSubtree(
                    key: ValueKey<int>(generation),
                    child: _iconButton(),
                  ),
                );
              },
            ),
          ),
        ),
      );
      final String ref = _refIn(_refLines(await _snapshotText()).single);
      final Element before = RefRegistry.lookup(ref)!.element;

      rebuild(() => generation = 1);
      await tester.pumpAndSettle();
      final RefEntry entry = resolveRefForAction(ref)!;

      expect(before.mounted, isFalse);
      expect(entry.element.mounted, isTrue);
    });
  });

  group('tapirSnapBuild', () {
    setUp(() {
      RefRegistry.resetForTesting();
      resetSnapshotBaselineForTesting();
    });
    tearDown(() {
      RefRegistry.resetForTesting();
      resetSnapshotBaselineForTesting();
    });

    group('snapshotForAction() with an unknown mode', () {
      Widget screen() {
        return MaterialApp(home: Scaffold(body: _button('Create monitor')));
      }

      testWidgets('is read case-insensitively', (WidgetTester tester) async {
        await tester.pumpWidget(screen());

        final Map<String, dynamic> payload = await snapshotForAction(
          <String, String>{'snapshot': ' Diff '},
        );

        expect(payload['snapshotMode'], equals('diff'));
      });

      testWidgets('is reported in the payload instead of dropped', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());

        final Map<String, dynamic> payload = await snapshotForAction(
          <String, String>{'snapshot': 'delta'},
        );

        expect(payload.containsKey('snapshot'), isFalse);
        expect(payload['snapshotError'], contains('"delta"'));
        expect(payload['snapshotError'], contains('full, diff or none'));
      });
    });

    group('snapshot baseline', () {
      Widget screen() {
        return MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[_button('Create monitor'), _button('Other')],
            ),
          ),
        );
      }

      testWidgets('is empty before the first snapshot', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());

        expect(snapshotBaseline, isNull);
      });

      testWidgets('an unfiltered walk records its own text', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(snapshotBaseline, equals(snapshot));
      });

      testWidgets('a later unfiltered walk replaces the baseline', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());
        await tapirSnapBuild();

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: _button('Create monitor'))),
        );
        final String second = (await tapirSnapBuild())['snapshot'] as String;

        expect(snapshotBaseline, equals(second));
      });

      testWidgets('a filtered walk leaves the baseline alone', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());
        final String full = (await tapirSnapBuild())['snapshot'] as String;

        final String grepped =
            (await tapirSnapBuild(grep: 'Create'))['snapshot'] as String;
        await tapirSnapBuild(maxDepth: 0);
        await tapirSnapBuild(interactiveOnly: true);

        expect(grepped, isNot(equals(full)));
        expect(snapshotBaseline, equals(full));
      });

      testWidgets('a filtered walk does not seed an empty baseline', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());

        await tapirSnapBuild(grep: 'Create');

        expect(snapshotBaseline, isNull);
      });

      testWidgets('a walk with enrichers does not record', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(screen());

        await tapirSnapBuild(includeEnrichers: true);

        expect(snapshotBaseline, isNull);
      });
    });

    group('grep', () {
      testWidgets(
        'falls back to a literal match when the pattern is not a regex',
        (WidgetTester tester) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Column(
                  children: <Widget>[
                    _button(_unbalancedLabel),
                    _button('Something else'),
                  ],
                ),
              ),
            ),
          );

          final Map<String, dynamic> payload = await tapirSnapBuild(
            grep: _unbalancedLabel,
          );
          final String snapshot = payload['snapshot'] as String;

          expect(snapshot, contains(_unbalancedLabel));
          expect(snapshot, isNot(contains('Something else')));
          expect(payload['grepLiteral'], isTrue);
        },
      );

      testWidgets('a valid regex behaves as before and carries no flag', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  _button('Create monitor'),
                  _button('Delete monitor'),
                  _button('Unrelated'),
                ],
              ),
            ),
          ),
        );

        final Map<String, dynamic> payload = await tapirSnapBuild(
          grep: 'Create|Delete',
        );
        final String snapshot = payload['snapshot'] as String;

        expect(snapshot, contains('Create monitor'));
        expect(snapshot, contains('Delete monitor'));
        expect(snapshot, isNot(contains('Unrelated')));
        expect(payload.containsKey('grepLiteral'), isFalse);
      });

      testWidgets('the extension reports the literal fallback too', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: _button(_unbalancedLabel))),
        );

        final developer.ServiceExtensionResponse response =
            await tapirSnapHandler('ext.tapir.snap', const <String, String>{
              'grep': _unbalancedLabel,
            });

        expect(response.errorDetail, isNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        expect(decoded['snapshot'], contains(_unbalancedLabel));
        expect(decoded['grepLiteral'], isTrue);
      });
    });

    group('line breaks in labels and values', () {
      List<String> linesOf(String snapshot) => snapshot.split('\n');

      testWidgets('a label with a newline prints on one line with its ref', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: _button('Have an account?\nSign in')),
          ),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final List<String> lines = linesOf(snapshot);
        final List<String> matching = lines
            .where((String l) => l.contains(r'Have an account?\nSign in'))
            .toList();

        expect(matching, hasLength(1));
        expect(matching.single, contains('[ref=e'));
        expect(
          lines.any((String l) => l.trimLeft().startsWith('Sign in')),
          isFalse,
        );
      });

      testWidgets('a textbox value with a newline prints on one line', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Semantics(
                container: true,
                textField: true,
                label: 'Notes',
                value: 'first\nsecond',
                child: const SizedBox(width: 160, height: 40),
              ),
            ),
          ),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final List<String> lines = linesOf(snapshot);
        final List<String> matching = lines
            .where((String l) => l.contains(r'"first\nsecond"'))
            .toList();

        expect(matching, hasLength(1));
        expect(matching.single, contains('[ref=e'));
        expect(
          lines.any((String l) => l.trimLeft().startsWith('second')),
          isFalse,
        );
      });

      testWidgets('a text line with a newline and a quote stays on one line', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('Say "hi"\nthen leave'))),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final List<String> lines = linesOf(snapshot);
        final List<String> matching = lines
            .where((String l) => l.trimLeft().startsWith('- text "Say'))
            .toList();

        expect(matching, hasLength(1));
        expect(
          matching.single.trim(),
          equals(r'- text "Say \"hi\"\nthen leave"'),
        );
        expect(
          lines.any((String l) => l.trimLeft().startsWith('then leave')),
          isFalse,
        );
      });

      testWidgets('a carriage return is escaped too', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: _button('one\r\ntwo'))),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(snapshot, contains(r'"one\r\ntwo"'));
        expect(snapshot, isNot(contains('\r')));
      });

      testWidgets('a literal backslash n in a label is not read as a newline', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: _button(r'C:\new'))),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(snapshot, contains(r'"C:\\new"'));
      });
    });

    group('visibility markers', () {
      testWidgets('flags a ref-bearing node outside the viewport', (
        WidgetTester tester,
      ) async {
        _useSmallView(tester);
        await tester.pumpWidget(_visibilityScreen());

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(_lineFor(snapshot, 'Away'), endsWith(' [offscreen]'));
        expect(
          _lineFor(snapshot, 'Away'),
          matches(r'\[ref=e\d+\] \[offscreen\]$'),
        );
        expect(_lineFor(snapshot, 'Visible'), isNot(contains('[offscreen]')));
      });

      testWidgets('flags a node whose centre is covered by another widget', (
        WidgetTester tester,
      ) async {
        _useSmallView(tester);
        await tester.pumpWidget(_visibilityScreen());

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(_lineFor(snapshot, 'Covered'), endsWith(' [occluded]'));
        expect(_lineFor(snapshot, 'Visible'), isNot(contains('[occluded]')));
        expect(_lineFor(snapshot, 'Away'), isNot(contains('[occluded]')));
      });

      testWidgets(
        'does not flag a node whose own container claims its centre',
        (WidgetTester tester) async {
          // The container is not painted above the node, so nothing covers it,
          // even though the gate refuses to tap it (the tap would reach the
          // container instead).
          _useSmallView(tester);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    child: Semantics(
                      container: true,
                      button: true,
                      label: 'Inside',
                      onTap: () {},
                      child: const SizedBox(width: 160, height: 40),
                    ),
                  ),
                ),
              ),
            ),
          );

          final String snapshot =
              (await tapirSnapBuild())['snapshot'] as String;

          expect(_lineFor(snapshot, 'Inside'), matches(r'\[ref=e\d+\]$'));
        },
      );

      testWidgets('leaves a healthy screen byte-identical', (
        WidgetTester tester,
      ) async {
        _useSmallView(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[_button('Save'), const Text('Saved')],
              ),
            ),
          ),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(snapshot, equals('- button "Save" [ref=e1]\n- text "Saved"\n'));
      });
    });

    group('focus', () {
      Future<void> setLifecycle(WidgetTester tester, AppLifecycleState state) =>
          tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flutter/lifecycle',
            const StringCodec().encodeMessage(state.toString()),
            (_) {},
          );

      Future<String> snap({String? within, String? grep}) async =>
          (await tapirSnapBuild(within: within, grep: grep))['snapshot']
              as String;

      Widget form({bool autofocus = true}) => MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              TextField(
                autofocus: autofocus,
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              const TextField(decoration: InputDecoration(labelText: 'Name')),
            ],
          ),
        ),
      );

      testWidgets('marks the focused ref line and no other', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(form());
        await tester.pump();

        final String snapshot = await snap();

        expect(
          _lineFor(snapshot, 'Email'),
          matches(r'\[ref=e\d+\] \[focused\]$'),
        );
        expect(_lineFor(snapshot, 'Name'), matches(r'\[ref=e\d+\]$'));
        expect(snapshot, isNot(contains('parked')));
      });

      testWidgets('marks the surviving textbox when the focused one inside it '
          'is collapsed', (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Semantics(
                container: true,
                explicitChildNodes: true,
                textField: true,
                label: 'Outer',
                child: const TextField(autofocus: true),
              ),
            ),
          ),
        );
        await tester.pump();

        final String snapshot = await snap();

        expect('[ref='.allMatches(snapshot), hasLength(1));
        expect(_lineFor(snapshot, 'Outer'), contains('[focused]'));
      });

      testWidgets(
        'parked focus gets one top line naming the node, and no ref is marked',
        (WidgetTester tester) async {
          addTearDown(() => setLifecycle(tester, AppLifecycleState.resumed));
          await tester.pumpWidget(form());
          await tester.pump();
          await setLifecycle(tester, AppLifecycleState.inactive);
          await tester.pump();

          final String snapshot = await snap();

          expect(
            snapshot.split('\n').first,
            '# parked focus: "Email" (a key press gives it back)',
          );
          expect('parked focus'.allMatches(snapshot), hasLength(1));
          expect(snapshot, isNot(contains('[focused]')));

          final String ref = RegExp(r'"Name" \[ref=(\w+)\]')
              .firstMatch(snapshot)!
              .group(1)!;
          expect(await snap(within: ref), isNot(contains('parked')));
          expect(await snap(grep: 'no such label'), isEmpty);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets('parked focus names an icon button by its tooltip', (
        WidgetTester tester,
      ) async {
        addTearDown(() => setLifecycle(tester, AppLifecycleState.resumed));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: IconButton(
                autofocus: true,
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh),
                onPressed: () {},
              ),
            ),
          ),
        );
        await tester.pump();
        await setLifecycle(tester, AppLifecycleState.inactive);
        await tester.pump();

        expect(
          (await snap()).split('\n').first,
          '# parked focus: "Refresh" (a key press gives it back)',
        );
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

      testWidgets(
        'an inactive window with nothing focused leaves the text as it was',
        (WidgetTester tester) async {
          addTearDown(() => setLifecycle(tester, AppLifecycleState.resumed));
          await tester.pumpWidget(form(autofocus: false));
          await tester.pump();
          final String active = await snap();
          await setLifecycle(tester, AppLifecycleState.inactive);
          await tester.pump();

          expect(await snap(), active);
          expect(active, isNot(contains('focus')));
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );
    });

    group('ref bindings', () {
      testWidgets('binds a labelled ref to its label, index and count', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  _button('Save'),
                  _button('Cancel'),
                  _button('Save'),
                ],
              ),
            ),
          ),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final List<String> saveRefs = RegExp(r'"Save" \[ref=(e\d+)\]')
            .allMatches(snapshot)
            .map((RegExpMatch m) => m.group(1)!)
            .toList();
        final String cancelRef = RegExp(r'"Cancel" \[ref=(e\d+)\]')
            .firstMatch(snapshot)!
            .group(1)!;

        expect(saveRefs, hasLength(2));
        for (int i = 0; i < saveRefs.length; i++) {
          final RefBinding? binding = RefRegistry.lookupBinding(saveRefs[i]);
          expect(binding, isNotNull);
          expect(binding!.query.semanticsLabel, equals('Save'));
          expect(binding.query.matchIndex, equals(i));
          expect(binding.matchCount, equals(2));
        }
        final RefBinding? cancel = RefRegistry.lookupBinding(cancelRef);
        expect(cancel!.query.semanticsLabel, equals('Cancel'));
        expect(cancel.query.matchIndex, equals(0));
        expect(cancel.matchCount, equals(1));
      });

      testWidgets('binds a labelled ref to the route it lives on', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: _button('Save'))),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final String ref = RegExp(r'"Save" \[ref=(e\d+)\]')
            .firstMatch(snapshot)!
            .group(1)!;
        final Route<dynamic>? expected = ModalRoute.of(
          tester.element(find.byType(Scaffold)),
        );

        expect(expected, isNotNull);
        expect(RefRegistry.lookupBinding(ref)!.route?.target, same(expected));
      });

      testWidgets('binds no route when the ref lives outside a navigator', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(alignment: Alignment.topLeft, child: _button('Save')),
          ),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final String ref = RegExp(r'"Save" \[ref=(e\d+)\]')
            .firstMatch(snapshot)!
            .group(1)!;

        final RefBinding? binding = RefRegistry.lookupBinding(ref);
        expect(binding, isNotNull);
        expect(binding!.route, isNull);
      });

      testWidgets('leaves a label-less ref unbound', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Semantics(
                container: true,
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {},
                  child: const SizedBox(width: 160, height: 40),
                ),
              ),
            ),
          ),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;
        final String ref = RegExp(r'button "" \[ref=(e\d+)\]')
            .firstMatch(snapshot)!
            .group(1)!;

        expect(RefRegistry.lookup(ref), isNotNull);
        expect(RefRegistry.lookupBinding(ref), isNull);
      });
    });
  });

  group('merged boundary tapOwner note (#60)', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    testWidgets(
      'the issue tree names where the Skip intro control is, under its ref',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final SemanticsHandle handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            mergedStageApp(onStageTap: () {}, onSkip: () {}),
          );

          final String snapshot =
              (await tapirSnapBuild())['snapshot'] as String;

          // The control is 120x40, inset 24px from the bottom-right corner.
          expect(
            snapshot,
            matches(
              RegExp(
                r'button "Skip intro" \[ref=e\d+\]\n\s+'
                r'tapOwner: \{"x":656\.0,"y":536\.0,"w":120\.0,"h":40\.0,'
                r'"centreHandled":true\}',
              ),
            ),
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('a plain button carries no tapOwner note', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: _button('Save'))),
        );

        final String snapshot = (await tapirSnapBuild())['snapshot'] as String;

        expect(snapshot, contains('"Save"'));
        expect(snapshot, isNot(contains('tapOwner')));
      } finally {
        handle.dispose();
      }
    });
  });
}
