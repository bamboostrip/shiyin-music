/// 车机播放页版式（issue #42 第三条：照 md3Music 的全屏样式）。
///
/// 车机横屏原本只有「分栏」一套版式（左封面右歌词）。issue 里作者贴的是
/// md3Music 的沉浸样式：封面大图 + 歌名歌手压在封面下 + 歌词独占右侧 +
/// 底部一整条进度/控制，顶栏只剩返回、音质与更多。两套版式并存，用户可切。
enum CarPlayerLayout {
  /// 沉浸（md3Music 风）：默认。
  immersive(
    storageValue: 'immersive',
    label: '沉浸',
    description: '大封面 + 全屏歌词，顶栏极简（md3Music 风）',
  ),

  /// 分栏（改动前的车机版式）。
  split(
    storageValue: 'split',
    label: '分栏',
    description: '左封面右歌词，歌名压在歌词上方',
  );

  const CarPlayerLayout({
    required this.storageValue,
    required this.label,
    required this.description,
  });

  /// 持久化值：与 enum 名称解耦，改名不破坏老用户的设置。
  final String storageValue;
  final String label;
  final String description;

  /// 读盘容错：未知/损坏值回落沉浸版式（新默认），不阻断启动。
  static CarPlayerLayout fromStorageValue(String? value) {
    for (final layout in values) {
      if (layout.storageValue == value) return layout;
    }
    return CarPlayerLayout.immersive;
  }
}

/// 当前这次播放页渲染是否走车机沉浸版式。
///
/// 三条同时成立才沉浸：
/// - 非桌面形态（PC 播放页有自己的底栏与分栏版式，不掺和）；
/// - 车机模式开着（横屏手机/平板不开车机模式时仍走原全屏播放页）；
/// - 用户选的是 [CarPlayerLayout.immersive]。
///
/// 抽成纯函数是为了单测：真正的选择点在 `PlayerPage` 的 build 里，
/// 那里铺一套 fake 成本太高。
bool useImmersiveCarPlayerLayout({
  required bool isDesktopFormFactor,
  required bool carModeEnabled,
  required CarPlayerLayout layout,
}) {
  return !isDesktopFormFactor &&
      carModeEnabled &&
      layout == CarPlayerLayout.immersive;
}

