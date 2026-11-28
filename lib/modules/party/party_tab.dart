import "package:bobomusic/components/sf_symbol.dart";
import "dart:async";

import "package:bobomusic/modules/bili_account/bili_login_gate.dart";
import "package:bobomusic/modules/party/party_page.dart";
import "package:bobomusic/modules/party/party_pick_page.dart";
import "package:bobomusic/modules/party/party_roster.dart";
import "package:bobomusic/modules/party/party_service.dart";
import "package:bobomusic/modules/party/party_widgets.dart";
import "package:bobomusic/origin_sdk/bili/auth.dart";
import "package:bot_toast/bot_toast.dart";
import "package:flutter/material.dart";

/// 「一起听」底部栏页面
///
/// 规则（也是这一页要讲清楚的事）：
/// - 我上线 = 开着我的房间，只有「一起听名单」里的人能进来
/// - 名单里点过红心的人 = 共管，可以和我一起换歌、拖进度
/// - 其他人进来只能听，想自己点歌得先退出房间
class PartyTabView extends StatefulWidget {
  const PartyTabView({super.key});

  @override
  State<PartyTabView> createState() => PartyTabViewState();
}

class PartyTabViewState extends State<PartyTabView>
    with WidgetsBindingObserver {
  final PartySession session = PartySession.instance;
  final BiliAuth auth = BiliAuth.instance;
  final PartyRoster roster = PartyRoster.instance;

  StreamSubscription<Map<String, String>>? _memberSub;
  StreamSubscription<void>? _changeSub;

  Map<int, PartyProbe?> probes = {};
  bool _busy = false;
  bool _probing = false;
  final _probeErrors = <int>{};
  Timer? _probeTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startProbing();

    _memberSub = session.memberStream.listen((_) {
      if (mounted) setState(() {});
    });

    _changeSub = session.changes.listen((_) {
      if (mounted) setState(() {});
    });

    roster.init().then((_) async {
      if (!mounted) return;
      setState(() {});
      await _probeAll();
    });
  }

  void _startProbing() {
    _probeTimer?.cancel();
    _probeTimer =
        Timer.periodic(const Duration(seconds: 45), (_) => _probeAll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startProbing();
      _probeAll();
    } else {
      _probeTimer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _probeTimer?.cancel();
    _memberSub?.cancel();
    _changeSub?.cancel();
    super.dispose();
  }

  String get _myName {
    if (auth.isLogin && auth.uname.isNotEmpty) return auth.uname;
    return "我";
  }

  Future<void> _toggleOnline() async {
    setState(() => _busy = true);
    if (session.inRoom) {
      await session.goOffline();
    } else {
      if (!auth.isLogin) {
        final ok = await BiliLoginGate.ensureLoggedIn(context);
        if (!ok) {
          if (mounted) setState(() => _busy = false);
          return;
        }
      }
      await session.goOnline();
    }
    if (!mounted) return;
    setState(() => _busy = false);
  }

  /// 只探测名单里的人
  Future<void> _probeAll({bool force = false}) async {
    if (!mounted || _probing) return;
    if (roster.members.isEmpty) {
      if (mounted) setState(() => probes = {});
      return;
    }

    setState(() => _probing = true);

    final result = <int, PartyProbe?>{};
    final errors = <int>{};
    await PartyService.forEachLimited(roster.members, (member) async {
      try {
        result[member.mid] =
            await PartyService.instance.probeRoom(member.roomId, force: force);
      } catch (_) {
        errors.add(member.mid);
        if (probes[member.mid]?.isFresh == true) {
          result[member.mid] = probes[member.mid];
        }
      }
    }, limit: 2, gap: const Duration(milliseconds: 400));

    if (!mounted) return;
    setState(() {
      probes = result;
      _probeErrors
        ..clear()
        ..addAll(errors);
      _probing = false;
    });
  }

  Future<void> _join(RosterMember member) async {
    if (_busy) return;
    if (!auth.isLogin) {
      final ok = await BiliLoginGate.ensureLoggedIn(context);
      if (!ok || !mounted) return;
    }

    setState(() => _busy = true);
    final ok = await session.join(member.roomId);
    if (!mounted) return;
    setState(() => _busy = false);

    BotToast.showText(
      text: ok ? "已加入 ${member.uname} 的一起听" : session.joinHint,
    );
  }

  Future<void> _toggleControl(RosterMember member) async {
    await roster.setControl(member.mid, !member.canControl);
    session.refreshPermissions();

    if (!mounted) return;
    setState(() {});

    BotToast.showText(
      text: member.canControl
          ? "已取消 ${member.uname} 的共管权限"
          : "${member.uname} 以后一进房间就能一起换歌",
    );
  }

  Future<void> _removeFromRoster(RosterMember member) async {
    await roster.remove(member.mid);
    session.refreshPermissions();

    if (!mounted) return;
    setState(() => probes.remove(member.mid));
    BotToast.showText(text: "已从名单移除 ${member.uname}");
  }

  Future<void> _pickPeople() async {
    if (!auth.isLogin) {
      final ok = await BiliLoginGate.ensureLoggedIn(context);
      if (!ok || !mounted) return;
      setState(() {});
    }

    if (!mounted) return;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const PartyPickPage()),
    );

    if (changed == true && mounted) {
      setState(() {});
      session.refreshPermissions();
      await _probeAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final primaryColor = colors.primary;
    final members = roster.members;
    final listeningCount =
        probes.values.where((e) => e?.isFresh == true).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text("一起听", style: TextStyle(fontSize: 17)),
        actions: [
          IconButton(
            tooltip: "刷新",
            icon: Icon(Icons.refresh, size: 20, color: primaryColor),
            onPressed: _probing
                ? null
                : () async {
                    // 房间掉线时刷新 = 立刻重连，别让用户干等退避
                    if (session.inRoom && !session.connected) {
                      await session.retryConnection();
                    }
                    await _probeAll(force: true);
                  },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        bottom: true,
        child: ColoredBox(
          color: colors.surface,
          child: RefreshIndicator(
            onRefresh: () => _probeAll(force: true),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
              children: [
                PartySelfCard(
                  nick: _myName,
                  face: auth.isLogin ? auth.face : "",
                  inRoom: session.inRoom,
                  connected: session.connected,
                  roomId: session.roomId,
                  isLogin: auth.isLogin,
                  isGuest: session.isGuest,
                  connectionHint: session.connectionHint,
                  onRetry: () async {
                    await session.retryConnection();
                    if (mounted) setState(() {});
                  },
                  onToggleOnline: _busy ? () {} : _toggleOnline,
                ),
                if (!auth.isLogin) ...[
                  const SizedBox(height: 12),
                  _loginHint(colors),
                ],
                if (session.isGuest) ...[
                  const SizedBox(height: 12),
                  _guestCard(colors),
                ],
                const SizedBox(height: 18),
                PartySectionTitle(
                  title: "一起听名单",
                  trailingText: members.isEmpty
                      ? null
                      : (listeningCount > 0
                          ? "$listeningCount 人在听"
                          : "${members.length} 人"),
                  action: TextButton(
                    onPressed: _pickPeople,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 28),
                    ),
                    child: Text(
                      members.isEmpty ? "添加" : "选择",
                      style: TextStyle(fontSize: 11, color: primaryColor),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 2, bottom: 10),
                  child: Text(
                    "名单里的人才能进你的房间。点红心 = 永久共管："
                    "他一进房间就能和你一起换歌、拖进度，不用每次重新设置。",
                    style: TextStyle(
                      fontSize: 9.5,
                      height: 1.6,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (members.isEmpty)
                  _emptyRoster(colors)
                else
                  ...members.map(
                    (m) => PartyRosterTile(
                      member: m,
                      probe:
                          probes[m.mid]?.isFresh == true ? probes[m.mid] : null,
                      statusUnavailable: !probes.containsKey(m.mid) ||
                          _probeErrors.contains(m.mid),
                      onTap: _busy ? () {} : () => _join(m),
                      onRemove: () => _removeFromRoster(m),
                      onToggleControl: () => _toggleControl(m),
                    ),
                  ),
                const SizedBox(height: 18),
                PartySectionTitle(
                  title: "房间里的人",
                  trailingText:
                      "${session.members.length + (session.inRoom ? 1 : 0)} 人",
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: PartyMemberChips(
                    myName: _myName,
                    myFace: auth.isLogin ? auth.face : "",
                    inRoom: session.inRoom,
                    members: session.members,
                    memberUids: session.memberUids,
                    controlUids: session.controlUids,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 作为听众在别人房间里的状态卡
  Widget _guestCard(ColorScheme colors) {
    final locked = session.isLocked;
    final foreground =
        locked ? colors.onTertiaryContainer : colors.onSecondaryContainer;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: locked ? colors.tertiaryContainer : colors.secondaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(
            locked ? Icons.lock_outline : Icons.graphic_eq,
            size: 16,
            color: foreground,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              locked ? "正在跟房主一起听：只能听，想自己点歌请先退出" : "你在这个房间有共管权限，可以一起换歌、拖进度",
              style: TextStyle(
                fontSize: 10,
                height: 1.6,
                color: foreground,
              ),
            ),
          ),
          TextButton(
            onPressed: () async {
              await session.leave();
              if (mounted) setState(() {});
            },
            style: TextButton.styleFrom(
              foregroundColor: foreground,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
            ),
            child: const Text("退出", style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _emptyRoster(ColorScheme colors) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          SfSymbol("plus", size: 34, color: colors.onSurfaceVariant),
          const SizedBox(height: 10),
          const Text(
            "名单还是空的",
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 5),
          Text(
            "从你关注的人里挑几个真正会一起听歌的。"
            "没加进来的人进不了你的房间，列表也不会乱。",
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 11, color: colors.onSurfaceVariant, height: 1.6),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 38,
            child: FilledButton(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(19),
                ),
              ),
              onPressed: _pickPeople,
              child: const Text("从关注列表添加", style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _loginHint(ColorScheme colors) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.tertiaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.lightbulb_outline,
            size: 15,
            color: colors.onTertiaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              "登录后好友才能按 UID 找到你，也才能认出谁在名单里。",
              style: TextStyle(
                fontSize: 10,
                color: colors.onTertiaryContainer,
                height: 1.6,
              ),
            ),
          ),
          TextButton(
            onPressed: _pickPeople,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
            ),
            child: Text(
              "去登录",
              style: TextStyle(fontSize: 11, color: colors.onTertiaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}
