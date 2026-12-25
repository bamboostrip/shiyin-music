import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../models/song.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/media_section_widgets.dart';
import '../widgets/toast.dart';

class _ThemeSourceResult {
  const _ThemeSourceResult({
    this.songs = const [],
    this.theme,
    this.failed = false,
    this.error,
  });

  final List<Song> songs;
  final MediaTheme? theme;
  final bool failed;
  final String? error;
}

/// 主题歌单 / 主题音乐详情页（`themePlaylistTrack` + `themeMusic` +
/// `themeMusicDetail`）。
///
/// 两个来源并行加载、互不拖累：
/// 1. 曲目：`themePlaylistTrack(themeId)` —— 若响应已是歌曲对象直接使用；
///    若只返回歌曲 id（列表 / 逗号串 / `song_ids`），再经 `themeMusic(ids)`
///    批量换取歌曲详情；
/// 2. 详情：`themeMusicDetail(themeId)` —— 补充主题元信息与歌曲，若只带
///    id 同样可经 `themeMusic` 补全。
/// 两侧都失败 → 错误 + 重试；曲目来源失败 → 错误 + 重试（元信息仍展示）；
/// 成功但无歌曲 → 空态；下拉刷新同时重载两个来源并丢弃旧响应。
class MediaThemeDetailPage extends StatefulWidget {
  const MediaThemeDetailPage({
    super.key,
    required this.api,
    required this.player,
    required this.themeId,
    this.initial,
  });

  final MusicApi api;
  final PlayerController player;
  final String themeId;
  final MediaTheme? initial;

  @override
  State<MediaThemeDetailPage> createState() => _MediaThemeDetailPageState();
}

class _MediaThemeDetailPageState extends State<MediaThemeDetailPage> {
  MediaTheme? _theme;
  List<Song> _songs = const [];
  bool _loading = true;
  String? _error;
  int _gen = 0;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _theme = widget.initial;
    _load();
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final gen = ++_gen;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final results = await Future.wait<_ThemeSourceResult>([
      _loadTrackSongs(),
      _loadThemeDetail(),
    ]);
    if (!mounted || gen != _gen) return;
    final track = results[0];
    final detail = results[1];
    final hasExisting = _songs.isNotEmpty;
    if (track.failed && detail.failed) {
      final message = track.error ?? detail.error ?? '加载失败';
      if (silent && hasExisting) {
        setState(() => _loading = false);
        Toast.error(friendlyServiceErrorMessage(message));
        return;
      }
      setState(() {
        _loading = false;
        _error = message;
        _songs = const [];
      });
      return;
    }
    final songs = _mergeSongs([...track.songs, ...detail.songs]);
    final theme = _mergeTheme(detail.theme, _theme, widget.initial);
    if (songs.isEmpty && track.failed) {
      final message = track.error ?? '加载失败';
      if (silent && hasExisting) {
        setState(() => _loading = false);
        Toast.error(friendlyServiceErrorMessage(message));
        return;
      }
      setState(() {
        _loading = false;
        _error = message;
        _songs = const [];
        if (theme != null) _theme = theme;
      });
      return;
    }
    setState(() {
      _loading = false;
      _error = null;
      _songs = songs;
      if (theme != null) _theme = theme;
    });
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await _load(silent: true);
    } finally {
      _refreshing = false;
    }
  }

  Future<_ThemeSourceResult> _loadTrackSongs() async {
    try {
      final raw = await widget.api.themePlaylistTrack(widget.themeId);
      if (!isMediaEnvelopeSuccess(raw)) {
        return _ThemeSourceResult(
          failed: true,
          error: mediaEnvelopeError(raw),
        );
      }
      var songs = parseMediaSongs(raw);
      if (songs.isEmpty) {
        final ids = extractMediaIds(raw);
        if (ids.isNotEmpty) {
          final musicRaw = await widget.api.themeMusic(ids.join(','));
          if (!isMediaEnvelopeSuccess(musicRaw)) {
            return _ThemeSourceResult(
              failed: true,
              error: mediaEnvelopeError(musicRaw),
            );
          }
          songs = parseMediaSongs(musicRaw);
        }
      }
      return _ThemeSourceResult(songs: songs);
    } catch (error) {
      return _ThemeSourceResult(failed: true, error: error.toString());
    }
  }

  Future<_ThemeSourceResult> _loadThemeDetail() async {
    try {
      final raw = await widget.api.themeMusicDetail(widget.themeId);
      if (!isMediaEnvelopeSuccess(raw)) {
        return _ThemeSourceResult(
          failed: true,
          error: mediaEnvelopeError(raw),
        );
      }
      final parsed = parseThemeMusicDetail(raw, fallbackId: widget.themeId);
      if (parsed.failed) {
        return _ThemeSourceResult(
          failed: true,
          error: parsed.error ?? '加载失败',
        );
      }
      final detail = parsed.data;
      if (detail == null) return const _ThemeSourceResult();
      var songs = detail.songs;
      if (songs.isEmpty && detail.songIds.isNotEmpty) {
        try {
          final musicRaw = await widget.api.themeMusic(
            detail.songIds.join(','),
          );
          if (isMediaEnvelopeSuccess(musicRaw)) {
            songs = parseMediaSongs(musicRaw);
          }
        } catch (_) {
          // 详情已拿到主题元信息，歌曲补全失败不单独判失败。
        }
      }
      return _ThemeSourceResult(songs: songs, theme: detail.theme);
    } catch (error) {
      return _ThemeSourceResult(failed: true, error: error.toString());
    }
  }

  static List<Song> _mergeSongs(List<Song> songs) {
    final out = <Song>[];
    final seen = <String>{};
    for (final song in songs) {
      final key = song.hash.isNotEmpty
          ? 'h:${song.hash}'
          : ((song.albumAudioId ?? '').isNotEmpty
                ? 'a:${song.albumAudioId}'
                : 't:${song.title}|${song.artist}');
      if (seen.add(key)) out.add(song);
    }
    return out;
  }

  static MediaTheme? _mergeTheme(
    MediaTheme? fresh,
    MediaTheme? current,
    MediaTheme? initial,
  ) {
    if (fresh == null && current == null && initial == null) return null;
    final id = fresh?.id ?? current?.id ?? initial?.id ?? '';
    final title = fresh != null && fresh.title != '未命名主题'
        ? fresh.title
        : (current != null && current.title != '未命名主题'
              ? current.title
              : (initial?.title ?? fresh?.title ?? current?.title ?? '主题歌单'));
    return MediaTheme(
      id: id,
      title: title,
      coverUrl: fresh?.coverUrl ?? current?.coverUrl ?? initial?.coverUrl,
      description:
          fresh?.description ?? current?.description ?? initial?.description,
      songCount: fresh?.songCount ?? current?.songCount ?? initial?.songCount,
      tag: fresh?.tag ?? current?.tag ?? initial?.tag,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final info = _theme;
    final rawTitle = info?.title.trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : '主题歌单';
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final header = _buildHeader(context);
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: RefreshIndicator(
        key: const ValueKey('media_theme_refresh'),
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(bottom: 24 + bottomInset),
          children: [
            ?header,
            if (_loading && _songs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 56),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && _songs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: AppErrorView(
                  message: friendlyServiceErrorMessage(_error!),
                  onRetry: _load,
                ),
              )
            else if (_songs.isEmpty)
              const AppEmptyState(
                icon: Icons.music_off_rounded,
                title: '暂无主题歌曲',
                subtitle: '该主题暂时没有可播放的歌曲，下拉可刷新',
                padding: EdgeInsets.symmetric(horizontal: 24, vertical: 40),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                child: Row(
                  children: [
                    Icon(
                      Icons.queue_music_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '歌曲列表（${_songs.length}）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              for (final song in _songs)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: MediaSongRow(
                    song: song,
                    queue: _songs,
                    player: widget.player,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                child: Center(
                  child: Text(
                    '没有更多了',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget? _buildHeader(BuildContext context) {
    final info = _theme;
    if (info == null) return null;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final meta = mediaMetaLine([
      info.tag,
      if (info.songCount != null && info.songCount! > 0)
        '${info.songCount} 首',
    ]);
    final description = info.description?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Artwork(
            url: info.coverUrl,
            size: 96,
            borderRadius: AppRadius.lg,
            icon: Icons.palette_outlined,
            highRes: true,
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    description,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
