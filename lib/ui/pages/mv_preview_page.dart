/// MV 信息面板 / 页面：展示 MV 封面、歌手、时长，点击后经
/// `videoDetail` 换高清 hash 再调 `videoUrl(hash)` 取播地址。
///
/// 工程内没有 video_player 依赖且禁止新增依赖，因此最终用已有的
/// url_launcher 在系统外部浏览器打开播放地址（页面已明示该限制）。
library;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/music_models.dart';
import '../../models/song_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/artwork.dart';

typedef ExternalUrlOpener = Future<bool> Function(Uri uri);

Future<bool> _openInExternalBrowser(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

class MvPreviewPage extends StatefulWidget {
  const MvPreviewPage({
    super.key,
    required this.api,
    required this.song,
    required this.mv,
    this.openExternal,
  });

  final MusicApi api;
  final Song song;
  final SongMvInfo mv;

  /// 可注入的外部打开器（测试用）；缺省走 url_launcher 外部浏览器。
  final ExternalUrlOpener? openExternal;

  @override
  State<MvPreviewPage> createState() => _MvPreviewPageState();
}

class _MvPreviewPageState extends State<MvPreviewPage> {
  bool _resolving = false;
  String? _errorMessage;

  Future<void> _openMv() async {
    if (_resolving) return;
    final videoId = widget.mv.videoId;
    final fallbackHash = widget.mv.hash;
    final hasVideoId = videoId != null && videoId.isNotEmpty;
    final hasFallbackHash = fallbackHash != null && fallbackHash.isNotEmpty;
    if (!hasVideoId && !hasFallbackHash) {
      setState(() => _errorMessage = '暂无可用 MV 播放地址');
      return;
    }
    setState(() {
      _resolving = true;
      _errorMessage = null;
    });

    try {
      var hash = hasFallbackHash ? fallbackHash : null;
      if (hasVideoId) {
        try {
          final detail = await widget.api.videoDetail(videoId);
          hash = parseVideoDetailHash(detail) ?? hash;
        } catch (_) {
          // 详情失败时退回 MV 列表自带 hash（若有）。
        }
      }
      if (!mounted) return;
      if (hash == null || hash.isEmpty) {
        setState(() {
          _resolving = false;
          _errorMessage = '暂时无法获取 MV 播放地址，请稍后重试';
        });
        return;
      }

      String? url;
      try {
        final raw = await widget.api.videoUrl(hash);
        url = parseVideoUrl(raw);
      } catch (_) {
        url = null;
      }
      if (!mounted) return;
      if (url == null || url.isEmpty) {
        setState(() {
          _resolving = false;
          _errorMessage = '暂时无法获取 MV 播放地址，请稍后重试';
        });
        return;
      }
      final uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme) {
        setState(() {
          _resolving = false;
          _errorMessage = 'MV 播放地址无效';
        });
        return;
      }
      final opener = widget.openExternal ?? _openInExternalBrowser;
      bool opened = false;
      try {
        opened = await opener(uri);
      } catch (_) {
        opened = false;
      }
      if (!mounted) return;
      setState(() {
        _resolving = false;
        _errorMessage = opened ? null : '无法打开外部浏览器，请稍后重试';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resolving = false;
        _errorMessage = '暂时无法获取 MV 播放地址，请稍后重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final mv = widget.mv;
    final song = widget.song;
    final coverUrl = mv.coverUrl ?? song.coverUrl;
    final singer = (mv.singer?.trim().isNotEmpty ?? false)
        ? mv.singer!.trim()
        : song.artist;
    final subtitleParts = <String>[
      if (singer.isNotEmpty) singer,
      if (mv.duration != null) formatDuration(mv.duration),
    ];

    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: const Text('MV'),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Artwork(
                  url: coverUrl,
                  size: double.infinity,
                  borderRadius: AppRadius.lg,
                  icon: Icons.movie_outlined,
                  highRes: true,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                mv.displayName,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (subtitleParts.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  subtitleParts.join(' · '),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                child: Column(
                  children: [
                    _MvInfoRow(label: '歌曲', value: song.title),
                    _MvInfoRow(
                      label: '歌手',
                      value: singer.isEmpty ? '未知艺人' : singer,
                    ),
                    if (mv.duration != null)
                      _MvInfoRow(
                        label: '时长',
                        value: formatDuration(mv.duration),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              FilledButton.icon(
                key: const ValueKey('mv-open-external'),
                onPressed: _resolving ? null : _openMv,
                icon: _resolving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow_rounded),
                label: Text(_resolving ? '正在获取播放地址…' : '在外部浏览器播放 MV'),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '当前版本未内置视频播放器，MV 将在系统外部浏览器中打开播放。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _errorMessage!,
                  key: const ValueKey('mv-error'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MvInfoRow extends StatelessWidget {
  const _MvInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
