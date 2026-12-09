import "dart:convert";
import "dart:io";

import "package:audio_service/audio_service.dart";
import "package:bobomusic/origin_sdk/bili/auth.dart";
import "package:bobomusic/origin_sdk/bili/utils.dart";
import "package:bobomusic/utils/clear_html_tags.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bobomusic/origin_sdk/service.dart";
import "package:flutter/services.dart";
import "package:flutter_cache_manager/flutter_cache_manager.dart";
import "package:just_audio/just_audio.dart";
import "package:path/path.dart" as path;
import "package:path_provider/path_provider.dart";
import "package:uuid/uuid.dart";

final _legacyAudioCache = CacheManager(Config("bbmusicMediaCache"));
const _cacheLookupTimeout = Duration(seconds: 3);
const _uuid = Uuid();
const int defaultAudioCacheMaxBytes = 512 * 1024 * 1024;

String music2cacheKey(MusicItem music) => "${music.origin.value}-${music.id}";

String _encodeCacheKey(String key) => base64Url.encode(utf8.encode(key));

Future<Directory> _audioCacheDirectory() async => Directory(
    path.join((await getTemporaryDirectory()).path, "manman-streams"));

typedef _CacheFile = ({File file, FileStat stat});

class _CacheGroup {
  final files = <_CacheFile>[];
  final directories = <Directory>[];

  int get bytes => files.fold(0, (total, entry) => total + entry.stat.size);

  DateTime get modified {
    var newest = DateTime.fromMillisecondsSinceEpoch(0);
    for (final entry in files) {
      if (entry.stat.modified.isAfter(newest)) newest = entry.stat.modified;
    }
    return newest;
  }
}

bool _isIncomplete(String filePath) =>
    const {".part", ".tmp"}.contains(path.extension(filePath).toLowerCase());

final _cacheFileSuffix = RegExp(
    r"(?:\.(?:m4a|mp3|aac|flac|ogg|opus|wav|webm|m4s))?(?:\.(?:mime|quality))?(?:\.(?:part|tmp))?$",
    caseSensitive: false);

Stream<FileSystemEntity> _cacheEntries(Directory directory) async* {
  try {
    await for (final entry in directory.list(followLinks: false)) {
      yield entry;
    }
  } on FileSystemException {
    // The temporary directory may disappear or become inaccessible.
  }
}

Future<Map<String, _CacheGroup>> _scanAudioCache() async {
  final Directory root;
  try {
    root = await _audioCacheDirectory();
  } on MissingPluginException {
    return {};
  } on PlatformException {
    return {};
  } on MissingPlatformDirectoryException {
    return {};
  } on FileSystemException {
    return {};
  }
  final groups = <String, _CacheGroup>{};

  Future<void> scan(FileSystemEntity entry, _CacheGroup group) async {
    if (entry is File) {
      try {
        final stat = await entry.stat();
        if (stat.type == FileSystemEntityType.file) {
          group.files.add((file: entry, stat: stat));
        }
      } on FileSystemException {
        // An individual file can disappear during a scan.
      }
    } else if (entry is Directory) {
      await for (final child in _cacheEntries(entry)) {
        await scan(child, group);
      }
      group.directories.add(entry);
    }
  }

  await for (final entry in _cacheEntries(root)) {
    if (entry is Link) continue;
    final name = path.basename(entry.path);
    final key = entry is File ? name.replaceFirst(_cacheFileSuffix, "") : name;
    await scan(entry, groups.putIfAbsent(key, _CacheGroup.new));
  }
  return groups;
}

Set<String> _cacheNames(Set<String> keys) =>
    {...keys, ...keys.map(_encodeCacheKey)};

Future<int> _deleteCacheFiles(Iterable<_CacheFile> entries) async {
  var freed = 0;
  for (final entry in entries) {
    try {
      await entry.file.delete();
      freed += entry.stat.size;
    } on FileSystemException {
      // The file may already be gone or in use.
    }
  }
  return freed;
}

Future<void> _deleteEmptyCacheDirectories(_CacheGroup group) async {
  for (final directory in group.directories) {
    try {
      await directory.delete();
    } on FileSystemException {
      // A retained or newly written file may still be in this directory.
    }
  }
}

/// Returns the disk footprint of cached tracks and their download files.
Future<int> audioCacheBytes() async => (await _scanAudioCache())
    .values
    .fold<int>(0, (total, group) => total + group.bytes);

/// Clears unretained tracks and removes incomplete files from retained tracks.
Future<int> clearUnusedAudioCache({Set<String> keepKeys = const {}}) async {
  final names = _cacheNames(keepKeys);
  final groups = await _scanAudioCache();
  var freed = 0;
  for (final entry in groups.entries) {
    final group = entry.value;
    final files = names.contains(entry.key)
        ? group.files.where(
            (file) => file.stat.size == 0 || _isIncomplete(file.file.path))
        : group.files;
    freed += await _deleteCacheFiles(files);
    await _deleteEmptyCacheDirectories(group);
  }
  return freed;
}

/// Evicts the oldest unretained tracks until the cache fits the byte budget.
Future<int> trimAudioCache({
  int maxBytes = defaultAudioCacheMaxBytes,
  Set<String> keepKeys = const {},
}) async {
  final groups = await _scanAudioCache();
  final size = groups.values.fold(0, (total, group) => total + group.bytes);
  if (size <= maxBytes) return 0;
  final names = _cacheNames(keepKeys);
  final candidates = groups.entries
      .where((entry) => !names.contains(entry.key))
      .map((entry) => (group: entry.value, modified: entry.value.modified))
      .toList()
    ..sort((a, b) => a.modified.compareTo(b.modified));
  var freed = 0;
  for (final candidate in candidates) {
    if (size - freed <= maxBytes) break;
    freed += await _deleteCacheFiles(candidate.group.files);
    await _deleteEmptyCacheDirectories(candidate.group);
  }
  return freed;
}

typedef PlaybackSourceKey = ({OriginType origin, String id, String localPath});

PlaybackSourceKey playbackSourceKey(MusicItem music) =>
    (origin: music.origin, id: music.id, localPath: music.localPath);

typedef PlaybackSource = ({AudioSource audio, String description});

class AudioCandidate {
  final File? file;
  final MusicUrl? remote;
  final File? playbackCache;
  final String description;

  const AudioCandidate.local(File this.file, this.description)
      : remote = null,
        playbackCache = null;

  AudioCandidate.online(MusicUrl this.remote, this.playbackCache)
      : file = null,
        description = remote.description.isEmpty ? "在线音轨" : remote.description;
}

typedef _CachedTrack = ({
  File file,
  String description,
  String format,
  int bitrate,
  String? variant,
});

MediaItem music2mediaItem(MusicItem music) {
  final cover = firstBiliCover([music.cover]);
  final album = clearHtmlTags(music.collectionName).trim();
  return MediaItem(
    id: music.id.isEmpty ? music.localPath : music.id,
    title: clearHtmlTags(music.name).trim(),
    artist: clearHtmlTags(music.author).trim(),
    album: album.isEmpty ? null : album,
    duration: music.duration > 0 ? Duration(seconds: music.duration) : null,
    artUri: cover.isEmpty ? null : Uri.parse(cover),
  );
}

Stream<PlaybackSource> musicSources(MusicItem music) async* {
  final tag = music2mediaItem(music);
  await for (final candidate in musicAudioCandidates(music)) {
    final file = candidate.file;
    if (file != null) {
      yield (
        audio: AudioSource.file(file.path, tag: tag),
        description: candidate.description,
      );
      continue;
    }
    final remote = candidate.remote!;
    final uri = Uri.parse(remote.url);
    final cache = candidate.playbackCache;
    if (cache != null) {
      yield (
        audio: LockCachingAudioSource(
          uri,
          headers: remote.headers,
          cacheFile: cache,
          tag: tag,
        ),
        description: candidate.description,
      );
    }
    yield (
      audio: AudioSource.uri(uri, headers: remote.headers, tag: tag),
      description: candidate.description,
    );
  }
}

Stream<AudioCandidate> musicAudioCandidates(MusicItem music) async* {
  if (music.localPath.isNotEmpty) {
    final file = File(music.localPath);
    final canRecover = music.origin == OriginType.bili && music.id.isNotEmpty;
    if (await file.exists()) {
      yield AudioCandidate.local(file, "本地文件");
      if (!canRecover) return;
    } else if (!canRecover) {
      throw StateError("本地音频文件不存在，可能已移动或删除");
    }
  }

  final auth = BiliAuth.instance;
  int accountId() => auth.isLogin ? auth.mid : 0;
  final account = accountId();
  final storage = await _audioCacheDirectory();
  final key = _encodeCacheKey(music2cacheKey(music));
  final directory = Directory(path.join(storage.path, key));
  final cached = await _cachedTracks(music, directory, account);

  MusicUrl? primary;
  try {
    final request = service.getMusicUrl(music.id);
    primary =
        await (cached.isEmpty ? request : request.timeout(_cacheLookupTimeout));
  } catch (_) {
    if (cached.isEmpty) rethrow;
  }

  final yieldedFiles = <String>{};
  if (primary != null) {
    final candidates = [primary, ...primary.alternatives];
    for (final remote in candidates) {
      if (remote.requiresAccount && account != accountId()) continue;
      final variant = _cacheVariant(remote);
      for (final item in cached) {
        final matches = item.variant == variant ||
            (item.variant == null &&
                item.format == remote.format &&
                (item.bitrate / 1000).round() ==
                    (remote.bitrate / 1000).round());
        if (matches && yieldedFiles.add(item.file.path)) {
          yield AudioCandidate.local(item.file, item.description);
        }
      }
      if (remote.requiresAccount && account != accountId()) continue;
      final scope = remote.requiresAccount ? account : 0;
      final canCache = !remote.requiresAccount || scope > 0;
      // Separate temporary downloads so a failed CDN attempt cannot overwrite
      // a completed file or another in-flight download of the same rendition.
      final cache = canCache
          ? File(path.join(directory.path, "$scope.$variant.${_uuid.v4()}.m4a"))
          : null;
      yield AudioCandidate.online(remote, cache);
    }
  }
  for (final item in cached) {
    final restricted = item.format == "FLAC" || item.format == "杜比音轨";
    if (restricted &&
        (primary != null || item.variant == null || account != accountId())) {
      continue;
    }
    if (yieldedFiles.add(item.file.path)) {
      yield AudioCandidate.local(item.file, item.description);
    }
  }
}

String _cacheVariant(MusicUrl url) => base64Url.encode(utf8.encode(jsonEncode([
      url.format,
      url.bitrate,
      url.trackId,
      url.codec,
    ])));

Future<List<_CachedTrack>> _cachedTracks(
    MusicItem music, Directory directory, int account) async {
  final tracks = <_CachedTrack>[];
  try {
    if (await directory.exists()) {
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is! File || _isIncomplete(entry.path)) continue;
        final parts = path.basename(entry.path).split(".");
        if (parts.length != 4 || parts.last != "m4a") continue;
        final scope = int.tryParse(parts.first);
        if (scope == null || (scope != 0 && scope != account)) continue;
        try {
          final variant = parts[1];
          final metadata = jsonDecode(utf8.decode(base64Url.decode(variant)));
          if (metadata case [String format, int bitrate, int _, String _]) {
            final quality = MusicUrl(url: "", format: format, bitrate: bitrate);
            if (quality.requiresAccount != (scope != 0)) continue;
            if (await entry.length() == 0) continue;
            tracks.add((
              file: entry,
              format: format,
              bitrate: bitrate,
              variant: variant,
              description: _cachedDescription(quality.description),
            ));
          }
        } on FormatException {
          // Ignore files outside the rendition naming format.
        } on FileSystemException {
          // The OS can evict an individual cache file during listing.
        }
      }
    }
  } on FileSystemException {
    // Streaming still works if temporary storage is unavailable.
  }

  final old = File("${directory.path}.m4a");
  try {
    if (await old.exists() && await old.length() > 0) {
      final label = await _readLegacyDescription(old);
      final parts = label.split(" · ");
      final bitrate = RegExp(r"^约 (\d+) kbps$").firstMatch(parts.last);
      tracks.add((
        file: old,
        format: parts.first,
        bitrate: (int.tryParse(bitrate?.group(1) ?? "") ?? 0) * 1000,
        variant: null,
        description: _cachedDescription(label),
      ));
    }
  } on FileSystemException {
    // The legacy cache can disappear between lookup and playback.
  }
  if (tracks.isEmpty) {
    try {
      final previous =
          await _legacyAudioCache.getFileFromCache(music2cacheKey(music));
      final file = previous?.file;
      if (file != null &&
          !_isIncomplete(file.path) &&
          await file.exists() &&
          await file.length() > 0) {
        tracks.add((
          file: file,
          format: "",
          bitrate: 0,
          variant: null,
          description: _cachedDescription(""),
        ));
      }
    } catch (_) {
      // This cache was written by older releases and may be unavailable.
    }
  }

  int priority(String format) => switch (format) {
        "FLAC" => 0,
        "AAC" || "DASH" => 1,
        "杜比音轨" => 2,
        _ => 3,
      };
  tracks.sort((a, b) {
    final byFormat = priority(a.format).compareTo(priority(b.format));
    return byFormat == 0 ? b.bitrate.compareTo(a.bitrate) : byFormat;
  });
  return tracks;
}

String _cachedDescription(String label) =>
    label.isEmpty ? "本机缓存" : "$label · 本机缓存";

Future<String> _readLegacyDescription(File cache) async {
  try {
    return await File("${cache.path}.quality").readAsString();
  } on FileSystemException {
    return "";
  }
}
