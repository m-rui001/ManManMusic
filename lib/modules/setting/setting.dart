import "package:bobomusic/constants/app_info.dart";
import "package:bobomusic/constants/cache_key.dart";
import "package:bobomusic/db/db.dart";
import "package:bobomusic/event_bus/event_bus.dart";
import "package:bobomusic/icons/icons_svg.dart";
import "package:bobomusic/modules/setting/components/setting_card.dart";
import "package:bobomusic/modules/bili_account/bili_account_page.dart";
import "package:bobomusic/modules/party/party_pick_page.dart";
import "package:bobomusic/modules/party/party_page.dart";
import "package:bobomusic/modules/party/party_roster.dart";
import "package:bobomusic/modules/party/party_tone.dart";
import "package:bobomusic/modules/player/model.dart";
import "package:bobomusic/modules/player/source.dart";
import "package:bobomusic/modules/setting/pages/guide_page.dart";
import "package:bobomusic/modules/setting/pages/theme_color_setting.dart";
import "package:bobomusic/modules/setting/playback_prefs.dart";
import "package:bobomusic/utils/get_cache_color.dart";
import "package:bobomusic/utils/update_version.dart";
import "package:bot_toast/bot_toast.dart";
import "package:flutter/material.dart";
import "package:flutter_svg/svg.dart";
import "package:provider/provider.dart";
import "package:shared_preferences/shared_preferences.dart";

final db = DBOrder();

class SettingView extends StatefulWidget {
  const SettingView({super.key});

  @override
  State<SettingView> createState() => SettingViewState();
}

class SettingViewState extends State<SettingView>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final _scroll = ScrollController();
  bool _autoOnline = true;
  int _rosterCount = 0;
  int? _audioCacheSize;
  bool _readingAudioCache = true;
  bool _clearingAudioCache = false;

  @override
  void initState() {
    super.initState();
    _refreshRoster();
    _loadAudioCacheSize();
    PartyRoster.isAutoOnline().then((v) {
      if (mounted) setState(() => _autoOnline = v);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refreshRoster() async {
    await PartyRoster.instance.init();
    if (!mounted) return;
    setState(() => _rosterCount = PartyRoster.instance.length);
  }

  Future<void> _loadAudioCacheSize() async {
    int? size;
    try {
      size = await audioCacheBytes();
    } catch (_) {
      // A cache scan can fail if temporary storage is unavailable.
    }
    if (!mounted) return;
    setState(() {
      _audioCacheSize = size;
      _readingAudioCache = false;
    });
  }

  Future<void> _clearAudioCache() async {
    if (_readingAudioCache || _clearingAudioCache) return;
    final player = context.read<PlayerModel>();
    final current = player.current;
    final keepKeys = {
      if (current != null) music2cacheKey(current),
      ...player.playerList.map(music2cacheKey),
      ...player.collectionQueue.map(music2cacheKey),
    };
    setState(() => _clearingAudioCache = true);
    try {
      final freed = await clearUnusedAudioCache(keepKeys: keepKeys);
      if (mounted) BotToast.showText(text: "已清理 ${_formatCacheSize(freed)}");
    } catch (_) {
      if (mounted) BotToast.showText(text: "清理音频缓存失败，稍后再试");
    } finally {
      await _loadAudioCacheSize();
      if (mounted) setState(() => _clearingAudioCache = false);
    }
  }

  String _formatCacheSize(int bytes) {
    if (bytes < 1024) return "$bytes B";
    if (bytes < 1024 * 1024) return "${(bytes / 1024).toStringAsFixed(1)} KiB";
    return "${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB";
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final primaryColor = colors.primary;
    final audioCacheSize = _audioCacheSize;

    return Scaffold(
        body: SafeArea(
            bottom: false,
            child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
                  child: Column(
                    children: [
                      SettingCard(
                        settingItems: [
                          SettingItem(
                            customTitle: Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const CircleAvatar(
                                  radius: 12,
                                  backgroundImage: AssetImage(appLogoAsset),
                                ),
                                Text(
                                  appName,
                                  style: TextStyle(
                                    color: colors.onSurface,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                  ),
                                ),
                                Text(
                                  appSlogan,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingCard(
                        sectionTitle: "外观",
                        settingItems: [
                          SettingItem(
                              leadingIcon: Icons.color_lens,
                              title: "更换主题色",
                              subtitle: "整个界面的强调色跟着它走",
                              trailing: Icon(Icons.chevron_right,
                                  color: primaryColor),
                              onTap: () async {
                                Color initialColor = await getCacheColor();

                                if (context.mounted) {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (BuildContext context) {
                                        return ThemeColorSetting(
                                            initialColor: initialColor,
                                            onColorChanged: (color, colorName,
                                                callback) async {
                                              eventBus.fire(
                                                  ThemeColorChanged(color));
                                              final localStorage =
                                                  await SharedPreferences
                                                      .getInstance();
                                              // ignore: deprecated_member_use
                                              localStorage.setString(
                                                  CacheKey.themeColor,
                                                  colorName);
                                              callback();
                                            });
                                      },
                                    ),
                                  );
                                }
                              }),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingCard(
                        sectionTitle: "播放",
                        settingItems: [
                          SettingItem(
                            leadingIcon: Icons.replay_rounded,
                            title: "「上一首」先回到开头",
                            subtitle: "播放超过 3 秒时先重听本曲，连按两次才切歌",
                            trailing: Switch(
                              value: PlaybackPrefs.instance.restartOnPrevious,
                              onChanged: (v) async {
                                await PlaybackPrefs.instance
                                    .setRestartOnPrevious(v);
                                if (mounted) setState(() {});
                              },
                            ),
                          ),
                          SettingItem(
                            leadingIcon: Icons.format_size_rounded,
                            customTitle: ListenableBuilder(
                              listenable: PlaybackPrefs.instance,
                              builder: (context, _) {
                                final prefs = PlaybackPrefs.instance;
                                final size = prefs.lyricFontSize;
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        const Expanded(child: Text("歌词字号")),
                                        Text(size.toStringAsFixed(0)),
                                      ],
                                    ),
                                    Slider(
                                      min: PlaybackPrefs.minLyricFontSize,
                                      max: PlaybackPrefs.maxLyricFontSize,
                                      divisions: 16,
                                      value: size,
                                      label: size.toStringAsFixed(0),
                                      onChanged: prefs.setLyricFontSize,
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                          SettingItem(
                            leadingIcon: Icons.delete_sweep_outlined,
                            title: "清理未使用的音频缓存",
                            subtitle: _readingAudioCache
                                ? "正在计算音频缓存大小"
                                : audioCacheSize == null
                                    ? "无法读取音频缓存大小"
                                    : "音频缓存 ${_formatCacheSize(audioCacheSize)}",
                            trailing: _clearingAudioCache
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : null,
                            onTap: _readingAudioCache || _clearingAudioCache
                                ? null
                                : _clearAudioCache,
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingCard(
                        sectionTitle: "账号",
                        settingItems: [
                          SettingItem(
                            leadingIcon: Icons.account_circle_outlined,
                            title: "哔哩哔哩账号",
                            subtitle: "登录后才能取到无损和杜比音轨",
                            trailing:
                                Icon(Icons.chevron_right, color: primaryColor),
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (BuildContext context) {
                                    return const BiliAccountPage();
                                  },
                                ),
                              );
                              if (context.mounted) setState(() {});
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingCard(
                        sectionTitle: "一起听",
                        settingItems: [
                          SettingItem(
                            leadingIcon: Icons.headphones_outlined,
                            title: "打开 App 自动上线一起听",
                            subtitle: "关掉后只能手动上线",
                            // 默认开启，关掉后只能手动上线
                            trailing: Switch(
                              value: _autoOnline,
                              onChanged: (v) async {
                                await PartyRoster.setAutoOnline(v);
                                if (mounted) setState(() => _autoOnline = v);
                              },
                            ),
                          ),
                          SettingItem(
                            leadingIcon: Icons.notifications_active_outlined,
                            title: "好友进入房间时轻响",
                            subtitle: "一起听在线时播放，可随时关闭",
                            trailing: Switch(
                              value: PartyTone.instance.enabled,
                              onChanged: (v) async {
                                await PartyTone.instance.setEnabled(v);
                                if (mounted) setState(() {});
                              },
                            ),
                          ),
                          SettingItem(
                            leadingIcon: Icons.group_outlined,
                            title: "一起听名单",
                            subtitle: "只有名单里的人能进房间",
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  "$_rosterCount 人",
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                Icon(Icons.chevron_right, color: primaryColor),
                              ],
                            ),
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const PartyPickPage(),
                                ),
                              );
                              await _refreshRoster();
                              // 名单改了要立刻生效：新加的人能进，移出的人被请出去
                              PartySession.instance.refreshPermissions();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SettingCard(
                        sectionTitle: "关于",
                        settingItems: [
                          SettingItem(
                              customLeadingIcon: Container(
                                padding: const EdgeInsets.only(left: 2),
                                child: SvgPicture.string(
                                  IconsSVG.update,
                                  // ignore: deprecated_member_use
                                  color: primaryColor,
                                  width: 21,
                                  height: 21,
                                ),
                              ),
                              title: "检查更新",
                              subtitle: "新版本发布后这里会提示",
                              trailing: Icon(Icons.chevron_right,
                                  color: primaryColor),
                              onTap: () {
                                updateAppVersion(context);
                              }),
                          SettingItem(
                            leadingIcon: Icons.menu_book_outlined,
                            title: "使用说明",
                            subtitle: "搜歌、收藏、一起听怎么用",
                            trailing:
                                Icon(Icons.chevron_right, color: primaryColor),
                            onTap: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const GuidePage(),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const CircleAvatar(
                            radius: 8,
                            backgroundImage: AssetImage(appLogoAsset),
                          ),
                          const SizedBox(width: 6),
                          Text("$appName v$appVersion",
                              style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                  fontSize: 12)),
                        ],
                      ),
                    ],
                  ),
                ))));
  }
}
