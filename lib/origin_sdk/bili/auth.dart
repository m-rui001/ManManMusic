import "dart:async";
import "dart:convert";

import "package:bobomusic/modules/party/party_page.dart";
import "package:dio/dio.dart";
import "package:shared_preferences/shared_preferences.dart";

/// 与 [BiliClient] 共用的 UA / Referer
const String biliUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";
const String biliReferer = "https://www.bilibili.com/";

/// 内嵌 WebView 登录用的移动端 UA
///
/// 用移动端 UA 的好处：登录页会展示为手机版单列布局，
/// 不需要缩放就能直接点，体验比桌面版好很多。
const String biliMobileUserAgent =
    "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/120.0.0.0 Mobile Safari/537.36";

const String _kCookie = "bili_login_cookie";
const String _kMid = "bili_login_mid";
const String _kUname = "bili_login_uname";
const String _kFace = "bili_login_face";
const String _kVip = "bili_login_vip";
const String _kLevel = "bili_login_level";
const _cookieKeys = {
  "SESSDATA",
  "bili_jct",
  "DedeUserID",
  "DedeUserID__ckMd5",
  "sid",
};
final _invalidCookie = RegExp(r"[;\x00-\x1f\x7f]");

/// 二维码登录状态
enum BiliQrStatus {
  waiting("等待扫码", "请使用哔哩哔哩客户端扫码登录"),
  scanned("已扫码", "请在手机端确认登录"),
  expired("已失效", "二维码已失效，请刷新"),
  success("登录成功", "欢迎回来"),
  failed("登录失败", "请稍后重试");

  const BiliQrStatus(this.title, this.tip);

  final String title;
  final String tip;
}

/// 二维码登录信息
class BiliQrCode {
  final String key;
  final String url;

  const BiliQrCode({required this.key, required this.url});
}

/// 轮询结果
class BiliQrPollResult {
  final BiliQrStatus status;

  /// 仅 [BiliQrStatus.success] 时有值
  final Map<String, String>? cookies;

  const BiliQrPollResult({required this.status, this.cookies});
}

/// B 站收藏夹
class BiliFavFolder {
  final int id;
  final String title;
  final int mediaCount;
  final String cover;

  const BiliFavFolder({
    required this.id,
    required this.title,
    required this.mediaCount,
    required this.cover,
  });

  factory BiliFavFolder.fromJson(Map<String, dynamic> json) {
    return BiliFavFolder(
      id: json["id"] ?? 0,
      title: json["title"] ?? "未命名收藏夹",
      mediaCount: json["media_count"] ?? 0,
      cover: json["cover"] ?? "",
    );
  }
}

/// 收藏夹里的一个视频
class BiliFavMedia {
  final String aid;
  final String bvid;
  final String title;
  final String cover;
  final int duration;
  final String upper;

  const BiliFavMedia({
    required this.aid,
    required this.bvid,
    required this.title,
    required this.cover,
    required this.duration,
    required this.upper,
  });

  factory BiliFavMedia.fromJson(Map<String, dynamic> json) {
    final upper = json["upper"];
    return BiliFavMedia(
      aid: "${json["id"] ?? json["aid"] ?? ""}",
      bvid: "${json["bvid"] ?? ""}",
      title: "${json["title"] ?? ""}",
      cover: "${json["cover"] ?? ""}",
      duration: (json["duration"] is int) ? json["duration"] : 0,
      upper: (upper is Map ? "${upper["name"] ?? ""}" : ""),
    );
  }
}

/// B 站登录态管理（纯客户端，无服务器）
///
/// 只使用官方 web 端接口，且仅在用户主动操作时发起请求，
/// 尽量降低触发风控、导致账号受限的概率。
class BiliAuth {
  BiliAuth._();

  static final BiliAuth instance = BiliAuth._();

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      headers: {
        "User-Agent": biliUserAgent,
        "Referer": biliReferer,
        "Origin": "https://www.bilibili.com",
      },
      validateStatus: (_) => true,
    ),
  );

  /// 登录产生的 Cookie（SESSDATA / bili_jct / DedeUserID ...）
  final Map<String, String> cookies = {};

  Future<void>? _initializing;
  Future<bool>? _applyingLogin;
  int _sessionRevision = 0;
  int get sessionRevision => _sessionRevision;

  int mid = 0;
  String uname = "";
  String face = "";
  int vipStatus = 0;
  int level = 0;

  bool get isLogin => mid > 0 && _hasSession(cookies);

  static bool _hasSession(Map<String, String> values) =>
      values["SESSDATA"]?.trim().isNotEmpty == true;

  static Map<String, String> _allowedCookies(Map values) => {
        for (final key in _cookieKeys)
          if (values[key] case final String value
              when value.trim().isNotEmpty && !_invalidCookie.hasMatch(value))
            key: value,
      };

  /// CSRF token
  String get csrf => cookies["bili_jct"] ?? "";

  /// 拼成请求头用的 Cookie 字符串
  String get cookieHeader => _cookieHeader(cookies);

  static String _cookieHeader(Map<String, String> values) {
    return values.entries
        .where((e) => e.value.isNotEmpty)
        .map((e) => "${e.key}=${e.value}")
        .join("; ");
  }

  /// 冷启动时读取本地登录态
  Future<void> init() => _initializing ??= _loadStoredLogin();

  Future<void> _loadStoredLogin() async {
    final storage = await SharedPreferences.getInstance();
    final raw = storage.getString(_kCookie);
    if (raw == null || raw.isEmpty) return;

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final storedCookies = _allowedCookies(decoded);
      if (!_hasSession(storedCookies)) return;
      cookies.addAll(storedCookies);
    } catch (_) {
      return;
    }

    mid = storage.getInt(_kMid) ?? 0;
    uname = storage.getString(_kUname) ?? "";
    face = storage.getString(_kFace) ?? "";
    vipStatus = storage.getInt(_kVip) ?? 0;
    level = storage.getInt(_kLevel) ?? 0;
  }

  /// 申请二维码
  Future<BiliQrCode> qrGenerate() async {
    final resp = await _dio.get(
      "https://passport.bilibili.com/x/passport-login/web/qrcode/generate",
      queryParameters: {"source": "main-fe-header"},
    );
    final data = _pick(resp.data);
    if (data == null || data["url"] == null) {
      throw Exception("获取登录二维码失败");
    }
    return BiliQrCode(key: "${data["qrcode_key"]}", url: "${data["url"]}");
  }

  /// 轮询扫码结果
  Future<BiliQrPollResult> qrPoll(String key) async {
    final resp = await _dio.get(
      "https://passport.bilibili.com/x/passport-login/web/qrcode/poll",
      queryParameters: {"qrcode_key": key, "source": "main-fe-header"},
    );

    final body = resp.data is String ? jsonDecode(resp.data) : resp.data;
    if (body is! Map) {
      return const BiliQrPollResult(status: BiliQrStatus.failed);
    }
    final data = body["data"];
    if (data is! Map) {
      return const BiliQrPollResult(status: BiliQrStatus.failed);
    }

    final code = data["code"];
    if (code == 86101) {
      return const BiliQrPollResult(status: BiliQrStatus.waiting);
    }
    if (code == 86090) {
      return const BiliQrPollResult(status: BiliQrStatus.scanned);
    }
    if (code == 86038) {
      return const BiliQrPollResult(status: BiliQrStatus.expired);
    }
    if (code != 0) {
      return const BiliQrPollResult(status: BiliQrStatus.failed);
    }

    // 登录成功，从回调 URL 中提取 Cookie
    final url = "${data["url"] ?? ""}";
    final parsed = Uri.tryParse(url);
    final result = <String, String>{};
    if (parsed != null) {
      parsed.queryParameters.forEach((k, v) => result[k] = v);
    }

    // 部分字段为空时用 refresh_token 兜底场景不发请求，直接返回
    if (result["SESSDATA"] == null) {
      return const BiliQrPollResult(status: BiliQrStatus.failed);
    }

    return BiliQrPollResult(status: BiliQrStatus.success, cookies: result);
  }

  /// 登录成功后落地
  Future<bool> applyLogin(Map<String, String> newCookies) async {
    await init();
    final candidate = _allowedCookies(newCookies);
    if (!_hasSession(candidate)) return false;
    final pending = _refreshUserInfo(candidate, ++_sessionRevision);
    _applyingLogin = pending;
    try {
      return await pending;
    } finally {
      if (identical(_applyingLogin, pending)) _applyingLogin = null;
    }
  }

  /// 拉取/刷新用户信息
  Future<bool> refreshUserInfo() =>
      _applyingLogin ?? _refreshUserInfo(Map.of(cookies), _sessionRevision);

  Future<bool> _refreshUserInfo(
    Map<String, String> candidate,
    int revision,
  ) async {
    if (!_hasSession(candidate)) return false;
    try {
      final resp = await _dio.get(
        "https://api.bilibili.com/x/web-interface/nav",
        options: Options(headers: {"Cookie": _cookieHeader(candidate)}),
      );
      final data = _pick(resp.data);
      final uid = data?["mid"];
      if (resp.statusCode != 200 ||
          data == null ||
          data["isLogin"] != true ||
          uid is! int ||
          uid <= 0) {
        return false;
      }
      final storage = await SharedPreferences.getInstance();
      if (revision != _sessionRevision) return false;

      final newName = data["uname"]?.toString() ?? "";
      final newFace = data["face"]?.toString() ?? "";
      final newVip = data["vipStatus"] is int ? data["vipStatus"] as int : 0;
      final lvl = data["level_info"];
      final newLevel = lvl is Map && lvl["current_level"] is int
          ? lvl["current_level"] as int
          : 0;
      await Future.wait([
        storage.setString(_kCookie, jsonEncode(candidate)),
        storage.setInt(_kMid, uid),
        storage.setString(_kUname, newName),
        storage.setString(_kFace, newFace),
        storage.setInt(_kVip, newVip),
        storage.setInt(_kLevel, newLevel),
      ]);
      if (revision != _sessionRevision) return false;
      if (mid != uid || cookieHeader != _cookieHeader(candidate)) {
        _sessionRevision++;
      }
      cookies
        ..clear()
        ..addAll(candidate);
      mid = uid;
      uname = newName;
      face = newFace;
      vipStatus = newVip;
      level = newLevel;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 退出登录
  Future<void> logout() async {
    await init();
    ++_sessionRevision;
    _applyingLogin = null;
    final leaving = PartySession.instance.leave();
    cookies.clear();
    mid = 0;
    uname = "";
    face = "";
    vipStatus = 0;
    level = 0;
    try {
      final storage = await SharedPreferences.getInstance();
      await Future.wait([
        for (final key in [_kCookie, _kMid, _kUname, _kFace, _kVip, _kLevel])
          storage.remove(key),
      ]);
    } finally {
      await leaving;
    }
  }

  /// 获取收藏夹列表（需要登录）
  Future<List<BiliFavFolder>> fetchFavFolders() async {
    if (!isLogin) throw Exception("请先登录哔哩哔哩账号");

    final resp = await _dio.get(
      "https://api.bilibili.com/x/v3/fav/folder/created/list-all",
      queryParameters: {
        "up_mid": "$mid",
        "web_location": "333.1387",
      },
      options: Options(headers: {"Cookie": cookieHeader}),
    );

    final data = _pick(resp.data);
    if (data == null) return [];

    final list = data["list"];
    if (list is! List) return [];

    return list
        .whereType<Map>()
        .map((e) => BiliFavFolder.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 获取某个收藏夹的内容（分页）
  Future<List<BiliFavMedia>> fetchFavMedias({
    required int mediaId,
    int page = 1,
    int pageSize = 20,
  }) async {
    if (!isLogin) throw Exception("请先登录哔哩哔哩账号");

    final resp = await _dio.get(
      "https://api.bilibili.com/x/v3/fav/resource/list",
      queryParameters: {
        "media_id": "$mediaId",
        "pn": "$page",
        "ps": "$pageSize",
        "keyword": "",
        "order": "mtime",
        "type": "0",
        "tid": "0",
        "platform": "web",
        "web_location": "333.1387",
      },
      options: Options(headers: {"Cookie": cookieHeader}),
    );

    final data = _pick(resp.data);
    if (data == null) return [];

    final medias = data["medias"];
    if (medias is! List) return [];

    return medias
        .whereType<Map>()
        .map((e) => BiliFavMedia.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.bvid.isNotEmpty)
        .toList();
  }

  /// 统一解包 `{code, message, data}` 结构
  Map<String, dynamic>? _pick(dynamic raw) {
    final body = raw is String ? jsonDecode(raw) : raw;
    if (body is! Map) return null;
    final data = body["data"];
    if (data is! Map) return null;
    return Map<String, dynamic>.from(data);
  }

  /// 拉取我关注的人（需要登录）
  ///
  /// 说明：B 站没有公开的「互关好友」接口，这里用关注列表代替。
  /// 只在用户主动打开「一起听」时拉一页，不做翻页/轮询，避免触发风控。
  Future<List<BiliFriend>> fetchFriends(
      {int page = 1, int pageSize = 20}) async {
    if (!isLogin) throw Exception("请先登录哔哩哔哩账号");

    final resp = await _dio.get(
      "https://api.bilibili.com/x/relation/followings",
      queryParameters: {
        "vmid": "$mid",
        "pn": "$page",
        "ps": "$pageSize",
        "order": "desc",
        "order_type": "",
      },
      options: Options(headers: {"Cookie": cookieHeader}),
    );

    final data = _pick(resp.data);
    if (data == null) return [];

    final list = data["list"];
    if (list is! List) return [];

    return list
        .whereType<Map>()
        .map((e) => BiliFriend.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.mid > 0)
        .toList();
  }
}

/// 关注的 UP 主 / 用户
class BiliFriend {
  final int mid;
  final String uname;
  final String face;
  final String sign;

  const BiliFriend({
    required this.mid,
    required this.uname,
    required this.face,
    required this.sign,
  });

  factory BiliFriend.fromJson(Map<String, dynamic> json) {
    return BiliFriend(
      mid: (json["mid"] is int)
          ? json["mid"]
          : int.tryParse("${json["mid"]}") ?? 0,
      uname: "${json["uname"] ?? ""}",
      face: "${json["face"] ?? ""}",
      sign: "${json["sign"] ?? ""}",
    );
  }

  /// 该好友的个人房间号（与自己房间号规则一致）
  String get roomId => "bili_$mid";
}
