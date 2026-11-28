import "package:bobomusic/modules/player/player_card/vinyl_matcher.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("EMD uses populations, is symmetric and ignores cluster ordering", () {
    final red = VinylColor(0xFFAA2222, 9);
    final blue = VinylColor(0xFF2222AA, 1);
    expect(vinylEarthMoverDistance([red, blue], [blue, red]), closeTo(0, 1e-7));
    final reversed = [VinylColor(0xFFAA2222, 1), VinylColor(0xFF2222AA, 9)];
    final distance = vinylEarthMoverDistance([red, blue], reversed);
    expect(distance, greaterThan(0));
    expect(distance,
        closeTo(vinylEarthMoverDistance(reversed, [red, blue]), 1e-7));
    expect(vinylEarthMoverDistance([], [red]), double.infinity);
  });

  test("dominant body wins over a small matching accent; ties use filename",
      () {
    final cover = [VinylColor(0xFF2244AA, 9), VinylColor(0xFFDDAA22, 1)];
    final right = VinylTexture("blue.webp", cover);
    final wrong = VinylTexture(
        "gold.webp", [VinylColor(0xFFDDAA22, 9), VinylColor(0xFF2244AA, 1)]);
    final match = VinylMatcher.select(cover, [wrong, right]);
    expect(match.asset, endsWith("blue.webp"));
    expect(match.rgbOffset.every((offset) => offset.abs() <= 10), isTrue);
    expect(
        VinylMatcher.select(cover, [
          VinylTexture("z.webp", cover),
          VinylTexture("a.webp", cover)
        ]).asset,
        endsWith("a.webp"));
  });

  test("all 61 real textures are bundled and matches are deterministic",
      () async {
    final catalog = await VinylMatcher.catalog();
    expect(catalog.length, 61);
    for (final texture in catalog) {
      expect(
          (await rootBundle.load("assets/vinyl/${texture.file}")).lengthInBytes,
          greaterThan(0));
      expect(texture.colors.fold<double>(0, (sum, c) => sum + c.population),
          greaterThan(0));
    }
    final palette = [VinylColor(0xFF895522, 8), VinylColor(0xFF113344, 2)];
    final first = VinylMatcher.select(palette, catalog);
    final second = VinylMatcher.select(palette, catalog.reversed.toList());
    expect(first.asset, second.asset);
    expect(first.rgbOffset, second.rgbOffset);
    expect(first.rgbOffset.every((v) => v.abs() <= 10), isTrue);
  });
}
