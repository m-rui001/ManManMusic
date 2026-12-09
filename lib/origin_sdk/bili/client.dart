import "dart:async";
import "dart:convert";
import "dart:io";

import "package:bot_toast/bot_toast.dart";
import "package:bobomusic/origin_sdk/bili/utils.dart";
import "package:dio/dio.dart";
import "package:shared_preferences/shared_preferences.dart";
import "../origin_types.dart";
import "./auth.dart";
import "./sign.dart";
import "./subtitle.dart";
import "./subtitle_cache.dart";
import "./ticket.dart";
import "./types.dart";

const _timeout = Duration(seconds: 10);
const _cacheTtl = Duration(days: 1);
const _retryDelay = Duration(minutes: 1);
const _cacheCreatedAtKey = "bili_catch_created_at";
const _signImgKey = "bili_sign_img_key";
const _signSubKey = "bili_sign_sub_key";
const _ticketKey = "bili_ticket";
const _spiB3 = "bili_spi_b3";
const _spiB4 = "bili_spi_b4";
const _cacheVersionKey = "bili_cache_version";
const _cacheVersionValue = "4";

class BiliClient implements OriginService {
  final dio = Dio(BaseOptions(
    connectTimeout: _timeout,
    receiveTimeout: _timeout,
    headers: {"User-Agent": biliUserAgent, "Referer": biliReferer},
  ));

  SignData? signData;
  SpiData? spiData;
  String? ticket;
  String? bNut;

  BiliBNut? _bNutCache;
  DateTime? _bNutRefreshAt;
  DateTime? _credentialsRefreshAt;
  Completer<void>? _initializing;

  final Duration serverClockOffset;

  BiliClient({this.serverClockOffset = Duration.zero}) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final host = options.uri.host;
          if (options.extra["bootstrap"] != true &&
              (host == "api.bilibili.com" || host == "s.search.bilibili.com")) {
            final auth = BiliAuth.instance;
            final isPlayUrl = options.uri.path == "/x/player/wbi/playurl";
            final cookies = [
              if (!isPlayUrl) ...[
                if (spiData?.b4.isNotEmpty == true) "buvid4=${spiData!.b4}",
                if (spiData?.b3.isNotEmpty == true) "buvid3=${spiData!.b3}",
                if (ticket?.isNotEmpty == true) "bili_ticket=$ticket",
                if (bNut?.isNotEmpty == true) "b_nut=$bNut",
              ],
              if (auth.isLogin) auth.cookieHeader,
            ];
            if (cookies.isNotEmpty) {
              options.headers["Cookie"] = cookies.join("; ");
            }
          }
          handler.next(options);
        },
        onError: (error, handler) {
          handler.reject(_requestError(
            error.requestOptions,
            error.type,
            statusCode: error.response?.statusCode,
          ));
        },
        onResponse: (response, handler) {
          final request = response.requestOptions;
          final data = response.data;
          // nav 和搜索建议返回不同的数据结构。
          if (request.uri.path == "/x/web-interface/nav" || data is! Map) {
            return handler.next(response);
          }
          final code = data["code"];
          final resData = data["data"];
          final throttled = resData is Map && resData["v_voucher"] != null;
          if ((data.containsKey("code") && code != 0) || throttled) {
            if (request.extra["silent"] != true) {
              BotToast.showText(
                text: throttled ? "请求失败，触发风控，请稍后重试" : "请求失败，请稍后重试",
              );
            }
            return handler.reject(_requestError(
              request,
              DioExceptionType.badResponse,
              statusCode: response.statusCode,
              code: code is int ? code : null,
            ));
          }
          handler.next(response);
        },
      ),
    );
  }

  DioException _requestError(
    RequestOptions request,
    DioExceptionType type, {
    int? statusCode,
    int? code,
  }) {
    final uri = request.uri;
    final url =
        Uri(scheme: uri.scheme, host: uri.host, path: uri.path).toString();
    final logData = {
      "url": url,
      "statusCode": statusCode,
      if (code != null) "code": code,
    };
    return DioException(
      requestOptions: RequestOptions(path: url, method: request.method),
      type: type,
      error: logData,
      message: "哔哩哔哩请求失败，请稍后重试",
    );
  }

  Future<void> init() {
    final pending = _initializing;
    if (pending != null) return pending.future;

    final completer = Completer<void>();
    _initializing = completer;
    unawaited(_initialize().then<void>(
      (_) {
        _initializing = null;
        completer.complete();
      },
      onError: (Object error, StackTrace stack) {
        _initializing = null;
        completer.completeError(error, stack);
      },
    ));
    return completer.future;
  }

  Future<void> _initialize() async {
    final bNutItem = await getBNut();
    bNut = bNutItem?.bNut;
    final previousSpi = spiData;
    if (bNutItem != null && previousSpi != null) {
      spiData = SpiData(b3: bNutItem.b3, b4: previousSpi.b4);
    }
    final now = DateTime.now();
    if (_credentialsRefreshAt?.isAfter(now) == true) return;

    final storage = await SharedPreferences.getInstance();
    final createdAt = storage.getInt(_cacheCreatedAtKey);
    if (createdAt != null &&
        storage.getString(_cacheVersionKey) == _cacheVersionValue) {
      final created = DateTime.fromMillisecondsSinceEpoch(createdAt);
      final refreshAt = created.add(_cacheTtl);
      if (!created.isAfter(now) && refreshAt.isAfter(now)) {
        final imgKey = storage.getString(_signImgKey);
        final subKey = storage.getString(_signSubKey);
        final b3 = storage.getString(_spiB3);
        final b4 = storage.getString(_spiB4);
        final cachedTicket = storage.getString(_ticketKey);
        if (imgKey != null &&
            subKey != null &&
            imgKey.length == 32 &&
            subKey.length == 32 &&
            b3 != null &&
            b4 != null &&
            cachedTicket?.isNotEmpty == true) {
          signData = SignData(imgKey: imgKey, subKey: subKey);
          spiData = SpiData(b3: bNutItem?.b3 ?? b3, b4: b4);
          ticket = cachedTicket;
          _credentialsRefreshAt = refreshAt;
          return;
        }
      }
    }

    await Future.wait([
      getSignData().then((value) => signData = value),
      _optional(getSpiData).then((value) => spiData = value),
      _optional(() => getBiliTicket("")).then((value) => ticket = value),
    ]);
    final spi = spiData;
    if (bNutItem != null) {
      spiData = SpiData(b3: bNutItem.b3, b4: spi?.b4 ?? "");
    }

    final newTicket = ticket;
    if (newTicket == null || newTicket.isEmpty || spi == null) {
      _credentialsRefreshAt = DateTime.now().add(_retryDelay);
      return;
    }

    final sign = signData!;
    final savedAt = DateTime.now();
    _credentialsRefreshAt = savedAt.add(_cacheTtl);
    await storage.setString(_signImgKey, sign.imgKey);
    await storage.setString(_signSubKey, sign.subKey);
    await storage.setString(_spiB3, spi.b3);
    await storage.setString(_spiB4, spi.b4);
    await storage.setString(_ticketKey, newTicket);
    await storage.setString(_cacheVersionKey, _cacheVersionValue);
    await storage.setInt(_cacheCreatedAtKey, savedAt.millisecondsSinceEpoch);
  }

  Future<T?> _optional<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on Exception {
      return null;
    }
  }

  // 获取签名秘钥
  Future<SignData> getSignData() async {
    final response = await dio.get(
      "https://api.bilibili.com/x/web-interface/nav",
      options: Options(extra: {"silent": true}),
    );
    final data = response.data;
    if (data is! Map<String, dynamic>) {
      throw const FormatException("Invalid Bilibili WBI response");
    }
    return SignData.fromJson(data);
  }

  // 获取 spi 唯一标识
  Future<SpiData> getSpiData() async {
    final response = await dio.get(
      "https://api.bilibili.com/x/frontend/finger/spi",
      options: Options(extra: {"silent": true, "bootstrap": true}),
    );
    final data = response.data;
    if (data is! Map<String, dynamic>) {
      throw const FormatException("Invalid Bilibili device ID response");
    }
    return SpiData.fromJson(data);
  }

  // 获取 b_nut
  Future<BiliBNut?> getBNut() async {
    final now = DateTime.now();
    if (_bNutRefreshAt?.isAfter(now) == true) return _bNutCache;
    _bNutCache = null;
    _bNutRefreshAt = now.add(_retryDelay);

    try {
      final response = await dio.get(
        biliReferer,
        options: Options(
          extra: {"silent": true, "bootstrap": true},
          responseType: ResponseType.plain,
        ),
      );
      final receivedAt = DateTime.now();
      var expiresAt = receivedAt.add(_cacheTtl);
      final values = <String, String>{};
      for (final header
          in response.headers[HttpHeaders.setCookieHeader] ?? <String>[]) {
        final name = header.split("=").first.trim();
        if (name != "buvid3" && name != "b_nut") continue;
        final cookie = Cookie.fromSetCookieValue(header);
        final maxAge = cookie.maxAge;
        final expiry = maxAge == null
            ? cookie.expires
            : receivedAt.add(Duration(seconds: maxAge));
        if (expiry != null && expiry.isBefore(expiresAt)) expiresAt = expiry;
        values[name] = cookie.value;
      }
      final b3 = values["buvid3"];
      final nut = values["b_nut"];
      if (b3 == null ||
          b3.isEmpty ||
          nut == null ||
          nut.isEmpty ||
          !expiresAt.isAfter(receivedAt)) {
        return null;
      }
      _bNutCache = BiliBNut(bNut: nut, b3: b3);
      _bNutRefreshAt = expiresAt;
      return _bNutCache;
    } on Exception {
      return null;
    }
  }

  // 搜索
  @override
  Future<SearchResponse> search(SearchParams params) async {
    await init();
    const url = "https://api.bilibili.com/x/web-interface/wbi/search/type";
    Map<String, String> query = _signParams({
      "search_type": "video",
      "keyword": params.keyword,
      "page": params.page.toString(),
      "pagesize": "20",
    });
    final apiPath = Uri.parse(url).replace(queryParameters: query).toString();
    final response = await dio.get(apiPath);
    return BiliSearchResponse.fromJson(response.data);
  }

  // 搜索条目详情
  @override
  Future<SearchItem> searchDetail(String id) async {
    BiliId biliid = BiliId.unicode(id);
    await init();
    const url = "https://api.bilibili.com/x/web-interface/view";
    Map<String, String> query = _signParams({
      "aid": biliid.aid,
      "bvid": biliid.bvid,
    });
    final response = await dio.get(
      Uri.parse(url).replace(queryParameters: query).toString(),
    );
    final data = response.data["data"];
    return BiliSearchItem.fromJson(data);
  }

  // 搜索视频所在系列或合集
  Future<BiliSearchSeasonItem?> searchSeason(int mid, int seasonId) async {
    await init();
    const url =
        "https://api.bilibili.com/x/polymer/web-space/seasons_archives_list";
    return loadSeasonPages((page, size) async {
      final query = _signParams({
        "mid": "$mid",
        "season_id": "$seasonId",
        "page_num": "$page",
        "page_size": "$size",
      });
      final response = await dio.get(
        Uri.parse(url).replace(queryParameters: query).toString(),
      );
      if (response.statusCode != 200 ||
          response.data["data"] is! Map<String, dynamic>) {
        throw StateError("合集加载失败");
      }
      return response.data["data"] as Map<String, dynamic>;
    });
  }

  // 搜索建议
  @override
  Future<List<SearchSuggestItem>> searchSuggest(String keyword) async {
    await init();
    const url = "https://s.search.bilibili.com/main/suggest";
    Map<String, String> query = _signParams({
      "term": keyword,
    });
    final response = await dio.get(
      url,
      queryParameters: query,
      options: Options(extra: {"silent": true}),
    );
    final data =
        response.data is String ? jsonDecode(response.data) : response.data;
    final result = data is Map ? data["result"] : null;
    final tags = result is Map ? result["tag"] : null;
    if (tags is! List) return [];
    return [
      for (final tag in tags.whereType<Map>())
        if (tag["name"] is String && tag["value"] is String)
          SearchSuggestItem(name: tag["name"], value: tag["value"]),
    ];
  }

  /// 用 aid / bvid 查 cid（取第一个分 P）
  ///
  /// 做过缓存，同一视频只查一次。
  Future<String?> _fetchCid({required String aid, required String bvid}) async {
    final revision = BiliAuth.instance.sessionRevision;
    if (_cidSessionRevision != revision) {
      _cidSessionRevision = revision;
      _cidCache.clear();
      _cidPending.clear();
    }
    final cacheKey = "cid_${bvid.isNotEmpty ? bvid : aid}";
    final cached = _cidCache[cacheKey];
    if (cached != null) return cached;

    // 同一视频并发请求时复用同一个 Future
    final pending = _cidPending[cacheKey];
    if (pending != null) return pending;

    final future = _doFetchCid(aid: aid, bvid: bvid);
    _cidPending[cacheKey] = future;
    try {
      final cid = await future;
      if (BiliAuth.instance.sessionRevision == revision &&
          cid != null &&
          cid.isNotEmpty) {
        _cidCache[cacheKey] = cid;
      }
      return cid;
    } finally {
      if (identical(_cidPending[cacheKey], future)) {
        _cidPending.remove(cacheKey);
      }
    }
  }

  Future<String?> _doFetchCid(
      {required String aid, required String bvid}) async {
    try {
      final resp = await dio.get(
        "https://api.bilibili.com/x/web-interface/view",
        queryParameters: {
          if (bvid.isNotEmpty) "bvid": bvid else "aid": aid,
        },
        options: Options(
          extra: {"silent": true},
        ),
      );
      final body = resp.data is String ? jsonDecode(resp.data) : resp.data;
      if (body is! Map) return null;

      final data = body["data"];
      if (data is! Map) return null;

      // 优先用当前分 P，否则第一个分 P
      final pages = data["pages"];
      if (pages is List && pages.isNotEmpty) {
        final first = pages.first;
        if (first is Map) return "${first["cid"] ?? ""}";
      }

      final direct = data["cid"];
      if (direct != null) return "$direct";
      return null;
    } catch (_) {
      return null;
    }
  }

  /// cid 缓存：key = bvid 或 aid
  final Map<String, String> _cidCache = {};
  int? _cidSessionRevision;

  /// 正在查询中的 cid，避免并发重复请求
  final Map<String, Future<String?>> _cidPending = {};

  /// 字幕 JSON 在 CDN 上，返回的不是 {code, data} 结构，
  /// 不能走上面那套业务拦截器，单独用一个干净的 Dio。
  final _subtitleDio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    headers: {"User-Agent": biliUserAgent, "Referer": biliReferer},
  ));

  /// 取当前视频的 CC 字幕，转成 LRC 文本；没有字幕返回 null
  ///
  /// 只读 web 接口：player/v2 拿字幕列表，再取字幕 JSON。
  /// 优先人工中文字幕，其次 AI 中文，最后兜底第一条。
  Future<String?> getSubtitleLrc(String id) async {
    final BiliId biliid;
    try {
      biliid = BiliId.unicode(id);
    } catch (_) {
      return null;
    }
    if (int.tryParse(biliid.aid) == null && biliid.bvid.isEmpty) return null;
    var cid = biliid.cid ?? "";
    if (cid.isEmpty) {
      cid = await _fetchCid(aid: biliid.aid, bvid: biliid.bvid) ?? "";
      if (cid.isEmpty) return null;
    }
    final resolvedCid = cid;
    return SubtitleCache.instance.getOrLoad(
        video: biliid.bvid.isNotEmpty ? biliid.bvid : "av${biliid.aid}",
        cid: resolvedCid,
        load: () async {
          try {
            await init();
            final query = _signParams({
              "aid": biliid.aid,
              "bvid": biliid.bvid,
              "cid": cid,
            });
            final response = await dio.get(
              Uri.parse("https://api.bilibili.com/x/player/wbi/v2")
                  .replace(queryParameters: query)
                  .toString(),
              options: Options(
                extra: {"silent": true},
                receiveTimeout: const Duration(seconds: 10),
              ),
            );
            final data = response.data is Map ? response.data["data"] : null;
            final subtitle = data is Map ? data["subtitle"] : null;
            final list = subtitle is Map ? subtitle["subtitles"] : null;
            if (list is! List || list.isEmpty) return null;
            final entries = list.whereType<Map>().toList();
            if (entries.isEmpty) return null;
            Map? chosen;
            for (final lan in const ["zh-Hans", "zh-CN", "zh", "ai-zh"]) {
              for (final entry in entries) {
                if (entry["lan"] == lan) {
                  chosen = entry;
                  break;
                }
              }
              if (chosen != null) break;
            }
            chosen ??= entries.first;
            var url = "${chosen["subtitle_url"] ?? ""}";
            if (url.isEmpty) return null;
            if (url.startsWith("//")) url = "https:$url";
            final json = await _subtitleDio.get(url);
            final body =
                json.data is String ? jsonDecode(json.data) : json.data;
            if (body is! Map<String, dynamic>) return null;
            return subtitleToLrc(body);
          } catch (_) {
            return null;
          }
        });
  }

  // 获取音乐播放地址
  //
  // 已登录（且为大会员）时请求 fnval=4048，可拿到 Hi-Res / 杜比 / 无损音轨；
  // 未登录时退回 fnval=16，只拿普通 DASH 音轨。
  @override
  Future<MusicUrl> getMusicUrl(String id) async {
    BiliId biliid = BiliId.unicode(id);

    // 收藏夹导入的条目只有 aid/bvid，没有 cid；
    // 这里惰性补一次，避免「source error」播不了。
    if (biliid.cid == null || biliid.cid == "") {
      final cid = await _fetchCid(aid: biliid.aid, bvid: biliid.bvid);
      if (cid == null || cid.isEmpty) {
        throw Exception("获取视频信息失败，可能已下架或仅限会员");
      }
      biliid = BiliId(aid: biliid.aid, bvid: biliid.bvid, cid: cid);
    }

    await init();
    const apiPath = "https://api.bilibili.com/x/player/wbi/playurl";
    // const url = "https://api.bilibili.com/x/player/playurl";
    Future<MusicUrl> requestAudio(String flags) async {
      final query = _signParams({
        "avid": biliid.aid,
        "bvid": biliid.bvid,
        "cid": biliid.cid!,
        "fnval": flags,
        "fourk": "1",
      });
      final response = await dio.get(
        Uri.parse(apiPath).replace(queryParameters: query).toString(),
        options: Options(receiveTimeout: const Duration(seconds: 10)),
      );
      final body = response.data;
      final data = body is Map ? body["data"] : null;
      final dash = data is Map ? data["dash"] : null;
      if (dash is! Map) throw StateError("该视频没有可播放的音轨");

      int trackInt(Object? value) =>
          value is num ? value.toInt() : int.tryParse("$value") ?? 0;

      Iterable<MusicUrl> urls(Map track, String format) sync* {
        final backup = track["backupUrl"] ?? track["backup_url"];
        for (final value in [
          track["baseUrl"] ?? track["base_url"],
          if (backup is List) ...backup,
        ]) {
          final uri = value is String ? Uri.tryParse(value) : null;
          if (uri == null || !uri.hasAuthority || uri.scheme != "https") {
            continue;
          }
          yield MusicUrl(
            url: value as String,
            headers: {"Referer": biliReferer},
            format: format,
            bitrate: trackInt(track["bandwidth"]),
            trackId: trackInt(track["id"]),
            codec: track["codecs"]?.toString() ?? "",
          );
        }
      }

      final flac = dash["flac"];
      final lossless = flac is Map ? flac["audio"] : null;
      final dolby = dash["dolby"];
      final dolbyAudio = dolby is Map ? dolby["audio"] : null;
      final audio = dash["audio"];
      final stereo = audio is List ? audio.whereType<Map>().toList() : <Map>[];
      stereo.sort((a, b) {
        final byBandwidth =
            trackInt(b["bandwidth"]).compareTo(trackInt(a["bandwidth"]));
        if (byBandwidth != 0) return byBandwidth;
        return trackInt(b["id"]).compareTo(trackInt(a["id"]));
      });
      final candidates = [
        if (lossless is Map) ...urls(lossless, "FLAC"),
        for (final track in stereo)
          ...urls(
              track, "${track["codecs"]}".contains("mp4a") ? "AAC" : "DASH"),
        if (dolbyAudio is Map) ...urls(dolbyAudio, "杜比音轨"),
        if (dolbyAudio is List)
          for (final track in dolbyAudio.whereType<Map>())
            ...urls(track, "杜比音轨"),
      ];
      final seen = <String>{};
      final usable =
          candidates.where((candidate) => seen.add(candidate.url)).toList();
      if (usable.isNotEmpty) {
        final best = usable.first;
        return MusicUrl(
          url: best.url,
          headers: best.headers,
          format: best.format,
          bitrate: best.bitrate,
          trackId: best.trackId,
          codec: best.codec,
          alternatives: usable.skip(1).toList(),
        );
      }
      throw StateError("获取音频地址失败：没有可用音轨");
    }

    if (BiliAuth.instance.isLogin) {
      try {
        return await requestAudio("4048");
      } catch (_) {
        // HTTP 成功也可能返回业务错误或缺失 DASH，继续请求常规音轨。
      }
    }
    return requestAudio("16");
  }

  // 对参数进行签名
  Map<String, String> _signParams(Map<String, String> params) {
    if (signData == null) {
      throw Exception("请先获取签名秘钥");
    }
    return Map<String, String>.from(encWbi(
      params,
      signData!.imgKey,
      signData!.subKey,
      serverClockOffset: serverClockOffset,
    ));
  }
}
