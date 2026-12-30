import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../services/cloud_history_cache.dart';
import '../../services/music_api.dart';
import '../../services/playback_report_service.dart';
import '../form_factor.dart';
import '../pages/audio_interruption_settings_page.dart';
import '../pages/cloud_history_page.dart';
import '../pages/playback_history_page.dart';
import '../pages/playback_stats_page.dart';
import '../widgets/audio_effects_sheet.dart';
import 'notification_buttons_settings.dart';
import 'settings_widgets.dart';
import 'startup_play_picker.dart';

/// 设置页「播放」二级页的内容分节。
///
/// 主设置页只保留「播放设置」入口；进入本页后按「音质与音效 / 播放行为 /
/// 后台与网络 / 内容与数据」分组，避免原来一个 15 项长卡片混在一起。
/// 分组内条目仍按平台形态与开关前置条件动态显隐，空分组不渲染。
/// 歌词相关入口已统一迁至设置一级菜单「歌词设置」（issue #51）。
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
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final VoidCallback onSelectDefaultAudioQuality;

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
      const SettingsDivider(),
      SettingsSwitchTile(
        icon: Icons.network_check_rounded,
        iconColor: const Color(0xFF3F51B5),
        title: '按网络自动降档',
        subtitle: '移动网络或蓝牙输出时，无损自动降到 320K',
        value: player.adaptiveQualityEnabled,
        onChanged: player.setAdaptiveQualityEnabled,
      ),
      const SettingsDivider(),
      SettingsSwitchTile(
        icon: Icons.bluetooth_rounded,
        iconColor: const Color(0xFF3F51B5),
        title: '蓝牙也播放无损',
        subtitle: '关闭时蓝牙耳机最高 320K（A2DP 链路本身有损，收益有限）',
        value: player.allowLosslessOnBluetooth,
        onChanged: player.setAllowLosslessOnBluetooth,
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
      const SettingsDivider(),
      SettingsTile(
        icon: Icons.cloud_outlined,
        title: '云端播放记录',
        subtitle: '按时间回顾账号云端听歌足迹',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CloudHistoryPage(
              api: api,
              auth: auth,
              player: player,
              cache: CloudHistoryCache.shared,
            ),
          ),
        ),
      ),
      const SettingsDivider(),
      ListenableBuilder(
        listenable: PlaybackReportService.instance,
        builder: (context, _) {
          final enabled = PlaybackReportService.instance.enabled;
          return SettingsSwitchTile(
            icon: Icons.cloud_sync_outlined,
            title: '同步播放记录',
            subtitle: enabled
                ? '播放时会向酷狗云端同步记录（需登录）'
                : '默认关闭；开启后播放会上报云端（需登录）',
            value: enabled,
            onChanged: (value) {
              unawaited(PlaybackReportService.instance.setEnabled(value));
            },
          );
        },
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _group('音质与音效', qualityTiles),
        _group('播放行为', behaviorTiles),
        if (backgroundTiles.isNotEmpty) _group('后台与网络', backgroundTiles),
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
