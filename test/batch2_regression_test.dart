import "dart:async";
import "dart:convert";
import "dart:ffi";
import "dart:io";

import "package:audio_service/audio_service.dart";
import "package:bobomusic/constants/cache_key.dart";
import "package:bobomusic/db/db.dart";
import "package:bobomusic/modules/player/instance.dart";
import "package:bobomusic/modules/player/service.dart";
import "package:bobomusic/modules/player/source.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:just_audio/just_audio.dart";
import "package:path/path.dart" as path;
import "package:shared_preferences/shared_preferences.dart";
import "package:sqflite/sqflite.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const paths = MethodChannel("plugins.flutter.io/path_provider");
  late Directory temp;
  late MusicItem first;
  late MusicItem second;
  late MusicItem third;
  late MusicItem fourth;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp("manman-batch2-");
    addTearDown(() => temp.delete(recursive: true));
    messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final local =
        await File(path.join(temp.path, "sample.m4a")).writeAsString("audio");
    first = MusicItem(
      id: "first",
      cover: "",
      name: "first",
      duration: 30,
      author: "",
      origin: OriginType.local,
      localPath: local.path,
    );
    second = first.copyWith(id: "second");
    third = first.copyWith(id: "third");
    fourth = first.copyWith(id: "fourth");
  });

  test("handler broadcasts idle before playback events and saves on pause",
      () async {
    final audio = _Audio();
    final handler = AudioPlayerHandler(player: BBPlayer(audio: audio));
    addTearDown(handler.disposeHandler);
    await handler.player.init();
    audio.positions.add(Duration.zero);
    audio.emit(ProcessingState.idle);
    await handler.pause();
    expect(
        handler.playbackState.value.processingState, AudioProcessingState.idle);
    expect(handler.playbackState.value.controls, isNotEmpty);
    expect(handler.playbackState.value.queueIndex, isNull);

    await handler.play(music: first);
    audio.position = const Duration(seconds: 14);
    await handler.pause();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(CacheKey.playerPosition), 14000);
    expect(audio.playing, isFalse);
  });

  test("insert and reorder persist the exact queue order across database opens",
      () async {
    final sqlite = _TestSqlite();
    const channel = MethodChannel("com.tekartik.sqflite");
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map?;
      switch (call.method) {
        case "getDatabasesPath":
          return temp.path;
        case "openDatabase":
          sqlite.open(arguments!["path"] as String);
          return 1;
        case "closeDatabase":
          sqlite.close();
          return null;
        case "query":
          return sqlite.run(arguments!);
        case "update":
        case "insert":
          sqlite.run(arguments!);
          return 1;
        case "execute":
          sqlite.run(arguments!);
          return null;
        case "batch":
          for (final operation
              in (arguments!["operations"] as List).cast<Map>()) {
            sqlite.run(operation);
          }
          return null;
        default:
          throw StateError("Unexpected sqflite method ${call.method}");
      }
    });
    final originalDb = db;
    db = DBOrder();
    addTearDown(() {
      db = originalDb;
      sqlite.close();
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = null;
    });
    databaseFactory = databaseFactorySqflitePlugin;
    final database = await db.database;
    addTearDown(() async {
      final opened = await db.database;
      if (opened.isOpen) await opened.close();
    });
    final waitList = TableName.musicWaitPlay;
    await database.insert(
        waitList, musicItem2Row(music: first.copyWith(orderName: waitList)));
    final player = BBPlayer(audio: _Audio());
    addTearDown(player.dispose);
    await player.init();
    await player.addPlayerList([second]);
    player.current = player.playerList.first;
    await player.insertNext(first);
    expect(
        player.playerList.map((item) => item.id), ["first", "first", "second"]);
    final playIds = player.playerList.map((item) => item.playId).toList();
    expect(playIds, everyElement(isNotEmpty));
    expect(playIds.toSet(), hasLength(3));
    expect(player.current!.playId, playIds[0]);

    await player.reorderPlayerList(0, 2);
    await player.reorderPlayerList(-1, 0);
    await player.reorderPlayerList(0, 3);
    await player.insertNext(third);
    expect(player.playerList.map((item) => item.id),
        ["first", "second", "first", "third"]);
    player.current = fourth;
    await player.insertNext(fourth);
    final ordered = player.playerList.map((item) => item.playId).toList();
    expect(ordered.sublist(1, 4), [playIds[1], playIds[2], playIds[0]]);
    expect(player.playerList.map((item) => item.id),
        ["fourth", "first", "second", "first", "third"]);

    await database.close();
    db = DBOrder();
    final restored = BBPlayer(audio: _Audio());
    addTearDown(restored.dispose);
    await restored.init();
    expect(restored.playerList.map((item) => item.playId), ordered);
    expect(restored.playerList.map((item) => item.orderName),
        everyElement(waitList));
  });

  test("completion advances once even when the audio reports playing false",
      () async {
    final audio = _Audio();
    final player = BBPlayer(audio: audio);
    addTearDown(player.dispose);
    await player.init();
    await player.play(music: first, collection: [first, second, third]);
    final nextStarted = audio.loaded.stream.firstWhere((count) => count == 2);
    audio.nextLoad = Completer<void>();
    audio.emit(ProcessingState.completed, playing: false);
    audio.emit(ProcessingState.completed, playing: false);
    await nextStarted;
    audio.emit(ProcessingState.completed, playing: false);
    audio.nextLoad!.complete();
    await audio.started.stream.firstWhere((count) => count == 2);
    await Future<void>.delayed(Duration.zero);
    expect(player.current, same(second));
    final thirdStarted = audio.started.stream.firstWhere((count) => count == 3);
    audio.emit(ProcessingState.completed, playing: false);
    await thirdStarted;
    expect(player.current, same(third));
    expect(audio.loads, 3);
  });

  test("rapid next and previous taps during a load use the net offset",
      () async {
    final audio = _Audio();
    final player = BBPlayer(audio: audio);
    addTearDown(player.dispose);
    await player.init();
    await player.play(music: first, collection: [first, second, third, fourth]);
    final nextStarted = audio.loaded.stream.firstWhere((count) => count == 2);
    audio.nextLoad = Completer<void>();
    final skipping = player.next();
    await nextStarted;
    await player.next();
    await player.next();
    await player.next();
    await player.prev();
    audio.nextLoad!.complete();
    await skipping;
    expect(player.current, same(fourth));
    expect(audio.loads, 3);
  });

  test(
      "cache clearing keeps active keys and removes incomplete and empty files",
      () async {
    Future<File> write(List<String> segments, String data) async {
      final file =
          File(path.joinAll([temp.path, "manman-streams", ...segments]));
      await file.parent.create(recursive: true);
      return file.writeAsString(data);
    }

    final active = base64Url.encode(utf8.encode("active"));
    final retained = await write([active, "nested", "audio.m4a"], "old audio");
    final legacy = await write(["legacy.m4a"], "old");
    final partial = await write([active, "orphan.m4a.part"], "partial");
    final tmp = await write([active, "empty-dir", "orphan.tmp"], "tmp");
    final empty = await write([active, "empty.m4a"], "");
    final removed = await write(["unused", "audio.m4a"], "unused");
    expect(await audioCacheBytes(), 28);
    expect(await clearUnusedAudioCache(keepKeys: {"active", "legacy"}), 16);
    expect(await audioCacheBytes(), 12);
    for (final file in [retained, legacy]) {
      expect(await file.exists(), isTrue);
    }
    for (final file in [partial, tmp, empty, removed]) {
      expect(await file.exists(), isFalse);
    }
    expect(await tmp.parent.exists(), isFalse);
    expect(await removed.parent.exists(), isFalse);
  });

  test("cache trimming evicts the oldest track and respects retained keys",
      () async {
    final root = Directory(path.join(temp.path, "manman-streams"));
    final now = DateTime.now();
    Future<File> write(String key, int age) async {
      final folder = Directory(path.join(root.path, key));
      await folder.create(recursive: true);
      final file = await File(path.join(folder.path, "audio.m4a"))
          .writeAsString("audio");
      await file.setLastModified(now.subtract(Duration(days: age)));
      return file;
    }

    final retained = await write("active", 3);
    final oldest = await write("oldest", 2);
    final newest = await write("newest", 1);
    expect(await trimAudioCache(maxBytes: 15, keepKeys: {"active"}), 0);
    expect(await trimAudioCache(maxBytes: 10, keepKeys: {"active"}), 5);
    expect(await audioCacheBytes(), 10);
    expect(await oldest.parent.exists(), isFalse);
    expect(await newest.exists(), isTrue);
    expect(await trimAudioCache(maxBytes: 0, keepKeys: {"active"}), 5);
    expect(await retained.exists(), isTrue);
    expect(await audioCacheBytes(), 5);
  });
}

class _Audio extends AudioPlayer {
  _Audio()
      : super(handleAudioSessionActivation: false, handleInterruptions: false);

  final states = StreamController<PlayerState>.broadcast(sync: true);
  final positions = StreamController<Duration>.broadcast(sync: true);
  final loaded = StreamController<int>.broadcast();
  final started = StreamController<int>.broadcast();
  Completer<void>? nextLoad;
  int loads = 0;
  int starts = 0;

  @override
  bool playing = false;
  @override
  ProcessingState processingState = ProcessingState.idle;
  @override
  Duration position = Duration.zero;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => positions.stream;

  void emit(ProcessingState state, {bool? playing}) {
    this.playing = playing ?? this.playing;
    processingState = state;
    states.add(PlayerState(this.playing, state));
  }

  @override
  Future<Duration?> setAudioSource(AudioSource source,
      {bool preload = true,
      int? initialIndex,
      Duration? initialPosition}) async {
    loaded.add(++loads);
    final pending = nextLoad;
    if (pending != null) {
      await pending.future;
      nextLoad = null;
    }
    position = Duration.zero;
    emit(ProcessingState.ready);
    return const Duration(seconds: 30);
  }

  @override
  Future<void> play() async {
    playing = true;
    started.add(++starts);
  }

  @override
  Future<void> pause() async => playing = false;

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    this.position = position ?? Duration.zero;
    emit(ProcessingState.ready);
  }

  @override
  Future<void> dispose() async {
    await Future.wait(
        [states.close(), positions.close(), loaded.close(), started.close()]);
    await super.dispose();
  }
}

// Connect the sqflite method channel to the host SQLite library during VM tests.
// This runs the app's schema, transactions and queries against a temporary DB.
typedef _RowCallback = Int32 Function(
    Pointer<Void>, Int32, Pointer<Pointer<Uint8>>, Pointer<Pointer<Uint8>>);
typedef _NativeExec = Int32 Function(
    Pointer<Void>,
    Pointer<Uint8>,
    Pointer<NativeFunction<_RowCallback>>,
    Pointer<Void>,
    Pointer<Pointer<Uint8>>);
typedef _DartExec = int Function(
    Pointer<Void>,
    Pointer<Uint8>,
    Pointer<NativeFunction<_RowCallback>>,
    Pointer<Void>,
    Pointer<Pointer<Uint8>>);

class _TestSqlite {
  final _library = DynamicLibrary.open(Platform.isWindows
      ? "winsqlite3.dll"
      : Platform.isMacOS
          ? "/usr/lib/libsqlite3.dylib"
          : "libsqlite3.so.0");
  late final _malloc = _library.lookupFunction<Pointer<Void> Function(Int32),
      Pointer<Void> Function(int)>("sqlite3_malloc");
  late final _free = _library.lookupFunction<Void Function(Pointer<Void>),
      void Function(Pointer<Void>)>("sqlite3_free");
  late final _exec =
      _library.lookupFunction<_NativeExec, _DartExec>("sqlite3_exec");
  Pointer<Void> _db = nullptr;

  T _withString<T>(String value, T Function(Pointer<Uint8>) action) {
    final bytes = utf8.encode(value);
    final buffer = _malloc(bytes.length + 1).cast<Uint8>();
    try {
      buffer.asTypedList(bytes.length + 1)
        ..setAll(0, bytes)
        ..[bytes.length] = 0;
      return action(buffer);
    } finally {
      _free(buffer.cast());
    }
  }

  String _readString(Pointer<Uint8> value) {
    var length = 0;
    while (value[length] != 0) {
      length++;
    }
    return utf8.decode(value.asTypedList(length));
  }

  void open(String filePath) {
    final open = _library.lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Pointer<Void>>),
        int Function(Pointer<Uint8>, Pointer<Pointer<Void>>)>("sqlite3_open");
    final handle = _malloc(sizeOf<Pointer<Void>>()).cast<Pointer<Void>>();
    try {
      final result = _withString(filePath, (value) => open(value, handle));
      _db = handle.value;
      if (result != 0) throw StateError("SQLite open failed with code $result");
    } finally {
      _free(handle.cast());
    }
  }

  void close() {
    if (_db == nullptr) return;
    _library.lookupFunction<Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)>("sqlite3_close")(_db);
    _db = nullptr;
  }

  List<Map<String, Object?>> run(Map operation) {
    final values = (operation["arguments"] as List? ?? []).iterator;
    final sql =
        (operation["sql"] as String).replaceAllMapped(RegExp(r"\?"), (_) {
      if (!values.moveNext()) throw StateError("Missing SQL argument");
      return switch (values.current) {
        null => "NULL",
        num number => number.toString(),
        String value => "'${value.replaceAll("'", "''")}'",
        _ => throw StateError("Unexpected SQL argument ${values.current}"),
      };
    });
    final rows = <Map<String, Object?>>[];
    Object? callbackError;
    final callback = NativeCallable<_RowCallback>.isolateLocal(
      (Pointer<Void> _, int count, Pointer<Pointer<Uint8>> fields,
          Pointer<Pointer<Uint8>> names) {
        try {
          final row = <String, Object?>{};
          for (var index = 0; index < count; index++) {
            final name = _readString(names[index]);
            final value =
                fields[index] == nullptr ? null : _readString(fields[index]);
            row[name] = value != null &&
                    const {"id", "duration", "user_version"}.contains(name)
                ? int.parse(value)
                : value;
          }
          rows.add(row);
          return 0;
        } catch (error) {
          callbackError = error;
          return 1;
        }
      },
      exceptionalReturn: 1,
    );
    try {
      final result = _withString(
          sql,
          (value) =>
              _exec(_db, value, callback.nativeFunction, nullptr, nullptr));
      if (callbackError != null) throw callbackError!;
      if (result != 0) {
        throw StateError("SQLite query failed with code $result: $sql");
      }
      return rows;
    } finally {
      callback.close();
    }
  }
}
