import "dart:async";
import "dart:convert";
import "dart:io";

import "package:bobomusic/constants/cache_key.dart";
import "package:bobomusic/modules/player/const.dart";
import "package:bobomusic/modules/player/instance.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:flutter_test/flutter_test.dart";
import "package:just_audio/just_audio.dart";
import "package:shared_preferences/shared_preferences.dart";

class _Audio extends AudioPlayer {
  _Audio()
      : super(handleAudioSessionActivation: false, handleInterruptions: false);
  final states = StreamController<PlayerState>.broadcast();
  bool active = false;
  ProcessingState processing = ProcessingState.ready;
  int starts = 0;
  @override
  bool get playing => active;
  @override
  ProcessingState get processingState => processing;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Duration get position => Duration.zero;
  @override
  Future<Duration?> setAudioSource(AudioSource source,
      {bool preload = true,
      int? initialIndex,
      Duration? initialPosition}) async {
    processing = ProcessingState.ready;
    return const Duration(seconds: 10);
  }

  @override
  Future<void> play() async {
    active = true;
    starts++;
  }

  @override
  Future<void> pause() async {
    active = false;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    processing = ProcessingState.ready;
  }

  void complete() {
    processing = ProcessingState.completed;
    states.add(PlayerState(active, processing));
  }

  @override
  Future<void> dispose() async {
    await states.close();
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late MusicItem first;
  late MusicItem second;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp("history-playback-");
    final file = await File("${temp.path}/audio.m4a").writeAsString("audio");
    first = MusicItem(
        id: "first",
        name: "first",
        author: "",
        cover: "",
        duration: 10,
        origin: OriginType.local,
        localPath: file.path);
    second = first.copyWith(id: "second", name: "second");
  });
  tearDown(() => temp.delete(recursive: true));

  Future<void> settle() async =>
      Future<void>.delayed(const Duration(milliseconds: 30));

  test("history stops in every mode, ignoring waiting songs and saved lists",
      () async {
    for (final mode in PlayerMode.values) {
      final audio = _Audio();
      final player = BBPlayer(audio: audio);
      await player.init();
      player.playerMode = mode;
      player.playerList.add(second);
      await player.playHistory(first);
      expect(audio.active, isTrue);
      expect(player.collectionQueue, [first]);
      audio.complete();
      await settle();
      expect(audio.active, isFalse, reason: mode.name);
      expect(player.current, same(first));
      expect(audio.starts, 1);
      player.dispose();
      await settle();
      SharedPreferences.setMockInitialValues({});
    }
  });

  test(
      "explicit list playback clears history stop behavior without changing mode",
      () async {
    final audio = _Audio();
    final player = BBPlayer(audio: audio);
    await player.init();
    await player.playHistory(first);
    player.playerMode = PlayerMode.listOrder;
    await player.play(music: second, collection: [second, first]);
    audio.complete();
    await settle();
    expect(player.current, same(first));
    expect(audio.active, isTrue);
    expect(player.playerMode, PlayerMode.listOrder);
    player.dispose();
    await settle();
  });

  test("history single-audition state survives restart", () async {
    final audio = _Audio();
    final player = BBPlayer(audio: audio);
    await player.init();
    await player.playHistory(first);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    final preferences = await SharedPreferences.getInstance();
    final saved = jsonDecode(preferences.getString(CacheKey.playerCurrent)!);
    expect(saved["stopAfterCurrent"], isTrue);
    player.dispose();
    await settle();
    final restoredAudio = _Audio();
    final restored = BBPlayer(audio: restoredAudio);
    await restored.init();
    await restored.resume();
    restoredAudio.complete();
    await settle();
    expect(restoredAudio.active, isFalse);
    restored.dispose();
    await settle();
  });
}
