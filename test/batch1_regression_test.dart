import "dart:async";

import "package:bobomusic/db/db.dart";
import "package:bobomusic/modules/music_order/components/edit_music.dart";
import "package:bobomusic/modules/share/share_payload.dart";
import "package:bobomusic/origin_sdk/bili/client.dart";
import "package:bobomusic/origin_sdk/bili/types.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bobomusic/utils/clear_html_tags.dart";
import "package:dio/dio.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_easyloading/flutter_easyloading.dart";
import "package:flutter_test/flutter_test.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:sqflite/sqflite.dart";

class _BiliAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final homepage = Completer<ResponseBody>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (options.uri.host == "www.bilibili.com") return homepage.future;
    if (options.uri.host == "s.search.bilibili.com") {
      return ResponseBody.fromString('{"result":null}', 200);
    }
    return ResponseBody.fromString("sensitive response", 503);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      "Bilibili initialization shares its pending request and search errors propagate",
      () async {
    SharedPreferences.setMockInitialValues({
      "bili_catch_created_at": DateTime.now().millisecondsSinceEpoch,
      "bili_cache_version": "4",
      "bili_sign_img_key": "a" * 32,
      "bili_sign_sub_key": "b" * 32,
      "bili_spi_b3": "b3",
      "bili_spi_b4": "b4",
      "bili_ticket": "cached-ticket",
    });
    final client = BiliClient();
    final adapter = _BiliAdapter();
    client.dio.httpClientAdapter = adapter;
    addTearDown(() => client.dio.close(force: true));

    final first = client.init();
    final second = client.init();
    expect(identical(first, second), isTrue);
    adapter.homepage.complete(ResponseBody.fromString("", 200));
    await Future.wait([first, second]);
    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.headers["User-Agent"], isNotEmpty);
    expect(adapter.requests.single.receiveTimeout, isNotNull);

    expect(await client.searchSuggest("music"), isEmpty);
    expect(adapter.requests.last.extra["silent"], isTrue);
    await expectLater(
      client.search(const SearchParams(keyword: "private query", page: 1)),
      throwsA(isA<DioException>()
          .having((error) => error.requestOptions.headers, "headers", isEmpty)
          .having(
              (error) => error.toString(),
              "diagnostic",
              allOf(
                  isNot(contains("sensitive response")),
                  isNot(contains("private query")),
                  isNot(contains("cached-ticket"))))),
    );
  });

  test("HTML cleanup decodes entities and preserves brackets in titles", () {
    expect(clearHtmlTags("【<em>标题</em>】&nbsp;&amp; &#x266A;"), "【标题】 & ♪");
  });

  test("unknown and absent enum values use defaults", () {
    expect(OriginType.getByValue("local"), OriginType.local);
    expect(OriginType.getByValue("unknown"), OriginType.bili);
    expect(OriginType.getByValue(null), OriginType.bili);
    expect(SearchType.getByValue("orderName"), SearchType.orderName);
    expect(SearchType.getByValue("unknown"), SearchType.music);
    expect(SearchType.getByValue(null), SearchType.music);
  });

  test("legacy music JSON with null fields uses safe defaults", () {
    final empty = MusicItem.fromJson(null);
    final music = MusicItem.fromJson({
      "id": null,
      "name": "Keep title",
      "duration": null,
      "origin": null,
      "localPath": null,
      "collectionName": null,
      "lyric": null,
    });
    expect(music.name, "Keep title");
    expect(music.toJson()..remove("name"), empty.toJson()..remove("name"));
    expect(music.duration, 0);
    expect(music.localPath, "");
    expect(music.origin, OriginType.bili);
  });

  test("missing search results and season metadata are safe", () {
    final response = BiliSearchResponse.fromJson({"data": null});
    expect(response.data, isEmpty);
    expect(response.current, 0);
    expect(response.pageSize, 0);
    expect(response.total, 0);

    final season = BiliSearchSeasonItem.fromJson({
      "meta": null,
      "archives": [
        {"aid": 123, "bvid": "BV123", "title": null}
      ],
    });
    expect(season.meta.mid, 0);
    expect(season.meta.seasonId, 0);
    expect(season.musicList.single.name, "BV123");
    expect(season.musicList.single.collectionName, "");
  });

  test("malformed song shares and party invites return null", () {
    const noSong = SharePayload(type: SharePayloadType.music);
    const noRoom = SharePayload(type: SharePayloadType.party);
    expect(SharePayload.decode(noSong.encode()), isNull);
    expect(SharePayload.decode(noRoom.encode()), isNull);
  });

  test("legacy DB rows round-trip nullable fields with explicit defaults", () {
    final row = musicItem2Row(
        music: row2MusicItem(dbRow: {
      "mid": null,
      "name": "Local file",
      "duration": null,
      "origin": "local",
      "lyric": null,
      "collectionName": null,
    }, lyric: "override"));
    expect(row, {
      "mid": "",
      "name": "Local file",
      "collectionName": "",
      "cover": "",
      "duration": 0,
      "author": "",
      "origin": "local",
      "playId": "",
      "lyric": "override",
      "orderName": "",
      "localPath": "",
      "prev": "",
      "next": "",
      "isFirst": "",
      "isLast": "",
    });
  });

  test("local DB writes require a play ID or file path for empty track IDs",
      () async {
    databaseFactory = databaseFactorySqflitePlugin;
    addTearDown(() => databaseFactory = null);
    const channel = MethodChannel("com.tekartik.sqflite");
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final writes = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map?;
      switch (call.method) {
        case "getDatabasesPath":
          return ".";
        case "openDatabase":
          return {"id": 17};
        case "query":
          return [
            {"user_version": 6},
          ];
        case "update":
          writes.add(arguments!);
          return 1;
        case "batch":
          writes.addAll((arguments!["operations"] as List).cast<Map>());
          return null;
        case "execute":
        case "closeDatabase":
          return null;
        default:
          throw StateError("Unexpected sqflite method: ${call.method}");
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final db = DBOrder();
    final table = TableName.musicLocal;
    expect(await db.update(table, {"mid": "", "name": "unsafe"}), 0);
    expect(await db.delete(table, ""), 0);
    expect(writes, isEmpty);

    await db.update(table, {"mid": "", "playId": "local-a", "name": "first"});
    await db.updateAll(table, [
      {"mid": "", "localPath": "/music/second.flac", "name": "second"},
      {"mid": "", "name": "unsafe"},
    ]);
    await db.delete(table, "", localPath: "/music/second.flac");
    await db.delete(table, "123_BV123");
    await (await db.database).close();

    expect(writes, hasLength(4));
    expect(writes[0]["sql"],
        endsWith("WHERE COALESCE(mid, '') = '' AND playId = ?"));
    expect(writes[0]["arguments"].last, "local-a");
    expect(writes[1]["sql"],
        endsWith("WHERE COALESCE(mid, '') = '' AND localPath = ?"));
    expect(writes[1]["arguments"].last, "/music/second.flac");
    expect(writes[2]["sql"],
        endsWith("WHERE COALESCE(mid, '') = '' AND localPath = ?"));
    expect(writes[2]["arguments"], ["/music/second.flac"]);
    expect(writes[3]["sql"], endsWith("WHERE mid = ?"));
    expect(writes[3]["arguments"], ["123_BV123"]);
  });

  for (final (minutes, seconds, expected) in [
    ("", "25", 25),
    ("2", "", 120),
    ("", "", 0),
  ]) {
    testWidgets(
        "editing time accepts minutes '$minutes' and seconds '$seconds'",
        (tester) async {
      MusicItem? saved;
      await tester.pumpWidget(MaterialApp(
        builder: EasyLoading.init(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => EditMusic(
                  musicItem: MusicItem.fromJson({"duration": 95}),
                  onOk: (music) => saved = music,
                ),
              ),
              child: const Text("Edit"),
            ),
          ),
        ),
      ));
      await tester.tap(find.text("Edit"));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(2), minutes);
      await tester.enterText(fields.at(3), seconds);
      await tester.tap(find.text("确认"));
      await tester.pump();
      expect(saved?.duration, expected);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byType(EditMusic), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
