import "dart:convert";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:material_color_utilities/material_color_utilities.dart";

class VinylColor {
  VinylColor(int argb, this.population) : hct = Hct.fromInt(argb);
  final Hct hct;
  final double population;
}

class VinylTexture {
  VinylTexture(this.file, this.colors);
  final String file;
  final List<VinylColor> colors;
}

class VinylMatch {
  const VinylMatch(this.asset, this.rgbOffset);
  final String asset;
  final List<double> rgbOffset;

  ColorFilter get filter => ColorFilter.matrix([
        1,
        0,
        0,
        0,
        rgbOffset[0],
        0,
        1,
        0,
        0,
        rgbOffset[1],
        0,
        0,
        1,
        0,
        rgbOffset[2],
        0,
        0,
        0,
        1,
        0,
      ]);
}

/// Minimum-cost transport, not nearest accent or a greedy pairing. Residual
/// reverse edges let later flows repair earlier choices in multi-color records.
double vinylEarthMoverDistance(List<VinylColor> a, List<VinylColor> b) {
  if (a.isEmpty || b.isEmpty) return double.infinity;
  final n = a.length + b.length + 2;
  final sink = n - 1;
  final capacity = List.generate(n, (_) => List.filled(n, 0.0));
  final cost = List.generate(n, (_) => List.filled(n, 0.0));
  void edge(int from, int to, double cap, double price) {
    capacity[from][to] = cap;
    cost[from][to] = price;
    cost[to][from] = -price;
  }

  final ta = a.fold<double>(0, (n, c) => n + c.population);
  final tb = b.fold<double>(0, (n, c) => n + c.population);
  if (ta <= 0 || tb <= 0) return double.infinity;
  for (var i = 0; i < a.length; i++) {
    edge(0, i + 1, a[i].population / ta, 0);
    for (var j = 0; j < b.length; j++) {
      edge(i + 1, a.length + j + 1, 1, vinylColorDistance(a[i].hct, b[j].hct));
    }
  }
  for (var j = 0; j < b.length; j++) {
    edge(a.length + j + 1, sink, b[j].population / tb, 0);
  }
  var total = 0.0;
  var flow = 0.0;
  while (flow < 1 - 1e-9) {
    final distance = List.filled(n, double.infinity)..[0] = 0;
    final previous = List.filled(n, -1);
    for (var iteration = 0; iteration < n - 1; iteration++) {
      var changed = false;
      for (var u = 0; u < n; u++) {
        if (!distance[u].isFinite) continue;
        for (var v = 0; v < n; v++) {
          final candidate = distance[u] + cost[u][v];
          if (capacity[u][v] > 1e-9 && candidate < distance[v] - 1e-9) {
            distance[v] = candidate;
            previous[v] = u;
            changed = true;
          }
        }
      }
      if (!changed) break;
    }
    if (previous[sink] < 0) return double.infinity;
    var amount = 1 - flow;
    for (var v = sink; v != 0; v = previous[v]) {
      amount = math.min(amount, capacity[previous[v]][v]);
    }
    for (var v = sink; v != 0; v = previous[v]) {
      final u = previous[v];
      capacity[u][v] -= amount;
      capacity[v][u] += amount;
    }
    total += amount * distance[sink];
    flow += amount;
  }
  return total;
}

double vinylColorDistance(Hct a, Hct b) {
  final raw = (a.hue - b.hue).abs();
  final angle = math.min(raw, 360 - raw) * math.pi / 180;
  final hue = 2 * math.sqrt(a.chroma * b.chroma) * math.sin(angle / 2);
  return math.sqrt(hue * hue +
      math.pow(a.chroma - b.chroma, 2) +
      math.pow(a.tone - b.tone, 2));
}

class VinylMatcher {
  static Future<List<VinylTexture>>? _catalog;
  static final _cache = <String, VinylMatch>{};
  static const fallback =
      VinylMatch("assets/vinyl/obsidian-black.webp", [0, 0, 0]);

  static Future<List<VinylTexture>> catalog() => _catalog ??= () async {
        final json = jsonDecode(
            await rootBundle.loadString("assets/vinyl/catalog.json"));
        final records = (json["records"] as List)
            .map((row) => VinylTexture(
                  row["file"] as String,
                  (row["colors"] as List)
                      .map((c) => VinylColor(c["argb"] as int,
                          (c["population"] as num).toDouble()))
                      .toList(),
                ))
            .toList()
          ..sort((a, b) => a.file.compareTo(b.file));
        return records;
      }();

  static VinylMatch select(
      List<VinylColor> palette, List<VinylTexture> records) {
    if (palette.isEmpty || records.isEmpty) return fallback;
    final cover = [...palette]
      ..sort((a, b) => b.population.compareTo(a.population));
    VinylTexture? best;
    var score = double.infinity;
    for (final record in [...records]
      ..sort((a, b) => a.file.compareTo(b.file))) {
      if (record.colors.isEmpty) continue;
      final colors = [...record.colors]
        ..sort((a, b) => b.population.compareTo(a.population));
      final value = vinylEarthMoverDistance(cover, colors) +
          .5 * vinylColorDistance(cover.first.hct, colors.first.hct);
      if (value < score - 1e-9) {
        score = value;
        best = record;
      }
    }
    if (best == null) return fallback;
    final body = ([...best.colors]
          ..sort((a, b) => b.population.compareTo(a.population)))
        .first
        .hct;
    final seed = cover.first.hct;
    final hueDelta = ((seed.hue - body.hue + 540) % 360 - 180).clamp(-6.0, 6.0);
    final adjusted = Hct.from(
        body.hue + hueDelta,
        body.chroma + (seed.chroma - body.chroma).clamp(-4.0, 4.0),
        body.tone + (seed.tone - body.tone).clamp(-3.0, 3.0));
    final original = body.toInt();
    final tinted = adjusted.toInt();
    return VinylMatch("assets/vinyl/${best.file}", [
      for (final shift in [16, 8, 0])
        (((tinted >> shift) & 255) - ((original >> shift) & 255))
            .toDouble()
            .clamp(-10, 10),
    ]);
  }

  static Future<VinylMatch> forImage(ui.Image image) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        const Rect.fromLTWH(0, 0, 32, 32),
        Paint());
    final picture = recorder.endRecording();
    ui.Image? preview;
    try {
      preview = await picture.toImage(32, 32);
      final bytes = await preview.toByteData();
      if (bytes == null) return fallback;
      final pixels = <int>[];
      for (var i = 0; i < bytes.lengthInBytes; i += 4) {
        if (bytes.getUint8(i + 3) < 192) continue;
        pixels.add(0xFF000000 |
            (bytes.getUint8(i) << 16) |
            (bytes.getUint8(i + 1) << 8) |
            bytes.getUint8(i + 2));
      }
      if (pixels.isEmpty) return fallback;
      final result = await QuantizerCelebi().quantize(pixels, 4);
      final entries = result.colorToCount.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      final key = entries.map((e) => "${e.key}:${e.value}").join(",");
      if (_cache.containsKey(key)) return _cache[key]!;
      final match = select(
          entries.map((e) => VinylColor(e.key, e.value.toDouble())).toList(),
          await catalog());
      if (_cache.length >= 128) _cache.remove(_cache.keys.first);
      return _cache[key] = match;
    } finally {
      preview?.dispose();
      picture.dispose();
    }
  }
}
