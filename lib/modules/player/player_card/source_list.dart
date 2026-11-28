import "package:bobomusic/db/db.dart";
import "package:bobomusic/modules/music_order/utils.dart";
import "package:bobomusic/modules/music_plaza/components/detail.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bobomusic/origin_sdk/service.dart";
import "package:flutter/material.dart";

/// Load by the track's real Bilibili identity rather than searching its title.
/// Also works for older history/imports that did not save a season ID.
Future<MusicOrderItem?> resolveTrackCollection(
  MusicItem music, {
  required Future<SearchItem> Function(String) detail,
  required Future<MusicOrderItem?> Function(UgcSeason) season,
}) async {
  final result = await detail(music.id);
  final source = result.ugcSeason;
  final tracks = result.musicList;
  final namedVideoParts = tracks != null &&
      tracks.length > 1 &&
      music.collectionName.isNotEmpty &&
      music.collectionName == result.name;
  if (source != null && !namedVideoParts) return season(source);
  if (tracks == null || tracks.length < 2) return null;
  return MusicOrderItem(
    id: result.id,
    name: result.name,
    cover: result.cover,
    author: result.author,
    desc: "",
    musicList: tracks,
  );
}

class TrackSourcePage extends StatefulWidget {
  const TrackSourcePage({super.key, required this.music, this.localOrder});
  final MusicItem music;
  final String? localOrder;

  @override
  State<TrackSourcePage> createState() => _TrackSourcePageState();
}

class _TrackSourcePageState extends State<TrackSourcePage> {
  late Future<MusicOrderItem?> _source = _load();

  Future<MusicOrderItem?> _load() async {
    final order = widget.localOrder;
    if (order != null) {
      // Never pass arbitrary remote titles as database table names.
      if (![TableName.myMusic, TableName.musicLocal, TableName.musicWaitPlay]
          .contains(order)) {
        return null;
      }
      return MusicOrderItem(
          id: order,
          cover: widget.music.cover,
          name: order,
          author: "",
          desc: "",
          musicList: await getUpdatedMusicList(tabName: order));
    }
    return resolveTrackCollection(widget.music, detail: service.searchDetail,
        season: (season) async {
      final result = await service.searchSeason(season.mid, season.seasonId);
      if (result == null) throw StateError("合集暂时无法加载");
      return MusicOrderItem(
        id: "${result.meta.seasonId}",
        name: result.meta.name,
        cover: result.meta.cover,
        author: "",
        desc: "",
        musicList: result.musicList,
      );
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MusicOrderItem?>(
        future: _source,
        builder: (context, snapshot) {
          final source = snapshot.data;
          if (source != null) {
            return MusicOrderDetail(
                musicOrderItem: source, shouldLoadData: false);
          }
          return Scaffold(
            appBar: AppBar(title: Text(widget.localOrder ?? "所在合集")),
            body: Center(
              child: snapshot.connectionState != ConnectionState.done
                  ? const CircularProgressIndicator()
                  : snapshot.hasError
                      ? TextButton.icon(
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text("列表加载失败，点击重试"),
                          onPressed: () => setState(() => _source = _load()),
                        )
                      : const Text("这首歌没有可打开的合集或多分 P 列表"),
            ),
          );
        },
      );
}
