import "package:bobomusic/constants/cache_key.dart";
import "package:shared_preferences/shared_preferences.dart";

Future<bool> getLaunchBilibiliConfirm() async {
  final localStorage = await SharedPreferences.getInstance();
  final bool res = localStorage.getBool(CacheKey.launchBilibiliConfirm) ?? true;
  return res;
}

setLaunchBilibiliConfirm({required bool confirm}) async {
  final localStorage = await SharedPreferences.getInstance();
  await localStorage.setBool(CacheKey.launchBilibiliConfirm, confirm);
}

Future<bool> openBilibiliVideo(
    String bvId, Future<bool> Function(Uri) launch) async {
  try {
    if (await launch(Uri.parse("bilibili://video/$bvId"))) return true;
  } catch (_) {
    // Platforms can report a missing app by throwing or returning false.
  }
  return launch(Uri.https("www.bilibili.com", "/video/$bvId/"));
}

List<Map<String, dynamic>> parseLyrics(String lyrics) {
  List<Map<String, dynamic>> parsedLyrics = [];
  List<String> lines = lyrics.split('\n');
  final timestamp = RegExp(r'^\[(\d+):(\d{2})(?:\.(\d{1,3}))?\](.*)$');
  // Duration stores signed 64-bit microseconds.
  const maxMilliseconds = 9223372036854775;
  for (String line in lines) {
    final newLine = line.replaceAll("&apos;", "'");
    final match = timestamp.firstMatch(newLine.trim());
    if (match != null) {
      final minutes = int.tryParse(match.group(1) ?? "");
      final seconds = int.tryParse(match.group(2) ?? "");
      final milliseconds =
          int.tryParse((match.group(3) ?? "").padRight(3, "0"));
      if (minutes == null ||
          minutes < 0 ||
          seconds == null ||
          seconds >= 60 ||
          milliseconds == null) {
        continue;
      }
      final remainder = seconds * 1000 + milliseconds;
      if (minutes > (maxMilliseconds - remainder) ~/ 60000) continue;
      String text = match.group(4)!;
      final totalMilliseconds = minutes * 60000 + remainder;
      if (text.trim().isNotEmpty) {
        parsedLyrics.add({
          'time': totalMilliseconds,
          'text': text,
        });
      } else if (parsedLyrics.isNotEmpty &&
          totalMilliseconds > parsedLyrics.last['time']) {
        parsedLyrics.last.putIfAbsent('end', () => totalMilliseconds);
      }
    }
  }
  parsedLyrics.sort((a, b) => a['time'].compareTo(b['time']));
  return parsedLyrics;
}
