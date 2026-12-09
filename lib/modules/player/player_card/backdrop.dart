import "dart:async";
import "dart:isolate";
import "dart:math" as math;
import "dart:typed_data";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:material_color_utilities/material_color_utilities.dart";

/// Static counterpart of Cirro alpha63's material.frag. Keep both saturation
/// passes: the intermediate extended-range clamp makes a single .98 matrix
/// mathematically different for saturated artwork.
class GlassBackdropMaterial {
  /// Cirro uses high-contrast HCT content tones over its material. A stock
  /// surfaceVariant/primary pair is too faint over bright, blurred artwork.
  static ColorScheme readablePalette(ColorScheme colors) {
    // ignore: deprecated_member_use
    final primary = Hct.fromInt(colors.primary.value);
    return colors.copyWith(
      primary: Color(Hct.from(primary.hue, primary.chroma,
              colors.brightness == Brightness.dark ? 90 : 20)
          .toInt()),
      onSurfaceVariant:
          Color.lerp(colors.onSurfaceVariant, colors.onSurface, .75),
    );
  }

  static List<double> _saturate(List<double> rgb, double s) => [
        (.2126 + .7873 * s) * rgb[0] +
            (.7152 - .7152 * s) * rgb[1] +
            (.0722 - .0722 * s) * rgb[2],
        (.2126 - .2126 * s) * rgb[0] +
            (.7152 + .2848 * s) * rgb[1] +
            (.0722 - .0722 * s) * rgb[2],
        (.2126 - .2126 * s) * rgb[0] +
            (.7152 - .7152 * s) * rgb[1] +
            (.0722 + .9278 * s) * rgb[2],
      ];

  static Color washColor(ColorScheme colors) {
    // ignore: deprecated_member_use
    final seed = Hct.fromInt(colors.primary.value);
    // p42.o(..., 30, 80): subdued artwork hue, dark/light HCT tone.
    return Color(Hct.from(seed.hue, math.min(seed.chroma, 24),
            colors.brightness == Brightness.dark ? 30 : 80)
        .toInt());
  }

  static double washAt(double y) {
    final t = ((y - .2) / .6).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t) * .8;
  }

  static Color shade(Color source, double y,
      {required Color wash, required Brightness brightness}) {
    var rgb = _saturate([source.r, source.g, source.b], 1.4)
        .map((c) => c.clamp(-.752941, 1.25098).toDouble())
        .toList();
    rgb = _saturate(rgb, .70);
    final luminance = .2126 * rgb[0] + .7152 * rgb[1] + .0722 * rgb[2];
    // Cirro sets .5 in h44.e/material preview; Moru halves it. We do not
    // enable Moru/refraction or a continuously running mesh renderer.
    final subtraction = .5 * math.pow(math.max(luminance, 0), 1.25);
    final amount = washAt(y);
    final tint = [wash.r, wash.g, wash.b];
    final channels = List.generate(3, (i) {
      var c = math.max(0.0, rgb[i] - subtraction);
      // Flutter supports a light player as well: lift its backdrop so dark
      // labels stay legible; the dark branch follows the original curve.
      if (brightness == Brightness.light) c = 1 - (1 - c) * .58;
      return ((c * (1 - amount) + tint[i] * amount).clamp(.07, .97) * 255)
          .round();
    });
    return Color.fromARGB(255, channels[0], channels[1], channels[2]);
  }
}

/// Render once per artwork/palette/orientation, not once per playback frame.
/// A low-resolution color field + bilinear enlargement keeps the field smooth
/// without the old repeated noise PNG. No visible-grain dither is added.
Future<ui.Image> renderGlassBackdrop(ui.Image artwork,
    {required int height, required ColorScheme colors}) async {
  const width = 96;
  final bounds = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  const sigma = width * .16;
  final padded = bounds.inflate(sigma * 3);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.saveLayer(padded,
      Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma));
  canvas.drawColor(colors.surface, BlendMode.src);
  final source =
      Rect.fromLTWH(0, 0, artwork.width.toDouble(), artwork.height.toDouble());
  final paint = Paint()..filterQuality = FilterQuality.medium;
  void cover(Rect target) {
    final fitted = applyBoxFit(BoxFit.cover, source.size, target.size);
    canvas.drawImageRect(artwork,
        Alignment.center.inscribe(fitted.source, source), target, paint);
  }

  cover(padded);
  // rotation.vert: 1.4/.7/.7 scales, translated secondary instances and
  // 120/70/90s rotations. Freeze a representative frame instead of animating.
  const time = 48.1093; // Cirro's own static rendering time (d44/c44).
  final longest = math.max(width.toDouble(), height.toDouble());
  const parentAngle = -time * 2 * math.pi / 120;
  for (var i = 0; i < 3; i++) {
    final angle = -time * 2 * math.pi / [120, 70, 90][i];
    var offset = [
      Offset.zero,
      Offset(-longest * .125, -longest * .075),
      Offset(longest * .35, -longest * .35),
    ][i];
    if (i == 2) {
      offset = Offset(
          offset.dx * math.cos(parentAngle) - offset.dy * math.sin(parentAngle),
          offset.dx * math.sin(parentAngle) +
              offset.dy * math.cos(parentAngle));
    }
    canvas.save();
    canvas.translate(
        bounds.center.dx + offset.dx, bounds.center.dy + offset.dy);
    canvas.rotate(angle + (i == 2 ? parentAngle : 0));
    final side = longest * (i == 0 ? 1.4 : .7);
    cover(Rect.fromCenter(center: Offset.zero, width: side, height: side));
    canvas.restore();
  }
  canvas.restore();
  final picture = recorder.endRecording();
  ui.Image? blurred;
  try {
    blurred = await picture.toImage(width, height);
    final data = await blurred.toByteData();
    if (data == null) throw StateError("Backdrop pixels unavailable");
    final rgba = await _shadeBackdrop(
      Uint8List.sublistView(data),
      width,
      height,
      // ignore: deprecated_member_use
      GlassBackdropMaterial.washColor(colors).value,
      colors.brightness == Brightness.dark,
    );
    final result = Completer<ui.Image>();
    ui.decodeImageFromPixels(
        rgba, width, height, ui.PixelFormat.rgba8888, result.complete);
    return await result.future;
  } finally {
    blurred?.dispose();
    picture.dispose();
  }
}

Future<Uint8List> _shadeBackdrop(
    Uint8List pixels, int width, int height, int washArgb, bool dark) {
  return Isolate.run(() {
    final rgba = Uint8List(width * height * 4);
    final wash = Color(washArgb);
    final brightness = dark ? Brightness.dark : Brightness.light;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = (y * width + x) * 4;
        final color = GlassBackdropMaterial.shade(
            Color.fromARGB(255, pixels[i], pixels[i + 1], pixels[i + 2]),
            (y + .5) / height,
            wash: wash,
            brightness: brightness);
        rgba[i] = (color.r * 255).round();
        rgba[i + 1] = (color.g * 255).round();
        rgba[i + 2] = (color.b * 255).round();
        rgba[i + 3] = 255;
      }
    }
    return rgba;
  });
}

/// Opaque static glass, using the player's already-resolved cover. Image
/// ownership stays with the player; a clone protects asynchronous rendering.
class PlayerGlassBackdrop extends StatefulWidget {
  const PlayerGlassBackdrop(
      {super.key, required this.artwork, required this.colors});
  final ui.Image? artwork;
  final ColorScheme colors;

  @override
  State<PlayerGlassBackdrop> createState() => _PlayerGlassBackdropState();
}

class _PlayerGlassBackdropState extends State<PlayerGlassBackdrop> {
  ui.Image? _source;
  ui.Image? _prepared;
  Color? _wash;
  Brightness? _brightness;
  Color? _surface;
  int _height = 0;
  int _generation = 0;

  void _prepare(int height) {
    final source = widget.artwork;
    final wash = GlassBackdropMaterial.washColor(widget.colors);
    if (identical(source, _source) &&
        height == _height &&
        wash == _wash &&
        widget.colors.brightness == _brightness &&
        widget.colors.surface == _surface) {
      return;
    }
    _source = source;
    _height = height;
    _wash = wash;
    _brightness = widget.colors.brightness;
    _surface = widget.colors.surface;
    final generation = ++_generation;
    final old = _prepared;
    _prepared = null;
    // RawImage must first release its reference during this frame's rebuild.
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    if (source == null) return;
    final retained = source.clone();
    final colors = widget.colors;
    unawaited(() async {
      try {
        final image =
            await renderGlassBackdrop(retained, height: height, colors: colors);
        if (!mounted || generation != _generation) {
          image.dispose();
          return;
        }
        setState(() => _prepared = image);
      } catch (_) {
        // Keep the smooth, opaque fallback if a driver/image readback fails.
      } finally {
        retained.dispose();
      }
    }());
  }

  @override
  void dispose() {
    ++_generation;
    _prepared?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    // Use the endpoint aspect, not the expanding card size: no per-frame work.
    _prepare((96 * viewport.height / math.max(viewport.width, 1))
        .round()
        .clamp(48, 240));
    return IgnorePointer(
        child: RepaintBoundary(
            child: ClipRect(
                child: Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: widget.colors.surface),
        if (_prepared != null)
          RawImage(
              image: _prepared,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium)
        else
          DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [widget.colors.surface, _wash!],
          ))),
      ],
    ))));
  }
}

/// 封面下方的一次倒影
///
/// 越往下越糊、越淡，糊的程度用「清晰层 + 模糊层」按渐变交叉淡化得到，
/// 比整块统一模糊更像玻璃台面。
class ArtworkReflection extends StatelessWidget {
  final ImageProvider? provider;
  final double width;
  final double height;
  final Widget fallback;

  const ArtworkReflection({
    super.key,
    required this.provider,
    required this.width,
    required this.height,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final provider = this.provider;
    if (provider == null || height <= 0) return const SizedBox.shrink();
    Widget source(double sigma) => ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: Image(
            image: ResizeImage(provider, width: 220),
            width: width,
            height: height,
            fit: BoxFit.cover,
            // 取封面底边做镜像，倒影的第一行才接得上封面最后一行
            alignment: Alignment.bottomCenter,
            errorBuilder: (_, __, ___) => fallback,
          ),
        );
    return SizedBox(
      width: width,
      height: height,
      child: ClipRect(
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, Colors.transparent],
            stops: [0, .82],
          ).createShader(bounds),
          child: Transform.flip(
            flipY: true,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.white],
                    stops: [.1, .62],
                  ).createShader(bounds),
                  child: source(13),
                ),
                ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.white, Colors.transparent],
                    stops: [0, .4],
                  ).createShader(bounds),
                  child: source(2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
