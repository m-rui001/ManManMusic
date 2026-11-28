import "dart:typed_data";
import "dart:ui" as ui;

import "package:bobomusic/constants/theme_color.dart";
import "package:bobomusic/modules/player/player_card/backdrop.dart";
import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_color_utilities/material_color_utilities.dart";

Color pixel(ByteData bytes, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return Color.fromARGB(bytes.getUint8(i + 3), bytes.getUint8(i),
      bytes.getUint8(i + 1), bytes.getUint8(i + 2));
}

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

Future<ui.Image> solid(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawPaint(Paint()..color = color);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(1, 1);
  } finally {
    picture.dispose();
  }
}

Future<ui.Image> loadedBackdrop(WidgetTester tester) async {
  for (var i = 0; i < 80; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump();
    final raw = find.byType(RawImage);
    if (raw.evaluate().isNotEmpty) {
      final image = tester.widget<RawImage>(raw.first).image;
      if (image != null) return image;
    }
  }
  throw StateError("Glass backdrop did not complete");
}

void main() {
  test("材质像素与独立计算的 Cirro shader 回归样本一致", () {
    const fixtures = [
      (Color(0xFFFF0000), 0.0, Color(0xFFDE1212)),
      (Colors.white, 0.0, Color(0xFF7F8080)),
      (Colors.black, 0.0, Color(0xFF121212)),
      (Color(0xFFCC4D1A), .5, Color(0xFF7D3821)),
      (Color(0xFF1E8CF0), 1.0, Color(0xFF385568)),
    ];
    for (final (source, y, expected) in fixtures) {
      expect(
          GlassBackdropMaterial.shade(source, y,
              wash: const Color(0xFF465453), brightness: Brightness.dark),
          expected);
    }
    expect(GlassBackdropMaterial.washAt(0), 0);
    expect(GlassBackdropMaterial.washAt(.5), closeTo(.4, .00001));
    expect(GlassBackdropMaterial.washAt(1), .8);
  });

  test("底部 wash 采用深浅色 HCT 30/80，不把封面硬染成固定蓝灰", () {
    for (final brightness in Brightness.values) {
      final colors = GlassBackdropMaterial.readablePalette(
          buildAppTheme(Colors.teal, brightness).colorScheme);
      final wash = GlassBackdropMaterial.washColor(colors);
      // ignore: deprecated_member_use
      expect(Hct.fromInt(wash.value).tone,
          closeTo(brightness == Brightness.dark ? 30 : 80, .5));
    }
    final teal = GlassBackdropMaterial.washColor(
        buildAppTheme(Colors.teal, Brightness.dark).colorScheme);
    final red = GlassBackdropMaterial.washColor(
        buildAppTheme(Colors.red, Brightness.dark).colorScheme);
    expect(teal, isNot(red));
  });

  testWidgets("玻璃背景不叠噪点，保持平滑不透明且不拦截点击", (tester) async {
    final key = GlobalKey();
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: SizedBox(
      width: 320,
      height: 600,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: RepaintBoundary(
            key: key,
            child: PlayerGlassBackdrop(
              artwork: null,
              colors: buildAppTheme(Colors.teal, Brightness.dark).colorScheme,
            )),
      ),
    ))));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await tester.runAsync(() => boundary.toImage());
    final bytes = (await tester.runAsync(() => image!.toByteData()))!;
    for (var x = 1; x < image!.width; x++) {
      final a = pixel(bytes, image.width, x - 1, 240);
      final b = pixel(bytes, image.width, x, 240);
      expect(b.a, 1);
      expect((a.r - b.r).abs(), lessThanOrEqualTo(2 / 255));
      expect((a.g - b.g).abs(), lessThanOrEqualTo(2 / 255));
      expect((a.b - b.b).abs(), lessThanOrEqualTo(2 / 255));
    }
    image.dispose();
    await tester.tapAt(tester.getCenter(find.byType(PlayerGlassBackdrop)));
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets("材质缓存不随重建重算，换歌/旋转/退出不会复用或泄漏旧图", (tester) async {
    final source = (await tester.runAsync(() => solid(Colors.teal)))!;
    final next = (await tester.runAsync(() => solid(Colors.orange)))!;
    final key = GlobalKey();
    Widget host(ui.Image? image, {Size size = const Size(320, 600)}) =>
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: size),
            child: SizedBox(
              width: 320,
              height: 600,
              child: PlayerGlassBackdrop(
                  key: key,
                  artwork: image,
                  colors:
                      buildAppTheme(Colors.teal, Brightness.dark).colorScheme),
            ),
          ),
        );
    await tester.pumpWidget(host(source));
    final prepared = await loadedBackdrop(tester);
    expect(source.debugDisposed, isFalse);
    await tester.pumpWidget(host(source));
    expect(
        tester.widget<RawImage>(find.byType(RawImage)).image, same(prepared));
    await tester.pumpWidget(host(source, size: const Size(600, 320)));
    expect(prepared.debugDisposed, isTrue);
    final landscape = await loadedBackdrop(tester);
    expect(landscape.height, 51);
    await tester.pumpWidget(host(next));
    expect(landscape.debugDisposed, isTrue);
    final changed = await loadedBackdrop(tester);
    expect(changed, isNot(same(prepared)));
    await tester.pumpWidget(host(null));
    expect(changed.debugDisposed, isTrue);
    expect(find.byType(RawImage), findsNothing);
    // Start another request, dispose the source owner and the widget before
    // its asynchronous readback completes. The retained clone must suffice.
    await tester.pumpWidget(host(next));
    next.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    source.dispose();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets("黑白极端和透明封面经模糊材质处理后保持可读与平滑", (tester) async {
    for (final brightness in Brightness.values) {
      for (final cover in [
        Colors.black,
        Colors.white,
        Colors.transparent,
        Colors.red,
        Colors.green,
        Colors.blue,
        Colors.yellow
      ]) {
        final colors = GlassBackdropMaterial.readablePalette(
            buildAppTheme(Colors.teal, brightness).colorScheme);
        await tester.runAsync(() async {
          final source = await solid(cover);
          final prepared =
              await renderGlassBackdrop(source, height: 180, colors: colors);
          source.dispose();
          try {
            final bytes = (await prepared.toByteData())!;
            for (final y in [108, 144, 171]) {
              final color = pixel(bytes, prepared.width, 48, y);
              expect(color.a, 1);
              expect(
                  contrast(colors.onSurface, color), greaterThanOrEqualTo(4.5),
                  reason: "$brightness / $cover / y=$y");
              expect(contrast(colors.onSurfaceVariant, color),
                  greaterThanOrEqualTo(4.5),
                  reason: "secondary $brightness / $cover / y=$y");
              expect(contrast(colors.primary, color), greaterThanOrEqualTo(4.5),
                  reason: "collection $brightness / $cover / y=$y");
            }
            for (var x = 1; x < prepared.width; x++) {
              final a = pixel(bytes, prepared.width, x - 1, 120);
              final b = pixel(bytes, prepared.width, x, 120);
              expect(b.a, 1);
              expect((a.r - b.r).abs(), lessThanOrEqualTo(2 / 255));
              expect((a.g - b.g).abs(), lessThanOrEqualTo(2 / 255));
              expect((a.b - b.b).abs(), lessThanOrEqualTo(2 / 255));
            }
            // Blur must not introduce dark/transparent borders.
            expect(pixel(bytes, prepared.width, 0, 0).a, 1);
            expect(pixel(bytes, prepared.width, 95, 179).a, 1);
          } finally {
            prepared.dispose();
          }
        });
      }
    }
  });
}
