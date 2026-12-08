/// 启动打开页面（issue #45）：冷启动后 AppShell / DesktopShell 的首个分区。
///
/// 与「启动播放内容」（[StartupPlaySelection]）是两件独立的事：这里只决定
/// 界面先落在哪一页，不影响是否自动起播。
enum StartupPage {
  recommended('recommend', '推荐', '首页推荐内容'),
  mine('mine', '我的', '我的音乐、歌单与云盘'),
  rank('rank', '排行榜', '各类榜单'),
  radio('radio', '电台', '电台与播客');

  const StartupPage(this.storageValue, this.label, this.description);

  /// SharedPreferences 里持久化的稳定值（枚举名改动不影响存量数据）。
  final String storageValue;

  /// 设置页展示的名称。
  final String label;

  /// 设置页展示的一句话说明。
  final String description;

  /// 移动端 / 车机 shell 索引（0=我的，1=推荐，2=排行榜，3=电台）。
  int get shellIndex => switch (this) {
        StartupPage.mine => 0,
        StartupPage.recommended => 1,
        StartupPage.rank => 2,
        StartupPage.radio => 3,
      };

  /// 桌面骨架的首页子 tab（0=推荐，1=排行榜，2=电台）。
  ///
  /// 「我的」在桌面打开的是 library 分区，不消费该值。
  int get desktopHomeTab => switch (this) {
        StartupPage.rank => 1,
        StartupPage.radio => 2,
        _ => 0,
      };

  /// 解析持久化值；缺失、非法或旧版本残留一律回落 [recommended]，
  /// 保持升级前「默认打开推荐」的行为。
  static StartupPage fromStorageValue(String? value) => values.firstWhere(
        (page) => page.storageValue == value,
        orElse: () => StartupPage.recommended,
      );
}
