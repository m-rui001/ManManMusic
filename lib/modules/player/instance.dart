import "dart:async";
import "dart:convert";

import "package:bobomusic/constants/cache_key.dart";
import "package:bobomusic/db/db.dart";
import "package:bobomusic/event_bus/event_bus.dart";
import "package:bobomusic/modules/music_order/utils.dart";
import "package:bobomusic/modules/party/party_service.dart";
import "package:bobomusic/modules/player/const.dart";
import "package:bobomusic/modules/player/source.dart";
import "package:bobomusic/modules/setting/playback_prefs.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bot_toast/bot_toast.dart";
import "package:just_audio/just_audio.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:uuid/uuid.dart";

const uuid = Uuid();
var db = DBOrder();

final _storageKeyCurrent = CacheKey.playerCurrent;
final _storageKeyPlayerMode = CacheKey.playerMode;
final _storageKeyPosition = CacheKey.playerPosition;

class BBPlayer {
  Timer? _timer;
  Future<SharedPreferences>? _prefsFuture;
  bool _disposed = false;
  bool _wasCompleted = false;
  bool _stepping = false;
  int _pendingStepOffset = 0;
  DateTime? _lastCacheTrim;
  bool isLoading = false;
  final List<StreamSubscription?> _subscriptions = [];

  bool get isPlaying {
    return audio.playing;
  }

  final AudioPlayer audio;

  BBPlayer({AudioPlayer? audio}) : audio = audio ?? AudioPlayer();
  MusicItem? current;
  final List<MusicItem> playerList = [];
  List<MusicItem> collectionQueue = const [];
  PlaybackSourceKey? _loadedTrack;
  String sourceDescription = "";
  String? lastError;
  PlayerMode playerMode = PlayerMode.listLoop;
  bool _stopAfterCurrent = false;

  /// 开始播放时的回调（用于记录历史播放）
  void Function(MusicItem music)? onPlayRecord;

  late AutoCloseMusic autoClose = AutoCloseMusic(onPause: pause);

  Future<void> init() async {
    _subscriptions.add(audio.playerStateStream.listen((state) {
      if (state.processingState != ProcessingState.completed) {
        _wasCompleted = false;
      } else if (!_wasCompleted && !isLoading && _loadedTrack != null) {
        _wasCompleted = true;
        unawaited(_completeTrack());
      }
    }));

    var t = DateTime.now();
    _subscriptions.add(audio.positionStream.listen((event) {
      var n = DateTime.now();
      if (n.difference(t) >= const Duration(seconds: 5)) {
        _cachePosition();
        t = n;
      }
    }));
    await _initLocalStorage();
  }

  void dispose() {
    _disposed = true;
    _loadRequest++;
    _pendingStepOffset = 0;
    _prefsFuture = null;
    for (var sub in _subscriptions) {
      sub?.cancel();
    }
    audio.dispose();
    _timer?.cancel();
    autoClose.cancel();
  }

  final _shuffleHistory = <MusicItem>[];

  void clearError() {
    if (lastError == null) return;
    lastError = null;
    eventBus.fire(RefreshPlayerCard());
  }

  Future<void> play({MusicItem? music, List<MusicItem>? collection}) {
    clearError();
    if (music != null) _pendingStepOffset = 0;
    return _selectTrack(music: music, collection: collection);
  }

  Future<void> playHistory(MusicItem music) {
    clearError();
    _pendingStepOffset = 0;
    return _selectTrack(
        music: music, collection: [music], stopAfterCurrent: true);
  }

  Future<void> _selectTrack(
      {MusicItem? music,
      List<MusicItem>? collection,
      bool queueStep = false,
      bool stopAfterCurrent = false}) async {
    final selected =
        music ?? current ?? (playerList.isEmpty ? null : playerList.first);
    if (_disposed || selected == null) return;

    var request = _loadRequest;
    try {
      final previous = current;
      final sameEntry = previous != null &&
          playbackSourceKey(previous) == playbackSourceKey(selected) &&
          previous.orderName == selected.orderName &&
          previous.playId == selected.playId;
      if (isLoading ||
          !sameEntry ||
          _loadedTrack != playbackSourceKey(selected)) {
        request++;
        await _play(music: selected);
      } else if (isPlaying) {
        await pause();
      } else {
        await _play();
      }
      if (request != _loadRequest) return;
      if (!queueStep && (!sameEntry || collection != null)) {
        _shuffleHistory.clear();
      }
      current = selected;
      if (music != null || collection != null) {
        _stopAfterCurrent = stopAfterCurrent;
      }
      if (collection != null) {
        collectionQueue = List.unmodifiable(collection);
      } else if (music != null && !collectionQueue.contains(music)) {
        collectionQueue = const [];
      }
      eventBus.fire(RefreshPlayerCard());
      _updateLocalStorage();
    } on PlayerInterruptedException {
      return;
    } catch (error) {
      if (request == _loadRequest) _reportPlaybackError(error);
    } finally {
      if (!queueStep && request == _loadRequest) await _drainPendingSteps();
    }
  }

  Future<void> followRoom({
    required MusicItem? music,
    required bool playing,
    required Duration Function(Duration?) position,
    required bool Function() isCurrent,
  }) async {
    _pendingStepOffset = 0;
    if (_disposed || !isCurrent()) return;
    if (music == null) {
      await audio.pause();
      return;
    }
    _stopAfterCurrent = false;
    final changed = isLoading || _loadedTrack != playbackSourceKey(music);
    final request = _loadRequest + (changed ? 1 : 0);
    try {
      if (changed) {
        await _load(music, isCurrent: isCurrent);
        if (request != _loadRequest || !isCurrent()) return;
        collectionQueue = const [];
        _shuffleHistory.clear();
        eventBus.fire(RefreshPlayerCard());
      }
      if (!playing && audio.playing) await audio.pause();
      final target = position(audio.duration);
      if (changed || (audio.position - target).abs().inMilliseconds > 900) {
        await _seek(target);
      }
      if (request == _loadRequest && isCurrent() && playing && !audio.playing) {
        _startPlayback();
      }
    } finally {
      if (request == _loadRequest && isCurrent()) await _drainPendingSteps();
    }
  }

  Future<void> resume() async {
    clearError();
    final music = current;
    if (_disposed || music == null || audio.playing || isLoading) return;
    final needsLoad = _loadedTrack != playbackSourceKey(music);
    final request = _loadRequest + (needsLoad ? 1 : 0);
    try {
      await _play(music: needsLoad ? music : null);
    } on PlayerInterruptedException {
      return;
    } catch (error) {
      if (request == _loadRequest) _reportPlaybackError(error);
    } finally {
      if (request == _loadRequest) await _drainPendingSteps();
    }
  }

  // 暂停
  Future<void> pause() async {
    await audio.pause();
    _updateLocalStorage();
    await _cachePosition();
  }

  Future<bool> setLyrics(MusicItem music, String lyrics) async {
    if (!identical(current, music)) return false;
    if (music.orderName.isNotEmpty) {
      await db.update(
          music.orderName, musicItem2Row(music: music.copyWith(lyric: lyrics)));
    }
    music.lyric = lyrics;
    if (!identical(current, music)) return false;
    _updateLocalStorage();
    return true;
  }

  Future<void> seek(Duration position) async {
    await _seek(position);
    await _cachePosition();
  }

  Future<void> _seek(Duration position) async {
    await audio.seek(position);
    if (audio.processingState != ProcessingState.completed) {
      _wasCompleted = false;
    }
  }

  /// 「上一首」在播放超过 3 秒时先回到本曲开头。
  ///
  /// 听了一半想重听，不该被扔去上一首；连按两次才是真的切歌。
  Future<void> prev() async {
    if (!isLoading &&
        !_stepping &&
        PlaybackPrefs.instance.restartOnPrevious &&
        current != null &&
        audio.position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    await _step(-1);
  }

  Future<void> next() => _step(1);

  bool _advancing = false;

  Future<void> _completeTrack() async {
    if (_advancing || _disposed) return;
    _advancing = true;
    try {
      if (_stopAfterCurrent ||
          PartyService.instance.isGuest ||
          autoClose.isPlayDoneAutoClose) {
        autoClose.isPlayDoneAutoClose = false;
        await pause();
      } else {
        await _step(1, completed: true);
      }
    } catch (_) {
      await pause();
    } finally {
      _advancing = false;
    }
  }

  Future<void> _step(int offset, {bool completed = false}) async {
    if (_disposed) return;
    if (isLoading || _stepping) {
      if (!completed) _pendingStepOffset += offset;
      return;
    }
    _stepping = true;
    try {
      await _stepQueue(offset, completed: completed);
    } finally {
      _stepping = false;
      await _drainPendingSteps();
    }
  }

  Future<void> _drainPendingSteps() async {
    if (_disposed || isLoading || _stepping || _pendingStepOffset == 0) return;
    final delta = _pendingStepOffset;
    _pendingStepOffset = 0;
    await _step(playerMode == PlayerMode.random ? delta.sign : delta);
  }

  Future<void> _stepQueue(int offset, {required bool completed}) async {
    final music = current;
    if (music == null) return;
    final request = _loadRequest;
    if (completed && playerMode == PlayerMode.signalLoop) {
      await _seek(Duration.zero);
      if (request == _loadRequest) _startPlayback();
      return;
    }

    final List<MusicItem> queue;
    if (collectionQueue.isNotEmpty) {
      queue = collectionQueue;
    } else if (music.orderName == TableName.musicWaitPlay ||
        (offset > 0 && playerList.isNotEmpty)) {
      queue = playerList;
    } else if (music.orderName.isNotEmpty) {
      queue = await getUpdatedMusicList(tabName: music.orderName);
    } else {
      queue = const [];
    }
    if (request != _loadRequest || !identical(current, music)) return;
    if (queue.isEmpty) {
      if (completed) {
        await pause();
      } else if (offset < 0) {
        await _seek(Duration.zero);
      }
      return;
    }

    int indexOf(MusicItem track) => queueEntryIndex(queue, track);
    final index = indexOf(music);
    int? previous;
    if (playerMode == PlayerMode.random && offset < 0) {
      while (_shuffleHistory.isNotEmpty) {
        final candidate = indexOf(_shuffleHistory.last);
        if (candidate >= 0 && candidate != index) {
          previous = candidate;
          break;
        }
        _shuffleHistory.removeLast();
      }
    }
    final nextIndex = previous ??
        nextQueueIndex(
          length: queue.length,
          current: index,
          offset: offset.abs() > 1 && playerMode == PlayerMode.listOrder
              ? offset.clamp(-index, queue.length - 1 - index)
              : offset,
          mode: playerMode,
        );
    if (nextIndex == null) {
      if (completed) await pause();
      return;
    }
    if (nextIndex == index) {
      await _seek(Duration.zero);
      if (request == _loadRequest) _startPlayback();
    } else {
      final next = queue[nextIndex];
      await _selectTrack(music: next, queueStep: true);
      if (!identical(current, next) || playerMode != PlayerMode.random) return;
      if (offset > 0 && index >= 0) {
        _shuffleHistory.add(music);
        if (_shuffleHistory.length > 1000) _shuffleHistory.removeAt(0);
      } else if (previous != null &&
          _shuffleHistory.isNotEmpty &&
          indexOf(_shuffleHistory.last) == previous) {
        _shuffleHistory.removeLast();
      }
    }
  }

  // 切换播放模式
  void togglePlayerMode({PlayerMode? mode}) {
    if (mode != null) {
      playerMode = mode;
    } else {
      const l = [
        PlayerMode.signalLoop,
        PlayerMode.listLoop,
        PlayerMode.random,
        PlayerMode.listOrder,
      ];
      int index = l.indexWhere((p) => playerMode == p);

      if (index == l.length - 1) {
        playerMode = l[0];
      } else {
        playerMode = l[index + 1];
      }
    }

    if (playerMode != PlayerMode.random) _shuffleHistory.clear();
    _updateLocalStorage();
    // notifyListeners();
  }

  Future<void> _waitListMutation = Future.value();

  Future<void> addPlayerList(List<MusicItem> musics, {bool? showToast}) =>
      _mutateWaitList(() async {
        if (playerList.length + musics.length > 1000) {
          BotToast.showText(text: "待播放列表最多可加入 1000 首");
          return false;
        }
        await db.insertAll(TableName.musicWaitPlay, [
          for (final music in musics)
            musicItem2Row(
                music: music.copyWith(
              playId: uuid.v4(),
              orderName: TableName.musicWaitPlay,
            )),
        ]);
        if (showToast == true) BotToast.showText(text: "已添加到待播放列表");
        return true;
      });

  Future<void> insertNext(MusicItem music) => _mutateWaitList(() async {
        if (playerList.length >= 1000) {
          BotToast.showText(text: "待播放列表最多可加入 1000 首");
          return false;
        }
        final index = queueEntryIndex(playerList, current) + 1;
        final ordered = [...playerList];
        ordered.insert(
          index,
          music.copyWith(playId: uuid.v4(), orderName: TableName.musicWaitPlay),
        );
        await _writeWaitList(ordered);
        return true;
      });

  Future<void> reorderPlayerList(int oldIndex, int newIndex) =>
      _mutateWaitList(() async {
        final length = playerList.length;
        if (oldIndex == newIndex ||
            oldIndex < 0 ||
            oldIndex >= length ||
            newIndex < 0 ||
            newIndex >= length) {
          return false;
        }
        final ordered = [...playerList];
        ordered.insert(newIndex, ordered.removeAt(oldIndex));
        await _writeWaitList(ordered);
        return true;
      });

  Future<void> _writeWaitList(List<MusicItem> ordered) async {
    final playing = current;
    final previousIndex = queueEntryIndex(playerList, playing);
    final previous = previousIndex < 0 ? null : playerList[previousIndex];
    final entries = [
      for (final item in ordered)
        item.playId.isEmpty ? item.copyWith(playId: uuid.v4()) : item,
    ];
    final database = await db.database;
    await database.transaction((transaction) async {
      await transaction.delete(TableName.musicWaitPlay);
      final batch = transaction.batch();
      for (final item in entries) {
        batch.insert(TableName.musicWaitPlay, musicItem2Row(music: item));
      }
      await batch.commit(noResult: true);
    });
    if (previous != null && playing != null && identical(current, playing)) {
      final index = ordered.indexOf(previous);
      if (entries[index].playId != playing.playId) {
        playing.playId = entries[index].playId;
        _updateLocalStorage();
      }
    }
  }

  Future<void> removePlayerList(List<MusicItem> musics) =>
      _mutateWaitList(() async {
        final database = await db.database;
        await database.transaction((transaction) async {
          final batch = transaction.batch();
          for (final item in musics.where((music) => music.playId.isNotEmpty)) {
            batch.delete(TableName.musicWaitPlay,
                where: "playId = ?", whereArgs: [item.playId]);
          }
          await batch.commit(noResult: true);
        });
        return true;
      });

  Future<void> clearPlayerList() => _mutateWaitList(() async {
        await db.deleteAll(TableName.musicWaitPlay);
        return true;
      });

  Future<void> _mutateWaitList(Future<bool> Function() action) {
    _waitListMutation = _waitListMutation.then((_) async {
      try {
        if (await action()) await _readWaitList();
      } catch (_) {
        BotToast.showText(text: "待播放列表更新失败");
      }
    });
    return _waitListMutation;
  }

  Future<void> _readWaitList() async {
    final rows = await db.queryAll(
      TableName.musicWaitPlay,
      groupBy: "playId",
      needOrder: false,
    );
    playerList
      ..clear()
      ..addAll(rows.map((row) => row2MusicItem(dbRow: row)));
  }

  int _loadRequest = 0;

  Future<void> _load(MusicItem music, {bool Function()? isCurrent}) async {
    final request = ++_loadRequest;
    bool canLoad() =>
        !_disposed && request == _loadRequest && (isCurrent?.call() ?? true);
    clearError();
    _wasCompleted = false;
    isLoading = true;
    try {
      if (!canLoad()) throw PlayerInterruptedException("歌曲已切换");
      Object? failure;
      await for (final source in musicSources(music)) {
        if (!canLoad()) throw PlayerInterruptedException("歌曲已切换");
        await audio.pause();
        if (!canLoad()) throw PlayerInterruptedException("歌曲已切换");
        _loadedTrack = null;
        sourceDescription = "";
        try {
          await audio.setAudioSource(source.audio);
        } on PlayerInterruptedException {
          rethrow;
        } on PlayerException catch (error) {
          failure = error;
          continue;
        }
        if (!canLoad()) throw PlayerInterruptedException("歌曲已切换");
        _loadedTrack = playbackSourceKey(music);
        sourceDescription = source.description;
        current = music;
        return;
      }
      throw failure ?? StateError("找不到可播放的音轨");
    } finally {
      if (request == _loadRequest) isLoading = false;
    }
  }

  Future<void> _play({MusicItem? music, bool isPlay = true}) async {
    final request = _loadRequest + (music == null ? 0 : 1);
    if (music != null) await _load(music);
    if (isPlay) {
      if (music != null) unawaited(_cachePosition());
      if (audio.processingState == ProcessingState.completed) {
        await _seek(Duration.zero);
      }
      if (request == _loadRequest) _startPlayback();
    }
  }

  void _startPlayback() {
    final music = current;
    final request = _loadRequest;
    unawaited(audio.play().then((_) {
      if (!_disposed && music != null && identical(current, music)) {
        onPlayRecord?.call(music);
      }
    }, onError: (Object error) {
      if (!_disposed && request == _loadRequest && identical(current, music)) {
        _reportPlaybackError(error);
      }
    }));
    final now = DateTime.now();
    final lastTrim = _lastCacheTrim;
    if (lastTrim == null ||
        now.difference(lastTrim) >= const Duration(minutes: 5)) {
      _lastCacheTrim = now;
      unawaited(trimAudioCache(keepKeys: {
        if (music != null) music2cacheKey(music),
        ...playerList.map(music2cacheKey),
        ...collectionQueue.map(music2cacheKey),
      }));
    }
  }

  void _reportPlaybackError(Object error) {
    lastError = error.toString();
    eventBus.fire(RefreshPlayerCard());
    BotToast.showText(text: "播放失败：$error");
  }

  Future<SharedPreferences> _preferences() async {
    final pending = _prefsFuture ??= SharedPreferences.getInstance();
    try {
      return await pending;
    } catch (_) {
      if (identical(_prefsFuture, pending)) _prefsFuture = null;
      rethrow;
    }
  }

  // 缓存播放进度
  Future<void> _cachePosition() async {
    if (_disposed || _loadedTrack == null || PartyService.instance.isGuest) {
      return;
    }
    final localStorage = await _preferences();
    if (_disposed || _loadedTrack == null || PartyService.instance.isGuest) {
      return;
    }
    await localStorage.setInt(
      _storageKeyPosition,
      audio.position.inMilliseconds,
    );
  }

  // 更新缓存
  void _updateLocalStorage() {
    if (_disposed || PartyService.instance.isGuest) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 500), () async {
      final localStorage = await _preferences();
      if (_disposed || PartyService.instance.isGuest) return;
      final music = current;
      await localStorage.setString(
          _storageKeyCurrent,
          music == null
              ? ""
              : jsonEncode({
                  ...music.toJson(),
                  if (_stopAfterCurrent) "stopAfterCurrent": true,
                  if (collectionQueue.isNotEmpty) "collection": collectionQueue,
                  if (collectionQueue.isNotEmpty)
                    "collectionIndex": queueEntryIndex(collectionQueue, music),
                }));
      localStorage.setString(
        _storageKeyPlayerMode,
        playerMode.value.toString(),
      );
    });
  }

  // 读取缓存
  Future<void> _initLocalStorage() async {
    final localStorage = await _preferences();
    final savedPosition = localStorage.getInt(_storageKeyPosition) ?? 0;
    final mode =
        int.tryParse(localStorage.getString(_storageKeyPlayerMode) ?? "");
    if (mode != null && PlayerMode.values.any((value) => value.value == mode)) {
      playerMode = PlayerMode.getByValue(mode);
    }

    // Wait for pending queue writes before reloading the persisted rows.
    try {
      await _waitListMutation;
      await _readWaitList();
    } catch (_) {
      // Playback remains available if the local database is unavailable.
    }

    final encoded = localStorage.getString(_storageKeyCurrent);
    if (encoded == null || encoded.isEmpty || _loadRequest != 0) return;
    try {
      final data = jsonDecode(encoded) as Map<String, dynamic>;
      var saved = MusicItem.fromJson(data);
      _stopAfterCurrent = data["stopAfterCurrent"] == true;
      final collection = data["collection"];
      final index = data["collectionIndex"];
      if (collection is List && collection.isNotEmpty) {
        final entries = collection
            .cast<Map<String, dynamic>>()
            .map(MusicItem.fromJson)
            .toList();
        final restoredIndex = restoredQueueIndex(entries, saved, index);
        if (restoredIndex >= 0) {
          entries[restoredIndex] = saved;
          collectionQueue = List.unmodifiable(entries);
        }
      } else if (saved.orderName == TableName.musicWaitPlay) {
        final restoredIndex = queueEntryIndex(playerList, saved);
        if (restoredIndex >= 0) saved = playerList[restoredIndex];
      }
      current = saved;
      await _play(music: saved, isPlay: false);
      if (savedPosition > 0 && identical(current, saved)) {
        await _seek(Duration(milliseconds: savedPosition));
      }
      eventBus.fire(RefreshPlayerCard());
    } catch (_) {
      // The saved track can be retried from the player.
    } finally {
      await _drainPendingSteps();
    }
  }
}

/// 定时关闭
class AutoCloseMusic {
  bool openPlayDoneAutoClose = false; // 是否开启等待播放完成后再关闭
  bool isPlayDoneAutoClose = false;
  DateTime? closeTime;
  Timer? autoCloseTimer;

  final Function onPause;

  AutoCloseMusic({
    required this.onPause,
  });

  void togglePlayDoneAutoClose() {
    openPlayDoneAutoClose = !openPlayDoneAutoClose;
  }

  // 自动关闭
  void close(Duration duration) {
    isPlayDoneAutoClose = false;
    if (autoCloseTimer != null) {
      autoCloseTimer!.cancel();
    }

    final now = DateTime.now();
    closeTime = now.add(duration);

    autoCloseTimer = Timer(duration, () {
      autoCloseTimer = null;
      closeTime = null;
      if (openPlayDoneAutoClose) {
        isPlayDoneAutoClose = true;
      } else {
        onPause();
      }
      eventBus.fire(RefreshPlayerCard());
    });
  }

  void cancel() {
    closeTime = null;
    isPlayDoneAutoClose = false;
    autoCloseTimer?.cancel();
    autoCloseTimer = null;
  }
}
