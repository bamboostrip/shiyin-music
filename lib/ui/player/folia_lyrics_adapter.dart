import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../widgets/folia_lyrics/folia_stage_bridge.dart';
import '../../widgets/folia_lyrics/folia_stage_artwork.dart';
import '../../widgets/folia_lyrics/folia_web_lyrics_view.dart';
import '../widgets/folia_style_sheet.dart';

bool _loggedUnsupportedHost = false;

/// 打开 Folia 样式选择面板并把结果落盘。播放页的圆形浮层胶囊与底栏
/// 「样式 · 绘光」按钮共用这一入口，避免两处状态不一致。
Future<void> showFoliaStylePicker(
  BuildContext context,
  PlayerController player,
) async {
  final selected = await showFoliaStyleSheet(
    context: context,
    selected: player.foliaStageStyle,
  );
  if (selected != null) {
    await player.setFoliaStageStyle(selected);
  }
}

/// 把 [PlayerController] 接到开放源代码 Folia 歌词舞台。
///
/// - 正式运行走 [FoliaWebLyricsView]：WebView 内跑打包好的开源 Folia
///   visualizer 运行时，这里只做进度桥接、样式切换与跳播回调；
/// - 进度使用 `lyricPosition`，与标准/灵动/景深歌词共用同一份平滑与偏移；
/// - 页面是否可见由外层传入，渲染器的时钟在不可见/暂停/切后台时停下；
/// - 宿主没有 WebView 平台插件时（纯 Dart 测试等）显示明确占位与日志，
///   旧原生 Canvas 舞台不再被静默挂到用户面前冒充新版 Folia。
class ShiyinFoliaLyrics extends StatelessWidget {
  const ShiyinFoliaLyrics({
    super.key,
    required this.player,
    required this.songHash,
    required this.lyrics,
    required this.showTranslation,
    required this.showRomanization,
    required this.lyricScale,
    required this.isPageVisible,
    this.onLongPressLine,
    this.songTitle,
    this.songArtist,
    this.songAlbum,
    this.coverUrl,
    this.duration,
  });

  final PlayerController player;
  final String songHash;
  final List<LyricLine> lyrics;
  final bool showTranslation;
  final bool showRomanization;
  final double lyricScale;
  final bool isPageVisible;
  final VoidCallback? onLongPressLine;
  final String? songTitle;
  final String? songArtist;
  final String? songAlbum;
  final String? coverUrl;
  final Duration? duration;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([player, player.positionListenable]),
      builder: (context, _) {
        final style = player.foliaStageStyle;
        final palette = FoliaPalette.fromSeed(songHash);
        final stageColor = palette.backgroundBottom.withValues(alpha: 1);
        if (!FoliaWebLyricsView.isSupported) {
          if (!_loggedUnsupportedHost) {
            _loggedUnsupportedHost = true;
            debugPrint(
              '[Folia] WebViewPlatform 未注册：无法创建 Folia 舞台，'
              '请确认 webview_flutter_android 已随安装包注册。',
            );
          }
          return _FoliaUnavailableStage(
            style: style,
            accent: palette.accent,
            backgroundColor: stageColor,
            onPickStyle: () =>
                unawaited(showFoliaStylePicker(context, player)),
          );
        }
        final document = FoliaStageDocument(
          mode: style,
          lines: lyrics,
          paletteSeed: songHash,
          showTranslation: showTranslation,
          showRomanization: showRomanization,
          lyricScale: lyricScale,
          songTitle: songTitle,
          songArtist: songArtist,
          songAlbum: songAlbum,
          coverUrl: coverUrl,
          duration: duration,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            FoliaWebLyricsView(
              document: document,
              currentPosition: player.lyricPosition,
              isPlaying: player.isPlaying,
              isPageVisible: isPageVisible,
              backgroundColor: stageColor,
              onSeek: (position) => unawaited(player.seekToAndPlay(position)),
            ),
            Positioned(
              top: 8,
              right: 10,
              child: _FoliaStyleChip(
                style: style,
                accent: palette.accent,
                onTap: () =>
                    unawaited(showFoliaStylePicker(context, player)),
                onLongPress: onLongPressLine,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FoliaStyleChip extends StatelessWidget {
  const _FoliaStyleChip({
    required this.style,
    required this.accent,
    required this.onTap,
    this.onLongPress,
  });

  final FoliaStageStyle style;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xCC0B0C18),
      elevation: 4,
      shadowColor: Colors.black,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: accent.withValues(alpha: 0.72), width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('folia_style_picker'),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(11, 7, 8, 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome_rounded, size: 15, color: accent),
              const SizedBox(width: 6),
              Text(
                '样式 · ${style.label}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(width: 2),
              const Icon(
                Icons.expand_more_rounded,
                size: 17,
                color: Colors.white70,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 宿主缺少 WebView 插件时的显式占位：沿用当前主题底色，给出说明与样式入口。
class _FoliaUnavailableStage extends StatelessWidget {
  const _FoliaUnavailableStage({
    required this.style,
    required this.accent,
    required this.backgroundColor,
    required this.onPickStyle,
  });

  final FoliaStageStyle style;
  final Color accent;
  final Color backgroundColor;
  final VoidCallback onPickStyle;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: backgroundColor,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome_rounded, color: accent, size: 34),
              const SizedBox(height: 12),
              const Text(
                'Folia 歌词引擎未就绪',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '当前运行环境没有注册系统 WebView，请更新 Android System WebView 后重试。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              TextButton(
                key: const ValueKey('folia_unavailable_pick_style'),
                onPressed: onPickStyle,
                child: Text('选择样式 · 当前${style.label}'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
