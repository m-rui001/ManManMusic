import "dart:async";
import "dart:ui" show SemanticsAction;

import "package:bobomusic/components/search_field.dart";
import "package:bobomusic/components/glass_pill.dart";
import "package:bobomusic/modules/tabbar/app_bottom_bar.dart";
import "package:bobomusic/modules/tabbar/app_navigation.dart";

import "package:bobomusic/constants/theme_color.dart";
import "package:bobomusic/modules/player/player_card/vinyl_record.dart";
import "package:bobomusic/components/pressable.dart";
import "package:bobomusic/components/sheet/bottom_sheet.dart";
import "package:bobomusic/modules/player/const.dart";
import "package:bobomusic/modules/player/utils.dart";
import "package:bobomusic/modules/player/model.dart";
import "package:bobomusic/modules/player/source.dart" show music2mediaItem;
import "package:bobomusic/modules/player/audio_options.dart";
import "package:bobomusic/modules/player/artwork.dart";
import "package:bobomusic/modules/player/instance.dart" show AutoCloseMusic;
import "package:bobomusic/modules/player/lyrics_card/lyric_scroller.dart";
import "package:bobomusic/modules/player/player.dart";
import "package:bobomusic/modules/player/player_card/card.dart";
import "package:bobomusic/modules/player/player_card/current_list.dart";
import "package:bobomusic/modules/player/player_card/progress.dart";
import "package:bobomusic/origin_sdk/origin_types.dart";
import "package:bobomusic/origin_sdk/bili/client.dart";
import "package:bobomusic/origin_sdk/service.dart" as origin;
import "package:bot_toast/bot_toast.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:provider/provider.dart";

class TestPlayer extends PlayerModel {
  TestPlayer(this.duration);

  @override
  final Duration? duration;

  Duration? seekTarget;
  Completer<void>? pendingSeek;

  @override
  Duration get bufferedPosition => const Duration(seconds: 80);

  @override
  Future<void> seek(Duration position) async {
    seekTarget = position;
    await pendingSeek?.future;
  }
}

void main() {
  testWidgets("播放模式面板明确显示选项与当前模式，不再盲切", (tester) async {
    final player = ModeTestPlayer();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: ModeButton())),
    ));
    await tester.tap(find.byTooltip("列表循环"));
    await tester.pumpAndSettle();
    expect(player.selected, PlayerMode.listLoop);
    expect(find.text("播放模式"), findsOneWidget);
    for (final mode in PlayerMode.values) {
      expect(find.text(mode.name), findsOneWidget);
    }
    expect(find.text("正在使用"), findsOneWidget);
    await tester.tap(find.text("顺序播放"));
    await tester.pumpAndSettle();
    expect(player.selected, PlayerMode.listOrder);
    expect(find.text("播放模式"), findsNothing);
  });

  testWidgets("定时徽标显示剩余时间、等本首结束和取消状态", (tester) async {
    final player = TimerTestPlayer();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child:
          MaterialApp(home: Scaffold(body: SleepTimerBadge(onPressed: () {}))),
    ));
    expect(find.textContaining("定时中"), findsNothing);
    player.end = DateTime.now().add(const Duration(minutes: 15));
    player.refresh();
    await tester.pump();
    expect(find.textContaining("分钟后暂停"), findsOneWidget);
    player.end = null;
    player.waiting = true;
    player.refresh();
    await tester.pump();
    expect(find.text("定时中 · 本首结束后暂停"), findsOneWidget);
    player.waiting = false;
    player.refresh();
    await tester.pump();
    expect(find.textContaining("定时中"), findsNothing);
  });

  testWidgets("从搜索页展开播放器也覆盖四边，不留下搜索内容或底部空带", (tester) async {
    final player = LayoutPlayer(playing: false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    final input = TextEditingController();
    final focus = FocusNode();
    addTearDown(input.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: MaterialApp(
          home: Builder(
              builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => SearchOverlayScaffold(
                                keywordController: input,
                                focusNode: focus,
                                hintText: "搜索",
                                onSearch: () {},
                                onInput: (_) {},
                                onClose: () {},
                                body: const ColoredBox(
                                    color: Colors.pink,
                                    child: Center(child: Text("搜索结果"))),
                                floatingActionButton:
                                    const PlayerView(cancelMargin: true),
                              ),
                            )),
                        child: const Text("打开搜索")),
                  ))),
    ));
    await tester.tap(find.text("打开搜索"));
    await tester.pumpAndSettle();
    await tester.tap(find.text(player.track.name));
    await tester.pumpAndSettle();
    final card = find.byType(PlayerCard);
    final window =
        find.ancestor(of: card, matching: find.byType(Positioned)).first;
    expect(tester.getRect(window), const Rect.fromLTRB(0, 0, 390, 844));
    expect(ModalRoute.of(tester.element(card))!.opaque, isTrue);
    expect(find.text("搜索结果").hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test("打开视频时按客户端结果决定是否使用网页", () async {
    for (final outcome in ["opened", "declined", "exception"]) {
      final urls = <Uri>[];
      final opened = await openBilibiliVideo("BV123", (uri) async {
        urls.add(uri);
        if (uri.scheme == "https") return true;
        if (outcome == "exception") throw StateError("unavailable");
        return outcome == "opened";
      });
      expect(opened, isTrue);
      expect(urls.map((uri) => uri.toString()), [
        "bilibili://video/BV123",
        if (outcome != "opened") "https://www.bilibili.com/video/BV123/",
      ]);
    }
    expect(await openBilibiliVideo("BV123", (_) async => false), isFalse);
  });

  test("队列优先定位相同曲目的实际条目，并识别重载后的待播放记录", () {
    final song = LyricTestPlayer(const Stream.empty()).track;
    final duplicate = song.copyWith();
    expect(queueEntryIndex([song, duplicate], duplicate), 1);
    final a = song.copyWith(playId: "a");
    final b = song.copyWith(playId: "b");
    expect(queueEntryIndex([a, b], b.copyWith()), 1);
    expect(queueEntryIndex([a], b), -1);
    expect(queueEntryIndex([a], null), -1);
  });

  test("重启时恢复重复条目的位置并兼容失效索引", () {
    final track = LyricTestPlayer(const Stream.empty()).track;
    final saved = MusicItem.fromJson(track.toJson());
    expect(restoredQueueIndex([track, track.copyWith()], saved, 1), 1);
    final a = track.copyWith(playId: "a");
    final b = track.copyWith(playId: "b");
    for (final index in [null, -1, 0, 9]) {
      expect(
          restoredQueueIndex([a, b], MusicItem.fromJson(b.toJson()), index), 1);
    }
    expect(restoredQueueIndex([a], b, 0), -1);
  });

  test("System media metadata uses clean titles, collection and HTTPS artwork",
      () {
    final song = LayoutPlayer().track.copyWith(
        name: "<em>Prelude</em>",
        author: "<b>Artist</b>",
        collectionName: "Suite",
        cover: "//i0.hdslb.com/test.jpg");
    final item = music2mediaItem(song);
    expect(item.title, "Prelude");
    expect(item.artist, "Artist");
    expect(item.album, "Suite");
    expect(item.artUri.toString(), "https://i0.hdslb.com/test.jpg");
    final local = music2mediaItem(song.copyWith(
        id: "",
        localPath: "song.mp3",
        cover: "",
        collectionName: "",
        duration: 0));
    expect(local.id, "song.mp3");
    expect(local.artUri, isNull);
    expect(local.album, isNull);
    expect(local.duration, isNull);
  });

  testWidgets("音质详情区分尚未载入、本地、缓存和在线来源", (tester) async {
    for (final (description, source, needsAccountNote) in [
      ("", "尚未载入", false),
      ("本地文件", "本地文件", false),
      ("FLAC · 约 900 kbps · 本机缓存", "本机缓存", false),
      ("FLAC · 约 900 kbps", "在线播放", true),
    ]) {
      await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
        value: LayoutPlayer(description: description),
        child: MaterialApp(
            home: Scaffold(
                body: Builder(
                    builder: (context) => TextButton(
                        onPressed: () => showAudioOptions(context),
                        child: const Text("音质"))))),
      ));
      await tester.tap(find.text("音质"));
      await tester.pumpAndSettle();
      expect(find.text(source), findsOneWidget);
      expect(find.textContaining("登录哔哩哔哩账号"),
          needsAccountNote ? findsOneWidget : findsNothing);
      if (source == "本地文件") {
        expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets("横屏大字号下可以滚动查看音轨码率", (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 300);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: LayoutPlayer(playing: false),
      child: MaterialApp(
          builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
          home: Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () => showAudioOptions(context),
                      child: const Text("音质"))))),
    ));
    await tester.tap(find.text("音质"));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text("码率"));
    await tester.pumpAndSettle();
    expect(find.text("码率").hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("定时暂停支持改期、到期播完本首和取消", (tester) async {
    var pauses = 0;
    final timer = AutoCloseMusic(onPause: () => pauses++);
    timer.close(const Duration(minutes: 15));
    timer.close(const Duration(minutes: 30));
    await tester.pump(const Duration(minutes: 15));
    expect(pauses, 0);
    await tester.pump(const Duration(minutes: 15));
    expect(pauses, 1);
    expect(timer.closeTime, isNull);
    timer.togglePlayDoneAutoClose();
    timer.close(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(timer.isPlayDoneAutoClose, isTrue);
    expect(pauses, 1);
    timer.cancel();
    expect(timer.isPlayDoneAutoClose, isFalse);
    timer.close(const Duration(minutes: 1));
    timer.cancel();
    await tester.pump(const Duration(minutes: 2));
    expect(timer.isPlayDoneAutoClose, isFalse);
    expect(pauses, 1);
  });

  testWidgets("操作菜单键盘焦点跳过禁用项并可执行", (tester) async {
    int? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => openBottomSheet(context, [
                          SheetItem(
                              title: "第一项", onPressed: () => selected = 1),
                          SheetItem(title: "禁用项"),
                          SheetItem(
                              title: "第三项", onPressed: () => selected = 3),
                        ]),
                    child: const Text("打开"))))));
    await tester.tap(find.text("打开"));
    await tester.pumpAndSettle();
    final first = tester.element(find.text("第一项"));
    Focus.of(first).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(Focus.of(tester.element(find.text("第三项"))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, 3);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets("横屏操作菜单能滚过标题并在系统导航栏上方点选末项", (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 300);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);
    int? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => openBottomSheet(
                          context,
                          List.generate(
                              12,
                              (index) => SheetItem(
                                  title: "操作 $index",
                                  onPressed: () => selected = index)),
                          header:
                              const SheetHeader(title: "歌曲", subtitle: "作者"),
                        ),
                    child: const Text("打开"))))));
    await tester.tap(find.text("打开"));
    await tester.pumpAndSettle();
    await tester.fling(find.byType(ListView), const Offset(0, -600), 1200);
    await tester.pumpAndSettle();
    expect(find.text("歌曲").hitTestable(), findsNothing);
    expect(tester.getBottomLeft(find.text("操作 11")).dy, lessThan(276));
    await tester.tap(find.text("操作 11"));
    await tester.pumpAndSettle();
    expect(selected, 11);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets("黑胶唱片暂停和减少动态效果时保持角度", (tester) async {
    Future<void> show({bool playing = true, bool reduced = false}) =>
        tester.pumpWidget(MaterialApp(
            home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Center(
              child: VinylRecordWidget(
                  imageInfo: null,
                  imageProvider: null,
                  errorCoverUrl: "assets/logo.png",
                  isPlaying: playing)),
        )));
    await show();
    final rotation = tester
        .widget<RotationTransition>(find.descendant(
            of: find.byType(VinylRecordWidget),
            matching: find.byType(RotationTransition)))
        .turns;
    await tester.pump(const Duration(seconds: 2));
    final angle = rotation.value;
    expect(angle, greaterThan(0));
    await show(reduced: true);
    await tester.pump(const Duration(seconds: 2));
    expect(rotation.value, angle);
    await show(playing: false);
    await tester.pump(const Duration(seconds: 2));
    expect(rotation.value, angle);
    await show();
    await tester.pump(const Duration(seconds: 1));
    expect(rotation.value, greaterThan(angle));
  });

  testWidgets("大字号下队列容纳标题和作者并定位当前行", (tester) async {
    final player = LayoutPlayer(playing: false);
    final tracks =
        List.generate(30, (index) => player.track.copyWith(name: "曲目 $index"));
    tracks[18] = player.track;
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2.5)),
          child: child!,
        ),
        home: Scaffold(body: CurrentList(musicList: tracks)),
      ),
    ));
    await tester.pumpAndSettle();
    final list = tester.widget<ListView>(find.byType(ListView));
    expect(list.itemExtent, greaterThan(66));
    expect(list.controller!.offset, closeTo(list.itemExtent! * 18, .1));
    expect(find.text(player.track.name).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("按钮按下时立即缩小反馈，松开后复原", (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Pressable(
              pressScale: .9,
              onTap: () {},
              builder: (context, value) {
                pressed = value;
                return const SizedBox(width: 80, height: 48);
              },
            ),
          ),
        ),
      ),
    );

    final gesture =
        await tester.startGesture(tester.getCenter(find.byType(Pressable)));
    await tester.pump();
    expect(pressed, isTrue);
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, .9);
    await gesture.up();
    await tester.pump();
    expect(pressed, isFalse);
    expect(tester.takeException(), isNull);
  });

  test("顺序模式从第 1 集播到第 4 集后停止，循环模式回到第 1 集", () {
    int? next(int current, PlayerMode mode) => nextQueueIndex(
          length: 4,
          current: current,
          offset: 1,
          mode: mode,
        );

    expect(next(-1, PlayerMode.listOrder), 0);
    expect(next(0, PlayerMode.listOrder), 1);
    expect(next(1, PlayerMode.listOrder), 2);
    expect(next(2, PlayerMode.listOrder), 3);
    expect(next(3, PlayerMode.listOrder), isNull);
    expect(next(3, PlayerMode.listLoop), 0);
    expect(next(1, PlayerMode.random), isNot(1));
  });

  Future<void> showProgress(WidgetTester tester, TestPlayer player,
          {TextDirection direction = TextDirection.ltr}) =>
      tester.pumpWidget(
        ChangeNotifierProvider<PlayerModel>.value(
          value: player,
          child: MaterialApp(
            home: Directionality(
              textDirection: direction,
              child: const Scaffold(
                body: Center(
                  child: SizedBox(
                      width: 300, child: PlayerProgress(color: Colors.indigo)),
                ),
              ),
            ),
          ),
        ),
      );

  testWidgets("蝌蚪进度条显示缓冲并支持点击跳转", (tester) async {
    final player = TestPlayer(const Duration(seconds: 100));
    await showProgress(tester, player);
    final slider = find.byType(Slider);
    expect(tester.widget<Slider>(slider).secondaryTrackValue, .8);
    await tester.tap(slider);
    await tester.pump();
    expect(player.seekTarget!.inMilliseconds, closeTo(50000, 500));
    expect(tester.takeException(), isNull);
  });

  testWidgets("前一次跳转返回时保留正在拖动的新位置", (tester) async {
    final player = TestPlayer(const Duration(seconds: 100));
    final pending = player.pendingSeek = Completer<void>();
    await showProgress(tester, player);
    final slider = find.byType(Slider);
    await tester.tap(slider);
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(70, 0));
    await tester.pump();
    final dragged = tester.widget<Slider>(slider).value;
    expect(dragged, greaterThan(.5));
    pending.complete();
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, dragged);
    await gesture.up();
    await tester.pump();
    expect(player.seekTarget!.inMilliseconds, closeTo(dragged * 100000, 1));
  });

  testWidgets("读屏可识别播放进度并前后跳转", (tester) async {
    final player = TestPlayer(const Duration(seconds: 100));
    await showProgress(tester, player);
    final node = tester.getSemantics(find.byType(Slider));
    expect(node.value, startsWith("播放进度 "));
    expect(node.value, contains(" / 01:40"));
    final owner = tester.binding.renderViews.single.owner!.semanticsOwner!;
    owner.performAction(node.id, SemanticsAction.increase);
    await tester.pump();
    expect(player.seekTarget, isNotNull);
    final later = player.seekTarget!;
    owner.performAction(node.id, SemanticsAction.decrease);
    await tester.pump();
    expect(player.seekTarget, lessThan(later));
  });

  testWidgets("反向布局从右侧开始，时长未知时禁用跳转", (tester) async {
    final player = TestPlayer(const Duration(seconds: 100));
    await showProgress(tester, player, direction: TextDirection.rtl);
    final slider = find.byType(Slider);
    final bounds = tester.getRect(slider);
    await tester.tapAt(Offset(bounds.right - 42, bounds.center.dy));
    await tester.pump();
    expect(player.seekTarget!.inSeconds, lessThan(20));

    final loading = TestPlayer(null);
    await showProgress(tester, loading);
    expect(tester.widget<Slider>(slider).onChanged, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets("播放时进度条有波动，系统减少动态效果时用平直轨道", (tester) async {
    final player = LayoutPlayer();
    await showProgress(tester, player);
    TadpoleTrackShape shape() => SliderTheme.of(
          tester.element(find.byType(Slider)),
        ).trackShape! as TadpoleTrackShape;
    expect(shape().amplitude, greaterThan(0));
    final before = shape().phase;
    await tester.pump(const Duration(milliseconds: 140));
    expect(shape().phase, isNot(before));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    expect(shape().amplitude, 0);
  });

  testWidgets("全屏播放器避开状态栏且可以在窄屏和横屏使用", (tester) async {
    final player = LayoutPlayer(playing: false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 590);
    tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerModel>.value(
        value: player,
        child: MaterialApp(
          theme: buildAppTheme(Colors.black, Brightness.light),
          darkTheme: buildAppTheme(Colors.black, Brightness.dark),
          home: const Scaffold(body: PlayerView()),
        ),
      ),
    );
    final bar = tester.getRect(find
        .descendant(
            of: find.byType(PlayerView), matching: find.byType(Material))
        .first);
    await tester.tap(find.text(player.track.name));
    // 展开动画 520ms，等窗口长到位再断言
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    final window = find
        .ancestor(
            of: find.byType(PlayerCard), matching: find.byType(Positioned))
        .first;
    final opening = tester.getRect(window);
    final progress = tester
        .widget<PlayerCard>(find.byType(PlayerCard))
        .transitionController!
        .value;
    final expected =
        Rect.lerp(bar, const Rect.fromLTRB(0, 0, 320, 590), progress)!;
    expect((opening.topLeft - expected.topLeft).distance, lessThan(.01));
    expect(
        (opening.bottomRight - expected.bottomRight).distance, lessThan(.01));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(PlayerCard), findsOneWidget);
    expect(tester.getRect(window), const Rect.fromLTRB(0, 0, 320, 590));
    final cardContext = tester.element(find.byType(PlayerCard));
    expect(ModalRoute.of(cardContext)!.opaque, isTrue);
    final clip = find
        .ancestor(of: find.byType(PlayerCard), matching: find.byType(ClipRRect))
        .first;
    expect(tester.widget<ClipRRect>(clip).borderRadius, BorderRadius.zero);
    expect(find.byType(VinylRecordWidget), findsOneWidget);
    expect(find.byTooltip("切换方形封面"), findsNothing);
    expect(find.byTooltip("切换黑胶封面"), findsNothing);
    final bottomRow = find
        .ancestor(of: find.byType(PlayerListButton), matching: find.byType(Row))
        .first;
    expect(tester.widget<Row>(bottomRow).children, hasLength(3));
    await tester.tap(find.byTooltip("更多播放选项"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("方形封面"));
    await tester.pumpAndSettle();
    expect(find.byType(VinylRecordWidget), findsNothing);
    await tester.tap(find.byTooltip("更多播放选项"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("黑胶封面"));
    await tester.pumpAndSettle();
    expect(find.byType(VinylRecordWidget), findsOneWidget);
    expect(find.byType(LyricsScroller), findsNothing);
    final cover = find.bySemanticsLabel("查看歌词");
    expect(tester.getTopLeft(cover).dy, greaterThanOrEqualTo(28));
    expect(find.byTooltip("收起播放器"), findsNothing);
    final play = find.descendant(
      of: find.byType(PlayerCard),
      matching: find.byTooltip("播放"),
    );
    expect(tester.getSize(play).width, greaterThan(80));
    expect(tester.takeException(), isNull);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(Theme.of(tester.element(cover)).brightness, Brightness.dark);

    tester.view.physicalSize = const Size(800, 380);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip("播放队列").hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test("歌词行跳转抵消显示偏移，并限制在可播放范围", () {
    const duration = Duration(seconds: 100);
    expect(lyricSeekPosition(25000, 500, duration).inMilliseconds, 24500);
    expect(lyricSeekPosition(25000, -500, null).inMilliseconds, 25500);
    expect(lyricSeekPosition(0, 500, duration), Duration.zero);
    expect(lyricSeekPosition(99900, -500, duration), duration);
  });

  testWidgets("歌词在暂停时跟随真实跳转位置", (tester) async {
    final positions = StreamController<Duration>();
    final player = LyricTestPlayer(positions.stream);

    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerModel>.value(
        value: player,
        child: const MaterialApp(home: Scaffold(body: LyricsScroller())),
      ),
    );

    double alpha(String line) =>
        tester.widget<Text>(find.text(line)).style!.color!.a;
    expect(alpha("第一行"), greaterThan(alpha("第二行")));
    positions.add(const Duration(seconds: 4));
    await tester.pump();
    expect(alpha("第一行"), alpha("第二行"));
    await tester.tap(find.text("第二行"));
    expect(player.seekTarget, const Duration(seconds: 25));
    positions.add(const Duration(seconds: 26));
    await tester.pump();
    expect(alpha("第二行"), greaterThan(alpha("第一行")));
    positions.add(const Duration(seconds: 1));
    await tester.pump();
    expect(alpha("第一行"), greaterThan(alpha("第二行")));
    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(positions.close());
  });

  testWidgets("长字幕列表跟随跨段跳转，手动浏览时保持位置", (tester) async {
    final positions = StreamController<Duration>();
    final player = LyricTestPlayer(positions.stream);
    player.track.lyric = List.generate(
            120,
            (i) =>
                "[${(i ~/ 60).toString().padLeft(2, '0')}:${(i % 60).toString().padLeft(2, '0')}]字幕 $i")
        .join("\n");
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: LyricsScroller())),
    ));
    Future<void> jump(int second) async {
      positions.add(Duration(seconds: second));
      await tester.pumpAndSettle();
    }

    await jump(90);
    expect(find.text("字幕 90").hitTestable(), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -260));
    await tester.pumpAndSettle();
    await jump(2);
    expect(find.text("字幕 2"), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text("字幕 2").hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(positions.close());
  });

  testWidgets("轻点封面显示整句字幕，再点缩略图回到封面", (tester) async {
    final player = LyricTestPlayer(const Stream.empty());
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlayerCard())),
    ));
    await tester.tap(find.bySemanticsLabel("查看歌词"));
    await tester.pumpAndSettle();
    expect(find.text("第二行"), findsOneWidget);
    expect(find.byTooltip("从这里播放"), findsNothing);
    expect(find.byTooltip("继续跟随播放"), findsNothing);
    await tester.tap(find.bySemanticsLabel("回到封面"));
    await tester.pumpAndSettle();
    expect(find.byType(LyricsScroller), findsNothing);
  });

  testWidgets("迷你播放条56dp、导航64dp、间隔12dp，封面缩至36dp", (tester) async {
    final player = LayoutPlayer(playing: false);
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: MaterialApp(
        theme: buildAppTheme(Colors.black, Brightness.dark),
        home: Scaffold(
            body: Column(children: [
          const Spacer(),
          const PlayerView(cancelMargin: true),
          AppBottomBar(
              currentIndex: 0,
              menus: AppNavigationState.menus,
              onItemTap: (_) {}),
        ])),
      ),
    ));
    final pills = find.byType(GlassPill);
    expect(tester.getSize(pills.at(0)).height, 56);
    expect(tester.getSize(pills.at(1)).height, 64);
    expect(
        tester.getTopLeft(pills.at(1)).dy -
            tester.getBottomLeft(pills.at(0)).dy,
        12);
    final title = find.byType(PlayInfo);
    final art = find.descendant(of: title, matching: find.byType(TrackArtwork));
    expect(tester.getSize(art), const Size.square(36));
    expect(tester.takeException(), isNull);
  });

  testWidgets("全屏主控制采用80/144/80比例并在小屏同比缩小", (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final player = LayoutPlayer(playing: false);
    for (final width in [400.0, 320.0]) {
      tester.view.physicalSize = Size(width, 844);
      await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
        value: player,
        child: const MaterialApp(home: Scaffold(body: PlayerCard())),
      ));
      await tester.pumpAndSettle();
      final scale = width == 400 ? 1.0 : 272 / 320;
      final play = find.descendant(
          of: find.byType(PlayerCard), matching: find.byTooltip("播放"));
      final previous = find.descendant(
          of: find.byType(PlayerCard), matching: find.byTooltip("上一首"));
      expect(tester.getSize(play), Size(144 * scale, 80 * scale));
      expect(tester.getSize(previous), Size.square(80 * scale));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets("合集名称保留主题色与点击入口但不带下划线", (tester) async {
    final player = EmptyLyricsPlayer();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlayerCard())),
    ));
    final title = find.text(player.track.collectionName);
    final style = tester.widget<Text>(title).style!;
    expect(style.decoration, isNot(TextDecoration.underline));
    expect(style.color, Theme.of(tester.element(title)).colorScheme.primary);
    final link = find.ancestor(of: title, matching: find.byType(InkWell)).first;
    expect(tester.widget<InkWell>(link).onTap, isNotNull);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets("无可用字幕时不显示重试，轻点提示外空白返回封面", (tester) async {
    final original = origin.service;
    final subtitles = EmptySubtitleClient();
    origin.service = subtitles;
    addTearDown(() => origin.service = original);
    final player = EmptyLyricsPlayer();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlayerCard())),
    ));
    await tester.tap(find.bySemanticsLabel("查看歌词"));
    await tester.pumpAndSettle();
    expect(find.text("这条视频没有可用字幕"), findsOneWidget);
    expect(find.text("重新匹配"), findsNothing);
    expect(subtitles.requests, 1);
    final blank =
        tester.getTopLeft(find.byType(LyricsScroller)) + const Offset(8, 8);
    await tester.tapAt(blank);
    await tester.pumpAndSettle();
    expect(find.byType(LyricsScroller), findsNothing);
    expect(find.bySemanticsLabel("查看歌词"), findsOneWidget);
    expect(player.lyricsUpdates, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets("字幕请求未结束时也能点空白退出，迟到结果不改封面状态", (tester) async {
    final original = origin.service;
    final subtitles = EmptySubtitleClient()..pending = Completer<String?>();
    origin.service = subtitles;
    addTearDown(() => origin.service = original);
    final player = EmptyLyricsPlayer();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlayerCard())),
    ));
    await tester.tap(find.bySemanticsLabel("查看歌词"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text("正在匹配字幕"), findsOneWidget);
    final blank =
        tester.getTopLeft(find.byType(LyricsScroller)) + const Offset(8, 8);
    await tester.tapAt(blank);
    await tester.pumpAndSettle();
    expect(find.byType(LyricsScroller), findsNothing);
    subtitles.pending!.complete("[00:01.00]迟到的字幕");
    await tester.pump();
    expect(player.lyricsUpdates, 0);
    expect(find.bySemanticsLabel("查看歌词"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("长按迷你播放器曲名复制干净文本", (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final player = LayoutPlayer(playing: false);
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerModel>.value(
        value: player,
        child: MaterialApp(
          navigatorObservers: [BotToastNavigatorObserver()],
          builder: BotToastInit(),
          home: const Scaffold(body: PlayerView()),
        ),
      ),
    );
    await tester.longPress(find.text(player.track.name));
    await tester.pump();
    final clip = calls.where((c) => c.method == "Clipboard.setData").single;
    expect((clip.arguments as Map)["text"], player.track.name);
    expect(tester.takeException(), isNull);
  });

  testWidgets("迷你播放器往上拖展开播放页", (tester) async {
    final player = LayoutPlayer(playing: false);
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerModel>.value(
        value: player,
        child: const MaterialApp(
            home: Scaffold(
                body: Align(
                    alignment: Alignment.bottomCenter, child: PlayerView()))),
      ),
    );
    expect(find.byType(PlayerCard), findsNothing);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(LinearProgressIndicator)),
    );
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(find.byType(PlayerCard), findsOneWidget);
    final previewState = tester.state(find.byType(PlayerCard));
    final transition = tester
        .widget<PlayerCard>(find.byType(PlayerCard))
        .transitionController!;
    expect(transition.value, greaterThan(.05));
    final window = find
        .ancestor(
            of: find.byType(PlayerCard), matching: find.byType(Positioned))
        .first;
    final top = tester.getTopLeft(window).dy;
    final cover = find.bySemanticsLabel("查看歌词");
    final initialWidth = tester.getRect(cover).width;
    final first = transition.value;
    await gesture.moveBy(const Offset(0, -96));
    await tester.pump();
    expect(transition.value, greaterThan(first));
    expect(tester.getTopLeft(window).dy, closeTo(top - 96, .1));
    expect(tester.getRect(cover).width, greaterThan(initialWidth));
    expect(
        find
            .descendant(
                of: find.byType(PlayerCard), matching: find.byTooltip("播放"))
            .hitTestable(),
        findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerCard), findsOneWidget);
    expect(tester.state(find.byType(PlayerCard)), same(previewState));
    final stage = find
        .descendant(
            of: find.byType(PlayerCard),
            matching: find.byWidgetPredicate((widget) =>
                widget is GestureDetector &&
                widget.onVerticalDragUpdate != null))
        .first;
    final pull = await tester.startGesture(tester.getCenter(stage));
    await pull.moveBy(const Offset(0, 30));
    await pull.moveBy(const Offset(0, 80));
    await tester.pump();
    final lowered = transition.value;
    expect(lowered, lessThan(1));
    await pull.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(transition.value, greaterThan(lowered));
    await pull.cancel();
    await tester.pumpAndSettle();
    expect(transition.value, 1);
    await tester.dragFrom(
        tester.getTopLeft(stage) + const Offset(50, 50), const Offset(0, 220));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerCard), findsNothing);
    await tester.tap(find.text(player.track.name));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerCard), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets("Short drags settle after a pause or pointer cancellation",
      (tester) async {
    final player = LayoutPlayer(playing: false);
    await tester.pumpWidget(ChangeNotifierProvider<PlayerModel>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlayerView())),
    ));
    for (final cancel in [false, true]) {
      final gesture = await tester
          .startGesture(tester.getCenter(find.byType(LinearProgressIndicator)));
      await gesture.moveBy(const Offset(0, -36),
          timeStamp: const Duration(milliseconds: 20));
      await tester.pump();
      expect(find.byType(PlayerCard), findsOneWidget);
      if (cancel) {
        await gesture.cancel();
      } else {
        await gesture.up(timeStamp: const Duration(milliseconds: 220));
      }
      await tester.pumpAndSettle();
      expect(find.byType(PlayerCard), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });
}

class LyricTestPlayer extends TestPlayer {
  LyricTestPlayer(this.positions) : super(const Duration(seconds: 100));

  @override
  final Stream<Duration> positions;

  @override
  MusicItem get current => track;

  final track = MusicItem(
    id: "lyric_test",
    cover: "",
    name: "歌词测试",
    duration: 100,
    author: "",
    origin: OriginType.bili,
    lyric: "[00:00.00] 第一行\n[00:03.00]\n[00:25.00] 第二行",
  );
}

class LayoutPlayer extends TestPlayer {
  LayoutPlayer({this.playing = true, this.description = ""})
      : super(const Duration(seconds: 906));

  final String description;
  @override
  String get sourceDescription => description;

  final bool playing;

  @override
  bool get isPlaying => playing;

  @override
  Duration get currentPosition => const Duration(seconds: 430);

  @override
  MusicItem get current => track;

  final track = MusicItem(
    id: "",
    name: "第一乐章 · Andante con moto",
    author: "柏林爱乐乐团",
    cover: "",
    duration: 906,
    origin: OriginType.bili,
    lyric: "",
  );
}

class ModeTestPlayer extends PlayerModel {
  PlayerMode selected = PlayerMode.listLoop;
  @override
  PlayerMode get playerMode => selected;
  @override
  void togglePlayerMode({PlayerMode? mode}) {
    selected = mode!;
    notifyListeners();
  }
}

class TimerTestPlayer extends PlayerModel {
  DateTime? end;
  bool waiting = false;
  @override
  DateTime? get sleepDeadline => end;
  @override
  bool get waitingForTrackEnd => waiting;
  void refresh() => notifyListeners();
}

class EmptySubtitleClient extends BiliClient {
  int requests = 0;
  Completer<String?>? pending;
  @override
  Future<String?> getSubtitleLrc(String id) async {
    requests++;
    return pending == null ? null : await pending!.future;
  }
}

class EmptyLyricsPlayer extends TestPlayer {
  EmptyLyricsPlayer() : super(const Duration(seconds: 100));
  final track = MusicItem(
    id: "123_fake_456",
    cover: "",
    name: "无字幕测试",
    collectionName: "测试合集",
    duration: 100,
    author: "测试歌手",
    origin: OriginType.bili,
  );
  int lyricsUpdates = 0;
  @override
  MusicItem get current => track;
  @override
  Future<bool> setLyrics(MusicItem music, String lyrics) async {
    lyricsUpdates++;
    music.lyric = lyrics;
    notifyListeners();
    return true;
  }
}
