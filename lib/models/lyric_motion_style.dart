/// 播放页歌词动效样式（issue #26）。
///
/// 歌词动效很主观，固定一种样式无法兼顾所有人，因此做成可选预设：
/// - [standard]：现有「稳」的样式（逐字扫色 + 当前句放大加粗，性能最好）；
/// - [lively]：Apple Music 风（整页歌词动效：逐行缩放/模糊、逐字扫光、
///   辉光强调、弹簧滚动，值取自 md3Music 移植实现）；
/// - [depth]：景深模糊（非当前行按距离逐行加重高斯模糊，无弹性缩放，
///   焦点线与滚动动画沿用参考实现参数）。
/// - [folia]：Folia 歌词舞台：Android 非车机通过 WebView 原样跑开源 Folia
///   的歌词渲染器（19 种整页样式：绘光、花火、町景、雾笺、商籁…），样式在
///   播放页右上角「样式」胶囊里切换并持久化到 `foliaStageStyle`。
///   只在 Android 非车机设备生效，其他环境读取到该值时按标准样式显示；
///   持久化值保留，不因临时回退被覆盖。
///
/// 样式只影响播放页歌词（移动端全屏 + 车机/横屏分栏）；其中 Folia 仅接入
/// 非车机 Android 的手机歌词页。桌面歌词悬浮窗均不跟进。
enum LyricMotionStyle {
  /// 现有默认样式（性能最好）。
  standard(
    storageValue: 'standard',
    label: '标准',
    description: '逐字高亮扫过，当前句放大加粗，性能最好',
  ),

  /// Apple Music 风：整页歌词动效（缩放/模糊/扫光/弹簧滚动）。
  lively(
    storageValue: 'lively',
    label: '灵动',
    description: '当前句放大回弹、上下行模糊渐隐与逐字扫光（Apple Music 风）',
  ),

  /// 景深模糊：非当前行按距离逐行加重高斯模糊。
  depth(
    storageValue: 'depth',
    label: '景深',
    description: '非当前行随距离逐行加重模糊，无弹性放大（较吃性能）',
  ),

  /// Folia 歌词舞台（issue #50）：WebView 嵌入开源 Folia 渲染器，
  /// Android 非车机生效，19 种样式见 [FoliaStageStyle]。
  folia(
    storageValue: 'folia',
    label: 'Folia',
    description: '开源 Folia 原版歌词引擎：光束、花火、雾笺、町景等 19 种整页样式（Android 非车机）',
  );

  const LyricMotionStyle({
    required this.storageValue,
    required this.label,
    required this.description,
  });

  /// 持久化值：与 enum 名称解耦，改名不破坏老用户的设置。
  final String storageValue;
  final String label;
  final String description;

  /// 读盘容错：未知/损坏值一律回退默认样式，不阻断启动。
  static LyricMotionStyle fromStorageValue(String? value) {
    for (final style in values) {
      if (style.storageValue == value) return style;
    }
    return LyricMotionStyle.standard;
  }
}
