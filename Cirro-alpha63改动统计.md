# Cirro alpha53 → alpha63 改动统计（二进制 diff 版）

> 本报告取代上一版（以 docs 为基线、无旧 APK 时的推断）。现有两版 APK 实物，逐条对过。
> 上一版误判为"新增"的人声分离、制作人员、同播共享、桌面图标、字体三选、动态取色、
> 杜比测试、音量平衡、拍一拍、设备接力、日志导出、四档音质、扫码登录等，**alpha53 里全都有**，特此纠正。

- 样本：`Cirro-alpha53.APK`（49.0MB，git `16500e02`，dex 6.38MB）→ `Cirro-alpha63.APK`（53.5MB，git `d327a92e`，dex 7.33MB）
- 反编译产物：`build/cirro-inspection/decompiled53/` 与 `build/cirro-inspection/decompiled/`（jadx 1.5.1）
- 下文 `53:` / `63:` 均相对各自反编译目录；`assets/`、`lib/`、`res/` 指 APK 内路径。
- 字符串索引：`build/cirro-inspection/strings-new63.txt`（79 条新增）、`strings-gone53.txt`（25 条移除）
- 类名是 R8 混淆符号，两版之间**不可按名字对应**，只能按字符串/结构锚点配对。

---

## 一、全新功能（53 完全没有）

### 1. 黑胶唱盘系统 ★最大新增
53 无任何 vinyl 字符串、无 `assets/vinyl/`。63 一次性加入：
- 61 张 GZ Media 真实唱片纹理（该目录共 63 个文件，另两个为 README.md 和 catalog.json；此前将目录文件数误写成图片数） `assets/vinyl/*.webp` + `catalog.json`（27KB，originalColors + 代表像素色占比）+ `README.md`
- 匹配算法：封面调色板 ↔ 唱片像素色分布做**最优传输（EMD）**，HCT 距离为代价、像素占比为容量，主色项权重 0.5；不依赖随机/主题/时间（`assets/vinyl/README.md` 全文）
- 渲染：HCT 有界微调（色相±6°/彩度±4/明度±3，RGB 每通道±10 封顶）；迷你播放器独立请求小尺寸标签纹理，与大图共享匹配结果和旋转时钟；着色纹理跨歌缓存
- 开关默认关：`63: sources/defpackage/o36.java:153`（`vinyl_artwork_enabled`, false）
- 设置文案：`63: sources/defpackage/ob5.java:99`（"按专辑封面配色选择黑胶唱片，播放时旋转。"）
- 播放器入口：`63: sources/defpackage/vf.java:423`（"黑胶唱盘"）；加载/匹配 `63: sources/defpackage/jf4.java:184`

### 2. MV 从「跳浏览器」变成「应用内全屏播放」
- 53 的做法：`53: sources/defpackage/qo4.java:36` 直接 `https://music.163.com/#/mv?id=` 外跳，失败 toast"无法打开音乐视频"（L42）
- 63 新增 native 接口（53 的 NcmBridge 没有这三个）：
  `63: sources/com/nevoit/cirro/data/NcmBridge.java:140-144`（`nativeMvMetadata` / `nativeMvSubscribe` / `nativeMvUrl`）
- 横屏全屏：`63: sources/defpackage/wz2.java:92`（"横屏全屏播放"）、`cm3.java:58,71`（WINDOW_ENTER + `setRequestedOrientation(6)`）、`lm3.java:14`（EXIT_FULLSCREEN_REQUEST）、`o4.java:125-130`（WINDOW_RESTORE 恢复原方向）
- 53 全库无 `setRequestedOrientation` / 横屏字符串
- MV 辉光渲染：`assets/shaders/mv_glow_{blur,color,copy,external,mix,seed}.frag`（6 个 GLSL，53 无）；GLES 渲染器 `63: sources/defpackage/sm3.java:45-48`
- 点赞/分享/操作显隐：`63: sources/defpackage/f42.java:981`（`toggleMvLike`）、`c92.java:263`（"分享 MV"）、`xl0.java:1281`（显示/隐藏视频操作）
- 新图标：`arrow_up_left_and_arrow_down_right`（全屏）、`music_note`、`person_fill`（53 无）

### 3. 曲风分类页
- native：`63: NcmBridge.java:136-138`（`nativeMusicGenres` / `nativeMusicGenrePage`），53 无
- so 新增路径：`/api/style-tag/home/{album,artist,songs,head}`、`/api/tag/list/get`
- UI：`63: sources/defpackage/nu.java:696`（"返回曲风"）、`v55.java:92`（"曲风未能加载，点按重试"）

### 4. 探索页「新近发布 / 新歌精选」
- `63: sources/defpackage/u00.java:601-608`（"新近发布"/"新歌精选"/"返回探索"），53 无
- so 新增 `/api/recommend/newalbums/newsongs`

### 5. 艺人页分栏：代表作 / 最新发行 / 最新歌曲
- 53 只有「专辑 / 单曲与EP」：`53: sources/defpackage/jn.java:174`
- 63 枚举扩成 Releases/Essentials/Latest：`63: sources/defpackage/fk3.java:35`

### 6. 首页新入口：音乐回忆 / 最近播放
- "音乐回忆"：`63: sources/defpackage/bu1.java:122`（53 有"回忆歌单"`53: s63.java:69`，但无此首页标签）
- "最近播放"：`63: sources/defpackage/gt1.java:86,125`，53 无

### 7. 搜索新分类「在线音乐」
- `63: sources/defpackage/x35.java:36`，53 无

### 8. 定时关闭（睡眠定时器）
- 53 全库无"定时/计时/睡眠"字符串、无 timer 图标
- 63：`sources/defpackage/st1.java:215-227`（`R.drawable.timer` + "计时中"状态 + "定时关闭"行，挂在歌曲操作面板里）

### 9. 新建播放列表入口
- 53 只有"添加到播放列表"（`53: n15.java:92`），无新建
- 63：`sources/defpackage/d5.java:97`（"新建播放列表"）+ plus 图标 `63: iy4.java:8`
- 注：NcmBridge 两版都没有 nativeCreatePlaylist，so 里也无 `/api/playlist/create` → 应为本地列表，未追到存储层

### 10. 播放模式选择面板（取代盲切）
- 53：只有一个"随机播放"开关（`53: s05.java:94`）+ 图标循环（`53: uc2.java:77` repeat/infinity），**全库无"顺序播放/列表循环/单曲循环"文案**
- 63：完整面板，四行带图标和当前态：`sources/defpackage/pp4.java:500-524`（随机/顺序/列表循环/单曲循环/无限播放），新增 `repeat_one` 图标
- 模式枚举本身两版相同（SEQUENTIAL/REPEAT_ALL/REPEAT_ONE）：`53: hs3.java:14-18` ↔ `63: o64.java:14-18`

### 11. SF Symbols 动画图标管线
- 53 APK 无 `assets/sfcompose/`；63 新增 15 个 `.sfgz` + 5 个 entries json（shareplay / arrow.trianglehead.clockwise / plus / triangle.fill）
- 加载器：`63: sources/defpackage/kc.java:255`（`.sfgz` 后缀协商）

### 12. Inter-Light 字重
- 53 已有 Inter 默认字体（`53: it2.java:16`）+ 3 个 ttf；63 多一个 `res/oF.ttf`（326KB）+ `assets/fonts/Inter-Light-NOTICE.md`

### 13. 百度移动统计 SDK ★负面新增
- 53：dex 里 0 个 baidu 类引用，CirroApplication 干净
- 63：`sources/com/nevoit/cirro/CirroApplication.java:40-42`
  ```java
  StatService.setAuthorizedState(this, true);
  StatService.setOn(this, 16);          // JAVA_EXCEPTION_LOG
  StatService.autoTrace(this, true, false);
  ```
- Manifest 新增 `BaiduMobAd_STAT_ID=9baea44206` / `BaiduMobAd_CHANNEL`；`com/baidu/mobstat/` 整包 + 414 个混淆类引用

---

## 二、已有机制做成开关 / 细化（不是新功能）

### 14. 长按渐进加速 → 加开关
- 加速斜坡逻辑 53 就有：`53: w71.java:455-485` ↔ `63: ic1.java:466-487`（逐帧逼近目标倍率）
- 63 新增偏好与文案：`es.java:78` / `g23.java:316`（`progressive_fast_forward`）、`xi0.java:27`（"长按渐进加速"）

### 15. 倍速保持音调 → 加开关
- pitch 参数 53 就在 PlaybackParameters 里（`53: vt3.java:49`）
- 63 新增：`es.java:75` / `g23.java:301`（`preserve_pitch_at_speed`，默认 true）、`xi0.java:147`（"倍速时保持音调"）

### 16. 歌词快照加格式版本号
- 53 只校验歌曲 id 匹配：`53: cc2.java:332`（`.a != j` → 丢弃）
- 63 校验格式版本：`k.java:54-55`（`!= 18` → throw "歌词快照版本过期"），防旧缓存串格式

### 17. 播放地址错误细化
- 63：`z62.java:1740-1767`（"这首歌不支持「X」，换一档试试" / "该歌曲暂无可播放的音频" / "播放地址或音质无效"），53 无这些分级文案

### 18. 展示页/分页框架契约化（内部健壮性）
- 63 新增一组断言文案：`x01.java`（展示页列表 key 非空唯一）、`bp3.java`、`nn0.java`、`e04.java`、`es0.java`（分页游标没有推进/返回了其他列表）、`vo2.java`、`s3.java`
- native 新增 `nativePresentation`：`63: NcmBridge.java:156`（53 无）
- 静态封面兜底：`63: ba.java:447`（"静态封面渲染失败，保留原图"）

---

## 三、渲染管线重做（pearmesh 流体背景）

### 19. 丢掉 Apple iPad LUT，改手写色彩曲线
- 53 有 `assets/pearmesh/BackdropLUT.bin`（128KB 32³ LUT）+ `BackdropLUT.md`（自述移植自 iPadOS 26.4 MediaCoreUI 抓取的 LUT + AppleBackdrop.metal）；63 **删除**这两个文件
- `rotation.frag`：53 在旋转 pass 里做黑幕/对比度/饱和度矩阵；63 只剩 `mix(previous,current)`（1375B→551B）
- `material.frag`（3945B→4786B）：63 改为两级饱和度（1.4 → 0.70，注释点名 Lyricify material）、亮度^1.25 非线性黑幕、interleaved gradient noise 抖动（取代双 hash）、输出 clamp(0.07,0.97)
- `blur.frag`：vec4→vec3，丢掉 alpha 通道运算
- 结论：从"抓 Apple LUT 做色彩移植"转向"自己调曲线"，去掉了对私有 LUT 的依赖

### 20. ONNX Runtime 1.22.0 → 1.23.2
- `lib/arm64-v8a/libonnxruntime.so` 34.2MB→36.3MB；版本字符串实测
- 人声分离四模型（Clarity/ViNnet/FourStem/Breeze）与 `libclassic.so`、`libcirro_lyrics.so` **两版哈希完全相同**，引擎没动

### 21. libncm_android +95KB
- 3.85MB→3.95MB，对应上面 MV / 曲风 / 新发布 / presentation 新接口

---

## 四、移除 / 替换（53 有、63 没了）

| 移除项 | 53 位置 | 说明 |
|---|---|---|
| QQ 搜索日志（"无够格候选"/"QQ搜索 N条"） | `xg2.java:116-118` | 歌词匹配日志清理 |
| "已同播共享 X"/"正在获取同播共享时长" | `mr1.java:200` | 时长展示去掉 |
| "灰阶封面无彩色种子，回落中性灰" | `un0.java:108` | 日志清理 |
| "保存播放状态失败"/"下一首封面预缓存未完成" | `k.java:143,292` | 改为首帧预取分级报错（`63: eo2.java:816`） |
| "播放器没连上" | `c8.java:524` | |
| "二维码加载失败" | `v84.java:428` | |
| 一批 toast 重试文案（"点击重试"/"加载失败·点按重试"/"艺人资料加载失败·点按重试"） | `ih0.java:58` / `bl.java:45` / `zj.java:25` | 换成内联重试态（`63: v55.java`"曲风未能加载，点按重试"等） |
| 资料库空态/搜索历史旧文案（"喜爱歌曲或收藏专辑后…"/"恢复网络后可加载资料库"/"歌曲推荐"） | `vj.java:95-120` | 展示页框架重构后替换 |
| `shareplay_hero` 图标 | drawable 引用 | 被 sfcompose shareplay 动画取代 |
| BackdropLUT.bin / .md | assets/pearmesh/ | 见 §19 |

---

## 五、移植到满满音乐的评价

满满音乐约束（MEMORY.md）：纯客户端 / B 站只读低风险 / 全 App 一张歌单 / 默认体验不做开关 / Flutter 无 native 重依赖。
现状核对：睡眠定时**已有**（`card.dart:227-262`）、四播放模式**已有但盲切**（`player.dart:505-531`）、
黑胶**已有程序化绘制**（`vinyl_record.dart`）、字幕**每次现取无缓存**（`client.dart:413`）、
MV **外跳**（`card.dart:566`）、倍速 setter **已有无 UI**（`service.dart:16`）。

### ★ 强烈推荐（低成本、纯客户端、不违反任何决策）

1. **播放模式选择面板**（对应 §10）
   把 `ModeButton` 的盲切+toast 换成底部面板：四行图标+名称+当前态高亮，复用现有 `bottom_sheet.dart`。
   盲切四档要按三次才能到目标，面板一次到位。约一个组件的工作量，可加 widget 测试。
2. **字幕快照缓存 + 格式版本号**（对应 §16）
   `getSubtitleLrc` 现在每次打开歌词都打两次 B 站接口。按 bvid+cid 落盘缓存 LRC，
   带一个 int 格式版本（学 `k.java:54` 的 `!= 18` 就丢弃），换歌秒开、离线有词、**减少请求次数=更低风控风险**。
   DB v2→v3 的教训正好用得上。
3. **长按渐进加速**（对应 §14）
   长按「下一首」或进度条斜坡到 2x→3x，松手回 1x。`just_audio` 的 speed 通道现成（`service.dart:16`）。
   纯手势，按 3.0.2 原则默认开启不做开关。注意远端同步时 `PartyService.applyingRemote` 放行逻辑别被倍速干扰。

### ☆ 推荐（中成本，值得做）

4. **黑胶按封面配色**（对应 §1 的*思路*，不是资产）
   `vinyl_record.dart` 已是程序化绘制+固定种子，把唱片主体色相改成跟随封面调色板主色即可。
   **不要搬 GZ Media 的 webp**（版权），也不必上 EMD——简单主色匹配就够，Cirro 那套最优传输是 63 张真实纹理才需要的。
5. **定时状态徽标**（对应 §8 的"计时中"）
   定时功能已有，但状态只藏在面板里。迷你播放器/播放页加一个"计时中 mm:ss"小徽标，一眼可见。小改。
6. **无限播放·简化版**（对应 §10 的无限行）
   队列放完自动接 B 站相关推荐（`archive/related` 只读接口）。符合低风险原则，但是产品决策，需要你拍板要不要"自动续"。

### △ 可选（先放着）

7. **探索页加「音乐区排行榜」**（对应 §4/§5 的思路）：B 站有只读排行接口，plaza 现在只有搜索，可加一个榜单入口。中成本。
8. **MV 应用内播放**（对应 §2）：`video_player`/`media_kit` 增重 + B 站 dash 视频流处理，横屏全屏+辉光更重。产品定位是"听"，外跳目前够用。缓。
9. **同播共享日志导出**（53 就有，非新增）：party 真机排障有用，低成本，但优先级低于上面。

### ✕ 不推荐（违反约束 / 版权 / 成本失衡）

- **百度统计 SDK**（§13）：纯客户端原则 + 隐私，碰都不碰。
- **SF Symbols 资产**（§11）：Apple 版权，json/sfgz 不能搬。
- **GZ Media 黑胶纹理**（§1 资产）：版权，只能学思路。
- **人声分离**：36MB onnx + Rust native + FFI，Flutter 集成成本巨大，续航杀手；且 53 就有，不是新东西。
- **pearmesh 流体背景**（§19）：3.0.2 已决策删除常驻动画，不复活。
- **新建播放列表**（§9）：违反"全 App 一张歌单"核心决策。
- **制作人员 credits**：B 站没有这个数据源，无米之炊。
- **音量平衡**：需要解码分析或 ReplayGain 元数据，B 站音频两者都没有。
- **音频输出路由 / 杜比自检页**：系统级插件成本 / 受众极窄。
- **Inter-Light**（§12）：+326KB 换一个细字重，收益边际。
- **窗口恢复**（§2 的 WINDOW_RESTORE）：主要为 MV 横屏服务；满满的 playerCurrent/playerPosition 持久化已覆盖自身需求。

---

## 附：证据可信度

| 证据 | 可信度 |
|---|---|
| 两版 APK assets/so 哈希与文件清单 diff | 最高（实物） |
| native 方法签名 diff（NcmBridge 46→52，LyricsBridge 不变） | 最高 |
| 中文 UI 字符串集合 diff（532→586，+79/−25） | 最高 |
| 混淆类逻辑归属（按字符串锚点配对） | 中——锚点可靠，完整职责推断可能有误差 |

满满音乐源码（`lib/`、`test/`、`pubspec.yaml`）本次**零改动**。