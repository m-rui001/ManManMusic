import "dart:async";
import "dart:convert";

import "package:bobomusic/origin_sdk/bili/subtitle_cache.dart";
import "package:flutter_test/flutter_test.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test("cache survives a new instance and separates each video/P", () async {
    var calls = 0;
    Future<String?> load() async => "[00:01.00]${++calls}";
    final cache = SubtitleCache();
    expect(await cache.getOrLoad(video: "BV1", cid: "1", load: load),
        "[00:01.00]1");
    expect(await SubtitleCache().getOrLoad(video: "BV1", cid: "1", load: load),
        "[00:01.00]1");
    await cache.getOrLoad(video: "BV1", cid: "2", load: load);
    await cache.getOrLoad(video: "BV2", cid: "1", load: load);
    expect(calls, 3);
  });

  test("format changes and corrupt JSON are cache misses", () async {
    for (final raw in [
      "invalid",
      jsonEncode({
        "version": 0,
        "entries": {
          jsonEncode(["BV1", "1"]): "old"
        }
      })
    ]) {
      SharedPreferences.setMockInitialValues({SubtitleCache.storageKey: raw});
      final result = await SubtitleCache()
          .getOrLoad(video: "BV1", cid: "1", load: () async => "new");
      expect(result, "new");
      final stored = (await SharedPreferences.getInstance())
          .getString(SubtitleCache.storageKey)!;
      expect(jsonDecode(stored)["version"], SubtitleCache.formatVersion);
    }
  });

  test("same-key concurrent requests share a load; failures are retryable",
      () async {
    final cache = SubtitleCache();
    final pending = Completer<String?>();
    var calls = 0;
    Future<String?> load() {
      calls++;
      return pending.future;
    }

    final a = cache.getOrLoad(video: "v", cid: "p", load: load);
    final b = cache.getOrLoad(video: "v", cid: "p", load: load);
    pending.complete(null);
    expect(await a, isNull);
    expect(await b, isNull);
    expect(calls, 1);
    expect(await cache.getOrLoad(video: "v", cid: "p", load: () async => "ok"),
        "ok");
    await expectLater(
        cache.getOrLoad(
            video: "x",
            cid: "p",
            load: () async => throw StateError("offline")),
        throwsStateError);
    expect(
        await cache.getOrLoad(video: "x", cid: "p", load: () async => "retry"),
        "retry");
  });

  test("entry count and total characters stay bounded", () async {
    final cache = SubtitleCache(maxEntries: 2, maxCharacters: 12);
    for (var i = 0; i < 4; i++) {
      await cache.getOrLoad(video: "$i", cid: "1", load: () async => "123456");
    }
    final preferences = await SharedPreferences.getInstance();
    final entries =
        jsonDecode(preferences.getString(SubtitleCache.storageKey)!)["entries"]
            as Map;
    expect(entries.length, 2);
    expect(entries.keys, [
      jsonEncode(["2", "1"]),
      jsonEncode(["3", "1"])
    ]);
    await cache.getOrLoad(video: "huge", cid: "1", load: () async => "a" * 13);
    expect(
        jsonDecode(preferences.getString(SubtitleCache.storageKey)!)["entries"],
        entries);
  });
}
