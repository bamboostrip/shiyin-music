# 开源 Folia 歌词引擎研究与复刻记录

> 研究日期：2026-12-20
> 上游：`chthollyphile/folia-major`，固定 commit `7b3d31c41ac8cafd30279d8c6ba6a087783ac8d9`
> （`package.json` 版本 0.8.4，AGPL-3.0）

![开源 Folia 19 种样式在手机逻辑视口下的渲染总览](folia/upstream-19-styles.jpg)

上面是用**本项目实际打包进 APK 的嵌入资源**、在 432×960 手机视口下逐种渲染出的截图
（Edge headless + SwiftShader 软件 WebGL，原创样例歌词）。代表性大图：
[绘光](folia/lumiere-mobile.png)、[雾笺](folia/nebbia-mobile.png)。

---

## 1. 结论

旧版项目里的 Folia（`lib/widgets/folia_lyrics/`）与开源 Folia 不是同一个东西：

| | 项目旧版 | 开源 Folia |
| --- | --- | --- |
| 形态 | 单一样式：Canvas 手绘「流光舞台」 | 19 种独立 visualizer，各自有构图、分镜、着色器与动效 |
| 代码量 | 约 3.3 千行 Dart（含测试） | 19 个样式目录约 10.3 万行 TS/TSX/CSS/GLSL（粗统计），另有一整套渲染/时序/主题设施 |
| 技术 | Flutter `CustomPainter`、四套固定色板、线性逐字点亮 | React DOM/CSS、Canvas 2D、PixiJS(WebGL)、Three.js、自研 WebGL/WebGL2 shader |
| 输入 | 行级 `time/text/duration/words` | `Line.fullText + Word[]` 逐词真源、`Theme`、逐帧 `MotionValue currentTime`、`AudioBands`、每样式 tuning |

结论：**靠给旧 Canvas 画笔补几束光、加几套色板追不上**，而且逐套用 Dart 重写 19 种样式既
不现实也无法跟上游持续演进。本次采用的复刻方式是：

- 把上游真实的 visualizer 运行时（未改任何已有源文件）用独立 Vite 入口打成约 17.3 MB
  的嵌入包，随 APK 资产分发；
- Android WebView 加载这个包，Flutter 只负责把已有歌词/进度/主题/译文开关推过去，并回传
  点击歌词行 seek；
- 播放页右上角新增「样式 · 绘光」胶囊、底栏左侧新增「样式 · 绘光」药丸，两处都可打开
  19 种样式面板并持久化；
- 整页背景在 Folia 歌词页切换为当前曲目的 Folia 调色板渐变，顶部导航、歌名区、WebView
  舞台与底栏使用同一主题底色，不再出现「封面模糊底 + 紫色/黑色舞台方块 + 黑底」三截；
- 宿主没有注册 WebView 平台时显示明确的「Folia 歌词引擎未就绪」占位与日志；旧原生
  `FoliaLyricsView` 不再被静默挂到用户面前冒充新版 Folia（只保留其独立单元测试）。

---

## 2. 上游是怎么实现的

### 2.1 共享渲染管线

`src/components/visualizer/README.md` 与 `VisualizerRenderer.tsx` 描述了统一入口：

```text
VisualizerRenderer（按 mode 取 registry entry，React.lazy 懒加载分包）
  → applyVisualizerTuning（按模式把 tuning 注入成具名 props）
  → VisualizerBackdrop（共享背景 latent/monet/nomand/sora/url/common、视频层、整体透明度）
  → <mode>/Visualizer*.tsx（样式自己的画面）
       ├─ VisualizerShell（透明容器、字体栈、字重、返回/面板热区）
       └─ VisualizerSubtitleOverlay（底部字幕、译文、下一句）
  → VisualizerHarmonyOverlay（和声行）
```

- 每种样式一个目录，`entry.tsx` 用 `defineVisualizer` 声明 `mode/order/label/render`，
  有参数的样式另带 `tuning.ts` 与设置面板；`registry.tsx` 用 `import.meta.glob` 发现。
- **连续时间不写 React state**：`currentTime` 是 framer-motion `MotionValue`，样式在
  rAF/Canvas/Pixi ticker/WebGL 循环里读它；React state 只保存当前行索引、播放状态等离散值。
  这是它能每帧跑重特效而 React 不重渲染的关键。
- **主题是唯一配色源**：`Theme { backgroundColor, primaryColor, accentColor, secondaryColor,
  fontStyle, fontWeight, fontFamilyStack, animationIntensity, wordColors, lyricsIcons }`。
  上游内置主题由封面色分析 + OKLCH 对比度修正生成明暗一对；本次嵌入改为把项目原有
  `FoliaPalette`（按 `songHash` 稳定取色）映射为 `Theme`。
- **歌词数据**：`Line { words: Word[], startTime, endTime, fullText, translation?, romanization?,
  backgroundVocals?, isChorus?, renderHints?, … }`，`Word { text, startTime, endTime, syllables? }`，
  时间单位为秒且逐词为绝对时间。`src/utils/lyrics/graphemeTiming.ts` 的
  `buildLineGraphemeTimeline` 把词级时间映射到显示字形；没有逐字数据时按行时长均分。
  `cjkSemanticLayout.ts` / `renderHints.ts` 提供 CJK 语义分组、标点处理与入场提示。
- **图标与背景**：主题的 `lyricsIcons` 走 `lucidePath2d` 画进 Canvas/Pixi；背景独立于样式，
  切换样式时背景层保留，可播放柔焦过渡。

### 2.2 19 种样式各画了什么

以下依据 `src/components/visualizer/README.md` 及对应目录源码整理，左侧为传给引擎的 `mode`。

| mode | 中文/上游名 | 渲染栈 | 关键机制（详见上游 README 对应小节） |
| --- | --- | --- | --- |
| `tune` | 调谐 Tune | Pixi + Canvas | 字符网格（R 字符码/G 亮度/B 强调色）+ 等宽字形图集；四个字符画场景、像素角色步态/情绪/宠物小动作、像素字体横幅从右往左漂 |
| `sonnet` | 商籁 Sonnet | Pixi(WebGL) | 段落→分镜程序、段落场景缓存 ±1、镜头姿态逐帧求解、换歌溶解、片尾模糊 |
| `tempera` | 凝彩 Tempera | Pixi + Canvas | 编译期分镜（121 种 shot kind）、拼贴排版与逐字入场求解、网点图形、文字对背景反色 filter、片尾卡 |
| `lumiere` | 绘光 Lumiere | Pixi(WebGL) | 整首编译镜头/光位程序，一个段落一个场景：体积光束、烟雾、线稿、浮尘；歌词按光束经过点亮，轨迹过渡可无缝串段 |
| `hanabi` | 花火 Hanabi | Pixi + Canvas | 日式 PV：50 个镜头预设、色块字、烟花粒子与升空尾迹、贴纸/胶片/蕾丝拼贴、全屏 bloom（副歌更亮）、世界上升+旋转 |
| `machi` | 町景 Machi | Three.js + 自研 WebGL 后处理 | 三个程序化街角微缩模型（便利店、加油站、城寨酒吧），昼夜/天气、湿路面倒影、景深/移轴、bloom、卡通描边；歌词是场景招牌上的 LED 屏/跑马灯 |
| `metaphor` | 隐喻 Metaphor | Three.js + 墨场/显影 shader | 每句 cue 独立排版/字形图集/几何；两遍渲染：墨场（字形+宽模糊+半调）→ 显影（流场扰动、网点、砂纸颗粒、反相、漫墨）；融球对撞、多机位硬切、十九种科学线稿 |
| `nebbia` | 雾笺 Nebbia | 自研 WebGL2 | 全屏雾玻璃：雾的预渲染、楼群缓存、水珠法线折射、擦痕笔顺遮罩逐笔写字；窗外霓虹雨夜或水族箱场景；手写笔顺来自 AnimCJK 数据 |
| `classic` | 流光 Luminous | React DOM/CSS | 逐词发光与柔光层，`GlowWord` 与 Partita 共用；最轻量 |
| `cadenza` | 心象 Mindscape | Canvas 2D + DOM | `@chenglou/pretext` 文本测量/排版准备，落点、碎片与时序包络，散点文字动画 |
| `partita` | 云阶 Partita | React DOM/CSS | 顺序排版、分栏/卡片布局、chunk/word 级动画，与 classic 共用逐词发光 |
| `fume` | 浮名 Fume | Canvas 2D + DOM | 文本测量 + 文章级 layout 与缓存，排版敏感的浮动态文字 |
| `tilt` | 倾斜 Tilt | React DOM/CSS | 透视/倾斜文字卡片 |
| `claddagh` | 克拉达 Claddagh | React DOM/CSS | 有限环形歌词行（ring lines）、时间线/布局/发光，沿环滚动 |
| `monet` | 莫奈 Monet | Canvas 2D + DOM | 歌词栏 rail（逐词扫色）、封面/肖像、主题色浮动装饰、背景 pipeline |
| `pendolo` | 时计 Pendolo | 自研 WebGL2 + Canvas2D 回退 | 齿轮几何缓存与机芯动画、摆轮/表盘/刻度；歌词沿表盘旋转；支持鼓点驱动形变/倾斜/震屏 |
| `cappella` | 群唱 Cappella | React DOM/CSS | 头像与表情包、聊天消息编排、气泡测量与逐字时序，歌词像群聊消息一样登场 |
| `diorama` | 镜台 Diorama | Three.js/@react-three/fiber + Canvas 光栅 | 场景/粒子/相机路径、当前行单元平面、邻行栅格缓存、镜面涟漪与歌词随拍跳起 |
| `still` | 静帧 Still | React DOM/CSS | 不挂共享背景的静止低占用模式，居中当前句+译文+上下句 |

### 2.3 为什么显示效果和旧版差那么远

1. **时间粒度不同**：上游是 `Word[]` 逐词 + 字形级时序 + 每样式入场/强调/退场曲线；旧版
   只有整行 `LyricLine` 与固定速度的逐字扫光。
2. **画面不是「歌词 + 装饰」而是整段编排**：上游把整首歌编译成镜头/段落/光位/分镜（绘光、
   花火、商籁、凝彩），或维护场景状态机（雾笺、时计、调谐），每句的构图、运镜都不同。
3. **真正的着色器与 3D**：体积光、Bloom、流体噪声、水珠折射、R3F 模型都不是 `Canvas.drawPath`
   级别能等价复刻的。
4. **主题联动**：上游主字/强调/副色/背景由主题统一驱动；旧版只有固定四套预设色板。

---

## 3. 本项目如何复刻

### 3.1 总体结构

```text
PlayerController.lyricPosition / isPlaying / song / foliaStageStyle
        │  AnimatedBuilder（约 200ms 的进度通知）
        ▼
ShiyinFoliaLyrics（lib/ui/player/folia_lyrics_adapter.dart）
        ├─ 右上角「样式 · 绘光」胶囊 / 底栏「样式 · 绘光」药丸 → showFoliaStylePicker（持久化）
        ├─ FoliaWebLyricsView（WebView 宿主，主题底色 = 当前曲目 FoliaPalette）
        │     ├─ FoliaAssetServer：127.0.0.1 随机端口，只读服务 assets/folia_embed/**
        │     ├─ FoliaStageBridge：文档整包 + 时钟锚点/漂移校正脚本生成
        │     └─ WebViewWidget → http://127.0.0.1:<port>/assets/folia_embed/index.html
        │               │ window.FoliaEmbed.receive(payload)
        │               ▼
        │     embed.tsx（上游 visualizer 运行时外层最小宿主）
        │        ├─ BridgeStore：保存文档与时钟锚点，rAF 外推位置
        │        ├─ FoliaEmbedView：组装 currentTime/audioPower/audioBands/theme/…，
        │        │                  调上游 VisualizerRenderer（原封不动）
        │        └─ 手机竖屏：1080 逻辑宽舞台 + 整体 zoom（并覆盖 innerWidth/Height/DPR）
        └─ 外层 PlayerPage：Folia 歌词页可见时用 FoliaPalette 渐变替换 ArtworkBackground，
           顶部 SafeArea/TopBar、歌名区、底栏全部透出同一主题底色（_page == 1 且生效样式为 folia）
```

### 3.2 嵌入入口 `tool/folia_embed/embed.tsx`

- 参考上游 `ObsWebSourceApp.tsx` 喂 `VisualizerRenderer` 的方式，但**没有**使用它的 OBS 4K
  缩放（只放大不缩小，手机 400px 宽不会触发）：窄竖屏单独按 1080 逻辑宽排版再缩小，
  解决 `classic` 等样式在 432px 被挤成竖排断字的问题。
- `BridgeStore.receive` 区分两类输入：文档字段（mode/lines/theme/…）变化才通知 React；
  纯时钟更新只改锚点，避免每个进度包引发 React 重渲染。
- 时钟锚点 `{ positionSec, anchoredAtMs, playing, durationSec }`；渲染器 rAF 中
  `now() = positionSec + (Date.now()-anchoredAtMs)/1000`（播放时，受时长封顶）。
- 首帧守卫：宿主尚未推来文档时只画纯色 `#07070D`，不闪挂默认 classic 场景。
- 回传通道：`ready`（页面可接收状态）、`seek`（`onLyricLineSeek` 点击歌词行回传秒数）。
- 主题：Flutter 侧生成后整包传入；缺失时按 `seed` 生成上游内置暗色主题（仅供开发预览）。
- 开发预览：`?demo=1&mode=<id>&t=<秒>` 用一段原创样例歌词（含逐字/译文/音译）驱动，用于
  逐样式截图；生产路径不读 demo 数据。

构建（`tool/folia_embed/sync_embed.ps1`）：把入口复制进上游 checkout 的 `embed/`，用
`npx vite build --config embed/vite.config.ts` 只打这一个入口，再由上游插件生成繁体文案
虚拟模块、中文分词数据、雾笺笔顺 JSON。产物整理为 `assets/folia_embed/index.html`（根）
+ `assets/`（哈希分包/图片/字体）+ `nebbia-strokes.json`（与 index 同级）+ `licenses/`。

### 3.3 Dart 侧桥接

**载荷映射（`folia_stage_bridge.dart`）**

- `LyricLine` → `{ id, startTime, endTime, fullText, translation?, romanization?, words[] }`；
  毫秒转秒（保留毫秒精度）。
- `LyricWord { time, duration, text }` 是绝对开始时间（与解析器 `music_api_lyric_parser.dart`
  一致）→ `{ text, startTime, endTime=time+duration }`；空 `words` 不下发伪造逐字，交给上游
  `buildLineGraphemeTimeline` 均分推导。
- 行结束时间：`line.duration`（若逐词末点更晚则取逐词末点）→ 逐词末点 → 下一行开始 →
  行开始 + 5s。末行无时长兜底 5s。
- 总时长：`song.duration` 与全部行末点取最大；无歌词/未知时长时 0。
- `Theme`：`FoliaPalette.fromSeed(paletteSeed)` → `backgroundColor=backgroundBottom`、
  `primaryColor=glowText`、`accentColor=accent`、`secondaryColor=beam`、`fontStyle=sans`、
  `animationIntensity=normal`。同一首歌主题稳定。
- `lyricsFontScale` = `subtitleFontScale` = `lyricScale` 夹到 0.7–1.5；`showTranslation` /
  `showRomanization` 下发并由嵌入页映射为 `subtitleContentMode`。
- `coverUrl` 仅放行 `http/https`；`content://`、本地路径不下发（WebView 读不到应用私有文件）。
- 歌曲元数据：`title/artist/albumName/coverUrl/duration` 由歌词视图从 `widget.song` 传入适配层。

**推送节流（`FoliaStageBridge`）**

- 文档：首次或 `sameAs` 变化时整包推；`lines` 用引用 `identical` 判等（换歌/换歌词必换列表），
  其余字段逐值比较。同值重建（每 200ms 的 AnimatedBuilder）不重发。
- 时钟：记录上次锚点；只有 `playing` 变化、或“预期位置（锚点+墙钟流逝）与实际位置差”
  超过 320ms（暂停、seek、漂移）才发 `{ positionSec, playing }` 紧凑包。
- 播放/暂停/可见性：`shouldPlay = isPlaying && isPageVisible && TickerMode.enabled &&
  App 生命周期活跃`；任一变为 false 立即发 `playing:false` 冻结画面并让 WebView 停表，
  恢复时用当前 `lyricPosition` 重新锚定。
- `ready` 到达 = `bridge.reset()` 后整包重发，页面重载不依赖旧状态。

**资源服务（`folia_asset_server.dart`）**

- `HttpServer.bind(loopbackIPv4, 0)` 随机端口，服务 `rootBundle` 中 `assets/folia_embed/`；
  严格 MIME（`text/javascript` 供 ES module）、GET/HEAD only、其余 405；前缀白名单与 `..`
  检查拒绝越权（实测目录穿越 400/404）。
- 为什么不用 `loadFlutterAsset`：`webview_flutter_android 4.14.1` 实现是
  `file:///android_asset/flutter_assets/...`，Chromium 视 `file://` 为不透明源，ES module /
  动态 `import()`（上游每个样式都是 `React.lazy` 分包）与 `fetch`（`nebbia-strokes.json`）
  会被拦截。改走回环 HTTP 后与浏览器/桌面上游行为一致，且已由 Flutter 单测用真实
  `HttpClient` 取回 index、入口 JS、笔顺 JSON 验证。
- 回环 HTTP 依赖 `INTERNET` 权限与 `android:usesCleartextTraffic="true"`，本应用 Manifest
  两者均已开启；服务只监听 127.0.0.1，不对外暴露。

**WebView 宿主（`folia_web_lyrics_view.dart`）**

- 首次创建：启动资源服务 → `WebViewController` 开启 JS、注册 `FoliaBridge` 通道 →
  `loadRequest(server.entryUri)`；加载中显示细圆环；主文档错误/异常显示「加载失败 + 重试」。
- 就绪后 `_sync()`；`didUpdateWidget` 每次进度通知都调用（内部节流），不额外起 Timer。
- `dispose` 关闭回环服务；`TickerMode`/生命周期停表。
- 平台判定：`FoliaWebLyricsView.isSupported` 直接检查 `WebViewPlatform.instance != null`
  （真实 Android 由 `webview_flutter_android` 的 Dart 插件注册器在 `main` 前设置），不再
  用「试建控制器 + catch 所有异常」的探测；`_start` 只负责启动回环服务与建立控制器，
  异常用 `debugPrint('[FoliaWeb] …')` 记录并进入可见错误/重试 UI。
- 宿主未注册 WebView（纯 Flutter 测试等）时，适配层显示明确占位「Folia 歌词引擎未就绪」
  与当前样式入口，不再静默换成旧原生紫色舞台。这解决了「真机/旧包看着只有旧样式且找不到
  切换入口」的第一类原因（旧 release 包没有嵌入资源与 WebView 插件；旧代码又会悄悄回退）。

**整页视觉统一（`player_page.dart` / `lyric_bottom_bar.dart` / `folia_lyrics_adapter.dart`）**

- `_PlayerBodyState` 在 `_page == 1`、歌词非空且生效样式为 `folia` 时，不再挂
  `ArtworkBackground`（封面旋转 + sigma24 模糊，原来透出棕灰色/黑色），改为铺满全屏的
  `FoliaPalette.backgroundTop → backgroundBottom` 渐变，`Scaffold` 底色同步为
  `backgroundBottom`；其余样式、封面页、车机/桌面分栏完全不变。
- WebView 加载中/失败底色取同一 `backgroundBottom`（不再固定 #07070D）；已验证星潮色板下
  绘光的深空紫黑、光束、淡紫主字与周围渐变属于同一色系。
- 样式入口有两处且共用 `showFoliaStylePicker`：舞台右上角深色描边胶囊「样式 · 当前样式」，
  以及底栏左侧（评论按钮旁）药丸「样式 · 当前样式」。底栏药丸只在 Folia 模式出现，其
  宽度在 360dp + 切歌键 + 词/译/音全开时仍由原 FittedBox 兜底不溢出（新增回归测试）。

**设置与界面**

- `FoliaStageStyle`（19 项）含 id / 中文名 / 上游名 / 一句话说明；未知/空 id 回退 `lumiere`。
- `PlayerController.foliaStageStyle` 默认 `lumiere`，`setFoliaStageStyle` 落盘
  `settings.folia_stage_style` 并 `notifyListeners`，同值幂等；与 `lyricMotionStyle` 独立，
  切回标准再回来仍保留所选样式。
- `showFoliaStyleSheet`：底部弹层，19 行可滚动（渐变图标 + 中文名 + 上游名 + 说明 + 已选勾选）。
- 平台策略未变：仅 Android 非车机启用 Folia；车机/桌面/横屏分栏照旧回退标准。

---

## 4. 验证记录

### 4.1 浏览器渲染（实际打包资产）

- 方法：`tool/folia_embed/sync_embed.ps1` 产出 `assets/folia_embed/`，用等价于
  `FoliaAssetServer` 的本地静态服务从 `index.html` 根目录提供（因此笔顺 JSON 正常 200），
  Edge headless + SwiftShader WebGL，432×960 CSS 视口（触发 1080 逻辑宽适配）。
- 结果：**19 种样式全部截图成功**；控制台除开发预览早期的一次 favicon 404 外，最终资产
  冒烟（lumiere / hanabi / nebbia）无 error/warning。总览图见文首，原始单张截图位于
  开发时临时目录（未入库）。逐态抽样：绘光的光束/线稿/大字、花火的拼贴色块、町景的
  3D 加油站与屏上歌词、雾笺的雨滴水珠与手写、时计的环形排版、调谐的像素横幅与角色、
  群唱的气泡、静帧的居中排版、隐喻的墨白高反差画面均可辨认。
- 修复过的问题：`audioBands.spectrum` 必须是 MotionValue（否则 monet/tune 崩）；
  Pixi 样式在软渲染下首帧要等场景编译（约 12–15 秒），早期 3 秒截图会只见背景。

### 4.2 Flutter 自动化测试

执行：

```powershell
.\.fvm\flutter_sdk\bin\flutter.bat test --no-pub `
  test\models\folia_lyrics_policy_test.dart `
  test\widgets\folia_stage_bridge_test.dart `
  test\widgets\folia_asset_server_test.dart `
  test\ui\widgets\folia_style_sheet_test.dart `
  test\controllers\player_lyric_motion_style_test.dart `
  test\ui\player\folia_lyrics_timing_test.dart `
  test\ui\player\folia_text_layout_test.dart `
  test\ui\player\folia_lyrics_view_test.dart `
  test\ui\player\lyric_player_page_test.dart `
  test\ui\widgets\lyric_motion_style_sheet_test.dart `
  test\ui\player\landscape_player_car_layout_test.dart `
  test\ui\player\lyric_bottom_bar_test.dart
```

结果：**99 项全部通过**。新增测试覆盖：

- `folia_stage_bridge_test.dart`：19 样式 id 集合与唯一性；毫秒→秒、逐词、译文/音译、空白
  过滤、行末时间四种优先级、末行兜底；主题四色与色板一致；总时长/字号夹取/封面过滤；
  文档整包/同文档不重发/引用变化必发；320ms 容差内不推时钟/漂移超限只推紧凑包；暂停、
  恢复、seek 立即同步；reset 后强制整包；seek 消息解析与非法值忽略。
- `folia_asset_server_test.dart`：真实回环 HTTP 取 index（无 `../assets/` 引用）、入口 JS
  （`text/javascript`，>100KB）、笔顺 JSON（`application/json`，>1MB）、HEAD 无正文；
  白名单外/穿越/缺失 404 或 400、POST 405；MIME 映射表。
- `folia_style_sheet_test.dart`：弹层标题与说明、已选项勾选、滚动到「静帧」/「花火」点选回传。
- `player_lyric_motion_style_test.dart` 增补：Folia 舞台样式默认绘光；`hanabi` 落盘只通知
  一次、同值幂等；与 `lyricMotionStyle` 独立；启动恢复 `nebbia`、未知 id 回退绘光。
- `lyric_player_page_test.dart` 的 Android Folia 用例验证：无 WebView 插件的测试环境显示
  显式「Folia 歌词引擎未就绪」占位（旧原生舞台不再出现），底栏固定显示「样式 · 绘光」药丸，
  点击后能打开「Folia 歌词样式」面板并列出全部样式；车机隐藏 Folia 用例保持通过。
- `lyric_bottom_bar_test.dart` 增补 3 项：Folia 药丸显示当前样式名、点按触发回调；非 Folia
  不出现药丸；360dp 宽度叠加切歌键与词/译/音时无溢出。

静态分析：本次新增/修改的 Dart 文件 `dart analyze` 无告警。

### 4.3 Android 构建

第二轮（收到真机截图反馈后）用项目正式脚本 `build_apk.ps1 impeller release arm64` 构建成功：
`build/app/outputs/flutter-apk/app-impeller-release.apk`，**39.5 MB**（2026-12-20 16:06:25）。

- 第一轮调试包：`flutter build apk --debug --no-pub` 的产物在
  `build/app/outputs/flutter-apk/app-impeller-debug.apk`（176.7 MB）。
- 解包核对（正式 release）：APK 共 2532 个条目，`assets/flutter_assets/assets/folia_embed/`
  仍为 **2013** 个文件，含 `index.html`、`nebbia-strokes.json` 与最终入口
  `assets/embed-QDTxUwZm.js`；`classes.dex` 含 `WebViewFlutterPlugin`；AOT 快照
  `lib/arm64-v8a/libapp.so` 中能检索到 `[FoliaWeb] start failed` 以及 UTF-16 的
  `样式 · `、`切换 Folia 歌词样式`，证明 release 包带的是第二轮修正后的代码。
- **旧包对照**：工作区里原有的 12-18 release 包（`app-impeller-release.apk`，30.7 MB）
  解包后 `folia_embed` 条目为 **0**，也不含 `WebViewFlutterPlugin`。用户截图呈现的是旧原生
  紫色舞台、无任何样式入口，与旧 release 包的特征一致——手机之前运行的并不是新引擎。
  本轮已用正式脚本覆盖生成新的 release 包（16:06:25，39.5 MB），需安装这一份才能看到
  WebView 上游样式与两处样式入口。
- 原生 `FoliaLyricsView` 现在只保留源码与独立测试，不再接入运行时（未注册 WebView 时显示
  明示占位，不再静默回退旧舞台）。

### 4.4 未做的验证

- 没有连接 Android 真机或模拟器（`adb devices` 为空），所以**未实测真机上的首帧耗时、
  持续帧率、发热、WebView 与 Flutter 浮层合成、手势点击 seek 回传**。软渲染 SwiftShader
  的等待时间不代表手机 GPU 表现；请安装本轮的正式 release APK 实测。
- 第二轮的整页渐变背景、顶部胶囊与底栏药丸通过 Flutter 组件测试和静态分析验证；星潮色板
  下的绘光舞台在 Edge 桌面 WebView 同源渲染中确认色调统一（深空紫黑 + 淡紫主字 + 光束），
  但没有 Android 真机整页截图。若新包仍显示「Folia 歌词引擎未就绪」或「加载失败」，
  可抓 `adb logcat -s flutter` 中 `[Folia]` / `[FoliaWeb]` 行定位。
- 未跑全仓 `flutter test`（只跑了 12 个相关文件 99 项）；改动集中在 Folia 新路径、
  播放页 Folia 背景联动与底栏可选入口，相关测试与静态分析通过。

---

## 5. 已知边界与后续可做

| 边界 | 现状 | 后续 |
| --- | --- | --- |
| 音频响应 | `audioPower/audioBands` 传 0；上游在无音频输入时走静态/低能量分支，逐字/主题/分镜不受影响 | 从播放器/原生侧取频谱/能量，经桥定时更新 MotionValue；或移植上游节拍分析缓存 |
| 样式参数面板 | 用各样式默认 tuning；`visualizerTunings` 通道已预留 | 逐个样式把上游 `tuning.ts` 的字段/默认值/面板搬到 Flutter 设置页 |
| 封面 | 只传 http(s) URL；本地封面不下发 | 读取本地封面转 data URL 或由回环服务临时提供；并用封面色生成主题 |
| 字体 | 系统字体栈（与上游 Web 版一致），未内嵌 Noto/Source Han、像素字体仅 tune 自带 | 可内置 CJK 字体子集以保证各 ROM 一致 |
| 性能 | 每次进入重新加载嵌入页；重型样式首次编译有等待 | 预热常用样式；按机型降级关闭部分后处理（上游已有 renderQuality 通道） |
| 交互 | 仅点击歌词行 seek（上游 `onLyricLineSeek`）；长按歌词偏移需长按右上角样式胶囊触发 | 需要时补更多手势映射 |
| 安装包 | 嵌入资源 17.3 MB / 2013 文件（APK 压缩后增量更小） | 可裁掉未启用样式的资源/图标分包，当前保留全部 19 种 |

---

## 6. 文件索引

| 路径 | 作用 |
| --- | --- |
| `tool/folia_embed/embed.tsx` / `embed.html` / `vite.config.ts` | 上游 visualizer 的最小嵌入宿主与独立构建配置 |
| `tool/folia_embed/sync_embed.ps1` | 固定上游 commit 重建并同步资产 |
| `tool/folia_embed/README.md` | 嵌入包说明、样式技术栈表、重建与边界 |
| `assets/folia_embed/` | 生成并入库的嵌入包（index.html、assets、笔顺 JSON、许可） |
| `lib/models/folia_stage_style.dart` | 19 种样式定义、默认 `lumiere`、id 容错 |
| `lib/widgets/folia_lyrics/folia_stage_bridge.dart` | 文档/时钟桥、字段映射、节流、消息解析 |
| `lib/widgets/folia_lyrics/folia_asset_server.dart` | 回环只读静态资源服务 |
| `lib/widgets/folia_lyrics/folia_web_lyrics_view.dart` | WebView 宿主生命周期与消息通道 |
| `lib/ui/widgets/folia_style_sheet.dart` | 样式选择底部弹层 |
| `lib/ui/player/folia_lyrics_adapter.dart` | `ShiyinFoliaLyrics`：WebView 舞台 + 样式胶囊 + `showFoliaStylePicker` + 无插件占位 |
| `lib/ui/player/lyric_views.dart` | 向适配层传歌曲元数据；Folia 底栏传样式入口与当前样式名 |
| `lib/ui/player/lyric_bottom_bar.dart` | Folia 底栏「样式 · 当前样式」药丸（可选参数，其他样式不渲染） |
| `lib/ui/pages/player_page.dart` | Folia 歌词页整页调色板渐变替换封面模糊底 |
| `lib/controllers/player_controller.dart` / `.settings.dart` | `foliaStageStyle` 字段、落盘与恢复 |
| `lib/widgets/folia_lyrics/folia_lyrics_view.dart` 等 | 旧原生舞台，只保留为独立回归测试对象，不再接入运行时 |
| `test/widgets/folia_stage_bridge_test.dart` 等 | 新增自动化测试 |
