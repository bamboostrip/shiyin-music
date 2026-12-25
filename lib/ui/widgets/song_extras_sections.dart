/// 歌曲详情 / 播放页「歌曲信息」共用的增强区块。
///
/// 每个区块独立加载、独立失败降级：失败 / 无数据时只返回
/// `SizedBox.shrink()`，绝不阻塞或影响主内容与主播放链路。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../models/song_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../pages/mv_preview_page.dart';
import '../pages/song_versions_sheet.dart';
import 'app_section.dart';
import 'artwork.dart';

// ============================================================================
// 通用小胶囊
// ============================================================================

enum _PillTone { action, primary, secondary, neutral }

class _ExtraPill extends StatelessWidget {
  const _ExtraPill({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.tooltip,
    this.tone = _PillTone.action,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final _PillTone tone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    late final Color background;
    late final Color foreground;
    BorderSide? side;
    switch (tone) {
      case _PillTone.action:
        background = colorScheme.surfaceContainerHighest;
        foreground = colorScheme.onSurface;
        side = BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: .8),
        );
      case _PillTone.primary:
        background = colorScheme.primaryContainer;
        foreground = colorScheme.onPrimaryContainer;
      case _PillTone.secondary:
        background = colorScheme.secondaryContainer;
        foreground = colorScheme.onSecondaryContainer;
      case _PillTone.neutral:
        background = colorScheme.surfaceContainerHighest;
        foreground = colorScheme.onSurfaceVariant;
    }

    final child = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 15,
              color: tone == _PillTone.action
                  ? colorScheme.primary
                  : foreground,
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: foreground,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
    Widget result = Material(
      color: background,
      shape: StadiumBorder(side: side ?? BorderSide.none),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? child : InkWell(onTap: onTap, child: child),
    );
    final tip = tooltip?.trim();
    if (tip != null && tip.isNotEmpty) {
      result = Tooltip(message: tip, child: result);
    }
    return result;
  }
}

// ============================================================================
// 头部快捷入口：更多版本 / MV / 特权与音质徽标
// ============================================================================

class SongQuickEntries extends StatefulWidget {
  const SongQuickEntries({
    super.key,
    required this.api,
    required this.player,
    required this.song,
  });

  final MusicApi api;
  final PlayerController player;
  final Song song;

  @override
  State<SongQuickEntries> createState() => _SongQuickEntriesState();
}

class _SongQuickEntriesState extends State<SongQuickEntries> {
  int? _versionsTotal;
  SongMvInfo? _mv;
  SongPrivilege? _privilege;
  bool _loaded = false;
  bool _openingVersions = false;
  bool _openingMv = false;

  String get _albumAudioIdText {
    final fromField = widget.song.albumAudioId?.trim();
    if (fromField != null && fromField.isNotEmpty) return fromField;
    return widget.song.id.trim();
  }

  int get _albumAudioIdInt => int.tryParse(_albumAudioIdText) ?? 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    if (widget.song.source != SongSource.kugou) return;
    await Future.wait([
      _loadPrivilege(),
      _loadVersionsTotal(),
      _loadMv(),
    ]);
  }

  Future<void> _loadPrivilege() async {
    final hash = widget.song.hash.trim();
    if (hash.isEmpty) return;
    try {
      final raw = await widget.api.privilegeLite(
        hash,
        albumIds: widget.song.albumId,
      );
      final privilege = parsePrivilegeLite(raw, hash: hash);
      if (!mounted || privilege == null) return;
      setState(() => _privilege = privilege);
    } catch (_) {
      // 失败静默：不展示特权徽标。
    }
  }

  Future<void> _loadVersionsTotal() async {
    final id = _albumAudioIdInt;
    if (id <= 0) return;
    try {
      final raw = await widget.api.audioRelated(id, showDetail: true);
      final total = parseAudioRelatedTotal(raw);
      // 只有 1 个（当前歌曲自身）时没有「更多版本」入口。
      if (!mounted || total == null || total <= 1) return;
      setState(() => _versionsTotal = total);
    } catch (_) {
      // 失败静默：隐藏入口。
    }
  }

  Future<void> _loadMv() async {
    if (_albumAudioIdInt <= 0) return;
    final id = _albumAudioIdText;
    if (id.isEmpty) return;
    try {
      final raw = await widget.api.kmrAudioMv(id);
      final mvs = parseAudioMvList(raw);
      if (!mounted || mvs.isEmpty) return;
      setState(() => _mv = mvs.first);
    } catch (_) {
      // 失败静默：无 MV 不展示入口。
    }
  }

  Future<void> _openVersions() async {
    if (_openingVersions) return;
    _openingVersions = true;
    try {
      await showSongVersionsSheet(
        context: context,
        api: widget.api,
        player: widget.player,
        song: widget.song,
      );
    } finally {
      _openingVersions = false;
    }
  }

  Future<void> _openMv() async {
    if (_openingMv) return;
    final mv = _mv;
    if (mv == null) return;
    _openingMv = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MvPreviewPage(
            api: widget.api,
            song: widget.song,
            mv: mv,
          ),
        ),
      );
    } finally {
      _openingMv = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final privilege = _privilege;
    final badges = privilege?.badges ?? const <String>[];
    final hasContent =
        _versionsTotal != null || _mv != null || badges.isNotEmpty;
    if (!hasContent) return const SizedBox.shrink();

    final tier = privilege?.tierLabel;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_versionsTotal != null)
            _ExtraPill(
              key: const ValueKey('song-versions-entry'),
              icon: Icons.library_music_outlined,
              label: '更多版本 $_versionsTotal',
              onTap: _openVersions,
            ),
          if (_mv != null)
            _ExtraPill(
              key: const ValueKey('song-mv-entry'),
              icon: Icons.smart_display_outlined,
              label: 'MV',
              tooltip: _mv!.displayName,
              onTap: _openMv,
            ),
          for (final badge in badges)
            _ExtraPill(
              key: ValueKey('song-privilege-$badge'),
              label: badge,
              tone: badge == tier ? _PillTone.primary : _PillTone.secondary,
              tooltip: badge == tier && privilege?.isFree == true
                  ? '当前歌曲免费播放'
                  : null,
            ),
        ],
      ),
    );
  }
}

// ============================================================================
// 歌曲成绩单
// ============================================================================

class SongRankingSection extends StatefulWidget {
  const SongRankingSection({
    super.key,
    required this.api,
    required this.albumAudioId,
    this.pageSize = 10,
  });

  final MusicApi api;
  final String albumAudioId;
  final int pageSize;

  @override
  State<SongRankingSection> createState() => _SongRankingSectionState();
}

class _SongRankingSectionState extends State<SongRankingSection> {
  SongRankingPage? _summary;
  bool _loadingSummary = false;
  bool _summaryLoaded = false;

  final List<SongRankingItem> _records = [];
  int? _recordsTotal;
  int _page = 0;
  bool _hasMore = false;
  bool _expanded = false;
  bool _loadingRecords = false;
  bool _recordsFailed = false;
  bool _recordsLoaded = false;
  int _requestSerial = 0;

  String get _id => widget.albumAudioId.trim();

  @override
  void initState() {
    super.initState();
    unawaited(_loadSummary());
  }

  Future<void> _loadSummary() async {
    if (_loadingSummary || _summaryLoaded) return;
    if (_id.isEmpty) return;
    _loadingSummary = true;
    try {
      final raw = await widget.api.songRanking(_id);
      final parsed = parseSongRankingPage(raw);
      if (!mounted) return;
      setState(() {
        _summary = (parsed != null && parsed.hasData) ? parsed : null;
        _summaryLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _summary = null;
        _summaryLoaded = true;
      });
    } finally {
      _loadingSummary = false;
    }
  }

  void _toggleExpanded() {
    if (_expanded) {
      setState(() => _expanded = false);
      return;
    }
    setState(() => _expanded = true);
    if (!_recordsLoaded && !_loadingRecords) {
      unawaited(_loadRecords(reset: true));
    }
  }

  Future<void> _loadRecords({required bool reset}) async {
    if (_id.isEmpty) return;
    if (reset) {
      if (_loadingRecords) return;
      final serial = ++_requestSerial;
      setState(() {
        _loadingRecords = true;
        _recordsFailed = false;
        _recordsLoaded = false;
        _records.clear();
        _recordsTotal = null;
        _page = 0;
        _hasMore = false;
      });
      await _fetchRecords(page: 1, serial: serial, reset: true);
    } else {
      if (_loadingRecords || !_hasMore) return;
      final serial = _requestSerial;
      setState(() {
        _loadingRecords = true;
        _recordsFailed = false;
      });
      await _fetchRecords(page: _page + 1, serial: serial, reset: false);
    }
  }

  Future<void> _fetchRecords({
    required int page,
    required int serial,
    required bool reset,
  }) async {
    try {
      final raw = await widget.api.songRankingFilter(
        _id,
        page: page,
        pageSize: widget.pageSize,
      );
      final parsed = parseSongRankingPage(raw);
      if (!mounted || serial != _requestSerial) return;
      if (parsed == null) {
        setState(() {
          _loadingRecords = false;
          _recordsFailed = true;
        });
        return;
      }
      setState(() {
        if (reset) {
          _records
            ..clear()
            ..addAll(parsed.items);
          _recordsLoaded = true;
          _recordsTotal = parsed.total;
        } else {
          final seen = _records.map((e) => e.dedupKey).toSet();
          for (final item in parsed.items) {
            if (seen.add(item.dedupKey)) _records.add(item);
          }
          _recordsTotal ??= parsed.total;
        }
        _page = page;
        final total = _recordsTotal ?? parsed.total;
        _hasMore = total != null
            ? _records.length < total
            : parsed.items.length >= widget.pageSize;
        _loadingRecords = false;
        _recordsFailed = false;
      });
    } catch (_) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _loadingRecords = false;
        _recordsFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    if (summary == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final total = _recordsTotal ?? summary.total;
    final summaryItems = summary.items.take(3).toList();
    final canExpand = summary.items.isNotEmpty || (summary.total ?? 0) > 0;
    if (!canExpand) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppSectionHeader(
            title: '歌曲成绩单',
            action: total != null && total > 0
                ? Text(
                    '共 $total 条上榜记录',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  )
                : null,
          ),
          const SizedBox(height: AppSpacing.md),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 收起态展示概览；展开后用去重后的完整上榜记录替换摘要，
                // 避免概览条目与筛选明细重复渲染同一榜单。
                if (!_expanded)
                  for (var i = 0; i < summaryItems.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        color: colorScheme.outlineVariant.withValues(alpha: .6),
                      ),
                    _RankingRow(item: summaryItems[i], colorScheme: colorScheme),
                  ],
                if (canExpand)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('song-ranking-toggle'),
                      onPressed: _toggleExpanded,
                      icon: Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 20,
                      ),
                      label: Text(_expanded ? '收起上榜记录' : '查看上榜记录'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ),
                if (_expanded) _buildExpanded(context, colorScheme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpanded(BuildContext context, ColorScheme colorScheme) {
    final theme = Theme.of(context);
    final mutedStyle = theme.textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    if (_loadingRecords && _records.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_recordsFailed && _records.isEmpty) {
      return Center(
        child: TextButton.icon(
          key: const ValueKey('song-ranking-retry'),
          onPressed: () => unawaited(_loadRecords(reset: true)),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('上榜记录加载失败，点击重试'),
        ),
      );
    }
    // 明细去重：同一条榜单记录在分页/聚合展开中只展示一次。
    final records = <SongRankingItem>[];
    final seen = <String>{};
    for (final item in _records) {
      if (seen.add(item.dedupKey)) records.add(item);
    }
    if (records.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Text('暂无上榜记录', style: mutedStyle),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(
          height: 1,
          color: colorScheme.outlineVariant.withValues(alpha: .6),
        ),
        for (final item in records)
          _RankingRow(item: item, colorScheme: colorScheme, dense: true),
        if (_recordsFailed)
          Center(
            child: TextButton.icon(
              key: const ValueKey('song-ranking-retry-more'),
              onPressed: () => unawaited(_loadRecords(reset: false)),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('加载失败，点击重试'),
            ),
          )
        else if (_hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Center(
              child: OutlinedButton(
                key: const ValueKey('song-ranking-load-more'),
                onPressed: _loadingRecords
                    ? null
                    : () => unawaited(_loadRecords(reset: false)),
                child: _loadingRecords
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('加载更多'),
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Center(child: Text('没有更多上榜记录', style: mutedStyle)),
          ),
      ],
    );
  }
}

class _RankingRow extends StatelessWidget {
  const _RankingRow({
    required this.item,
    required this.colorScheme,
    this.dense = false,
  });

  final SongRankingItem item;
  final ColorScheme colorScheme;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rankNo = item.rankNo;
    final topRank = rankNo != null && rankNo > 0 && rankNo <= 3;
    final subtitleParts = <String>[
      if (item.period?.isNotEmpty ?? false) item.period!,
      if (item.date?.isNotEmpty ?? false) item.date!,
      if (item.score?.isNotEmpty ?? false) '指数 ${item.score}',
      if (item.extra?.isNotEmpty ?? false) item.extra!,
    ];
    final trailingParts = <String>[];
    if (rankNo != null) trailingParts.add('第$rankNo名');
    final change = item.rankChange;
    if (change != null) {
      trailingParts.add(
        change > 0
            ? '↑$change'
            : change < 0
            ? '↓${change.abs()}'
            : '持平',
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: dense ? 8 : 10),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: topRank
                  ? colorScheme.primaryContainer
                  : colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              Icons.emoji_events_rounded,
              size: 16,
              color: topRank
                  ? colorScheme.onPrimaryContainer
                  : colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.rankName ?? '上榜记录',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitleParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailingParts.isNotEmpty) ...[
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Text(
                trailingParts.join(' '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ============================================================================
// K 歌 / 伴奏
// ============================================================================

class SongKtvSection extends StatefulWidget {
  const SongKtvSection({super.key, required this.api, required this.song});

  final MusicApi api;
  final Song song;

  @override
  State<SongKtvSection> createState() => _SongKtvSectionState();
}

class _SongKtvSectionState extends State<SongKtvSection> {
  SongAccompanyInfo? _accompany;
  int? _ktvTotal;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  String? _fileName(Song song) {
    final title = (song.rawTitle ?? song.title).trim();
    if (title.isEmpty) return null;
    final artist = song.artist.trim();
    if (artist.isEmpty || artist == '未知艺人') return title;
    return '$artist - $title';
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final song = widget.song;
    if (song.source != SongSource.kugou) return;
    final hash = song.hash.trim();
    if (hash.isEmpty) return;

    SongAccompanyInfo? accompany;
    try {
      final raw = await widget.api.audioAccompanyMatching(
        hash,
        mixId: int.tryParse(song.albumAudioId?.trim() ?? ''),
        fileName: _fileName(song),
      );
      accompany = parseAccompanyMatching(raw);
    } catch (_) {
      accompany = null;
    }
    if (!mounted) return;
    if (accompany != null && accompany.hasData) {
      setState(() => _accompany = accompany);
    }

    final songId =
        accompany?.songId ??
        int.tryParse(song.albumAudioId?.trim() ?? '') ??
        int.tryParse(song.id.trim()) ??
        0;
    final songHash =
        (accompany?.songHash?.trim().isNotEmpty ?? false)
        ? accompany!.songHash!.trim()
        : hash;
    final singerName =
        (accompany?.singerName?.trim().isNotEmpty ?? false)
        ? accompany!.singerName!.trim()
        : song.artist.replaceAll(' / ', '、');
    try {
      final raw = await widget.api.audioKtvTotal(
        songId: songId,
        songHash: songHash,
        singerName: singerName,
      );
      final total = parseAudioKtvTotal(raw);
      if (!mounted || total == null) return;
      setState(() => _ktvTotal = total);
    } catch (_) {
      // 失败静默：不展示 K 歌数。
    }
  }

  @override
  Widget build(BuildContext context) {
    final accompany = _accompany;
    final ktvTotal = _ktvTotal;
    final hasKtv = ktvTotal != null && ktvTotal > 0;
    final hasAccompany = accompany?.hasData ?? false;
    if (!hasKtv && !hasAccompany) return const SizedBox.shrink();

    final colorScheme = Theme.of(context).colorScheme;
    final accompanyTip = accompany?.fileName?.trim();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionHeader(title: 'K歌伴奏'),
          const SizedBox(height: AppSpacing.md),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (hasKtv)
                  _ExtraPill(
                    key: const ValueKey('song-ktv-total'),
                    icon: Icons.mic_none_rounded,
                    label: 'K歌版 $ktvTotal 个',
                    tone: _PillTone.secondary,
                  ),
                if (hasAccompany)
                  _ExtraPill(
                    key: const ValueKey('song-accompany'),
                    icon: Icons.queue_music_rounded,
                    label: '伴奏已匹配',
                    tone: _PillTone.neutral,
                    tooltip: accompanyTip,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 歌曲 / 歌手图片
// ============================================================================

class SongImagesSection extends StatefulWidget {
  const SongImagesSection({super.key, required this.api, required this.song});

  final MusicApi api;
  final Song song;

  @override
  State<SongImagesSection> createState() => _SongImagesSectionState();
}

class _SongImagesSectionState extends State<SongImagesSection> {
  final List<SongImageItem> _images = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final song = widget.song;
    if (song.source != SongSource.kugou) return;
    final hash = song.hash.trim();
    if (hash.isEmpty) return;
    final albumAudioId = song.albumAudioId?.trim();
    final results = await Future.wait([
      _fetch(
        () => widget.api.songImages(
          hash,
          albumIds: song.albumId,
          albumAudioIds: (albumAudioId != null && albumAudioId.isNotEmpty)
              ? albumAudioId
              : song.id,
          count: 8,
        ),
      ),
      _fetch(
        () => widget.api.audioImages(
          hash,
          audioIds: song.id,
          albumAudioIds: (albumAudioId != null && albumAudioId.isNotEmpty)
              ? albumAudioId
              : song.id,
          fileNames: song.title,
          count: 8,
        ),
      ),
    ]);
    if (!mounted) return;
    final merged = <SongImageItem>[];
    final seen = <String>{};
    for (final list in results) {
      for (final item in list) {
        if (seen.add(item.url)) merged.add(item);
      }
    }
    if (merged.isEmpty) return;
    setState(() {
      _images
        ..clear()
        ..addAll(merged.take(12));
    });
  }

  Future<List<SongImageItem>> _fetch(
    Future<Map<String, dynamic>> Function() call,
  ) async {
    try {
      final raw = await call();
      return parseSongImageList(raw, limit: 8);
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_images.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSectionHeader(title: '歌手与歌曲图片'),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: 128,
            child: ListView.separated(
              key: const PageStorageKey('song-images-rail'),
              scrollDirection: Axis.horizontal,
              itemCount: _images.length,
              separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
              itemBuilder: (context, index) {
                final image = _images[index];
                final artwork = SizedBox(
                  width: 100,
                  height: 128,
                  child: Artwork(
                    key: ValueKey('song-image-$index'),
                    url: image.url,
                    size: double.infinity,
                    borderRadius: AppRadius.md,
                    icon: Icons.image_outlined,
                  ),
                );
                final caption = image.caption?.trim();
                if (caption == null || caption.isEmpty) return artwork;
                return Tooltip(message: caption, child: artwork);
              },
            ),
          ),
        ],
      ),
    );
  }
}
