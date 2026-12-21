# Folia 上游歌词引擎嵌入包

这里是把开源 Folia 的真实歌词渲染器打包成 Flutter 可加载网页的资源与脚本。
应用运行时不需要 Node、npm 或网络：生成好的产物直接提交在 `assets/folia_embed/`。

## 为什么是 WebView

项目旧版 Folia（`folia_lyrics_view.dart` 等）是 Flutter Canvas 手绘的「流光 + 星尘」
简化舞台：一套固定构图、四套色板、线性逐字点亮，与上游不是同一个实现。

上游 `chthollyphile/folia-major` 有 **19 种 visualizer**，合计数万行 TypeScript：

| 样式 id | 上游名 | 主渲染栈 | 核心文件 |
| --- | --- | --- | --- |
| `tune` | Tune 调谐 | Pixi + Canvas 字形图集 | `tune/runtime.ts`、`lyrics.ts`、`scenes.ts`、`mood.ts` |
| `sonnet` | Sonnet 商籁 | Pixi (WebGL) | `sonnet/createSonnetPixiRuntime.ts`、`sonnetProgram.ts` 等 60 文件 |
| `tempera` | Tempera 凝彩 | Pixi + Canvas | `tempera/temperaProgram.ts`（121 种 shot）、`temperaLayout.ts` |
| `lumiere` | Lumiere 绘光 | Pixi (WebGL) | `lumiere/createLumierePixiRuntime.ts`、`lumiereProgram.ts`、体积光/烟雾/线稿 |
| `hanabi` | 花火 | Pixi + Canvas 拼贴 | `hanabi/createHanabiPixiRuntime.ts`、`hanabiProgram.ts`、`text/`、`mg/`、`collage/` |
| `machi` | 町景 | Three.js + 自研 WebGL 后处理 | `machi/createMachiRuntime.ts`、`engine/`、三个程序化场景 |
| `metaphor` | 隐喻 | Three.js + 墨场/显影 shader | `metaphor/createMetaphorRuntime.ts`、`metaphorShaders.ts` |
| `nebbia` | 雾笺 | 自研 WebGL2 全屏 shader | `nebbia/nebbiaShaders.ts`、`nebbiaGl.ts`、`nebbiaScene.ts`、手写笔顺 |
| `classic` | Luminous 流光 | React DOM/CSS | `classic/Visualizer.tsx`、`GlowWord.tsx`、`wordGlow.ts` |
| `cadenza` | Mindscape 心象 | Canvas 2D + DOM | `cadenza/VisualizerCadenza.tsx`、`cadenzaPreparedState.ts` |
| `partita` | Partita 云阶 | React DOM/CSS | `partita/VisualizerPartita.tsx`、`partitaLayout.ts` |
| `fume` | Fume 浮名 | Canvas 2D + DOM | `fume/VisualizerFume.tsx`、`fume/useFumeCanvasStage.ts` |
| `tilt` | Tilt | React DOM/CSS 3D | `tilt/VisualizerTilt.tsx` |
| `claddagh` | Claddagh | DOM + 动画 | `claddagh/VisualizerCladdagh.tsx`、`claddaghGlow.ts` |
| `monet` | Monet 莫奈 | Canvas 2D + DOM | `monet/VisualizerMonet.tsx`、`MonetLyricsRail.tsx` |
| `pendolo` | Pendolo 时计 | 自研 WebGL2 + Canvas2D 回退 | `pendolo/pendoloClockworkWebGL.ts`、`pendoloClockworkDraw2d.ts` |
| `cappella` | Cappella 群唱 | React DOM/CSS（内置头像与表情 PNG） | `cappella/VisualizerCappella.tsx`、`cappellaMessages.ts`、`CappellaMessageRow.tsx` |
| `diorama` | 镜台 | Three.js / R3F + Canvas 文字光栅 | `diorama/VisualizerDiorama.tsx`、`DioramaScene.tsx`、`dioramaParticle*.ts` |
| `still` | Still 静帧 | React DOM/CSS | `still/VisualizerStill.tsx` |

这些样式共用上游的 `VisualizerRenderer → VisualizerBackdrop → visualizer entry` 管线，
输入是已解析的 `Line { fullText, startTime, endTime, words: Word[] }`、`Theme`、
`MotionValue currentTime`、`AudioBands`、模式 tuning 等。逐字动画的真源是 `words`，
没有逐字数据时上游 `buildLineGraphemeTimeline` 会按行时长均分推导。要让 19 种样式
在 Flutter 里达到与上游同一水平的还原度，逐套用 Dart 重写既不可维护也无法保证一致。

因此这里直接复用上游渲染代码（未改任何上游已有文件），只新增一个最小宿主入口：

- `embed.tsx`：读取参考 `ObsWebSourceApp.tsx` 的 `VisualizerRenderer` 喂参方式，
  自己实现一个极简的 `FoliaEmbedView`：
  - `window.FoliaEmbed.receive(payload)` 接收 Flutter 推来的文档/时钟；
  - `BridgeStore` 保存最新文档与时钟锚点（`positionSec`、`anchoredAtMs`、`playing`），
    渲染器在 rAF 中自行外推时间，Flutter 不需要每帧跨桥；
  - 手机竖屏（CSS 宽 < 720）时把舞台按 **1080 逻辑宽** 排布再整体 `zoom` 到物理宽度，
    同时覆盖 `innerWidth/innerHeight/devicePixelRatio`，让按桌面/OBS 尺寸设计的样式在
    手机上保持原有字距与构图（实测未缩放时 `classic` 会在 432 宽被挤断行）；
  - `?demo=1&mode=...&t=...` 为浏览器开发预览准备了一段原创样例歌词，不参与生产路径。
- `embed.html` / `vite.config.ts`：独立 Vite 构建配置，只打包这个入口；
  复用上游 `traditionalLocalePlugin`（i18n 虚拟模块）、`icuFoliaDataPlugin`（中文分词数据）、
  `nebbiaStrokesPlugin`（手写笔顺数据）。
- `sync_embed.ps1`：固定上游 commit → 复制入口 → `vite build` → 整理到
  `assets/folia_embed/`（`index.html` 在根目录，`nebbia-strokes.json` 与它同级，
  `assets/` 放哈希分包与图片字体，`licenses/` 保留上游第三方许可）。

## 重建

```powershell
# 需要 Node >= 24、npm、git；首次会 npm ci（约 40s）并构建（约 20s）
pwsh -NoProfile -File tool/folia_embed/sync_embed.ps1
```

上游固定在 commit `7b3d31c41ac8cafd30279d8c6ba6a087783ac8d9`（`package.json` 版本 0.8.4）。
默认复用项目根目录 `.tmp-upstream-folia` 浅克隆；加 `-ForceClone` 可重建克隆。
产物约 17.3 MB / 2013 个文件，其中较大的有：
`nebbia-strokes.json` 4.5 MB、中文分词数据块 2.8 MB、像素字体 0.78 MB、Three.js 0.72 MB。

## 运行时如何消费（Flutter 侧）

- `lib/widgets/folia_lyrics/folia_stage_bridge.dart`：纯 Dart 的载荷与时钟桥。
  - `LyricLine`（毫秒、`LyricWord` 已含绝对开始时间）→ 上游 `Line`（秒）；
  - 行结束时间优先级：`duration` → 逐词末点 → 下一行起点 → 兜底 5 秒；
  - `FoliaPalette.fromSeed(songHash)` 转为上游 `Theme`（背景/主字/强调/副色）；
  - 文档变化整包推送；进度按「锚点 + 320ms 漂移容差」推紧凑时钟；暂停/恢复/seek 立即推。
- `lib/widgets/folia_lyrics/folia_asset_server.dart`：只监听 `127.0.0.1` 随机端口的静态资源服务。
  Android `loadFlutterAsset` 是 `file:///android_asset/...`，Chromium 会把 `file://` 当不透明源，
  拦截 ES module / 动态 `import()` / `fetch`；改走回环 HTTP 后与浏览器预览完全一致。
  只放行 `assets/folia_embed/` 前缀、只接受 GET/HEAD。
- `lib/widgets/folia_lyrics/folia_web_lyrics_view.dart`：WebView 生命周期、就绪/失败/重试、
  `TickerMode` 与 App 生命周期停表、点击歌词行 seek 回传。
- `lib/models/folia_stage_style.dart`：19 种样式的中文名、上游名、说明与 id 容错。
- `lib/ui/widgets/folia_style_sheet.dart`：样式选择底部弹层。
- `lib/ui/player/folia_lyrics_adapter.dart`：`ShiyinFoliaLyrics` 挂载
  `FoliaWebLyricsView`，并在右上角浮「样式 · <当前样式>」胶囊；宿主没有注册 WebView 平台
  （纯 Flutter 测试等）时显示「Folia 歌词引擎未就绪」占位与日志，旧原生 `FoliaLyricsView`
  不再出现在用户界面，仅保留其独立回归测试。
- `lib/ui/player/lyric_views.dart` 与 `lib/ui/player/lyric_bottom_bar.dart`：Folia 模式底栏
  左侧固定显示「样式 · 绘光」药丸，与右上角胶囊共用 `showFoliaStylePicker`。
- `lib/ui/pages/player_page.dart`：Folia 歌词页可见时整页背景从「封面模糊底」切到当前曲目
  的 Folia 调色板渐变，顶部导航、歌名区、舞台与底栏共用一个底色，消除紫色/黑色方块硬边。

## 已知边界

- 仅 Android 非车机启用（沿用 `folia_lyrics_policy.dart`）。WebView 宿主不参与 PC/车机分栏。
  真机安装时要确认装的是包含 `assets/folia_embed/` 的新包：项目根 `build_apk.ps1` 的
  release 产物在 `build/app/outputs/flutter-apk/app-impeller-release.apk`；旧 release 包既
  没有嵌入资源也没有 WebView 插件，安装旧包会继续看到旧的原生 Folia 画面。
- 音频频段 `audioPower/audioBands` 目前传 0（上游注释说明画面走静态/低能量分支）；
  依赖节拍分析的「智能动感」效果未接入。上下行/逐词/主题/分镜均由歌词时间驱动，不受影响。
- 封面只下发 `http(s)` URL，本地 `content://`/文件封面不下发（样式仍可用主题与种子正常绘制）。
- 字体走系统字体栈（与上游 Web 版一致，未内嵌 Noto/Source Han），不同厂商 ROM 的 CJK 字体会有差异。
- 各样式的高级 tuning 面板（灯泡、齿轮、花火参数等）未搬到 Flutter；使用上游默认调参。
- 首次打开某个重型 Pixi/WebGL 样式需现场编译着色器（浏览器无头软渲染 SwiftShader 下等待约 15 秒才能截到首帧；
  未在真机 GPU 上测耗时），期间 Flutter 侧显示加载指示直至收到 `ready`。切换样式时上游按 `React.lazy`
  懒加载对应分包，首次进入某个样式也有一次分包加载。
- 上游为 AGPL-3.0；嵌入包内的 `LICENSE-Folia.txt`、笔顺与像素字体许可随 assets 一并分发。
