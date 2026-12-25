/// 歌曲「更多版本」底部弹窗：先用 `showDetail: true` 拿总数，再用
/// `showDetail: false` 分页拉列表；支持排序（all/hot/new）与分类（type）
/// 切换，点击条目经主播放链路 [PlayerController.playSong] 播放。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../models/song_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';

Future<void> showSongVersionsSheet({
  required BuildContext context,
  required MusicApi api,
  required PlayerController player,
  required Song song,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) {
      final size = MediaQuery.sizeOf(sheetContext);
      final horizontal = size.width > 680 ? (size.width - 640) / 2 : 0.0;
      return SafeArea(
        child: SizedBox(
          height: size.height * 0.82,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            child: _SongVersionsSheet(api: api, player: player, song: song),
          ),
        ),
      );
    },
  );
}

class _SongVersionsSheet extends StatefulWidget {
  const _SongVersionsSheet({
    required this.api,
    required this.player,
    required this.song,
  });

  final MusicApi api;
  final PlayerController player;
  final Song song;

  @override
  State<_SongVersionsSheet> createState() => _SongVersionsSheetState();
}

class _SongVersionsSheetState extends State<_SongVersionsSheet> {
  static const int _pageSize = 20;
  static const List<({String value, String label})> _sorts = [
    (value: 'all', label: '综合'),
    (value: 'hot', label: '最热'),
    (value: 'new', label: '最新'),
  ];
  static const List<({int value, String label})> _types = [
    (value: 0, label: '全部'),
    (value: 1, label: '演唱'),
    (value: 2, label: '伴奏'),
  ];

  final List<SongVersion> _versions = [];
  int? _total;
  int _page = 0;
  bool _hasMore = false;
  bool _initializing = true;
  bool _loadingList = false;
  bool _loadingMore = false;
  bool _failed = false;
  bool _loadMoreFailed = false;
  bool _prepared = false;
  bool _dispatched = false;
  String _sort = 'all';
  int _type = 0;
  int _requestSerial = 0;

  Song get _song => widget.song;

  int get _albumAudioId =>
      int.tryParse(_song.albumAudioId?.trim() ?? '') ??
      int.tryParse(_song.id.trim()) ??
      0;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    if (_prepared) return;
    _prepared = true;
    if (_albumAudioId <= 0) {
      if (mounted) setState(() => _initializing = false);
      return;
    }
    // 先拿总数，再拉分页列表。
    await _loadTotal();
    if (!mounted) return;
    await _loadPage(reset: true);
    if (!mounted) return;
    setState(() => _initializing = false);
  }

  Future<void> _loadTotal() async {
    try {
      final raw = await widget.api.audioRelated(_albumAudioId, showDetail: true);
      final total = parseAudioRelatedTotal(raw);
      if (!mounted || total == null) return;
      setState(() => _total = total);
    } catch (_) {
      // 总数失败静默：列表接口仍独立加载（可能自带 total）。
    }
  }

  Future<void> _reload() async {
    if (_loadingList) return;
    if (_total == null) {
      await _loadTotal();
      if (!mounted) return;
    }
    await _loadPage(reset: true);
  }

  Future<void> _loadPage({required bool reset}) async {
    if (reset) {
      if (_loadingList) return;
      final serial = ++_requestSerial;
      setState(() {
        _loadingList = true;
        _failed = false;
        _loadMoreFailed = false;
        _versions.clear();
        _page = 0;
        _hasMore = false;
      });
      await _fetchPage(page: 1, serial: serial, reset: true);
    } else {
      if (_loadingList || _loadingMore || !_hasMore) return;
      final serial = _requestSerial;
      setState(() {
        _loadingMore = true;
        _loadMoreFailed = false;
      });
      await _fetchPage(page: _page + 1, serial: serial, reset: false);
    }
  }

  Future<void> _fetchPage({
    required int page,
    required int serial,
    required bool reset,
  }) async {
    try {
      final raw = await widget.api.audioRelated(
        _albumAudioId,
        page: page,
        pageSize: _pageSize,
        sort: _sort,
        type: _type,
        showDetail: false,
      );
      final parsed = parseAudioRelatedPage(raw);
      if (!mounted || serial != _requestSerial) return;
      if (parsed == null) {
        setState(() {
          if (reset) {
            _loadingList = false;
            _failed = true;
          } else {
            _loadingMore = false;
            _loadMoreFailed = true;
          }
        });
        return;
      }
      if (reset) {
        setState(() {
          _versions
            ..clear()
            ..addAll(parsed.versions);
          _page = 1;
          if (parsed.total != null) _total = parsed.total;
          _hasMore = _computeHasMore(
            total: parsed.total ?? _total,
            loaded: _versions.length,
            batchSize: parsed.versions.length,
          );
          _loadingList = false;
          _failed = false;
          _loadMoreFailed = false;
        });
      } else {
        setState(() {
          final keys = _versions.map((v) => v.dedupKey).toSet();
          for (final version in parsed.versions) {
            if (keys.add(version.dedupKey)) _versions.add(version);
          }
          _page = page;
          _total ??= parsed.total;
          _hasMore = _computeHasMore(
            total: parsed.total ?? _total,
            loaded: _versions.length,
            batchSize: parsed.versions.length,
          );
          _loadingMore = false;
          _loadMoreFailed = false;
        });
      }
    } catch (_) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        if (reset) {
          _loadingList = false;
          _failed = true;
        } else {
          _loadingMore = false;
          _loadMoreFailed = true;
        }
      });
    }
  }

  bool _computeHasMore({
    required int? total,
    required int loaded,
    required int batchSize,
  }) {
    if (total != null) return loaded < total;
    return batchSize >= _pageSize;
  }

  void _changeSort(String sort) {
    if (_sort == sort) return;
    if (_initializing || _loadingList || _loadingMore) return;
    setState(() => _sort = sort);
    unawaited(_loadPage(reset: true));
  }

  void _changeType(int type) {
    if (_type == type) return;
    if (_initializing || _loadingList || _loadingMore) return;
    setState(() => _type = type);
    unawaited(_loadPage(reset: true));
  }

  Widget _buildTypeChip(
    BuildContext context,
    ({int value, String label}) type,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final selected = _type == type.value;
    return FilterChip(
      key: ValueKey('song-versions-type-${type.value}'),
      label: Text(type.label),
      selected: selected,
      onSelected: (_) => _changeType(type.value),
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      labelStyle: theme.textTheme.bodySmall?.copyWith(
        color: selected
            ? colorScheme.onSecondaryContainer
            : colorScheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      selectedColor: colorScheme.secondaryContainer,
      backgroundColor: colorScheme.surfaceContainerHighest,
      side: BorderSide(
        color: selected
            ? colorScheme.secondary.withValues(alpha: .7)
            : colorScheme.outlineVariant,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6),
    );
  }

  bool _isCurrent(SongVersion version) {
    final h = version.song.hash.trim().toLowerCase();
    final currentHash = _song.hash.trim().toLowerCase();
    if (h.isNotEmpty && currentHash.isNotEmpty && h == currentHash) return true;
    final aid = version.song.albumAudioId;
    final currentAid = _song.albumAudioId;
    return aid != null &&
        aid.isNotEmpty &&
        currentAid != null &&
        aid == currentAid;
  }

  void _play(SongVersion version) {
    if (_dispatched || !version.playable) return;
    _dispatched = true;
    final queue = <Song>[];
    final seen = <String>{};
    for (final item in _versions) {
      if (!item.playable) continue;
      if (seen.add(item.dedupKey)) queue.add(item.song);
    }
    final target = version.song;
    if (!queue.any(
      (s) => s.hash == target.hash && s.albumAudioId == target.albumAudioId,
    )) {
      queue.add(target);
    }
    final player = widget.player;
    Navigator.of(context).pop();
    unawaited(_startPlayback(player, target, queue));
  }

  Future<void> _startPlayback(
    PlayerController player,
    Song song,
    List<Song> queue,
  ) async {
    try {
      await player.playSong(song, queue: queue);
    } catch (_) {
      Toast.error('播放失败，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '更多版本',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              if (_total != null)
                Text(
                  '共 $_total 个版本',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              for (final sort in _sorts)
                ButtonSegment<String>(
                  value: sort.value,
                  label: Text(
                    sort.label,
                    key: ValueKey('song-versions-sort-${sort.value}'),
                  ),
                ),
            ],
            selected: {_sort},
            onSelectionChanged: (selection) {
              if (selection.isEmpty) return;
              _changeSort(selection.first);
            },
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ),
        const SizedBox(height: 8),
        // 自适应高度（仅约束最小高度 36）：大字号下 FilterChip 可自然撑高，
        // 不再被固定 36px 裁切溢出；横向滚动避免窄屏挤压换行导致跳动。
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var index = 0; index < _types.length; index++) ...[
                  if (index > 0) const SizedBox(width: 8),
                  _buildTypeChip(context, _types[index], theme, colorScheme),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Expanded(child: _buildBody(context)),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final showInitialSpinner =
        (_initializing || _loadingList) && _versions.isEmpty;
    if (showInitialSpinner) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_failed && _versions.isEmpty) {
      return AppErrorView(
        title: '加载失败',
        message: '更多版本暂时无法获取',
        onRetry: () => unawaited(_reload()),
        padding: const EdgeInsets.all(24),
      );
    }
    if (_versions.isEmpty) {
      return AppEmptyState(
        icon: Icons.library_music_outlined,
        title: '暂无更多版本',
        subtitle: _sort != 'all' || _type != 0 ? '换一个筛选条件试试' : '暂时没有找到其他版本',
        padding: const EdgeInsets.all(24),
      );
    }
    return ListView.separated(
      key: const PageStorageKey('song-versions-list'),
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
      itemCount: _versions.length + 1,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        indent: 54,
        endIndent: 4,
        color: colorScheme.outlineVariant.withValues(alpha: .6),
      ),
      itemBuilder: (context, index) {
        if (index == _versions.length) return _buildFooter(context);
        final version = _versions[index];
        return _VersionTile(
          version: version,
          isCurrent: _isCurrent(version),
          onTap: version.playable ? () => _play(version) : null,
        );
      },
    );
  }

  Widget _buildFooter(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_loadMoreFailed) {
      return Center(
        child: TextButton.icon(
          key: const ValueKey('song-versions-retry-more'),
          onPressed: () => unawaited(_loadPage(reset: false)),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('加载失败，点击重试'),
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Center(
          child: OutlinedButton(
            key: const ValueKey('song-versions-load-more'),
            onPressed: _loadingList
                ? null
                : () => unawaited(_loadPage(reset: false)),
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          '没有更多了',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _VersionTile extends StatelessWidget {
  const _VersionTile({
    required this.version,
    required this.isCurrent,
    required this.onTap,
  });

  final SongVersion version;
  final bool isCurrent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final song = version.song;
    final subtitleParts = <String>[
      song.artist,
      if (song.albumName?.isNotEmpty == true) song.albumName!,
      if (song.duration != null) formatDuration(song.duration),
    ];
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Artwork(url: song.coverUrl, size: 44, borderRadius: 10),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: isCurrent ? colorScheme.primary : colorScheme.onSurface,
                  ),
                ),
                if (isCurrent || version.tags.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      if (isCurrent)
                        const _VersionTag(text: '当前', highlight: true),
                      for (final tag in version.tags.take(2))
                        _VersionTag(text: tag),
                    ],
                  ),
                ],
                const SizedBox(height: 3),
                Text(
                  subtitleParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (onTap == null)
            Text(
              '暂无音源',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            )
          else
            Icon(
              Icons.play_circle_outline_rounded,
              color: colorScheme.primary,
              size: 26,
            ),
        ],
      ),
    );
    if (onTap == null) return content;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: content,
    );
  }
}

class _VersionTag extends StatelessWidget {
  const _VersionTag({required this.text, this.highlight = false});

  final String text;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: highlight
            ? colorScheme.primaryContainer
            : colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          height: 1.15,
          color: highlight
              ? colorScheme.onPrimaryContainer
              : colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
