import "dart:convert";
import "dart:io";

import "package:bobomusic/event_bus/event_bus.dart";
import "package:bobomusic/modules/download/types.dart";
import "package:bobomusic/modules/player/source.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bot_toast/bot_toast.dart";
import "package:device_info_plus/device_info_plus.dart";
import "package:dio/dio.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:path/path.dart" as path;
import "package:path_provider/path_provider.dart";
import "package:permission_handler/permission_handler.dart";

final _dio = Dio(BaseOptions(
  connectTimeout: const Duration(seconds: 10),
  receiveTimeout: const Duration(seconds: 30),
));
const _downloadsChannel = MethodChannel("manman/downloads");

class DownloadModel extends ChangeNotifier {
  // 列表
  final List<DownloadItem> list = [];
  // 并行数量
  int parallelCount = 3;

  // 添加下载任务
  void addDownloadTask(DownloadItem item) {
    list.add(item);
    notifyListeners();
  }

  // 下载
  void download(List<MusicItem> musics) async {
    for (final item in musics) {
      try {
        final resultPath = await _downloadMusic(item);
        BotToast.showText(text: "下载完成: $resultPath");
        eventBus.fire(ScanLocalListWithoutLoading());
      } catch (_) {
        BotToast.showText(text: "下载失败");
      }
    }
  }
}

Future<Directory?> getDownloadDir() async {
  if (Platform.isAndroid) {
    return Directory("/storage/emulated/0/Download/满满音乐");
  }
  return getDownloadsDirectory();
}

String _safeFilename(String name) {
  final sanitized = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]'), "_");
  // Leave room for the extension and any suffix added by the filesystem.
  final limited = StringBuffer();
  var remaining = 200;
  for (final rune in sanitized.runes) {
    final character = String.fromCharCode(rune);
    remaining -= utf8.encode(character).length;
    if (remaining < 0) break;
    limited.write(character);
  }
  final stem = limited.toString().trim().replaceAll(RegExp(r'^\.+|[. ]+$'), "");
  if (stem.isEmpty) return "audio";
  if (RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
          caseSensitive: false)
      .hasMatch(stem)) {
    return "_$stem";
  }
  return stem;
}

String _extension(AudioCandidate source) {
  final format = source.remote?.format ?? source.description.split(" · ").first;
  if (format.toLowerCase() == "flac") return ".flac";
  final file = source.file;
  if (file == null) return ".m4a";
  final extension = path.extension(file.path).toLowerCase();
  return RegExp(r"^\.[a-z0-9]{1,10}$").hasMatch(extension) ? extension : ".m4a";
}

Future<String> _downloadMusic(MusicItem music) async {
  final androidSdk = Platform.isAndroid
      ? (await DeviceInfoPlugin().androidInfo).version.sdkInt
      : null;
  final useMediaStore = androidSdk != null && androidSdk >= 29;
  if (androidSdk != null &&
      androidSdk < 29 &&
      !await Permission.storage.status.isGranted &&
      !await Permission.storage.request().isGranted) {
    throw StateError("未授权");
  }
  final directory =
      useMediaStore ? await getTemporaryDirectory() : await getDownloadDir();
  if (directory == null) throw StateError("找不到下载目录");
  await directory.create(recursive: true);

  final stem = _safeFilename(music.name);
  final temporary = await directory.createTemp(".manman-download-");
  final partial = File(path.join(temporary.path, "audio.part"));
  try {
    await for (final source in musicAudioCandidates(music)) {
      final file = source.file;
      final remote = source.remote;
      try {
        if (file != null) {
          await file.copy(partial.path);
        } else {
          await _dio.download(
            remote!.url,
            partial.path,
            options: Options(headers: remote.headers),
          );
        }
      } on DioException {
        continue;
      } on FileSystemException {
        if (file != null && !await file.exists()) continue;
        rethrow;
      }

      final filename = stem + _extension(source);
      if (useMediaStore) {
        await _downloadsChannel.invokeMethod<void>("publish", {
          "sourcePath": partial.path,
          "filename": filename,
        });
        return "Download/满满音乐";
      }
      final destination = path.join(directory.path, filename);
      await partial.rename(destination);
      return destination;
    }
    throw StateError("找不到可下载的音轨");
  } finally {
    if (await partial.exists()) await partial.delete();
    await temporary.delete();
  }
}
