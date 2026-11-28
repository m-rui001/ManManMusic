import "package:bobomusic/modules/player/player_card/source_list.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:flutter_test/flutter_test.dart";

void main() {
  final song = MusicItem(
      id: "1_BV1_99",
      name: "song",
      cover: "",
      author: "",
      duration: 0,
      origin: OriginType.bili);
  SearchItem result({UgcSeason? season, List<MusicItem>? tracks}) => SearchItem(
      id: "1_BV1",
      cover: "",
      name: "source",
      duration: 0,
      author: "uploader",
      origin: OriginType.bili,
      isSeasonDisplay: season != null,
      ugcSeason: season,
      musicList: tracks);

  test(
      "source lookup uses video ID and opens the real season, not a title search",
      () async {
    const season = UgcSeason(mid: 123, seasonId: 456, title: "合集");
    final list = MusicOrderItem(
        id: "456", name: "合集", author: "", desc: "", musicList: [song]);
    final resolved = await resolveTrackCollection(song, detail: (id) async {
      expect(id, song.id);
      return result(season: season);
    }, season: (source) async {
      expect(source.mid, 123);
      expect(source.seasonId, 456);
      return list;
    });
    expect(resolved, same(list));
  });

  test("multi-P fallback stays in the video's own list; standalone has no list",
      () async {
    final tracks = [song, song.copyWith(id: "1_BV1_100")];
    final multi = await resolveTrackCollection(song,
        detail: (_) async => result(tracks: tracks),
        season: (_) async => fail("not a season"));
    expect(multi!.musicList, tracks);
    expect(
        await resolveTrackCollection(song,
            detail: (_) async => result(tracks: [song]),
            season: (_) async => null),
        isNull);
  });
}
