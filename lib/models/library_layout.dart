/// 「我的」页布局：
///
/// - [concept]：概念版分组。云盘、听歌时光机与歌单区一样做成可折叠分组；
///   顶部快捷区只保留收藏、最近、本地、已下载。
/// - [cards]：顶部卡片。云盘、听歌时光机并入顶部两列快捷卡片网格。
enum LibraryLayout {
  concept('concept', '概念版分组', '云盘与听歌时光机放在歌单分组区域，可折叠展开'),
  cards('cards', '顶部卡片', '云盘与听歌时光机并入顶部快捷卡片网格');

  const LibraryLayout(this.storageValue, this.label, this.description);

  /// SharedPreferences 里持久化的稳定值（枚举名改动不影响存量数据）。
  final String storageValue;

  /// 设置页展示的名称。
  final String label;

  /// 设置页展示的一句话说明。
  final String description;

  /// 解析持久化值；缺失或非法时返回 null，由调用方决定回落策略。
  static LibraryLayout? tryParse(String? value) {
    for (final layout in values) {
      if (layout.storageValue == value) return layout;
    }
    return null;
  }
}
