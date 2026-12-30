import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img_lib;

import 'package:tapir/src/extensions/ext_screenshot.dart';
import 'package:tapir/src/ref_registry.dart';
import 'package:tapir/src/utils/error_envelope.dart';

bool _isError(developer.ServiceExtensionResponse response) =>
    response.errorCode != null;

void main() {
  // flutter_test does not paint with a real engine, so the full
  // toImage()/PNG encode/JPEG encode pipeline can hang. We restrict tests
  // to the param-validation + utility paths that do not need rendering.
  // End-to-end screenshot capture is covered by the example/ live drive
  // (`tapir:screenshot --output=...` in the playground sweep).

  group('screenshotHandler — param validation', () {
    testWidgets('errors on malformed rect string', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );
      final response = await screenshotHandler('ext.tapir.screenshot', const {
        'rect': 'not,a,rect',
      });
      expect(_isError(response), isTrue);
      expect(
        response.errorCode,
        developer.ServiceExtensionResponse.invalidParams,
      );
      expect(
        parseEnvelopeFromErrorDetail(response.errorDetail!)!['type'],
        'invalid_param',
      );
    });

    testWidgets('errors on rect with negative dimensions', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );
      final response = await screenshotHandler('ext.tapir.screenshot', const {
        'rect': '0,0,-100,-100',
      });
      expect(_isError(response), isTrue);
    });

    testWidgets('errors on rect with non-numeric tokens', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );
      final response = await screenshotHandler('ext.tapir.screenshot', const {
        'rect': '0,0,foo,bar',
      });
      expect(_isError(response), isTrue);
    });

    testWidgets('errors on rect with wrong field count', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );
      final response = await screenshotHandler('ext.tapir.screenshot', const {
        'rect': '0,0,100',
      });
      expect(_isError(response), isTrue);
    });

    testWidgets('errors on unknown ref', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );
      final response = await screenshotHandler('ext.tapir.screenshot', const {
        'ref': 'e999',
      });
      expect(_isError(response), isTrue);
    });
  });

  group('registerScreenshotExtension', () {
    test('runs without throwing twice in a row (hot-restart safe)', () {
      registerScreenshotExtension();
      registerScreenshotExtension();
    });
  });

  group('encodeToJpeg', () {
    Uint8List buildSamplePng() {
      final image = img_lib.Image(width: 4, height: 4);
      img_lib.fill(image, color: img_lib.ColorRgb8(200, 50, 50));
      return Uint8List.fromList(img_lib.encodePng(image));
    }

    test('returns non-empty JPEG bytes for a valid PNG input', () {
      final png = buildSamplePng();
      final jpeg = encodeToJpeg(png, quality: 70);
      expect(jpeg, isA<Uint8List>());
      expect(jpeg.length, greaterThan(0));
      // JPEG magic bytes: SOI = 0xFFD8
      expect(jpeg[0], equals(0xFF));
      expect(jpeg[1], equals(0xD8));
    });

    test('quality boundary: 1 is accepted', () {
      final png = buildSamplePng();
      final jpeg = encodeToJpeg(png, quality: 1);
      expect(jpeg.length, greaterThan(0));
    });

    test('quality boundary: 100 is accepted', () {
      final png = buildSamplePng();
      final jpeg = encodeToJpeg(png, quality: 100);
      expect(jpeg.length, greaterThan(0));
    });

    test('throws ArgumentError when quality is below 1', () {
      final png = buildSamplePng();
      expect(
        () => encodeToJpeg(png, quality: 0),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('throws ArgumentError when quality is above 100', () {
      final png = buildSamplePng();
      expect(
        () => encodeToJpeg(png, quality: 101),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('throws ArgumentError when input is not valid PNG data', () {
      expect(
        () => encodeToJpeg(Uint8List.fromList(<int>[0, 1, 2, 3]), quality: 70),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  // =========================================================================
  // End-to-end capture — covers the rasterise + encode path. `runAsync` is
  // required because `toImage()` schedules native engine work that
  // FakeAsync's clock cannot drive. We wrap a real `RepaintBoundary` over
  // the pumped widget so the screenshot handler's repaint-boundary lookup
  // resolves successfully.
  // =========================================================================
  group('cropOfBoundaryPicture', () {
    const Rect bounds = Rect.fromLTWH(20, 10, 10, 5);

    test('is at 2 pixels per logical pixel on a full-scale picture', () {
      expect(
        cropOfBoundaryPicture(bounds, const Size(100, 50), 200, 100),
        const Rect.fromLTWH(40, 20, 20, 10),
      );
      // The picture's size is rounded up, which is not a different scale.
      expect(
        cropOfBoundaryPicture(bounds, const Size(40.25, 20), 81, 40),
        const Rect.fromLTWH(40, 20, 20, 10),
      );
    });

    test('follows a picture the engine shrank to the texture limit', () {
      expect(
        cropOfBoundaryPicture(bounds, const Size(100, 20000), 50, 10000),
        const Rect.fromLTWH(10, 5, 5, 2.5),
      );
    });
  });

  group('screenshotHandler — end-to-end capture', () {
    testWidgets('captures the root viewport as JPEG by default', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(200, 100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const RepaintBoundary(
          child: ColoredBox(color: Color(0xFFFF0000), child: SizedBox.expand()),
        ),
      );

      developer.ServiceExtensionResponse? response;
      await tester.runAsync(() async {
        response = await screenshotHandler(
          'ext.tapir.screenshot',
          const <String, String>{},
        );
      });

      expect(_isError(response!), isFalse);
      expect(response!.result, isNotNull);
      expect(response!.result, contains('"format":"jpeg"'));
      expect(response!.result, contains('"width"'));
      expect(response!.result, contains('"height"'));
      expect(response!.result, contains('"base64"'));
    });

    testWidgets('captures the root viewport as PNG when format=png', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(200, 100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const RepaintBoundary(
          child: ColoredBox(color: Color(0xFF00FF00), child: SizedBox.expand()),
        ),
      );

      developer.ServiceExtensionResponse? response;
      await tester.runAsync(() async {
        response = await screenshotHandler(
          'ext.tapir.screenshot',
          const <String, String>{'format': 'png'},
        );
      });

      expect(_isError(response!), isFalse);
      expect(response!.result, contains('"format":"png"'));
    });

    testWidgets('honours --quality flag on JPEG encode', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(200, 100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const RepaintBoundary(
          child: ColoredBox(color: Color(0xFF0000FF), child: SizedBox.expand()),
        ),
      );

      developer.ServiceExtensionResponse? response;
      await tester.runAsync(() async {
        response = await screenshotHandler(
          'ext.tapir.screenshot',
          const <String, String>{'format': 'jpeg', 'quality': '30'},
        );
      });

      expect(_isError(response!), isFalse);
      expect(response!.result, contains('"format":"jpeg"'));
    });
  });

  group('screenshotHandler image size', () {
    for (final double dpr in <double>[1, 2, 3]) {
      testWidgets('is 2 pixels per logical pixel at a ratio of $dpr', (
        WidgetTester tester,
      ) async {
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = const Size(200, 100) * dpr;
        addTearDown(tester.view.reset);
        // A box under the view, and one under a boundary of its own.
        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: <Widget>[
                SizedBox(key: Key('plain'), width: 40, height: 20),
                RepaintBoundary(
                  child: SizedBox(key: Key('bounded'), width: 40, height: 20),
                ),
              ],
            ),
          ),
        );
        Future<List<Object?>> sizeOf([String? key]) async {
          final Map<String, String> params = <String, String>{'format': 'png'};
          if (key != null) {
            final Element element = tester.element(find.byKey(Key(key)));
            params['ref'] = RefRegistry.register(
              rect: Rect.zero,
              element: element,
              groupId: 'g',
              isTextField: false,
            );
          }
          final developer.ServiceExtensionResponse? response = await tester
              .runAsync(
                () => screenshotHandler('ext.tapir.screenshot', params),
              );
          final Map<String, dynamic> decoded =
              jsonDecode(response!.result!) as Map<String, dynamic>;

          return <Object?>[decoded['width'], decoded['height']];
        }

        expect(await sizeOf(), <int>[400, 200]);
        expect(await sizeOf('plain'), <int>[80, 40]);
        expect(await sizeOf('bounded'), <int>[80, 40]);
      });
    }
  });

  group('screenshotHandler without debug layers (profile build)', () {
    setUp(() {
      RefRegistry.resetForTesting();
      screenshotWithoutDebugLayers = true;
    });
    tearDown(() {
      RefRegistry.resetForTesting();
      screenshotWithoutDebugLayers = false;
    });

    Future<developer.ServiceExtensionResponse> call(
      WidgetTester tester,
      Map<String, String> params,
    ) async {
      final developer.ServiceExtensionResponse? response = await tester
          .runAsync(() {
            final Future<developer.ServiceExtensionResponse> pending =
                screenshotHandler('ext.tapir.screenshot', params);
            // The screen route waits for a frame, and this harness only draws
            // one when it is told to.
            tester.binding
              ..handleBeginFrame(null)
              ..handleDrawFrame();
            return pending;
          });
      return response!;
    }

    Future<img_lib.Image> shoot(
      WidgetTester tester, [
      Map<String, String> params = const <String, String>{},
    ]) async {
      final developer.ServiceExtensionResponse response = await call(
        tester,
        <String, String>{'format': 'png', ...params},
      );
      expect(response.errorDetail, isNull);
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      return img_lib.decodePng(base64Decode(decoded['base64'] as String))!;
    }

    String refOf(WidgetTester tester, String key) => RefRegistry.register(
      rect: Rect.zero,
      element: tester.element(find.byKey(Key(key), skipOffstage: false)),
      groupId: 'g',
      isTextField: false,
    );

    List<int> pixel(img_lib.Image image, int x, int y) {
      final img_lib.Pixel p = image.getPixel(x, y);
      return <int>[p.r.toInt(), p.g.toInt(), p.b.toInt()];
    }

    const List<int> red = <int>[255, 0, 0];
    const List<int> blue = <int>[0, 0, 255];

    testWidgets('captures the whole screen, what is painted above the '
        'outermost RepaintBoundary included', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(600, 300);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: RepaintBoundary(
                  child: ColoredBox(color: Color(0xFFFF0000)),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                width: 20,
                height: 20,
                child: ColoredBox(color: Color(0xFF0000FF)),
              ),
            ],
          ),
        ),
      );

      final img_lib.Image image = await shoot(tester);

      expect(<int>[image.width, image.height], <int>[400, 200]);
      expect(pixel(image, 10, 10), blue);
      expect(pixel(image, 100, 100), red);
    });

    testWidgets('two whole-screen captures at once both show the screen', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(600, 300);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fill(child: ColoredBox(color: Color(0xFFFF0000))),
              Positioned(
                left: 0,
                top: 0,
                width: 20,
                height: 20,
                child: ColoredBox(color: Color(0xFF0000FF)),
              ),
            ],
          ),
        ),
      );

      final List<developer.ServiceExtensionResponse>? responses = await tester
          .runAsync(() async {
            bool done = false;
            final Future<List<developer.ServiceExtensionResponse>> both =
                Future.wait(<Future<developer.ServiceExtensionResponse>>[
                  for (int i = 0; i < 2; i++)
                    screenshotHandler(
                      'ext.tapir.screenshot',
                      const <String, String>{'format': 'png'},
                    ),
                ]).whenComplete(() => done = true);
            // A queued capture needs a frame of its own.
            while (!done) {
              tester.binding
                ..handleBeginFrame(null)
                ..handleDrawFrame();
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            return both;
          });

      for (final developer.ServiceExtensionResponse response in responses!) {
        expect(response.errorDetail, isNull);
        final Map<String, dynamic> decoded =
            jsonDecode(response.result!) as Map<String, dynamic>;
        final img_lib.Image image = img_lib.decodePng(
          base64Decode(decoded['base64'] as String),
        )!;
        expect(<int>[image.width, image.height], <int>[400, 200]);
        expect(pixel(image, 10, 10), blue);
        expect(pixel(image, 100, 100), red);
      }
    });

    testWidgets('captures a ref at 2 pixels per logical pixel, with and '
        'without a RepaintBoundary around it', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(600, 300);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ColoredBox(
                key: Key('plain'),
                color: Color(0xFFFF0000),
                child: SizedBox(width: 40, height: 20),
              ),
              RepaintBoundary(
                child: ColoredBox(
                  key: Key('bounded'),
                  color: Color(0xFF0000FF),
                  child: SizedBox(width: 40, height: 20),
                ),
              ),
            ],
          ),
        ),
      );

      final img_lib.Image plain = await shoot(tester, <String, String>{
        'ref': refOf(tester, 'plain'),
      });
      final img_lib.Image bounded = await shoot(tester, <String, String>{
        'ref': refOf(tester, 'bounded'),
      });

      expect(<int>[plain.width, plain.height], <int>[80, 40]);
      expect(pixel(plain, 40, 20), red);
      expect(<int>[bounded.width, bounded.height], <int>[80, 40]);
      expect(pixel(bounded, 40, 20), blue);
    });

    testWidgets('crops a sub-rect out of a RepaintBoundary', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              child: Row(
                key: Key('halves'),
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ColoredBox(
                    color: Color(0xFFFF0000),
                    child: SizedBox(width: 20, height: 20),
                  ),
                  ColoredBox(
                    color: Color(0xFF0000FF),
                    child: SizedBox(width: 20, height: 20),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final img_lib.Image image = await shoot(tester, <String, String>{
        'ref': refOf(tester, 'halves'),
        'rect': '20,0,10,5',
      });

      expect(<int>[image.width, image.height], <int>[20, 10]);
      expect(pixel(image, 0, 0), blue);
      expect(pixel(image, 19, 9), blue);
    });

    testWidgets('says so when the RepaintBoundary was never painted', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const Offstage(
          child: RepaintBoundary(
            child: SizedBox(key: Key('hidden'), width: 40, height: 20),
          ),
        ),
      );

      final developer.ServiceExtensionResponse response = await call(
        tester,
        <String, String>{'ref': refOf(tester, 'hidden')},
      );

      expect(response.errorDetail, contains('never been painted'));
    });
  });

  group('screenshotHandler — geometry mode', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    testWidgets('reports the viewport rect when no ref is supplied', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(400, 200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const SizedBox.expand());

      final developer.ServiceExtensionResponse response =
          await screenshotHandler(
            'ext.tapir.screenshot',
            const <String, String>{'geometry': 'true'},
          );

      expect(_isError(response), isFalse);
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      final Map<String, dynamic> rect = decoded['rect'] as Map<String, dynamic>;
      // Logical pixels, so the physical 400x200 at DPR 2 is 200x100.
      expect(rect['x'], equals(0.0));
      expect(rect['y'], equals(0.0));
      expect(rect['width'], equals(200.0));
      expect(rect['height'], equals(100.0));
      expect(decoded['devicePixelRatio'], equals(2.0));
    });

    testWidgets('reports the ref rect in viewport coordinates', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(left: 30, top: 40),
            child: SizedBox(width: 100, height: 50, child: Placeholder()),
          ),
        ),
      );

      final Element element = tester.element(find.byType(Placeholder));
      final String ref = RefRegistry.register(
        rect: const Rect.fromLTWH(0, 0, 1, 1),
        element: element,
        groupId: 'g',
        isTextField: false,
      );

      final developer.ServiceExtensionResponse response =
          await screenshotHandler('ext.tapir.screenshot', <String, String>{
            'ref': ref,
            'geometry': 'true',
          });

      expect(_isError(response), isFalse);
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      final Map<String, dynamic> rect = decoded['rect'] as Map<String, dynamic>;
      // The stale cached rect on the RefEntry is ignored: geometry re-reads
      // the live render box, which is where the widget actually is.
      expect(rect['x'], equals(30.0));
      expect(rect['y'], equals(40.0));
      expect(rect['width'], equals(100.0));
      expect(rect['height'], equals(50.0));
    });

    testWidgets('offsets a sub-rect by the ref origin', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(left: 30, top: 40),
            child: SizedBox(width: 100, height: 50, child: Placeholder()),
          ),
        ),
      );

      final Element element = tester.element(find.byType(Placeholder));
      final String ref = RefRegistry.register(
        rect: const Rect.fromLTWH(0, 0, 1, 1),
        element: element,
        groupId: 'g',
        isTextField: false,
      );

      final developer.ServiceExtensionResponse response =
          await screenshotHandler('ext.tapir.screenshot', <String, String>{
            'ref': ref,
            'rect': '5,10,20,15',
            'geometry': 'true',
          });

      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      final Map<String, dynamic> rect = decoded['rect'] as Map<String, dynamic>;
      expect(rect['x'], equals(35.0));
      expect(rect['y'], equals(50.0));
      expect(rect['width'], equals(20.0));
      expect(rect['height'], equals(15.0));
    });

    testWidgets('errors on an unknown ref instead of guessing a region', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(const SizedBox.expand());

      final developer.ServiceExtensionResponse response =
          await screenshotHandler(
            'ext.tapir.screenshot',
            const <String, String>{'ref': 'e999', 'geometry': 'true'},
          );

      expect(_isError(response), isTrue);
      expect(response.errorDetail ?? '', contains('e999'));
    });
  });

  group('screenshotHandler — geometry refusals', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    testWidgets('a ref whose render object is not a RenderBox is refused', (
      WidgetTester tester,
    ) async {
      // A sliver has no localToGlobal answer worth clipping to, and a clip
      // computed from a stale cached rect would crop the wrong region of the
      // screen while still returning a plausible PNG.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            slivers: <Widget>[SliverToBoxAdapter(child: SizedBox(height: 40))],
          ),
        ),
      );

      final Element sliver = tester.element(
        find.byType(SliverToBoxAdapter, skipOffstage: false),
      );
      final String ref = RefRegistry.register(
        rect: const Rect.fromLTWH(0, 0, 100, 40),
        element: sliver,
        groupId: 'g',
        isTextField: false,
      );

      final developer.ServiceExtensionResponse response =
          await screenshotHandler('ext.tapir.screenshot', <String, String>{
            'ref': ref,
            'geometry': 'true',
          });

      expect(response.result, isNull);
      expect(response.errorDetail, contains('no live rect'));
    });
  });

  group('screenshotHandler ref resolution', () {
    setUp(RefRegistry.resetForTesting);
    tearDown(RefRegistry.resetForTesting);

    testWidgets('a q-handle resolves, as both surfaces promise it does', (
      WidgetTester tester,
    ) async {
      // The CLI help and the MCP schema both say `ref` takes "an e<N> token
      // from tapir_snap or a q<N> handle from tapir_find", but the resolver
      // only ever consulted the e space, so a q handle came back with "not
      // found in RefRegistry. Call ext.tapir.snapshot first", which is the
      // wrong recovery for a query handle.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: Text('Capture me')),
        ),
      );

      final String ref = RefRegistry.registerQuery(
        const TapirQuery(text: 'Capture me'),
      );
      expect(ref, startsWith('q'));

      final developer.ServiceExtensionResponse response =
          await screenshotHandler('ext.tapir.screenshot', <String, String>{
            'ref': ref,
            'geometry': 'true',
          });

      expect(
        response.result,
        isNotNull,
        reason: 'q-handle rejected: ${response.errorDetail}',
      );
      final Map<String, dynamic> decoded =
          jsonDecode(response.result!) as Map<String, dynamic>;
      expect(decoded['rect'], isA<Map<String, dynamic>>());
    });

    testWidgets('a key selector captures the keyed widget; two are refused', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: <Widget>[
              SizedBox(key: Key('card'), width: 120, height: 40),
              Text('Twice'),
              Text('Twice'),
            ],
          ),
        ),
      );
      Future<developer.ServiceExtensionResponse> geometryOf(String ref) =>
          screenshotHandler('ext.tapir.screenshot', <String, String>{
            'ref': ref,
            'geometry': 'true',
          });

      final Map<String, dynamic> decoded = jsonDecode(
        (await geometryOf('key=card')).result!,
      ) as Map<String, dynamic>;
      expect((decoded['rect'] as Map<String, dynamic>)['width'], 120);

      expect(
        parseEnvelopeFromErrorDetail(
          (await geometryOf('text=Twice')).errorDetail!,
        )!['type'],
        'refused',
      );
    });

    testWidgets('an unknown ref names both token spaces in the recovery', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(const SizedBox.shrink());

      final developer.ServiceExtensionResponse response =
          await screenshotHandler(
            'ext.tapir.screenshot',
            const <String, String>{'ref': 'e999', 'geometry': 'true'},
          );

      expect(response.errorDetail, contains('ext.tapir.find'));
    });
  });
}
