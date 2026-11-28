# 项目记忆 — 满满音乐（bobomusic）

## 环境
- Flutter SDK：`D:/flutter`（3.27.1 stable / Dart 3.6.0）
- 每次命令前先：
  ```bash
  export PATH="/d/flutter/bin:$PATH"
  export PUB_HOSTED_URL=https://pub.flutter-io.cn FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
  ```
- 验证手段：`flutter analyze`（必须 No issues found）+ `flutter test`（38 tests）
- **Android APK 走 GitHub Actions 构建**（本地没有 gradle 缓存）：
  - 新仓库：`m-rui001/ManManMusic`（public，MIT）；旧 fork `m-rui001/bobomusic` 只用来出包
  - 工作流：`.github/workflows/release-android.yaml`，`workflow_dispatch` 或 push `v*` tag
  - 下载产物必须用 curl（`gh run download` 会超时）：
    ```bash
    gh api repos/m-rui001/bobomusic/actions/artifacts --jq '.artifacts[] | select(.workflow_run.id==<RUN_ID>) | .id'
    TOKEN=$(gh auth token)
    curl -sL -H "Authorization: Bearer $TOKEN" -o dist/a.zip "https://api.github.com/repos/m-rui001/bobomusic/actions/artifacts/<ARTIFACT_ID>/zip"
    ```
  - 产物落 `dist/`（已 gitignore）

## 代码结构要点
- 应用信息集中：`lib/constants/app_info.dart`
- B 站 SDK：`lib/origin_sdk/bili/`（client / auth / ticket / utils / sign）
- 播放器：`lib/modules/player/` — `model.dart`（PlayerModel）、`instance.dart`（BBPlayer）、
  `service.dart`（AudioPlayerHandler，**播放控制的唯一拦截点**）、`player_card/card.dart`（播放页）
- 数据库：`lib/db/db.dart` — `DBOrder(version: 3)`，表：满满音乐 / 本地 / 待播放
- 一起听：`lib/modules/party/`
  - `party_service.dart` 协议 + 准入 + 共管 + 保活 + probe
  - `party_page.dart` PartySession（跟随 / 广播 / 提示音 / Toast）+ PartyJoinPage
  - `party_roster.dart` 名单（含 canControl）、`party_tone.dart` 提示音、`party_control.dart` 控制锁
  - `party_tab.dart` / `party_widgets.dart` / `party_pick_page.dart` 界面
- 收藏夹：`lib/modules/bili_account/fav_sync.dart`（并入满满音乐）+ `bili_fav_page.dart`

## 关键决策（勿改）
- **不部署服务器**：一起听用 ntfy.sh（`GET /topic/json` 订阅、`POST /topic` 发布），
  分享用 base64url 载荷内嵌在 `manman://play?d=xxx`
- **B 站登录低风险原则**：只用官方登录页（内嵌 WebView）+ 只读 web 接口，不做任何写操作
- **全 App 只有一张歌单「满满音乐」**：红心 / 导入都进这张表。
  不再按收藏夹建表（v2 的表名取自标题，重名或空标题就 `table already exists`）
- **导入的条目必须带 playId**：`getUpdatedMusicList` 用 playId 链算 prev/next，
  缺了 playId 整个列表会被算成「一首歌」，表现为「只能播放一首」
- **不做自动同步**：收藏夹只增不删，用户点「同步」才请求接口
- **一起听权限**：房主按 UID 校验名单准入；名单里点红心 = 共管；其余只能听
- **播放控制锁放在 AudioPlayerHandler**：通知栏 / 锁屏 / 页面按钮一次全管住，
  远端同步时用 `PartyService.applyingRemote` 放行
- 高音质：登录后 `fnval=4048`，失败静默回退 `fnval=16`
- 一起听名单默认空；未登录不开房（uid=0 认不出人）

## 数据库升级（v2 → v3）
- `我喜欢` → 改名 `满满音乐`（若目标表已存在则按 mid 合并后删除旧表）
- 所有 `收藏夹_*` 表按 mid 合并进 `满满音乐` 后 DROP
- `orderTableSql()` 一律 `CREATE TABLE IF NOT EXISTS`

## 常用命令
```bash
# 提示音重新生成（assets/sounds/*.wav）
python tools/gen_sounds.py
# 图标
python tools/gen_icons.py
# 检查
export PATH="/d/flutter/bin:$PATH"
flutter analyze && flutter test
```

## 当前状态
- `flutter analyze` No issues / 38 tests passed
- 文档：`README.md`、`docs/新增功能说明.md`
- 待真机验证：网页登录、收藏夹导入、两机一起听（准入 / 共管 / 提示音 / 掉线）

## Cirro 反编译（2026-11-28）
- 双版本：`Cirro-alpha53.APK`（git 16500e02）/ `Cirro-alpha63.APK`（git d327a92e），Kotlin+Compose，R8 混淆
- 工具链 `build/cirro-inspection/`：jadx 1.5.1 + 便携 JRE17；输出 `decompiled53/` 与 `decompiled/`
- 字符串 diff：`strings-new63.txt`（+79）/ `strings-gone53.txt`（−25）
- 报告：根目录 `Cirro-alpha63改动统计.md`（已重写为 53→63 真实 diff + 移植建议）
- **53→63 真新增**：黑胶唱盘（61张GZ纹理+EMD配色；目录63文件含README/catalog）、MV应用内横屏全屏+辉光、曲风页、新近发布/新歌精选、艺人页代表作/最新发行、音乐回忆/最近播放入口、定时关闭、新建播放列表、播放模式选择面板、SF动画图标、Inter-Light、百度统计SDK（负面）、pearmesh去Apple-LUT改手写曲线、ONNX 1.22→1.23
- **53就有的（勿再当新增）**：人声分离四模型、制作人员、同播共享官方协议、桌面图标四套、字体三选、动态取色、杜比测试、音量平衡、拍一拍、设备接力、日志导出、扫码登录、歌词四源
- 用户已批准移植：模式选择面板、字幕缓存+版本号、GZ真实纹理+EMD、SF图标、定时徽标；明确不做倍速/长按加速。

## 坑（踩过，别再踩）
- **Write 工具覆盖文件前必须先 Read**，否则报 "File has been modified since read" 并静默失败
- 用 REPL 写 Dart 源码时，模板字符串里的 ${ 会被 JS 插值 → 用 String.raw + 占位符替换
- `flutter analyze` 在 CI 上会因依赖漂移报 info 级 deprecated → 工作流用 `--no-fatal-infos --no-fatal-warnings`
- `share_plus 12.0.2` 要求 Kotlin ≥ 2.2.0；`androidx.core 1.16.0` 要求 AGP ≥ 8.6.0
- **CI 每次构建会生成随机 debug keystore** → 已改用正式签名（Secrets：`KEYSTORE_BASE64` / `KEY_PROPERTIES`）
- `flutter_inappwebview` 要求 AGP ≥ 8.0.1 / minSdk 19 / compileSdk 34
- 命令行输出里连续空行可能被折叠，看文件请用 `python -c "print(repr(...))"` 确认

## v3.0.7（本轮实现）
- 默认真实黑胶：`vinyl_record.dart`；`vinyl_matcher.dart` 用 Celebi 4色量化、HCT距离、带残量反向边的最小费用流 EMD；主色项0.5、文件名打平、有界HCT/RGB微调、128项匹配缓存。全部61张纹理（非63张；APK目录的另外两个是README/catalog）。右下角切方形并记住偏好。
- SF Symbols：5个中号轮廓转换为SVG，播放/一起听/加人界面接入；沿用Flutter缩放淡入过渡，不解释Apple私有动画关键帧。
- `player.dart` 展开终点为全屏、圆角归零、opaque路由；展开时收起键盘；修正上拉手势分母同步新终点。深色迷你播放器/底栏为暖烟金渐变、浅金边缘与选中态。
- 最近播放走 `PlayerModel/AudioPlayerHandler/BBPlayer.playHistory`，持久化stopAfterCurrent，所有模式均播完停，不改全局模式、不清空待播队列；手动选列表恢复正常续播。
- 播放页更多菜单打开对应B站合集/多P/本地歌单；`source_list.dart`按真实视频ID读取，不按标题搜索，兼容旧历史无seasonId。已知合集名可直接点开。
- 字幕缓存 `subtitle_cache.dart` 格式版本1，视频ID+cid键，48条/512K字符上限，同键请求合并；不缓存失败/空结果，格式不符丢弃。默认不新增开关。
- 设置页用父约束视口、滚动内容内padding、独立常显Scrollbar，去掉全屏height和重复底部safe area。
- 本地验证：flutter analyze --no-pub 无问题，flutter test --no-pub 117 tests passed；本地pub.dev解析成功但Windows插件symlink提示不影响Dart测试，Android由CI构建。锁文件保留原版本，仅material_color_utilities改为直接依赖。
- 本轮开工前ios/整目录已在工作区被删除；这是用户已有变更，不包含在本轮提交中。problem.jpg/problem2.jpg同样不提交。
- 已完成构建/发布：tag v3.0.7，源码提交5c65a99；Actions run46132099866（7m51s成功），CI静态检查/测试通过，日志确认使用正式签名。与dist原有旧包CERT.RSA的SHA256证书指纹相同。
- APK `dist/ManManMusic-3.0.7.apk`（41,484,913字节），SHA256 `1db04b08695182f0115396683b1b45b116a7aeb9af9dc6152a98593609029f05`；已验证包内61张纹理+5个SF SVG。
- Release https://github.com/m-rui001/ManManMusic/releases/tag/v3.0.7 ，直链 https://github.com/m-rui001/ManManMusic/releases/download/v3.0.7/ManManMusic-universal.apk 。待用户真机反馈，不宣称已真机验证。

## v3.0.8（待 CI 发布）
- 用户要求：底部去掉第4个封面按钮；合集链接去下划线；无字幕提示下去掉重试、点击空白返回封面；背景去颗粒并参考Cirro代码，不只凭截图；调整底部两条/主控尺寸配色。
- `backdrop.dart` 新静态材质：多层封面+高斯近似Cirro六级模糊；两级饱和度(1.4→扩展clamp→.70)、亮度^1.25黑幕、HCT30/80 wash、输出clamp；无噪点PNG，无常驻mesh，无Moru。复用card已解析图片；clone保护异步，generation丢弃旧结果，按封面/配色/朝向缓存；退出释放。
- Cirro证据与实现差异见 `docs/v3.0.8更新说明.md`（附Java/shader行号）；`build/cirro-inspection/focused/p8.java` 为mini条溢出方法单类重导出，56dp/36dp/48dp/28dp。nav64dp/4dp内缩、间距12dp，控制80/144/80dp+8dp间隔。暖橄榄金为用户偏好对应HCT hue96/chroma18，非Cirro固定RGB。
- `card.dart` 只保留三个底部入口，更多菜单可换封面；合集无下划线；空歌词支持onEmptyTap，加载未完也能退出；已有歌词设置中的重新匹配不移除。
- 本地最终 analyze 无问题、全量127 tests passed。新增静态shader样本/对比度/缓存图像生命周期/尺寸缩放/无字幕退出测试。版本3.0.8+14，回退appVersion3.0.8。
- 构建/发布还需检查CI和签名；不提交用户已有ios删除、1.jpg/2.jpg/problem*.jpg。当前不要将本地测试等同真机效果。
