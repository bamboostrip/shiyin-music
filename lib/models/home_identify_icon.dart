/// 首页顶栏「听歌识曲」入口的图标样式（issue #43）。
///
/// 默认波形图标，与搜索页 / 桌面顶栏统一；喜欢原先品牌线稿 Logo 的
/// 用户可以切回。
enum HomeIdentifyIconStyle {
  waveform('waveform', '波形图标', '与搜索页、桌面顶栏一致'),
  brandLogo('brand_logo', '品牌 Logo', '时音线稿标志');

  const HomeIdentifyIconStyle(this.storageValue, this.label, this.description);

  final String storageValue;
  final String label;
  final String description;

  static HomeIdentifyIconStyle fromStorageValue(String? raw) {
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return HomeIdentifyIconStyle.waveform;
  }
}
