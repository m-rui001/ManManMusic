import "dart:async";
import "dart:io";
import "dart:ui";

import "package:app_links/app_links.dart";
import "package:audio_service/audio_service.dart";
import "package:bobomusic/constants/app_info.dart";
import "package:bobomusic/constants/notification.dart";
import "package:bobomusic/constants/theme_color.dart";
import "package:bobomusic/db/db.dart";
import "package:bobomusic/event_bus/event_bus.dart";
import "package:bobomusic/modules/download/model.dart";
import "package:bobomusic/modules/history/play_history.dart";
import "package:bobomusic/permission/permission.dart";
import "package:bobomusic/utils/get_cache_color.dart";
import "package:bobomusic/utils/update_version.dart";
import "package:bobomusic/utils/window_manage.dart";
import "package:bot_toast/bot_toast.dart";
import "package:flutter/material.dart";
import "package:bobomusic/modules/home/home.dart";
import "package:bobomusic/modules/party/party_page.dart";
import "package:bobomusic/modules/party/party_service.dart";
import "package:bobomusic/modules/party/party_tone.dart";
import "package:bobomusic/modules/player/model.dart";
import "package:bobomusic/modules/player/service.dart";
import "package:bobomusic/modules/setting/playback_prefs.dart";
import "package:bobomusic/modules/share/share_handler.dart";
import "package:bobomusic/modules/share/share_payload.dart";
import "package:bobomusic/origin_sdk/bili/auth.dart";
import "package:bobomusic/utils/bili_link.dart";
import "package:flutter/services.dart";
import "package:flutter_easyloading/flutter_easyloading.dart";
import "package:just_audio_media_kit/just_audio_media_kit.dart";
import "package:provider/provider.dart";

// toast 初始化
final botToastBuilder = BotToastInit();
// 数据库
final DBOrder db = DBOrder();

final _playerHandler = AudioPlayerHandler();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = FlutterError.presentError;
  PlatformDispatcher.instance.onError = (error, stack) {
    FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack));
    return true;
  };

  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    await initWindowManage();
  }

  await loadAppInfo();
  JustAudioMediaKit.ensureInitialized(
    iOS: false,
    android: false,
    windows: true,
    linux: true,
    macOS: false,
  );
  final playerService = await AudioService.init(
    builder: () => _playerHandler,
    config: AudioServiceConfig(
      androidNotificationChannelId: NotificationAudio.channelId,
      androidNotificationChannelName: NotificationAudio.channelName,
      androidNotificationOngoing: true,
    ),
  );

  await db.deleteAll(TableName.musicWaitPlay);

  // 读取 B 站登录态（失败不影响启动）
  await BiliAuth.instance.init();

  // 历史播放（纯本地）
  await PlayHistory.instance.init();

  // 一起听提示音设置
  await PartyTone.instance.initFromStorage();

  // 播放与界面偏好
  await PlaybackPrefs.instance.init();

  final accent = await getCacheColor();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (context) => PlayerModel()),
        ChangeNotifierProvider(create: (context) => DownloadModel()),
      ],
      child: MyApp(
        initialAccent: accent,
        playerHandler: _playerHandler,
        playerService: playerService,
      ),
    ),
  );
}

class MyApp extends StatefulWidget {
  final Color initialAccent;
  final AudioPlayerHandler playerHandler;
  final AudioHandler playerService;

  const MyApp({
    super.key,
    required this.initialAccent,
    required this.playerHandler,
    required this.playerService,
  });

  @override
  MyAppState createState() => MyAppState();
}

class MyAppState extends State<MyApp> with WidgetsBindingObserver {
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;
  StreamSubscription<ThemeColorChanged>? _themeColorSubscription;
  bool _startupClipboardPending = true;
  bool _startupClipboardReady = false;
  String? _lastExternalShare;
  DateTime? _externalShareAt;
  Timer? _startupClipboardTimer;
  ReleaseInfo? _pendingUpdate;

  /// 回前台时提示剪贴板链接要用，不能拿 MaterialApp 外面的 context
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // 以前用 immersiveSticky 把系统导航栏藏起来，结果底部三个 tab
    // 正好压在返回键 / 圆圈 / 方框上，退出还得先上滑。
    // 改成 edgeToEdge：系统栏常驻，SafeArea 会自动让出高度。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _setAccent(widget.initialAccent);

    Provider.of<PlayerModel>(context, listen: false).init(
      playerHandler: widget.playerHandler,
      playerService: widget.playerService,
    );

    // 记录历史播放
    widget.playerHandler.player.onPlayRecord = (music) {
      PlayHistory.instance.record(music);
    };

    // 一起听：挂载播放器
    PartySession.instance.attach(
      Provider.of<PlayerModel>(context, listen: false),
    );

    // 打开 App 自动上线一起听（设置里可关）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(PartySession.instance.autoOnlineIfEnabled());
      unawaited(_checkForUpdate());
      if (Platform.isAndroid) {
        unawaited(Permissions.requestNotificationPermission());
      }
      // 等首页的首次登录引导显示后再读取剪贴板。
      _startupClipboardTimer = Timer(const Duration(milliseconds: 1500), () {
        _startupClipboardReady = true;
        _checkStartupClipboard();
      });
    });

    _initDeepLinks();
    IncomingShare.listen(_onSharedText);

    _themeColorSubscription = eventBus.on<ThemeColorChanged>().listen((event) {
      setState(() => _setAccent(event.newColor));
    });
  }

  StreamSubscription<Uri>? _linkSub;

  void _setAccent(Color accent) {
    _lightTheme = buildAppTheme(accent, Brightness.light);
    _darkTheme = buildAppTheme(accent, Brightness.dark);
  }

  /// 监听深度链接（满满音乐 / manman:// 与 B 站分享）
  void _initDeepLinks() {
    final appLinks = AppLinks();
    _linkSub = appLinks.uriLinkStream.listen(_onUri);
    unawaited(_readInitialLink(appLinks));
  }

  Future<void> _readInitialLink(AppLinks appLinks) async {
    final Uri? uri;
    try {
      uri = await appLinks.getInitialLink();
    } on PlatformException {
      return;
    }
    if (uri != null) await _onUri(uri);
  }

  /// 其它 App 分享过来的文本
  Future<void> _onSharedText(String text, {bool showUnknown = true}) async {
    if (!mounted) return;
    final payload = parseManmanShareText(text);
    final biliUrl = extractBiliUrl(text);
    final link = payload == null ? biliUrl : buildManmanLink(payload);
    if (link == null) {
      if (showUnknown && _navKey.currentContext != null) {
        BotToast.showText(text: "没有识别到可播放的内容");
      }
      return;
    }

    final now = DateTime.now();
    if (_lastExternalShare == link &&
        _externalShareAt != null &&
        now.difference(_externalShareAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastExternalShare = link;
    _externalShareAt = now;
    _startupClipboardPending = false;
    ClipboardShareWatcher.markHandled(text);

    if (_navKey.currentContext == null) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final shareContext = _navKey.currentContext;
    if (shareContext == null || !shareContext.mounted) return;
    if (payload != null) {
      await handleSharePayload(shareContext, payload);
    } else {
      await openBiliShareText(shareContext, text);
    }
  }

  Future<void> _onUri(Uri uri) =>
      _onSharedText(uri.toString(), showUnknown: false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(PartyService.instance.recoverAfterResume());
    if (_startupClipboardPending) {
      _checkStartupClipboard();
    } else {
      unawaited(_checkClipboardOnResume());
    }
    _showPendingUpdate();
  }

  void _checkStartupClipboard() {
    final shareContext = _navKey.currentContext;
    if (!_startupClipboardPending ||
        !_startupClipboardReady ||
        shareContext == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _startupClipboardPending = false;
    unawaited(autoCheckClipboard(
      shareContext,
      canHandle: () =>
          mounted &&
          _lastExternalShare == null &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    ));
  }

  Future<void> _checkForUpdate() async {
    if (!Platform.isAndroid) return;
    _pendingUpdate = await checkForAutomaticUpdate();
    _showPendingUpdate();
  }

  void _showPendingUpdate() {
    final release = _pendingUpdate;
    final messenger = _messengerKey.currentState;
    if (release == null ||
        !mounted ||
        messenger == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _pendingUpdate = null;
    messenger.showSnackBar(SnackBar(
      content: Text("满满音乐 v${release.latestVersion} 已发布"),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: "查看",
        onPressed: () {
          final context = _navKey.currentContext;
          if (context != null) unawaited(showAppUpdate(context, release));
        },
      ),
    ));
  }

  /// 从后台回到前台：剪贴板里有新的分享链接就提示一下，不自动播放
  ///
  /// 冷启动才直接处理（那是用户主动复制的），
  /// 回前台只给一个 SnackBar，点「打开」才真的处理。
  Future<void> _checkClipboardOnResume() async {
    final text = await ClipboardShareWatcher.pollNewShare();
    if (text == null || !mounted) return;

    // 等页面转场稳定再弹，别一回来就糊一脸
    await Future.delayed(const Duration(milliseconds: 600));
    if (!mounted) return;

    final messenger = _messengerKey.currentState;
    if (messenger == null) return;

    final isParty = parseManmanShareText(text)?.type == SharePayloadType.party;

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          isParty ? "剪贴板里有一个一起听邀请" : "剪贴板里有 B 站链接",
          style: const TextStyle(fontSize: 12),
        ),
        duration: const Duration(seconds: 8),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: "打开",
          onPressed: () {
            unawaited(_onSharedText(text));
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _themeColorSubscription?.cancel();
    _linkSub?.cancel();
    _startupClipboardTimer?.cancel();
    IncomingShare.stopListening();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: _lightTheme,
      darkTheme: _darkTheme,
      themeMode: ThemeMode.system,
      home: const HomeView(),
      debugShowCheckedModeBanner: false,
      navigatorKey: _navKey,
      scaffoldMessengerKey: _messengerKey,
      navigatorObservers: [BotToastNavigatorObserver()],
      builder: (context, child) {
        child = EasyLoading.init()(context, child);
        child = botToastBuilder(context, child);
        // 消息提示框的默认配置
        BotToast.defaultOption.text.duration = const Duration(seconds: 3);
        BotToast.defaultOption.text.textStyle = const TextStyle(
          fontSize: 12,
          color: Colors.white,
        );
        EasyLoading.instance.indicatorType = EasyLoadingIndicatorType.cubeGrid;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: appSystemOverlayStyle(Theme.of(context).brightness),
          child: child,
        );
      },
    );
  }
}
