import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../form_factor.dart';
import '../pages/audio_interruption_settings_page.dart';
import '../pages/desktop_lyrics_settings_page.dart';
import '../pages/playback_history_page.dart';
import '../pages/playback_stats_page.dart';
import '../pages/status_bar_lyrics_settings_page.dart';
import '../player/folia_lyrics_availability.dart';
import '../widgets/audio_effects_sheet.dart';
import '../widgets/toast.dart';
import 'notification_buttons_settings.dart';
import 'settings_widgets.dart';
import 'startup_play_picker.dart';

/// 「歌词样式」瓦片副标题：字重 · 对齐 · 行距（issue #42）。
///
/// 抽成纯函数便于单测（本分节构建一次要拉十几个控制器字段，单测成本过高）。
String lyricAppearanceSummary(LyricAppearance appearance) =>
    '${appearance.fontWeight.label} · '
    '${appearance.alignment.label} · '
    '行距${appearance.lineSpacing.label}';

/// 设置页「播放」二级页的内容分节。
///
/// 主设置页只保留「播放设置」入口；进入本页后按「音质与音效 / 播放行为 /
/// 后台与网络 / 歌词与设备 / 内容与数据」分组，避免原来一个 15 项长卡片混在
/// 一起。分组内条目仍按平台形态与开关前置条件动态显隐，空分组不渲染。
///
/// [onSelectDefaultAudioQuality] 由页面注入（默认音质选择弹窗保留在
/// `PlaybackSettingsPage`）。
class PlaybackSettingsSection extends StatelessWidget {
  const PlaybackSettingsSection({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.onSelectDefaultAudioQuality,
    this.onSelectLyricMotionStyle,
    this.onSelectLyricStyle,
    required this.showLyricPageSkipButtons,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final VoidCallback onSelectDefaultAudioQuality;

  /// 打开「歌词动效」选择弹层（移动端歌词页与 PC 播放页共用）。
  ///
  /// 可选：仅测试里直接构造本分节时允许缺省（该行不可点）。
  final VoidCallback? onSelectLyricMotionStyle;

  /// 打开「歌词样式」弹层（字重 / 对齐 / 行距，issue #42）。
  ///
  /// 同样允许缺省：缺省时该行不可点，不影响其余分节。桌面形态整行隐藏
  /// （PC 分栏歌词走 DesktopLyricList，不消费 LyricAppearance）。
  final VoidCallback? onSelectLyricStyle;

  /// 是否展示「歌词页切歌键」开关：仅手机/平板形态需要（移动端歌词页
  /// 底栏才有切歌键）；PC 与车机隐藏，避免「看得到但无效」。
  final bool showLyricPageSkipButtons;

  String _audioInterruptionSummary(PlayerController player) {
    final parts = <String>[];
    if (!player.audioInterruptionEnabled) parts.add('已阻止打断');
    if (player.autoResumeAfterInterruption) parts.add('自动恢复');
    if (player.autoPauseOnDeviceDisconnect) parts.add('断开即停');
    return parts.isEmpty ? '未开启' : parts.join(' · ');
  }

  /// 当前环境是否会往通知栏注入自定义按钮。与 MusicAudioHandler 的判定同
  /// 口径（Android + 非车机）；按 `defaultTargetPlatform` 判断而非 `Platform`
  /// 是为了让 widget 测试能在桌面宿主上覆盖到这条分支。
  bool get _hasNotificationButtons =>
      !isDesktopFormFactor &&
      defaultTargetPlatform == TargetPlatform.android &&
      !ThemeController.instance.carModeEnabled &&
      !ThemeController.instance.isAutomotiveDevice;

  /// 语音点歌设置是否可见：MEDIA_PLAY_FROM_SEARCH 的 intent-filter 与
  /// `shiyin_music/voice_search` 通道都只有 Android 有实现，其余平台显示出来
  /// 也是「看得到但无效」。与 [_hasNotificationButtons] 同口径按平台判。
  bool get _showsVoiceSearch =>
      !isDesktopFormFactor && defaultTargetPlatform == TargetPlatform.android;

  String _voiceSearchModeLabel(String mode) =>
      mode == 'first' ? '仅播首曲（插入当前队列）' : '全部结果（替换播放队列）';

  /// 语音点歌策略二选一。用 SimpleDialog 而不是 RadioListTile：只有两个
  /// 互斥选项，点一下就走，不用再点确定。
  Future<void> _selectVoiceSearchMode(
    BuildContext context,
    PlayerController player,
  ) async {
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        SimpleDialogOption option(String value) {
          final active = player.voiceSearchMode == value;
          return SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(value),
            child: Row(
              children: [
                Icon(
                  active ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 20,
                  color: active
                      ? Theme.of(dialogContext).colorScheme.primary
                      : Theme.of(dialogContext).colorScheme.outline,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(_voiceSearchModeLabel(value))),
              ],
            ),
          );
        }

        return SimpleDialog(
          title: const Text('语音点歌'),
          children: [option('all'), option('first')],
        );
      },
    );
    if (selected != null) {
      await player.setVoiceSearchMode(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    // ---- 音质与音效 ----
    final qualityTiles = <Widget>[
      SettingsTile(
        icon: Icons.high_quality_rounded,
        iconColor: const Color(0xFF7E57C2),
        title: '默认音质',
        subtitle: player.audioQuality.label,
        onTap: onSelectDefaultAudioQuality,
      ),
      const SettingsDivider(),
      SettingsSwitchTile(
        icon: Icons.auto_awesome_rounded,
        iconColor: const Color(0xFF3F51B5),
        title: '智能音质',
        subtitle: '播放失败时自动降级音质重试',
        value: player.smartQualityEnabled,
        onChanged: player.setSmartQualityEnabled,
      ),
    ];
    if (player.isAudioEffectsSupported) {
      qualityTiles.add(const SettingsDivider());
      qualityTiles.add(
        SettingsTile(
          icon: Icons.graphic_eq_rounded,
          iconColor: const Color(0xFF8E24AA),
          title: '音效',
          subtitle: player.audioEffectsLabel,
          onTap: () => showAudioEffectsSheet(context: context, player: player),
        ),
      );
    }
    qualityTiles.add(const SettingsDivider());
    qualityTiles.add(
      SettingsSwitchTile(
        icon: Icons.volume_up_rounded,
        iconColor: const Color(0xFF43A047),
        title: '响度均衡',
        // 平台差异如实标注：macOS 无分析通道（Rust 引擎未接入，
        // 见 form_factor.dart 清单）。Windows 迁移 mpv 后端后放大/
        // 衰减能力与 Linux 一致，不再需要差异化文案。
        // 移动端无需显示桌面平台专属限制提示。
        subtitle: !isDesktopFormFactor
            ? '基于 EBU R128 LUFS 标准化，降低各首歌曲音量差异'
            : switch (defaultTargetPlatform) {
                TargetPlatform.macOS => 'macOS 暂不支持响度分析',
                _ => '基于 EBU R128 LUFS 标准化，降低各首歌曲音量差异',
              },
        value: player.loudnessEnabled,
        onChanged: player.setLoudnessEnabled,
      ),
    );

    // ---- 播放行为 ----
    final behaviorTiles = <Widget>[
      // issue #6-3：默认关 = 搜索点单曲只插入当前队列（不摧毁正在听的
      // 歌单）；打开 = 旧行为（用搜索结果整体替换播放队列）。
      SettingsSwitchTile(
        icon: Icons.queue_music_rounded,
        iconColor: const Color(0xFF5E35B1),
        title: '搜索点歌替换播放队列',
        subtitle: player.searchPlayReplaceQueue
            ? '点搜索结果会以整个搜索列表作为播放队列'
            : '点搜索结果只把该曲插入当前队列，不打乱正在播放的歌单',
        value: player.searchPlayReplaceQueue,
        onChanged: player.setSearchPlayReplaceQueue,
      ),
      // 语音点歌（系统助手/车机语音说「播放稻香」）：与上面的搜索点歌同属
      // 播放行为，但只在 Android 有原生入口，故跟平台门控。
      if (_showsVoiceSearch) ...[
        const SettingsDivider(),
        SettingsTile(
          icon: Icons.mic_rounded,
          iconColor: const Color(0xFF3949AB),
          title: '语音点歌',
          subtitle: _voiceSearchModeLabel(player.voiceSearchMode),
          onTap: () => _selectVoiceSearchMode(context, player),
        ),
      ],
      const SettingsDivider(),
      SettingsSwitchTile(
        icon: Icons.power_settings_new_rounded,
        iconColor: const Color(0xFF00897B),
        title: '启动时自动播放',
        subtitle: '打开应用时自动播放',
        value: player.autoPlayOnStartupEnabled,
        onChanged: player.setAutoPlayOnStartupEnabled,
      ),
      // 来源选择只在开关打开时出现（issue #43）：关着时调来源没有意义。
      if (player.autoPlayOnStartupEnabled) ...[
        const SettingsDivider(),
        SettingsTile(
          icon: Icons.playlist_play_rounded,
          iconColor: const Color(0xFF00897B),
          title: '启动播放内容',
          subtitle: player.startupPlaySelection.summary,
          onTap: () => showStartupPlayPicker(
            context,
            player: player,
            auth: auth,
            api: api,
          ),
        ),
      ],
    ];
    if (!isDesktopFormFactor) {
      behaviorTiles.add(const SettingsDivider());
      behaviorTiles.add(
        SettingsSwitchTile(
          icon: Icons.bluetooth_audio_rounded,
          iconColor: const Color(0xFF00ACC1),
          title: '连接新音频设备自动播放',
          subtitle: '连接蓝牙或耳机时自动恢复播放',
          value: player.autoPlayOnDeviceConnected,
          onChanged: player.setAutoPlayOnDeviceConnected,
        ),
      );
      behaviorTiles.add(const SettingsDivider());
      // 可见性只跟形态走（与「后台打断机制」同口径），不叠
      // defaultTargetPlatform 判断：Windows 上用
      // `--dart-define=FORCE_MOBILE=true` 预览移动端布局时，
      // isDesktopFormFactor 被强制为 false 而宿主平台仍是 windows，
      // 叠加平台判断会让这个开关在移动端预览里凭空消失。
      behaviorTiles.add(
        SettingsSwitchTile(
          icon: Icons.stay_current_portrait_rounded,
          iconColor: const Color(0xFF00ACC1),
          title: '播放页保持屏幕常亮',
          subtitle: '仅在播放中常亮；暂停或停止后交回系统自动休眠',
          value: player.keepScreenOnEnabled,
          onChanged: player.setKeepScreenOnEnabled,
        ),
      );
      if (showLyricPageSkipButtons) {
        // 歌词页切歌键：仅手机/平板形态提供；PC 与车机没有移动端
        // 歌词页底栏（车机横屏走分栏布局），隐藏以免无效开关。
        behaviorTiles.add(const SettingsDivider());
        behaviorTiles.add(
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
    }

    // ---- 后台与网络（移动端/车机专属）----
    final backgroundTiles = <Widget>[];
    if (!isDesktopFormFactor) {
      backgroundTiles.add(
        SettingsTile(
          icon: Icons.block_rounded,
          iconColor: const Color(0xFFFF7043),
          title: '后台打断机制',
          subtitle: _audioInterruptionSummary(player),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => AudioInterruptionSettingsPage(player: player),
            ),
          ),
        ),
      );
      backgroundTiles.add(const SettingsDivider());
      // 移动端/车机专属：桌面无蜂窝网络，显示纯属摆设。
      backgroundTiles.add(
        SettingsSwitchTile(
          icon: Icons.wifi_rounded,
          iconColor: const Color(0xFF0288D1),
          title: '移动数据下后台缓存',
          subtitle: player.allowCellularPrecache
              ? '蜂窝网络也会预缓存下一首'
              : '默认仅 WiFi 下预缓存，省流量',
          value: player.allowCellularPrecache,
          onChanged: player.setAllowCellularPrecache,
        ),
      );
      backgroundTiles.add(const SettingsDivider());
      backgroundTiles.add(
        SettingsSwitchTile(
          icon: Icons.timelapse_rounded,
          iconColor: const Color(0xFF7CB342),
          title: '增加听歌时长',
          subtitle: '每播放 30 分钟自动同步一次',
          value: player.addListeningTimeEnabled,
          onChanged: player.setAddListeningTimeEnabled,
        ),
      );
      // 通知栏按钮：只有 Android 且非车机才有自定义按钮（车机通知渠道
      // 静默、自定义按钮整体不注入，见 main.dart 的 MusicAudioHandler
      // 构造），其余平台隐藏以免「看得到但无效」。
      if (_hasNotificationButtons) {
        backgroundTiles.add(const SettingsDivider());
        backgroundTiles.add(const NotificationButtonsSettings());
      }
    }

    // ---- 歌词与设备 ----
    // 歌词动效不依赖桌面歌词开关，移动端/PC 播放页都有，恒显示。
    final motionStyle = effectiveLyricMotionStyle(player.lyricMotionStyle);
    final lyricTiles = <Widget>[
      SettingsTile(
        icon: Icons.animation_rounded,
        iconColor: const Color(0xFF00897B),
        title: '歌词动效',
        subtitle:
            '${motionStyle.label} · '
            '${motionStyle.description}',
        onTap: onSelectLyricMotionStyle,
      ),
      // 歌词样式（issue #42）：车机用户反馈字重/行距/对齐都改不了。
      // 与「歌词动效」并列放在最前，两者都是播放页歌词的观感设置。
      //
      // 仅非桌面形态提供：PC 分栏歌词走 DesktopLyricList，不消费
      // LyricAppearance，桌面显示会变成「看得到但无效」。
      if (!isDesktopFormFactor) ...[
        const SettingsDivider(),
        SettingsTile(
          icon: Icons.format_align_left_rounded,
          iconColor: const Color(0xFF00897B),
          title: '歌词样式',
          subtitle: lyricAppearanceSummary(player.lyricAppearance),
          onTap: onSelectLyricStyle,
        ),
      ],
    ];
    if (player.isDesktopLyricsSupported) {
      if (lyricTiles.isNotEmpty) lyricTiles.add(const SettingsDivider());
      lyricTiles.add(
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
        lyricTiles.add(const SettingsDivider());
        lyricTiles.add(
          SettingsTile(
            icon: Icons.tune_rounded,
            iconColor: const Color(0xFF651FFF),
            title: '歌词设置',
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
      if (lyricTiles.isNotEmpty) lyricTiles.add(const SettingsDivider());
      lyricTiles.add(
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
      // 默认关闭——覆盖 title 会让锁屏/车机的歌名变成歌词行。
      if (player.bluetoothLyricsEnabled) {
        lyricTiles.add(const SettingsDivider());
        lyricTiles.add(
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
      if (lyricTiles.isNotEmpty) lyricTiles.add(const SettingsDivider());
      lyricTiles.add(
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

    // ---- 内容与数据 ----
    final dataTiles = <Widget>[
      // 已下架/无版权歌曲：默认隐藏（保持现状，仅提示数量）；打开后
      // 按原始顺序置灰显示、不可播放，方便用户按名单找替代版本。
      SettingsSwitchTile(
        icon: Icons.visibility_off_rounded,
        iconColor: const Color(0xFF607D8B),
        title: '显示已下架/无版权歌曲',
        subtitle: player.showUnavailableSongs
            ? '在歌单与专辑中置灰显示，点击不会播放'
            : '不显示这些歌曲，仅在列表上方提示数量',
        value: player.showUnavailableSongs,
        onChanged: player.setShowUnavailableSongs,
      ),
      const SettingsDivider(),
      SettingsTile(
        icon: Icons.bar_chart_rounded,
        iconColor: const Color(0xFFD81B60),
        title: '播放统计',
        subtitle: '听歌时长、最常听歌手等',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PlaybackStatsPage(player: player)),
        ),
      ),
      const SettingsDivider(),
      SettingsTile(
        icon: Icons.history_rounded,
        iconColor: const Color(0xFF0288D1),
        title: '播放历史',
        subtitle: '最近播放的歌曲',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                PlaybackHistoryPage(api: api, auth: auth, player: player),
          ),
        ),
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _group('音质与音效', qualityTiles),
        _group('播放行为', behaviorTiles),
        if (backgroundTiles.isNotEmpty) _group('后台与网络', backgroundTiles),
        if (lyricTiles.isNotEmpty) _group('歌词与设备', lyricTiles),
        _group('内容与数据', dataTiles),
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
