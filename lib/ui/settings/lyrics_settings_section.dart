import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../controllers/player_logic.dart';
import '../form_factor.dart';
import '../pages/desktop_lyrics_settings_page.dart';
import '../pages/status_bar_lyrics_settings_page.dart';
import '../player/lyric_offset_sheet.dart';
import '../widgets/lyric_style_sheet.dart';
import '../widgets/toast.dart';
import 'settings_widgets.dart';

/// 「歌词设置」二级页的内容分节（issue #51）。
///
/// 歌词相关入口原先散落在「播放设置 → 歌词与设备」与「外观与个性化」，
/// 现统一收口到设置一级入口「歌词设置」下的独立页面，按两组展示：
/// - 「歌词页」：歌词动效 / 歌词样式（非桌面）/ 歌词页切歌键（条件显示）；
/// - 「设备与同步」：全局歌词偏移 / 桌面歌词 / 车载蓝牙歌词 / 状态栏歌词。
///
/// 分组内条目仍按平台形态与开关前置条件动态显隐，空分组不渲染。
class LyricsSettingsSection extends StatelessWidget {
  const LyricsSettingsSection({
    super.key,
    required this.player,
    required this.showLyricPageSkipButtons,
    this.onSelectLyricMotionStyle,
    this.onSelectLyricStyle,
  });

  final PlayerController player;

  /// 是否展示「歌词页切歌键」开关：仅手机/平板形态需要（移动端歌词页
  /// 底栏才有切歌键）；PC 与车机隐藏，避免「看得到但无效」。
  final bool showLyricPageSkipButtons;

  /// 打开「歌词动效」选择弹层（移动端歌词页与 PC 播放页共用）。
  ///
  /// 可选：仅测试里直接构造本分节时允许缺省（该行不可点）。
  final VoidCallback? onSelectLyricMotionStyle;

  /// 打开「歌词样式」弹层（字重 / 对齐 / 行距，issue #42）。
  ///
  /// 同样允许缺省：缺省时该行不可点，不影响其余分节。桌面形态整行隐藏
  /// （PC 分栏歌词走 DesktopLyricList，不消费 LyricAppearance）。
  final VoidCallback? onSelectLyricStyle;

  @override
  Widget build(BuildContext context) {
    // ---- 歌词页 ----
    final pageTiles = <Widget>[];
    void addPage(Widget tile) {
      if (pageTiles.isNotEmpty) pageTiles.add(const SettingsDivider());
      pageTiles.add(tile);
    }

    addPage(
      SettingsTile(
        icon: Icons.animation_rounded,
        iconColor: const Color(0xFF00897B),
        title: '歌词动效',
        subtitle:
            '${player.lyricMotionStyle.label} · '
            '${player.lyricMotionStyle.description}',
        onTap: onSelectLyricMotionStyle,
      ),
    );
    // 歌词样式（issue #42 / #51）：车机用户反馈字重/行距/对齐都改不了；
    // 与歌词动效并列，标准 / 景深 / 灵动三种动效样式均生效。
    //
    // 仅非桌面形态提供：PC 分栏歌词走 DesktopLyricList，不消费
    // LyricAppearance，桌面显示会变成「看得到但无效」。
    if (!isDesktopFormFactor) {
      addPage(
        SettingsTile(
          icon: Icons.format_align_left_rounded,
          iconColor: const Color(0xFF00897B),
          title: '歌词样式',
          subtitle: lyricAppearanceSummary(player.lyricAppearance),
          onTap: onSelectLyricStyle,
        ),
      );
    }
    if (showLyricPageSkipButtons) {
      addPage(
        SettingsSwitchTile(
          icon: Icons.skip_next_rounded,
          iconColor: const Color(0xFF5C6BC0),
          title: '歌词页切歌键',
          subtitle: '在歌词页底部显示上一首/下一首按钮，无需滑回封面页',
          value: player.lyricPageSkipButtonsEnabled,
          onChanged: player.setLyricPageSkipButtonsEnabled,
        ),
      );
    }

    // ---- 设备与同步 ----
    final deviceTiles = <Widget>[];
    void addDevice(Widget tile) {
      if (deviceTiles.isNotEmpty) deviceTiles.add(const SettingsDivider());
      deviceTiles.add(tile);
    }

    final globalLyricOffset = player.globalLyricOffset;
    addDevice(
      SettingsTile(
        icon: Icons.timer_rounded,
        iconColor: const Color(0xFF00897B),
        title: '全局歌词偏移',
        subtitle: globalLyricOffset == Duration.zero
            ? '所有歌曲生效 · 无偏移'
            : '所有歌曲生效 · '
                  '${PlayerLyricOffsetLogic.describe(globalLyricOffset)}',
        onTap: () => showGlobalLyricOffsetSheet(context, player: player),
      ),
    );
    if (player.isDesktopLyricsSupported) {
      addDevice(
        SettingsSwitchTile(
          icon: Icons.lyrics_rounded,
          iconColor: const Color(0xFF00B0FF),
          title: '桌面歌词',
          subtitle: '在其他应用上方显示歌词悬浮窗',
          value: player.desktopLyricsEnabled,
          onChanged: (value) async {
            await player.setDesktopLyricsEnabled(value);
            if (!player.desktopLyricsEnabled && value) {
              Toast.error('需要悬浮窗权限才能使用桌面歌词');
            }
          },
        ),
      );
      if (player.desktopLyricsEnabled) {
        addDevice(
          SettingsTile(
            icon: Icons.tune_rounded,
            iconColor: const Color(0xFF651FFF),
            title: '桌面歌词设置',
            subtitle: '透明度、颜色、锁定位置等',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DesktopLyricsSettingsPage(player: player),
              ),
            ),
          ),
        );
      }
    }
    if (player.isBluetoothLyricsSupported) {
      addDevice(
        SettingsSwitchTile(
          icon: Icons.bluetooth_rounded,
          iconColor: const Color(0xFF2979FF),
          title: '车载蓝牙歌词',
          subtitle: '通过系统广播将歌词同步到车机/第三方歌词 App',
          value: player.bluetoothLyricsEnabled,
          onChanged: player.setBluetoothLyricsEnabled,
        ),
      );
      // 手环/AVRCP 标题同步是车载蓝牙歌词的下级能力：只有车机
      // 广播开启时才可见（关闭后隐藏，避免「看得到但无效」），
      // 默认开启（上游 3.3.0 后续改 true：普通车机多只读 AVRCP 标题）。
      if (player.bluetoothLyricsEnabled) {
        addDevice(
          SettingsSwitchTile(
            icon: Icons.watch_rounded,
            iconColor: const Color(0xFF2979FF),
            title: '手环 / AVRCP 歌词同步',
            subtitle: '将实时歌词同步为媒体标题，供手环、手表与车机仪表盘显示',
            value: player.bluetoothLyricsTitleSyncEnabled,
            onChanged: player.setBluetoothLyricsTitleSyncEnabled,
          ),
        );
      }
    }
    // 状态栏悬浮歌词（issue #45）：Android 专属，独立于桌面歌词。
    if (!isDesktopFormFactor &&
        defaultTargetPlatform == TargetPlatform.android) {
      addDevice(
        SettingsTile(
          icon: Icons.vertical_align_top_rounded,
          iconColor: const Color(0xFF00897B),
          title: '状态栏歌词',
          subtitle: player.statusBarLyricsSettings.enabled
              ? '已开启 · 贴顶悬浮显示'
              : '在屏幕顶部悬浮显示歌词',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => StatusBarLyricsSettingsPage(player: player),
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pageTiles.isNotEmpty) _group('歌词页', pageTiles),
        if (deviceTiles.isNotEmpty) _group('设备与同步', deviceTiles),
      ],
    );
  }

  Widget _group(String title, List<Widget> children) {
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(title: title),
        const SizedBox(height: 8),
        SettingsCard(children: children),
        const SizedBox(height: 20),
      ],
    );
  }
}
