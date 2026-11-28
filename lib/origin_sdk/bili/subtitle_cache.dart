import "dart:convert";

import "package:shared_preferences/shared_preferences.dart";

/// Parsed subtitle cache. Bump [formatVersion] when subtitleToLrc changes.
/// Only successful, nonempty LRC is retained; transient failures can be retried.
class SubtitleCache {
  SubtitleCache({this.maxEntries = 48, this.maxCharacters = 512 * 1024});

  static final instance = SubtitleCache();
  static const storageKey = "manman_subtitle_cache";
  static const formatVersion = 1;
  final int maxEntries;
  final int maxCharacters;
  final _entries = <String, String>{};
  final _pending = <String, Future<String?>>{};
  Future<void>? _initializing;
  Future<void> _writing = Future.value();
  SharedPreferences? _storage;

  Future<String?> getOrLoad({
    required String video,
    required String cid,
    required Future<String?> Function() load,
  }) {
    final key = jsonEncode([video, cid]);
    return _pending.putIfAbsent(key, () async {
      try {
        await (_initializing ??= _read());
        final cached = _entries.remove(key);
        if (cached != null) {
          _entries[key] = cached;
          return cached;
        }
        final value = await load();
        if (value == null || value.trim().isEmpty) return null;
        if (value.length <= maxCharacters) {
          _entries[key] = value;
          _trim();
          // Serialize snapshots, so concurrent songs cannot overwrite newer data.
          final snapshot = jsonEncode({
            "version": formatVersion,
            "entries": _entries,
          });
          _writing = _writing.then((_) async {
            try {
              await _storage?.setString(storageKey, snapshot);
            } catch (_) {
              // Preferences are only a cache, never a playback dependency.
            }
          });
          await _writing;
        }
        return value;
      } finally {
        _pending.remove(key);
      }
    });
  }

  Future<void> _read() async {
    try {
      _storage = await SharedPreferences.getInstance();
      final raw = _storage!.getString(storageKey);
      if (raw == null) return;
      final data = jsonDecode(raw);
      if (data is! Map || data["version"] != formatVersion) {
        await _storage!.remove(storageKey);
        return;
      }
      final entries = data["entries"];
      if (entries is! Map) return;
      for (final entry in entries.entries) {
        if (entry.key is String &&
            entry.value is String &&
            (entry.value as String).trim().isNotEmpty) {
          _entries[entry.key as String] = entry.value as String;
        }
      }
      _trim();
    } catch (_) {
      // Malformed/old preferences or unavailable storage are cache misses.
    }
  }

  void _trim() {
    var characters = _entries.values.fold<int>(0, (n, s) => n + s.length);
    while (_entries.isNotEmpty &&
        (_entries.length > maxEntries || characters > maxCharacters)) {
      characters -= _entries.remove(_entries.keys.first)!.length;
    }
  }
}
