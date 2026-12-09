import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:ui" as ui;

import "package:bobomusic/modules/party/party_service.dart";
import "package:bobomusic/modules/player/model.dart";
import "package:bobomusic/modules/player/player_card/backdrop.dart";
import "package:bobomusic/modules/player/player_card/current_list.dart";
import "package:bobomusic/modules/player/utils.dart";
import "package:bobomusic/modules/setting/playback_prefs.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:provider/provider.dart";
import "package:shared_preferences/shared_preferences.dart";

const _room = "bili_100";

Map<String, dynamic> _partyPayload(PartyMessageType type) => PartyState(
      type: type,
      roomId: _room,
      from: "host",
      uid: 100,
      musicId: "100_BV1_1",
      name: "Current track",
      at: 1000,
    ).toJson();

String _relayLine(Map<String, dynamic> payload, {int time = 1}) => jsonEncode(
    {"event": "message", "time": time, "message": jsonEncode(payload)});

void main() {
  test("Unknown party messages do not replace a valid playback snapshot", () {
    final valid = _partyPayload(PartyMessageType.state);
    final unknown = {...valid, "ty": "unknown", "n": "Other track"};
    expect(PartyMessageType.tryParse("unknown"), isNull);
    expect(PartyState.tryFromJson(unknown), isNull);
    expect(PartyState.fromJson(unknown).type, PartyMessageType.state);
    expect(PartyState.tryFromJson(valid, receivedAt: 20)?.receivedAt, 20);
    expect(
      PartyService.parseProbe([_relayLine(unknown)], room: _room, nowMs: 2000),
      isNull,
    );
    final probe = PartyService.parseProbe(
      [_relayLine(valid), _relayLine(unknown, time: 2)],
      room: _room,
      nowMs: 2000,
    );
    expect(probe?.musicName, valid["n"]);
  });

  test("Party signatures are deterministic and reject tampering", () {
    const secret = "shared room secret";
    final payload = _partyPayload(PartyMessageType.state);
    final reverseOrder = Map.fromEntries(payload.entries.toList().reversed);
    final sig = PartyService.signPayload(payload, secret: secret);
    expect(PartyService.signPayload(reverseOrder, secret: secret), sig);

    payload["sig"] = sig;
    final tampered = {...payload, "p": 9000};
    expect(PartyService.signPayload(payload, secret: secret), sig);
    expect(PartyService.verifyPayload(payload, secret: secret), isTrue);
    expect(PartyService.verifyPayload(payload), isFalse);
    expect(PartyService.verifyPayload(tampered, secret: secret), isFalse);
    expect(PartyService.verifyPayload({...payload, "sig": null}), isFalse);

    PartyProbe? probe(Map<String, dynamic> message) => PartyService.parseProbe(
          [_relayLine(message)],
          room: _room,
          nowMs: 2000,
          secret: secret,
        );
    expect(probe(payload), isNotNull);
    expect(probe(tampered), isNull);
    expect(probe(_partyPayload(PartyMessageType.state)), isNull);
  });

  test(
      "A poll 429 blocks regular requests but leaveRoom sends a signed bye",
      () => HttpOverrides.runWithHttpOverrides(() async {
            final relay =
                await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
            final host =
                PartyService.withRelay("http://127.0.0.1:${relay.port}", 100);
            final subscriptionClosed = Completer<void>();
            final posted = <Map<String, dynamic>>[];
            var polls = 0;
            relay.listen((request) async {
              final response = request.response;
              response.headers.contentType = ContentType.json;
              if (request.method == "POST") {
                final raw = await utf8.decoder.bind(request).join();
                posted.add(jsonDecode(raw) as Map<String, dynamic>);
                response.write("{}");
              } else if (request.uri.queryParameters.containsKey("poll")) {
                polls++;
                response.statusCode = HttpStatus.tooManyRequests;
                response.headers.set("retry-after", "15");
              } else {
                response.bufferOutput = false;
                response.writeln('{"event":"open"}');
                await response.flush();
                await subscriptionClosed.future;
              }
              await response.close();
            });
            addTearDown(() async {
              await host.leaveRoom(silent: true);
              host.dispose();
              subscriptionClosed.complete();
              await relay.close(force: true);
            });

            expect(await host.createRoom(name: "Host", id: _room), isTrue);
            await expectLater(
                host.probeRoom(_room, force: true), throwsStateError);
            await expectLater(
                host.probeRoom(_room, force: true), throwsStateError);
            expect(polls, 1);
            host.broadcast();
            await host.leaveRoom();
            expect(posted.map((payload) => payload["ty"]), ["bye"]);
            expect(PartyService.verifyPayload(posted.single), isTrue);
          }, _LoopbackHttpOverrides()));

  test("Malformed and oversized lyric timestamps are ignored", () {
    final lyrics = parseLyrics(
      "[999999999999999999999999:00.000]too wide\n"
      "[999999999999999999:00.000]would overflow\n"
      "[00:61.000]bad seconds\n"
      "[00:03.x]bad fraction\n"
      "[00:01.2]valid\n"
      "[00:02]\n"
      "[01:00.05]also valid",
    );
    expect(lyrics, [
      {"time": 1200, "text": "valid", "end": 2000},
      {"time": 60050, "text": "also valid"},
    ]);
  });

  test("Lyric font size clamps, persists, and reloads", () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = PlaybackPrefs.instance;
    await prefs.init();
    addTearDown(() async {
      SharedPreferences.setMockInitialValues({});
      await prefs.init();
    });
    const key = "player_lyric_font_size";
    final storage = await SharedPreferences.getInstance();
    expect(prefs.lyricFontSize, 26.0);
    await prefs.setLyricFontSize(10);
    expect(prefs.lyricFontSize, 18.0);
    expect(storage.getDouble(key), 18.0);
    await prefs.setLyricFontSize(42);
    expect(storage.getDouble(key), 34.0);
    await prefs.init();
    expect(prefs.lyricFontSize, 34.0);
  });

  testWidgets("Waiting queue can reorder by drag and insert a track next",
      (tester) async {
    final first = _track("first");
    final second = _track("second");
    final third = _track("third");
    final player = _QueuePlayer([first, second, third]);
    addTearDown(player.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerModel>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer<PlayerModel>(
              builder: (_, model, __) =>
                  CurrentList(waiting: true, musicList: model.playerList),
            ),
          ),
        ),
      ),
    );
    final handles = find.byType(ReorderableDragStartListener);
    expect(handles, findsNWidgets(3));
    final drag = await tester.startGesture(tester.getCenter(handles.first));
    await tester.pump();
    for (var step = 0; step < 4; step++) {
      await drag.moveBy(const Offset(0, 50));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await drag.up();
    await tester.pumpAndSettle();

    expect(player.reorderCalls, [(0, 2)]);
    expect(player.playerList, [second, third, first]);
    await tester.tap(find.byTooltip("曲目选项").first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.playlist_play_rounded), findsOneWidget);
    await tester.tap(find.text("下一首播放"));
    await tester.pumpAndSettle();
    expect(player.inserted, same(second));
  });

  test("Backdrop isolate returns an opaque image at the requested height",
      () async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawPaint(Paint()..color = Colors.transparent);
    final picture = recorder.endRecording();
    addTearDown(picture.dispose);
    final artwork = await picture.toImage(2, 2);
    addTearDown(artwork.dispose);
    final backdrop = await renderGlassBackdrop(
      artwork,
      height: 24,
      colors: ColorScheme.fromSeed(seedColor: Colors.teal),
    );
    addTearDown(backdrop.dispose);
    expect(backdrop.width, 96);
    expect(backdrop.height, 24);
    final bytes = (await backdrop.toByteData())!;
    for (var i = 3; i < bytes.lengthInBytes; i += 4) {
      expect(bytes.getUint8(i), 255);
    }
  });
}

MusicItem _track(String id) => MusicItem(
      id: id,
      playId: id,
      origin: OriginType.local,
      name: id,
      author: "",
      cover: "",
      duration: 100,
    );

class _LoopbackHttpOverrides extends HttpOverrides {}

class _QueuePlayer extends PlayerModel {
  _QueuePlayer(this.playerList);

  @override
  final List<MusicItem> playerList;
  final reorderCalls = <(int, int)>[];
  MusicItem? inserted;

  @override
  Future<void> reorderPlayerList(int oldIndex, int newIndex) async {
    reorderCalls.add((oldIndex, newIndex));
    playerList.insert(newIndex, playerList.removeAt(oldIndex));
    notifyListeners();
  }

  @override
  Future<void> insertNext(MusicItem music) async {
    inserted = music;
  }
}
