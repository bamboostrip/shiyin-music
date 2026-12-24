import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_lyric/flutter_lyric.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/player_logic.dart';
import '../../models/music_models.dart';
import '../../services/lyric_converter.dart';
import '../form_factor.dart';
import '../desktop/desktop_player_bar.dart' hide formatDuration;
import '../pages/desktop_lyrics_settings_page.dart';
import '../pages/song_detail_page.dart';
import '../widgets/artwork.dart';
import '../widgets/audio_effects_sheet.dart';
import '../widgets/desktop_anchored_menu.dart';
import '../widgets/marquee_text.dart';
import '../widgets/playback_speed_sheet.dart';
import '../widgets/sleep_timer_sheet.dart';
import '../widgets/song_action_sheets.dart';
import '../widgets/toast.dart';
import 'apple_lyrics_adapter.dart';
import 'desktop_lyric_list.dart';
import 'lyric_display_mode.dart';
import 'lyric_offset_sheet.dart';
import 'lyric_seek_pointer_button.dart';
import 'lyric_toggle_controller.dart';
import 'player_controls.dart';
import 'square_cover_art.dart';
import 'song_info_sheet.dart';

/// PC / 车机分栏播放页主体。
///
/// 译/音显示开关状态挂在这里：封面左下的切换按钮（[LandscapeLyricToggleColumn]）
/// 与右侧歌词面板分属两棵子树，由本组件统一持有并持久化
/// （与移动端歌词页共用 [kLyricShowTranslationPrefKey] / [kLyricShowRomanizationPrefKey]）。
class LandscapePlayerContent extends StatefulWidget {
  const LandscapePlayerContent({
    super.key,
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.onQueue,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final VoidCallback onQueue;

  @override
  State<LandscapePlayerContent> createState() => _LandscapePlayerContentState();
}

class _LandscapePlayerContentState extends State<LandscapePlayerContent> {
  /// 译/音开关（与车机沉浸版式共用同一份持久化设置）。
  final _toggles = LyricToggleController();

  @override
  void initState() {
    super.initState();
    unawaited(_toggles.load());
  }

  @override
  void dispose() {
    _toggles.dispose();
    super.dispose();
  }

  /// 打开「歌词进度」锚定面板（封面开关列的 `调` 按钮 / 歌词列表右键）。
  void _openLyricOffsetMenu(Offset anchor) {
    unawaited(
      showLyricOffsetMenu(context, player: widget.player, anchor: anchor),
    );
  }

  @override
  Widget build(BuildContext context) {
    // PC（QQ 音乐 PC 正在播放页式）：页面最底是那条与主界面同源的常驻播放栏
    // （封面/歌名/操作 + 控制/进度 + 音质/音效/桌面词/队列），最左「收起」返回。
    // 车机横屏没有鼠标语义，保持原「右栏内进度+控制」，不套这层。
    final useBottomBar = isDesktopFormFactor;
    final lyrics = widget.player.lyrics;
    final hasTranslation = lyrics.any((l) => l.translation?.isNotEmpty == true);
    final hasRomanization = lyrics.any(
      (l) => l.romanization?.isNotEmpty == true,
    );
    return AnimatedBuilder(
      animation: _toggles,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 350;
          // 车机/移动形态是方形封面（可等比放大），左栏放宽才有收益；
          // 桌面是硬限 330dp 的旋转唱片，放宽左栏不会让封面变大，只会白窄
          // 歌词区，所以桌面保持改动前的 9:12（issue #42 复核）。
          final splitArtworkFlex = isDesktopFormFactor ? 9 : 10;
          final splitPanelFlex = isDesktopFormFactor ? 12 : 11;
          final content = Column(
            children: [
              LandscapeHeader(
                player: widget.player,
                auth: widget.auth,
                song: widget.song,
                onClose: widget.onClose,
                compact: compact,
                // 车机形态下封面不再挂 译/音 按钮列（issue #42），开关下沉到
                // 右上「更多」菜单：这里把状态与回调透传过去。
                showTranslation: _toggles.showTranslation,
                showRomanization: _toggles.showRomanization,
                hasTranslation: hasTranslation,
                hasRomanization: hasRomanization,
                onToggleTranslation: _toggles.setShowTranslation,
                onToggleRomanization: _toggles.setShowRomanization,
              ),
              SizedBox(height: compact ? 2 : 10),
              Expanded(
                child: Row(
                  children: [
                    // 车机封面改方形后可等比放大到左栏极限（issue #42），
                    // 9:12 会让右栏白占宽度，非桌面形态收成 10:11。
                    Expanded(
                      flex: splitArtworkFlex,
                      child: LandscapeArtworkShowcase(
                        player: widget.player,
                        song: widget.song,
                        compact: compact,
                        showTranslation: _toggles.showTranslation,
                        showRomanization: _toggles.showRomanization,
                        hasTranslation: hasTranslation,
                        hasRomanization: hasRomanization,
                        onToggleTranslation: _toggles.setShowTranslation,
                        onToggleRomanization: _toggles.setShowRomanization,
                        onOpenLyricOffset: _openLyricOffsetMenu,
                      ),
                    ),
                    SizedBox(width: compact ? 14 : 24),
                    Expanded(
                      flex: splitPanelFlex,
                      child: LandscapeRightPanel(
                        player: widget.player,
                        auth: widget.auth,
                        song: widget.song,
                        onQueue: widget.onQueue,
                        compact: compact,
                        // 进度/控制已下沉到页面底部常驻播放栏时，右栏只留歌名 + 歌词，
                        // 歌词区域顺势吃满剩余高度。
                        showTransport: !useBottomBar,
                        showTranslation: _toggles.showTranslation,
                        showRomanization: _toggles.showRomanization,
                        onOpenLyricOffset: _openLyricOffsetMenu,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );

          if (!useBottomBar) {
            return Padding(
              // 车机横屏（issue #42「全屏样式」）：外留白收窄，封面/歌词尽量
              // 铺满屏幕；上下仍留一点安全余量给车机系统栏。
              padding: EdgeInsets.fromLTRB(
                compact ? 12 : 20,
                compact ? 2 : 6,
                compact ? 14 : 22,
                compact ? 8 : 12,
              ),
              child: content,
            );
          }

          return Column(
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    compact ? 14 : 24,
                    compact ? 4 : 10,
                    compact ? 16 : 30,
                    compact ? 8 : 16,
                  ),
                  child: content,
                ),
              ),
              // 播放页内复用常驻底栏：禁止再进一层播放页，最左加「收起」返回主界面。
              // 桌面端歌名可点进歌曲详情页：内嵌处拿不到内容区 Navigator，
              // 发请求走 shell（先退播放页、再推入内容区，侧栏保留）；
              // 车机保持不可点（详情页是桌面版式）。
              DesktopPlayerBar(
                player: widget.player,
                auth: widget.auth,
                overlayDark: true,
                openPlayerPageEnabled: false,
                onCollapse: widget.onClose,
                onOpenSongDetail: isDesktopFormFactor
                    ? (song, tab) =>
                          widget.player.openSongDetailRequest.value = (
                            song: song,
                            commentsTab: tab == SongDetailTab.comments,
                          )
                    : null,
              ),
            ],
          );
        },
      ),
    );
  }
}

class LandscapeHeader extends StatelessWidget {
  const LandscapeHeader({
    super.key,
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.compact,
    this.showTranslation = true,
    this.showRomanization = false,
    this.hasTranslation = false,
    this.hasRomanization = false,
    this.onToggleTranslation,
    this.onToggleRomanization,
    this.showTitle = true,
    this.showQualityPill = false,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final bool compact;

  /// 顶部是否显示歌名/歌手。沉浸版式传 false：歌名已经压在封面下方，
  /// 顶部再写一遍就是 issue #42 说的「左上角和歌词上方各有一份」。
  final bool showTitle;

  /// 右上角是否常驻音质胶囊（沉浸版式照 md3Music 放一枚，点开就能切音质）。
  final bool showQualityPill;

  /// 歌词翻译/音译的当前开关（车机形态下「更多」菜单里的两行据此显示状态）。
  final bool showTranslation;
  final bool showRomanization;

  /// 当前歌曲的歌词是否真有翻译/音译内容；没有就不渲染对应菜单行。
  final bool hasTranslation;
  final bool hasRomanization;

  /// 切换翻译/音译（与封面按钮列同一份持久化设置）。
  final ValueChanged<bool>? onToggleTranslation;
  final ValueChanged<bool>? onToggleRomanization;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      // issue #42：歌名/歌手原先 14/16dp，车机上远看偏小；抬到 17/21dp。
      //
      // 高度只给**下限**而不是固定值：系统字体放大（车机常开无障碍大字，
      // textScaler 可到 1.6~2.0）时两行文字会长过 58dp，固定高度就是
      // 黄黑溢出条纹（改动前固定 48dp 在 1.3 倍时就已溢出 4px）。这里让
      // 标题栏按内容长高，下面的封面/歌词区是 Expanded，会自动让位。
      constraints: BoxConstraints(minHeight: compact ? 44 : 58),
      child: Row(
        children: [
          LandscapeHeaderButton(
            tooltip: '返回',
            size: compact ? 38 : 44,
            iconSize: compact ? 30 : 34,
            onPressed: onClose,
            icon: Icons.keyboard_arrow_left_rounded,
          ),
          SizedBox(width: compact ? 10 : 16),
          Expanded(
            child: showTitle
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MarqueeText.text(
                        song.title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: Colors.white.withValues(alpha: .94),
                              fontSize: compact ? 17 : 21,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.2,
                            ),
                      ),
                      if (!compact)
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Text(
                            song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Colors.white.withValues(alpha: .72),
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
          if (showQualityPill) ...[
            PlayerAudioQualityPill(player: player, compact: true),
            SizedBox(width: compact ? 8 : 12),
          ],
          if (!isDesktopFormFactor)
            Builder(
              builder: (moreButtonContext) => LandscapeHeaderButton(
                tooltip: '更多',
                size: compact ? 38 : 44,
                iconSize: compact ? 22 : 24,
                onPressed: () => _showMoreSheet(moreButtonContext),
                icon: Icons.more_horiz_rounded,
              ),
            ),
        ],
      ),
    );
  }

  void _showMoreSheet(BuildContext context) {
    showSongActionSheet(
      context: context,
      song: song,
      // PC：锚定到"更多"按钮下方（context 已由调用点传入按钮级 context）。
      anchor: anchorBelow(context),
      actions: [
        SongSheetAction(
          icon: Icons.speed_rounded,
          title: '倍速播放',
          subtitle: player.playbackSpeedLabel,
          onTap: () => showPlaybackSpeedSheet(context: context, player: player),
        ),
        SongSheetAction(
          icon: Icons.high_quality_rounded,
          title: '音质：${player.audioQuality.label}',
          subtitle: audioQualityDetailSubtitle(player),
          onTap: () => showAudioQualityPicker(context, player),
        ),
        SongSheetAction(
          icon: Icons.auto_awesome_rounded,
          title: '试听高潮',
          subtitle: '播放歌曲高潮片段',
          onTap: () async {
            final ok = await player.playClimaxPreview();
            if (!ok) Toast.error('暂无高潮片段');
          },
        ),
        if (player.isAudioEffectsSupported)
          SongSheetAction(
            icon: Icons.graphic_eq_rounded,
            title: '音效',
            subtitle: player.audioEffectsLabel,
            onTap: () => showAudioEffectsSheet(
              context: context,
              player: player,
            ),
          ),
        if (song.source == SongSource.kugou)
          SongSheetAction(
            icon: Icons.playlist_add_rounded,
            title: '添加到歌单',
            onTap: () => showAddToPlaylistSheet(
              context: context,
              auth: auth,
              song: song,
            ),
          ),
        SongSheetAction(
          icon: Icons.bedtime_rounded,
          title: '定时播放',
          subtitle: player.isSleepTimerActive
              ? '剩余 ${formatSleepRemaining(player.sleepTimerRemaining)}'
              : player.isSleepFinishCurrentSong
              ? '播完歌曲后停止'
              : null,
          onTap: () => showSleepTimerSheet(context: context, player: player),
        ),
        // 歌曲信息：车机偶尔也要看（与移动端详情弹层入口对齐）。
        SongSheetAction(
          icon: Icons.info_outline_rounded,
          title: '歌曲信息',
          subtitle: '歌手 · 专辑 · 发行年份',
          onTap: () => showSongInfoSheet(
            context: context,
            player: player,
            auth: auth,
            song: song,
          ),
        ),
        // 译/音显示开关（issue #42）：原先挂在封面左下角，车机上两只小方块
        // 既挡封面又不好认；改为收进本菜单——有标题、有开关状态，点一下即切换。
        if (hasTranslation)
          SongSheetAction(
            icon: Icons.translate_rounded,
            title: '歌词翻译',
            subtitle: showTranslation
                ? '翻译已开启 · 点击关闭'
                : '翻译已关闭 · 点击开启',
            active: showTranslation,
            onTap: () => onToggleTranslation?.call(!showTranslation),
          ),
        if (hasRomanization)
          SongSheetAction(
            icon: Icons.record_voice_over_rounded,
            title: '歌词音译',
            subtitle: showRomanization
                ? '音译已开启 · 点击关闭'
                : '音译已关闭 · 点击开启',
            active: showRomanization,
            onTap: () => onToggleRomanization?.call(!showRomanization),
          ),
        // 歌词进度：触屏形态的封面左下角不再常驻 `调` 方块（issue #41），
        // 入口下沉到这里——有标题、有偏移读数（`0 秒` / `+0.5 秒`）、调过的
        // 歌点亮 active，比单字方块可发现得多；与移动端详情弹层同款交互。
        SongSheetAction(
          icon: Icons.timer_rounded,
          title: '歌词进度',
          subtitle: PlayerLyricOffsetLogic.formatSigned(player.lyricOffset),
          active: player.hasLyricOffset,
          onTap: () {
            // 菜单壳先关闭再回调：关闭过程中页面可能已被退出。
            if (!context.mounted) return;
            unawaited(
              showLyricOffsetSheet(
                context,
                player: player,
                song: song,
              ),
            );
          },
        ),
        if (player.isDesktopLyricsSupported) ...[
          SongSheetAction(
            icon: player.desktopLyricsEnabled
                ? Icons.lyrics_rounded
                : Icons.lyrics_outlined,
            title: '桌面歌词',
            subtitle: player.desktopLyricsEnabled ? '已开启' : '已关闭',
            onTap: () async {
              // 菜单壳已负责关闭（先 pop + 120ms 后回调），这里不再手动 pop，
              // 否则会连带退出播放页（与 player_top_bar 同款修复）。
              await player.setDesktopLyricsEnabled(
                !player.desktopLyricsEnabled,
              );
            },
          ),
          if (player.desktopLyricsEnabled)
            SongSheetAction(
              icon: Icons.tune_rounded,
              title: '歌词设置',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DesktopLyricsSettingsPage(player: player),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class LandscapeHeaderButton extends StatelessWidget {
  const LandscapeHeaderButton({
    super.key,
    required this.tooltip,
    required this.size,
    required this.iconSize,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final double size;
  final double iconSize;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: isDesktopFormFactor
            ? Colors.transparent
            : Colors.white.withValues(alpha: .12),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: SizedBox.square(
          dimension: size,
          child: IconButton(
            color: Colors.white,
            iconSize: iconSize,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(width: size, height: size),
            onPressed: onPressed,
            icon: Icon(icon),
          ),
        ),
      ),
    );
  }
}

class LandscapeArtworkShowcase extends StatefulWidget {
  const LandscapeArtworkShowcase({
    super.key,
    required this.player,
    required this.song,
    required this.compact,
    required this.showTranslation,
    required this.showRomanization,
    required this.hasTranslation,
    required this.hasRomanization,
    required this.onToggleTranslation,
    required this.onToggleRomanization,
    this.onOpenLyricOffset,
  });

  final PlayerController player;
  final Song song;
  final bool compact;
  final bool showTranslation;
  final bool showRomanization;
  final bool hasTranslation;
  final bool hasRomanization;
  final ValueChanged<bool> onToggleTranslation;
  final ValueChanged<bool> onToggleRomanization;

  /// 打开「歌词进度」面板（锚点 = 按钮右上角全局坐标）。
  final ValueChanged<Offset>? onOpenLyricOffset;

  @override
  State<LandscapeArtworkShowcase> createState() =>
      _LandscapeArtworkShowcaseState();
}

class _LandscapeArtworkShowcaseState extends State<LandscapeArtworkShowcase>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _rotationController;
  bool _appHidden = false;

  @override
  void initState() {
    super.initState();
    _rotationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 32),
    );
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appHidden = lifecycle != null && _isHiddenState(lifecycle);
    _syncRotation();
  }

  /// 仅在窗口真正不可见（hidden/paused/detached）时冻结：最小化后桌面端
  /// 仍会出帧，不可见空转唱片没有意义。仅失焦（inactive）但可见时保持
  /// 旋转——桌面多软件并排是常态，转着更自然。
  static bool _isHiddenState(AppLifecycleState state) =>
      state != AppLifecycleState.resumed && state != AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appHidden = _isHiddenState(state);
    _syncRotation();
  }

  @override
  void didUpdateWidget(covariant LandscapeArtworkShowcase oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.hash != widget.song.hash) {
      _rotationController.value = 0;
    }
    _syncRotation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rotationController.dispose();
    super.dispose();
  }

  void _syncRotation() {
    // 旋转唱片只服务桌面形态；车机形态是静态方形封面（issue #42），
    // 不必为不存在的 Transform 空转动画控制器。
    if (isDesktopFormFactor && widget.player.isPlaying && !_appHidden) {
      if (!_rotationController.isAnimating) {
        _rotationController.repeat();
      }
    } else if (_rotationController.isAnimating) {
      _rotationController.stop(canceled: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0.0;
        if (velocity < -200) {
          widget.player.next();
        } else if (velocity > 200) {
          widget.player.previous();
        }
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final available = math.min(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                // 车机/触屏形态改方形大封面（issue #42）：圆盘外壳与盘心
                // 那枚「小白点」都是唱片造型的装饰，方图不需要，等比放大后
                // 也能把左栏吃满。
                return Center(
                  child: isDesktopFormFactor
                      ? _buildRotatingDisc(available)
                      : _buildSquareCover(available),
                );
              },
            ),
          ),
          // 封面左下角的 `调`/译/音 按钮列只在桌面形态渲染：车机形态已把
          // 译/音 全部下沉到右上「更多」菜单（issue #42），`调` 更早已下沉
          // （issue #41）。
          if (isDesktopFormFactor)
            Positioned(
              left: 2,
              bottom: 4,
              child: LandscapeLyricToggleColumn(
                showTranslation: widget.showTranslation,
                showRomanization: widget.showRomanization,
                hasTranslation: widget.hasTranslation,
                hasRomanization: widget.hasRomanization,
                onToggleTranslation: widget.onToggleTranslation,
                onToggleRomanization: widget.onToggleRomanization,
                hasLyricOffset: widget.player.hasLyricOffset,
                onOpenLyricOffset: widget.onOpenLyricOffset,
                buttonSize: widget.compact ? 32.0 : 36.0,
              ),
            ),
        ],
      ),
    );
  }

  /// 车机方形封面：尺寸与圆角见 [SquareCoverArt]。
  ///
  /// 上限取 600 = 播放页大图的 2x/600 解码档，再大只会把位图拉糊；
  /// 1920x720 这类超宽车机上 600 已经能吃掉左栏大半高度。
  Widget _buildSquareCover(double available) {
    final side = (available * (widget.compact ? .92 : 1.0))
        .clamp(140.0, 600.0)
        .toDouble();
    return ExcludeSemantics(
      excluding: isDesktopPlatform,
      child: SquareCoverArt(coverUrl: widget.song.coverUrl, side: side),
    );
  }

  /// 桌面旋转唱片（原封面观感，保留盘心白点与多层圆环）。
  Widget _buildRotatingDisc(double available) {
    final discSize = (available * (widget.compact ? .84 : .9))
        .clamp(150.0, 330.0)
        .toDouble();
    final coverSize = discSize * (widget.compact ? .58 : .70);

    // 旋转唱片是纯装饰动画，仅桌面 Windows 排除语义树
    // （AXTree 竞态），移动端保留
    return ExcludeSemantics(
      excluding: isDesktopPlatform,
      child: SizedBox.square(
        dimension: discSize,
        child: AnimatedBuilder(
          animation: _rotationController,
          builder: (context, child) {
            return Transform.rotate(
              angle: _rotationController.value * math.pi * 2,
              child: child,
            );
          },
          // 静态唱片内容外包 RepaintBoundary：每帧只有外层
          // Transform.rotate 变化，唱片栅格（含 30px 阴影模糊
          // 与多层圆环描边）因此能命中缓存，不必逐帧重绘。
          child: RepaintBoundary(
            child: Stack(
              alignment: Alignment.center,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        Colors.white.withValues(alpha: .88),
                        Colors.white.withValues(alpha: .58),
                        Colors.white.withValues(alpha: .22),
                      ],
                      stops: const [0, .62, 1],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .26),
                        blurRadius: 30,
                        offset: const Offset(0, 18),
                      ),
                    ],
                  ),
                  child: const SizedBox.expand(),
                ),
                for (final ratio in const [.36, .52, .68, .82])
                  SizedBox.square(
                    dimension: discSize * ratio,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: .16),
                        ),
                      ),
                    ),
                  ),
                ClipOval(
                  child: Artwork(
                    url: widget.song.coverUrl,
                    size: coverSize,
                    borderRadius: coverSize,
                    // 横屏唱片大图：任何形态都保持 2x/600 解码档。
                    highRes: true,
                  ),
                ),
                SizedBox.square(
                  dimension: discSize * .08,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: .82),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LandscapeRightPanel extends StatelessWidget {
  const LandscapeRightPanel({
    super.key,
    required this.player,
    required this.auth,
    required this.song,
    required this.onQueue,
    required this.compact,
    this.showTransport = true,
    this.showTranslation = true,
    this.showRomanization = false,
    this.onOpenLyricOffset,
  });

  final PlayerController player;
  final AuthController auth;
  final Song? song;
  final VoidCallback onQueue;
  final bool compact;

  /// 是否在本栏底部渲染进度条 + 控制行。
  ///
  /// PC 播放页已把这些下沉到页面底部的常驻播放栏，故传 false；
  /// 车机横屏没有常驻播放栏，保持 true。
  final bool showTransport;

  /// 歌词是否显示翻译/音译（由 [LandscapePlayerContent] 持有的开关传入）。
  final bool showTranslation;
  final bool showRomanization;

  /// 歌词列表右键时打开「歌词进度」面板（锚点 = 指针全局坐标）。
  final ValueChanged<Offset>? onOpenLyricOffset;

  @override
  Widget build(BuildContext context) {
    final currentSong = song;
    return LayoutBuilder(
      builder: (context, constraints) {
        final veryTight = constraints.maxHeight < 250;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (currentSong != null)
              Padding(
                padding: EdgeInsets.only(
                  bottom: veryTight ? 6.0 : 12.0,
                  top: veryTight ? 2.0 : 6.0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      currentSong.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      // issue #42：歌词上方的歌名/歌手比左侧顶部那块还小，
                      // 整页「头轻脚重」；同步抬到 20/26dp 并收紧间距。
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: Colors.white.withValues(alpha: .94),
                        fontSize: compact ? 20 : 26,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      currentSong.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Colors.white.withValues(alpha: .66),
                        fontSize: compact ? 13.5 : 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: LandscapeLyricPanel(
                player: player,
                songHash: currentSong?.hash ?? '',
                lyrics: player.lyrics,
                compact: compact || veryTight,
                showTranslation: showTranslation,
                showRomanization: showRomanization,
                onOpenLyricOffset: onOpenLyricOffset,
              ),
            ),
            if (showTransport) ...[
              SizedBox(height: veryTight ? 2 : 6),
              Progress(player: player, bright: true, compact: true),
              SizedBox(height: veryTight ? 0 : 4),
              Controls(
                player: player,
                bright: true,
                onQueue: onQueue,
                compactOverride: true,
                denseOverride: veryTight,
                likeAuth: auth,
                likeSong: song,
              ),
            ],
          ],
        );
      },
    );
  }
}

class LandscapeLyricPanel extends StatefulWidget {
  const LandscapeLyricPanel({
    super.key,
    required this.player,
    required this.songHash,
    required this.lyrics,
    required this.compact,
    this.showTranslation = true,
    this.showRomanization = false,
    this.onOpenLyricOffset,
  });

  final PlayerController player;
  final String songHash;
  final List<LyricLine> lyrics;
  final bool compact;

  /// 歌词是否显示翻译/音译。桌面分支换算 [LyricDisplayMode]，
  /// 车机分支透传给 flutter_lyric 模型（两者切换都会触发歌词重建）。
  final bool showTranslation;
  final bool showRomanization;

  /// 桌面分支：歌词列表右键打开「歌词进度」面板。
  final ValueChanged<Offset>? onOpenLyricOffset;

  @override
  State<LandscapeLyricPanel> createState() => _LandscapeLyricPanelState();
}

class _LandscapeLyricPanelState extends State<LandscapeLyricPanel> {
  late final LyricController _lyricController;
  late final Ticker _ticker;
  bool _isUserSelecting = false;
  // 与竖屏 LyricViewport 同理：记录已下发进度，屏蔽冷启动定位起播加载期的回 0 闪动。
  Duration _lastSentProgress = Duration.zero;
  // 已加载歌词快照：面板自己监听 player，切歌后歌词到达不再依赖父级 rebuild
  // 透传（此前全靠 PlayerPage 顶层 AnimatedBuilder 顺带刷新，一旦复用位置变动
  // 或父级不再重建，就会卡在"正在准备音乐..."）。
  List<LyricLine> _loadedLyrics = const [];
  // 准备态快照：歌词为空时 isPreparing 翻转（"正在准备音乐..."→"暂无歌词"）
  // 也要自刷新，否则空歌词歌曲的状态文本不会更新。
  bool _lastPreparing = false;
  // 歌词进度偏移快照：偏移变更后桌面歌词列表/车机歌词视图都要按新位置重排
  // （暂停时没有 ticker 帧，不主动补推就会停在旧位置）。
  Duration _lastLyricOffset = Duration.zero;
  // 动效样式 / 歌词样式快照：设置页改完返回播放页需自刷新（灵动分支
  // ShiyinAppleLyrics 依赖 appearance 同步字重/对齐/行距）。
  LyricMotionStyle _lastLyricMotionStyle = LyricMotionStyle.standard;
  LyricAppearance _lastLyricAppearance = LyricAppearance.defaults;

  @override
  void initState() {
    super.initState();
    _loadedLyrics = widget.lyrics;
    _lastPreparing = widget.player.isPreparing;
    _lastLyricMotionStyle = widget.player.lyricMotionStyle;
    // 仅灵动分支消费外观；标准/景深测试替身不必实现 lyricAppearance。
    _lastLyricAppearance = _lastLyricMotionStyle == LyricMotionStyle.lively
        ? widget.player.lyricAppearance
        : LyricAppearance.defaults;
    _lyricController = LyricController();
    _lyricController.setOnTapLineCallback((position) {
      // 进度显示停在所选歌词行（lyricPosition = 音频位置 + 偏移），
      // 音频位置需按偏移补偿反推后再跳转。
      _lastSentProgress = position;
      _lyricController.setProgress(position);
      widget.player.seekToAndPlay(
        PlayerLyricOffsetLogic.seekTarget(
          lineTime: position,
          lyricOffset: widget.player.lyricOffset,
        ),
      );
    });
    _lyricController.isSelectingNotifier.addListener(_onSelectingChanged);
    widget.player.addListener(_onPlayerChanged);
    _syncLyrics();
    _ticker = Ticker(_onTick);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant LandscapeLyricPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onPlayerChanged);
      widget.player.addListener(_onPlayerChanged);
      _lastPreparing = widget.player.isPreparing;
      _lastLyricMotionStyle = widget.player.lyricMotionStyle;
      _lastLyricAppearance = _lastLyricMotionStyle == LyricMotionStyle.lively
          ? widget.player.lyricAppearance
          : LyricAppearance.defaults;
    }
    if (oldWidget.songHash != widget.songHash ||
        oldWidget.showTranslation != widget.showTranslation ||
        oldWidget.showRomanization != widget.showRomanization ||
        !_sameLyricContent(oldWidget.lyrics, widget.lyrics)) {
      _loadedLyrics = widget.lyrics;
      _syncLyrics();
    }
    _syncTicker();
  }

  @override
  void dispose() {
    widget.player.removeListener(_onPlayerChanged);
    _lyricController.isSelectingNotifier.removeListener(_onSelectingChanged);
    _ticker.dispose();
    _lyricController.dispose();
    super.dispose();
  }

  void _onSelectingChanged() {
    _isUserSelecting = _lyricController.isSelectingNotifier.value;
    _syncTicker();
  }

  /// player 状态变化（切歌清空/歌词到达/准备态翻转）时自刷新，不依赖父级 rebuild。
  ///
  /// 歌词以 player 持有的为准（`loadLyrics` 落定即 `notifyListeners`），快照比对
  /// 去重后才 `setState`，高频通知只走轻量 `_syncTicker`（启停判断），不开销重建。
  void _onPlayerChanged() {
    if (!mounted) return;
    final current = widget.player.lyrics;
    final preparing = widget.player.isPreparing;
    if (!_sameLyricContent(current, _loadedLyrics) ||
        preparing != _lastPreparing) {
      _loadedLyrics = current;
      _lastPreparing = preparing;
      setState(() {
        _syncLyrics();
        _syncTicker();
      });
      return;
    }
    if (widget.player.lyricOffset != _lastLyricOffset) {
      _lastLyricOffset = widget.player.lyricOffset;
      final position = widget.player.lyricPosition;
      _lastSentProgress = position;
      _lyricController.setProgress(position);
      setState(() {});
      return;
    }
    final motionStyle = widget.player.lyricMotionStyle;
    if (motionStyle != _lastLyricMotionStyle) {
      _lastLyricMotionStyle = motionStyle;
      _lastLyricAppearance = motionStyle == LyricMotionStyle.lively
          ? widget.player.lyricAppearance
          : LyricAppearance.defaults;
      setState(() {});
      // 样式切换会改变驱动归属（灵动由 ShiyinAppleLyrics 自驱，标准/景深
      // 走 flutter_lyric ticker）：除重建外必须同步 ticker 启停，否则从
      // 灵动切回标准时 ticker 不重启、切到灵动时旧 ticker 继续空转。
      _syncTicker();
      return;
    }
    if (motionStyle == LyricMotionStyle.lively) {
      final appearance = widget.player.lyricAppearance;
      if (appearance != _lastLyricAppearance) {
        _lastLyricAppearance = appearance;
        setState(() {});
        return;
      }
    }
    _syncTicker();
  }

  void _syncLyrics() {
    final lyrics = _loadedLyrics;
    if (lyrics.isNotEmpty) {
      final model = convertToFlutterLyricModel(
        lyrics,
        showTranslation: widget.showTranslation,
        showRomanization: widget.showRomanization,
      );
      _lyricController.loadLyricModel(model);
      // 重载后立即用当前播放位置校准，避免用陈旧 progress(0) 闪回开头。
      final current = widget.player.lyricPosition;
      _lastSentProgress = current;
      _lyricController.setProgress(current);
    }
  }

  bool _sameLyricContent(List<LyricLine> a, List<LyricLine> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 长按歌词：以面板中心为锚点打开「歌词进度」菜单（车机无鼠标右键语义）。
  void _openOffsetAtCenter() {
    final box = context.findRenderObject() as RenderBox?;
    final anchor = (box == null || !box.hasSize)
        ? Offset.zero
        : box.localToGlobal(box.size.center(Offset.zero));
    widget.onOpenLyricOffset?.call(anchor);
  }

  void _syncTicker() {
    // 灵动样式由 ShiyinAppleLyrics 自己驱动帧，flutter_lyric 的 ticker 不必空转。
    final useAppleLyrics =
        widget.player.lyricMotionStyle == LyricMotionStyle.lively;
    final shouldTick =
        !useAppleLyrics &&
        widget.player.isPlaying &&
        _loadedLyrics.isNotEmpty &&
        !widget.player.isScrubbing &&
        !_isUserSelecting;
    if (shouldTick && !_ticker.isActive) {
      _ticker.start();
    } else if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || widget.player.isScrubbing) {
      return;
    }
    // 车载/分栏歌词按带偏移的歌词位置推进（偏移只作用于歌词）。
    final pos = widget.player.lyricPosition;
    if (widget.player.isPreparing &&
        _lastSentProgress > Duration.zero &&
        (pos <= Duration.zero ||
            _lastSentProgress - pos > const Duration(milliseconds: 500))) {
      return;
    }
    _lastSentProgress = pos;
    _lyricController.setProgress(pos);
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final lyrics = _loadedLyrics;
    if (lyrics.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          player.isPreparing ? '正在准备音乐...' : '暂无歌词',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            color: Colors.white.withValues(alpha: .82),
            fontWeight: FontWeight.w900,
          ),
        ),
      );
    }

    // 灵动样式走整页 Apple 歌词（手机、车机与 PC 分栏一致）；标准/景深
    // 仍用原歌词列表：PC 的 DesktopLyricList（鼠标滚轮/右键）或车机的
    // flutter_lyric LyricView（准星胶囊由 _buildSelectionCrosshair 负责）。
    if (player.lyricMotionStyle == LyricMotionStyle.lively) {
      return ExcludeSemantics(
        excluding: isDesktopPlatform,
        child: ShiyinAppleLyrics(
          player: player,
          songHash: widget.songHash,
          lyrics: lyrics,
          showTranslation: widget.showTranslation,
          showRomanization: widget.showRomanization,
          lyricScale: widget.compact ? 0.85 : 1.0,
          appearance: player.lyricAppearance,
          isPageVisible: true,
          onLongPressLine: widget.onOpenLyricOffset == null
              ? null
              : _openOffsetAtCenter,
        ),
      );
    }

    if (isDesktopFormFactor) {
      return ExcludeSemantics(
        excluding: isDesktopPlatform,
        child: DesktopLyricList(
          player: player,
          songHash: widget.songHash,
          lyrics: lyrics,
          activeIndex: player.activeLyricIndex,
          displayMode: lyricDisplayModeOf(
            showTranslation: widget.showTranslation,
            showRomanization: widget.showRomanization,
          ),
          lyricScale: widget.compact ? 0.85 : 1.0,
          motionStyle: player.lyricMotionStyle,
          onSecondaryTapLine: widget.onOpenLyricOffset,
        ),
      );
    }

    final lyricStyle = landscapeLyricStyleFor(
      Theme.of(context).textTheme,
      compact: widget.compact,
      appearance: player.lyricAppearance,
    );

    return ExcludeSemantics(
      // 歌词视图高频更新会触发 Windows AXTree 竞态崩溃，仅桌面排除
      excluding: isDesktopPlatform,
      child: Stack(
        children: [
          LyricView(controller: _lyricController, style: lyricStyle),
          _buildSelectionCrosshair(),
        ],
      ),
    );
  }

  /// 用户滚动歌词时的准星覆盖层：与移动端 MobileLyricList 同款——
  /// 左侧渐隐准星线 + 右侧 [ ▶ mm:ss ] 播放胶囊，点击跳转播放并立即恢复
  /// 跟随播放行；点击歌词行直接跳播的逻辑保持不变。
  Widget _buildSelectionCrosshair() {
    return SelectListenableBuilder(
      controller: _lyricController,
      builder: (state, _) {
        final seekTarget = PlayerLyricOffsetLogic.seekTarget(
          lineTime: state.duration,
          lyricOffset: widget.player.lyricOffset,
        );
        return Positioned(
          left: 0,
          right: 12,
          top: state.centerY - 14,
          height: 28,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                // 准星线仅 1px 高且不参与命中，保证拖拽手势穿透回歌词视图
                child: IgnorePointer(
                  child: Container(
                    height: 1,
                    margin: const EdgeInsets.only(right: 10),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0.0),
                          Colors.white.withValues(alpha: 0.08),
                          Colors.white.withValues(alpha: 0.28),
                          Colors.white.withValues(alpha: 0.14),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              LyricSeekPointerButton(
                key: const ValueKey('landscape_lyric_seek_pointer_button'),
                timeText: formatDuration(seekTarget),
                onTap: () {
                  // 先校准进度（防跳转后回 0 闪动），再退出选区恢复跟随，
                  // 最后走与点击歌词行相同的跳播路径。
                  _lastSentProgress = state.duration;
                  _lyricController.setProgress(state.duration);
                  _lyricController.stopSelection();
                  widget.player.seekToAndPlay(seekTarget);
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 封面左下角的译/音显示切换 + 歌词进度调整按钮列（**仅桌面形态**）。
///
/// 视觉对齐移动端歌词页的开关语义（同一份持久化设置），按钮为竖排
/// 圆角方形描边样式：开启时主题色描边 + 淡色衬底高亮，关闭时灰色
/// 无高亮；仅在当前歌词确有翻译/音译内容时渲染对应按钮。
///
/// `调`（歌词进度）由 [onOpenLyricOffset] 决定是否渲染（桌面常驻）。
/// 车机/触屏形态整列都不渲染（issue #42）：封面左下角几枚无说明的小方块
/// 既挡封面又难认，译/音与 `调` 全部下沉到右上「更多」菜单（有标题、有
/// 开关状态），长按歌词行同样能调进度。
class LandscapeLyricToggleColumn extends StatelessWidget {
  const LandscapeLyricToggleColumn({
    super.key,
    required this.showTranslation,
    required this.showRomanization,
    required this.hasTranslation,
    required this.hasRomanization,
    required this.onToggleTranslation,
    required this.onToggleRomanization,
    this.hasLyricOffset = false,
    this.onOpenLyricOffset,
    this.buttonSize = 36,
  });

  final bool showTranslation;
  final bool showRomanization;
  final bool hasTranslation;
  final bool hasRomanization;
  final ValueChanged<bool> onToggleTranslation;
  final ValueChanged<bool> onToggleRomanization;

  /// 当前歌曲是否带非零歌词进度偏移（`调` 按钮据此点亮）。
  final bool hasLyricOffset;

  /// 打开「歌词进度」面板；为空则不渲染 `调` 按钮。
  final ValueChanged<Offset>? onOpenLyricOffset;

  /// 按钮边长：桌面取 36（对齐移动端药丸宽度量级），车机触控取 52，
  /// 紧凑高度取 32。
  final double buttonSize;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (onOpenLyricOffset != null) ...[
          _LyricOffsetAnchorButton(
            size: buttonSize,
            isOn: hasLyricOffset,
            onOpen: onOpenLyricOffset!,
          ),
          if (hasTranslation || hasRomanization)
            SizedBox(height: buttonSize * .24),
        ],
        if (hasTranslation)
          _LandscapeSquareToggle(
            label: '译',
            size: buttonSize,
            isOn: showTranslation,
            tooltip: '翻译 (${showTranslation ? '已开启' : '已关闭'})',
            onToggle: () => onToggleTranslation(!showTranslation),
          ),
        if (hasTranslation && hasRomanization)
          SizedBox(height: buttonSize * .24),
        if (hasRomanization)
          _LandscapeSquareToggle(
            label: '音',
            size: buttonSize,
            isOn: showRomanization,
            tooltip: '拼音/音译 (${showRomanization ? '已开启' : '已关闭'})',
            onToggle: () => onToggleRomanization(!showRomanization),
          ),
      ],
    );
  }
}

/// `调` 按钮：与 [_LandscapeSquareToggle] 同款外观，但点击打开锚定面板
/// （锚点取按钮右上角，菜单落在按钮右侧，不遮挡封面）。
class _LyricOffsetAnchorButton extends StatelessWidget {
  const _LyricOffsetAnchorButton({
    required this.size,
    required this.isOn,
    required this.onOpen,
  });

  final double size;
  final bool isOn;
  final ValueChanged<Offset> onOpen;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final borderColor = isOn ? accent : Colors.white.withValues(alpha: .30);
    final foreground = isOn ? accent : Colors.white.withValues(alpha: .55);

    return Tooltip(
      message: isOn ? '歌词进度（已调整）' : '调整歌词进度',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onOpen(anchorAboveRight(context)),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * .26),
              border: Border.all(color: borderColor, width: 1.4),
              color: isOn ? accent.withValues(alpha: .14) : null,
            ),
            alignment: Alignment.center,
            child: Text(
              '调',
              style: TextStyle(
                fontSize: size * .42,
                fontWeight: FontWeight.w700,
                color: foreground,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LandscapeSquareToggle extends StatelessWidget {
  const _LandscapeSquareToggle({
    required this.label,
    required this.size,
    required this.isOn,
    required this.tooltip,
    required this.onToggle,
  });

  final String label;
  final double size;
  final bool isOn;
  final String tooltip;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    // 播放页底是封面背景，按钮用主题强调色点亮（深色主题下为提亮后的
    // 主题色），关闭态仅保留低透明度描边，不与背景抢视线。
    final accent = Theme.of(context).colorScheme.primary;
    final borderColor = isOn ? accent : Colors.white.withValues(alpha: .30);
    final foreground = isOn ? accent : Colors.white.withValues(alpha: .55);

    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * .26),
              border: Border.all(color: borderColor, width: 1.4),
              color: isOn ? accent.withValues(alpha: .14) : null,
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: size * .42,
                fontWeight: FontWeight.w700,
                color: foreground,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 车机/PC 分栏歌词面板的 flutter_lyric 样式。
///
/// 抽成纯函数有两个原因：
/// 1. 字号层级（主行 / 未激活行 / 译文行）是 issue #42 的核心诉求，真正
///    落在 `LyricView` 的 painter 里，widget 测试点不到，只能对着样式断言；
/// 2. 「歌词样式」（字重/行距/对齐）设置直接改这里的入参，不必在
///    `build` 里堆条件（见 [LyricAppearance]）。
///
/// 与移动端 [MobileLyricList] / PC [DesktopLyricList] 同一层级策略：用户
/// 滚动时锚点行不放大字号，仅把颜色加重到移动端聚焦行的量级。
LyricStyle landscapeLyricStyleFor(
  TextTheme textTheme, {
  required bool compact,
  LyricAppearance appearance = LyricAppearance.defaults,
}) {
  final fontSize = compact ? 26.0 : 34.0;
  final inactiveFontSize = compact ? 18.0 : 24.0;
  final align = appearance.alignment;
  return LyricStyles.default1.copyWith(
    textStyle: textTheme.titleLarge!.copyWith(
      color: Colors.white.withValues(alpha: .34),
      fontSize: inactiveFontSize,
      height: 1.18,
      fontWeight: appearance.fontWeight.inactive,
    ),
    activeStyle: textTheme.headlineMedium!.copyWith(
      color: Colors.white.withValues(alpha: .34),
      fontSize: fontSize,
      height: 1.18,
      fontWeight: appearance.fontWeight.active,
    ),
    // 翻译/音译行（issue #42）：原先没覆盖 translationStyle，一直吃
    // flutter_lyric 默认的 12dp，在主歌词 26/34dp 旁边小到几乎看不清。
    // 这里配到主歌词的 0.62~0.65，并把「译行紧跟在主行下」与「下一句主
    // 歌词前」的间距分开，避免译行贴到下一句。
    translationStyle: textTheme.titleLarge!.copyWith(
      color: Colors.white.withValues(alpha: .62),
      fontSize: compact ? 18 : 22,
      height: 1.22,
      fontWeight: appearance.fontWeight.inactive,
    ),
    translationActiveColor: Colors.white.withValues(alpha: .88),
    translationLineGap: compact ? 3 : 5,
    selectedColor: Colors.white.withValues(alpha: .85),
    selectedTranslationColor: Colors.white.withValues(alpha: .70),
    lineGap: appearance.scaleLineGap(compact ? 12 : 20),
    contentPadding: EdgeInsets.symmetric(
      horizontal: 24,
      vertical: compact ? 20 : 40,
    ),
    fadeRange: FadeRange(top: 40, bottom: 40),
    textAlign: align.textAlign,
    contentAlignment: align.crossAxisAlignment,
    activeHighlightColor: Colors.white,
  );
}
