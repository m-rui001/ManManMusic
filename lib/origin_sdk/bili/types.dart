import "package:bobomusic/origin_sdk/bili/utils.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bobomusic/utils/clear_html_tags.dart";

/// 签名秘钥
class SignData {
  final String imgKey;
  final String subKey;

  const SignData({required this.imgKey, required this.subKey});

  factory SignData.fromJson(Map<String, dynamic> json) {
    final data = json["data"];
    final images = data is Map ? data["wbi_img"] : null;
    final imgKey = _imageKey(images is Map ? images["img_url"] : null);
    final subKey = _imageKey(images is Map ? images["sub_url"] : null);
    if (imgKey.length != 32 || subKey.length != 32) {
      throw const FormatException("Bilibili WBI keys missing from response");
    }
    return SignData(
      imgKey: imgKey,
      subKey: subKey,
    );
  }

  static String _imageKey(Object? value) {
    if (value is! String) return "";
    final start = value.lastIndexOf("/") + 1;
    final end = value.lastIndexOf(".");
    return end > start ? value.substring(start, end) : "";
  }
}

/// 签名秘钥
class SpiData {
  final String b3;
  final String b4;

  const SpiData({required this.b3, required this.b4});

  factory SpiData.fromJson(Map<String, dynamic> json) {
    final data = json["data"];
    final b3 = data is Map ? data["b_3"] : null;
    final b4 = data is Map ? data["b_4"] : null;
    if (b3 is! String || b4 is! String || b3.isEmpty || b4.isEmpty) {
      throw const FormatException("Bilibili device IDs missing from response");
    }
    return SpiData(b3: b3, b4: b4);
  }
}

int _intOrZero(Object? value) => int.tryParse("$value") ?? 0;

int _durationSeconds(Object? value) {
  if (value is num && value.isFinite && value > 0) return value.toInt();
  return value is String ? duration2seconds(value) : 0;
}

/// 搜索结果
class BiliSearchResponse extends SearchResponse {
  BiliSearchResponse({
    required super.current,
    required super.total,
    required super.pageSize,
    required super.data,
  });
  factory BiliSearchResponse.fromJson(Object? json) {
    final rawBody = json is Map ? json["data"] : null;
    final body = rawBody is Map ? rawBody : const {};
    final rawResult = body["result"];
    final result = rawResult is List ? rawResult : const [];
    final data = <BiliSearchItem>[];
    for (final row in result.whereType<Map<String, dynamic>>()) {
      final bvid = row["bvid"];
      if (row["type"] == "ketang" ||
          bvid is! String ||
          bvid.isEmpty ||
          row["aid"] == null ||
          row["title"] is! String) {
        continue;
      }
      data.add(BiliSearchItem.fromJson(row));
    }
    return BiliSearchResponse(
      current: _intOrZero(body["page"]),
      total: _intOrZero(body["numResults"]),
      pageSize: _intOrZero(body["pagesize"]),
      data: data,
    );
  }
}

/// 搜索条目
class BiliSearchItem extends SearchItem {
  const BiliSearchItem({
    required super.id,
    required super.cover,
    required super.name,
    required super.duration,
    required super.author,
    required super.origin,
    required super.isSeasonDisplay,
    required super.ugcSeason,
    super.musicList,
    super.type,
  });
  factory BiliSearchItem.fromJson(Map<String, dynamic> json) {
    final String aid = json["aid"].toString();
    final String bvid = json["bvid"];
    final title = clearHtmlTags(json["title"]);
    final season = json["ugc_season"];
    String id = BiliId(aid: aid, bvid: bvid).decode();

    SearchType? type;
    List<MusicItem> musicList = [];

    // 判断是否为歌单
    final pages = json["pages"];
    if (pages is List) {
      final owner = json["owner"];
      for (final j in pages.whereType<Map>()) {
        if (j["cid"] == null) continue;
        final mid = BiliId(
          aid: aid,
          bvid: bvid,
          cid: j["cid"]?.toString(),
        ).decode();

        final item = MusicItem(
          id: mid,
          cover: firstBiliCover([
            j["first_frame"],
            json["pic"],
            if (season is Map) season["cover"],
          ]),
          name: j["part"] is String ? j["part"] : title,
          collectionName: pages.length > 1 ? title : "",
          duration: _durationSeconds(j["duration"]),
          author: owner is Map ? "${owner["name"] ?? ""}" : "",
          origin: OriginType.bili,
        );
        musicList.add(item);
      }
    }
    if (musicList.isNotEmpty) {
      if (musicList.length > 1) {
        type = SearchType.orderName;
      } else {
        type = SearchType.music;
        id = musicList[0].id;
      }
    }

    return BiliSearchItem(
      id: id,
      cover: firstBiliCover([json["pic"]]),
      name: title,
      duration: _durationSeconds(json["duration"]),
      author: json["author"] is String ? json["author"] : "",
      origin: OriginType.bili,
      type: type,
      musicList: musicList,
      isSeasonDisplay:
          json["is_season_display"] == true || json["is_season_display"] == 1,
      ugcSeason: season is Map && season["mid"] is int && season["id"] is int
          ? UgcSeason(
              mid: season["mid"],
              seasonId: season["id"],
              title: "${season["title"] ?? ""}".trim(),
            )
          : null,
    );
  }
}

/// 搜索条目
class BiliSearchSeasonItem {
  final Meta meta;
  final List<MusicItem> musicList;

  const BiliSearchSeasonItem({
    required this.meta,
    required this.musicList,
  });

  factory BiliSearchSeasonItem.fromJson(Map<String, dynamic>? json) {
    final rawMeta = json?["meta"];
    final jsonMeta = rawMeta is Map ? rawMeta : const {};
    final rawArchives = json?["archives"];
    final archives = rawArchives is List ? rawArchives : const [];
    final collectionName = clearHtmlTags("${jsonMeta["name"] ?? ""}").trim();
    final musicList = <MusicItem>[];

    for (final archive in archives.whereType<Map>()) {
      final aid = int.tryParse("${archive["aid"]}");
      final bvid = archive["bvid"];
      if (aid == null || aid <= 0 || bvid is! String || bvid.trim().isEmpty) {
        continue;
      }
      final title = clearHtmlTags("${archive["title"] ?? ""}").trim();
      musicList.add(MusicItem(
        id: BiliId(
          aid: "$aid",
          bvid: bvid.trim(),
        ).decode(),
        cover: firstBiliCover(
            [archive["pic"], archive["cover"], jsonMeta["cover"]]),
        name: title.isEmpty ? bvid.trim() : title,
        collectionName: collectionName,
        duration: _durationSeconds(archive["duration"]),
        author: archive["author"] is String ? archive["author"] : "",
        origin: OriginType.bili,
      ));
    }

    return BiliSearchSeasonItem(
      meta: Meta(
          mid: _intOrZero(jsonMeta["mid"]),
          name: collectionName,
          seasonId: _intOrZero(jsonMeta["season_id"]),
          cover: firstBiliCover([jsonMeta["cover"]])),
      musicList: musicList,
    );
  }
}

Future<BiliSearchSeasonItem> loadSeasonPages(
  Future<Map<String, dynamic>> Function(int page, int size) fetch,
) async {
  const size = 30;
  final tracks = <String, MusicItem>{};
  Meta? meta;
  for (var page = 1;; page++) {
    final data = await fetch(page, size);
    final parsed = BiliSearchSeasonItem.fromJson(data);
    meta ??= parsed.meta;
    final before = tracks.length;
    for (final track in parsed.musicList) {
      tracks.putIfAbsent(track.id, () => track);
    }
    final archives = data["archives"];
    final rawCount = archives is List ? archives.length : 0;
    final paging = data["page"];
    final total = paging is Map ? int.tryParse("${paging["total"]}") : null;
    final pageSize =
        paging is Map ? int.tryParse("${paging["page_size"]}") : null;
    final limit = pageSize != null && pageSize > 0 ? pageSize : size;
    if (rawCount == 0 ||
        (total != null && page * limit >= total) ||
        (total == null && rawCount < limit) ||
        (total == null && page > 1 && before == tracks.length)) {
      return BiliSearchSeasonItem(
          meta: meta, musicList: tracks.values.toList());
    }
  }
}

class Meta {
  final int mid;
  final String name;
  final String cover;
  final int seasonId;

  Meta({
    required this.mid,
    required this.name,
    required this.cover,
    required this.seasonId,
  });
}

class BiliMusicDetail extends MusicDetail {
  BiliMusicDetail({
    required super.id,
    required super.cover,
    required super.name,
    required super.duration,
    required super.author,
    required super.origin,
    required super.url,
  });

  factory BiliMusicDetail.fromJson(
    String id,
    Map<String, dynamic> json,
  ) {
    return BiliMusicDetail(
      id: id,
      cover: firstBiliCover([json["first_frame"], json["pic"]]),
      name: json["part"],
      duration: json["duration"],
      author: "",
      origin: OriginType.bili,
      url: "",
    );
  }
}

class BiliBNut {
  final String bNut;
  final String b3;

  const BiliBNut({required this.bNut, required this.b3});
}
