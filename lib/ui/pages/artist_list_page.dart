import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../core/api_client.dart';
import '../../models/artist_extras.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artist_extras_widgets.dart';
import '../widgets/artwork.dart';
import 'artist_detail_page.dart';

/// 歌手分类 / 全部歌手浏览页。
///
/// 数据走 MusicApi.artistLists（GET /artist/lists），支持分类 / 性别 / 音乐人
/// 筛选；接口没有 page 参数，翻页通过逐次增大 hotSize 重新拉取并追加去重实现。
class ArtistListPage extends StatefulWidget {
  const ArtistListPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.initialType = 0,
    this.initialSexType = 0,
    this.initialMusician = 0,
    this.pageSize = 30,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final int initialType;
  final int initialSexType;
  final int initialMusician;
  final int pageSize;

  @override
  State<ArtistListPage> createState() => _ArtistListPageState();
}

class _ArtistListPageState extends State<ArtistListPage> {
  final ScrollController _scrollController = ScrollController();
  List<ArtistListEntry> _artists = const [];
  List<ArtistListFilterOption> _typeOptions = const [];
  List<ArtistListFilterOption> _sexOptions = const [];
  int? _total;
  late int _type;
  late int _sexType;
  late int _musician;
  late int _hotSize;
  bool _hasMore = false;
  bool _initialLoading = true;
  bool _loadingMore = false;
  bool _loaded = false;
  String? _error;
  String? _loadMoreError;
  int _epoch = 0;
  DateTime? _lastNavAt;

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _sexType = widget.initialSexType;
    _musician = widget.initialMusician;
    _hotSize = widget.pageSize;
    _scrollController.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    _epoch++;
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  String get _envelopeFailureMessage =>
      friendlyServiceErrorMessage(ApiException('歌手列表加载失败'));

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (!_loaded || !_hasMore || _initialLoading || _loadingMore) return;
    if (_loadMoreError != null) return;
    if (_scrollController.position.extentAfter < 360) {
      _load(reset: false);
    }
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (_loadingMore || _initialLoading || !_hasMore)) return;
    final targetHotSize = reset ? widget.pageSize : _hotSize + widget.pageSize;
    final epoch = reset ? ++_epoch : _epoch;
    final type = _type;
    final sexType = _sexType;
    final musician = _musician;
    if (reset) {
      setState(() {
        _initialLoading = true;
        _loadingMore = false;
        _error = null;
        _loadMoreError = null;
        _artists = const [];
        _hasMore = false;
        _total = null;
        _hotSize = widget.pageSize;
        _loaded = false;
      });
    } else {
      setState(() {
        _loadingMore = true;
        _loadMoreError = null;
      });
    }

    try {
      final raw = await widget.api.artistLists(
        musician: musician,
        sexType: sexType,
        type: type,
        hotSize: targetHotSize,
      );
      if (!mounted || epoch != _epoch) return;
      if (type != _type || sexType != _sexType || musician != _musician) {
        return;
      }
      final result = parseArtistLists(raw, requestedHotSize: targetHotSize);
      if (result == null) {
        _applyFailure(reset, _envelopeFailureMessage);
        return;
      }
      setState(() {
        final merged = reset
            ? <ArtistListEntry>[]
            : List<ArtistListEntry>.of(_artists);
        final keys = merged.map((artist) => artist.dedupKey).toSet();
        var added = 0;
        for (final artist in result.artists) {
          if (keys.add(artist.dedupKey)) {
            merged.add(artist);
            added++;
          }
        }
        _artists = merged;
        _hotSize = targetHotSize;
        _total = result.total ?? (reset ? null : _total);
        _loaded = true;
        _initialLoading = false;
        _loadingMore = false;
        _error = null;
        _loadMoreError = null;
        if (result.typeOptions.isNotEmpty) {
          _typeOptions = result.typeOptions;
        }
        if (result.sexOptions.isNotEmpty) {
          _sexOptions = result.sexOptions;
        }
        if (reset) {
          _hasMore = result.hasMore;
        } else {
          // 增大 hotSize 后没有拿到任何新条目：视为已经到底，避免死循环。
          _hasMore = added > 0 && result.hasMore;
        }
      });
    } catch (error) {
      if (!mounted || epoch != _epoch) return;
      _applyFailure(reset, friendlyServiceErrorMessage(error));
    }
  }

  void _applyFailure(bool reset, String message) {
    if (!mounted) return;
    setState(() {
      if (reset) {
        _initialLoading = false;
        _error = message;
        _loaded = false;
      } else {
        _loadingMore = false;
        _loadMoreError = message;
      }
    });
  }

  void _onTypeSelected(int value) {
    if (value == _type) return;
    setState(() => _type = value);
    _load(reset: true);
  }

  void _onSexSelected(int value) {
    if (value == _sexType) return;
    setState(() => _sexType = value);
    _load(reset: true);
  }

  void _onMusicianSelected(int value) {
    final normalized = value == 1 ? 1 : 0;
    if (normalized == _musician) return;
    setState(() => _musician = normalized);
    _load(reset: true);
  }

  void _resetFilters() {
    if (_type == 0 && _sexType == 0 && _musician == 0) return;
    setState(() {
      _type = 0;
      _sexType = 0;
      _musician = 0;
    });
    _load(reset: true);
  }

  void _openArtist(ArtistListEntry artist) {
    final now = DateTime.now();
    final last = _lastNavAt;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 600)) {
      return;
    }
    _lastNavAt = now;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          artist: ArtistRef(
            id: artist.id,
            name: artist.name,
            avatarUrl: artist.avatarUrl,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: const Text('歌手分类'),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        foregroundColor: colorScheme.onSurface,
      ),
      body: AdaptiveContentPadding(
        child: Column(
          children: [
            _buildFilters(context),
            Expanded(child: _buildContent(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final typeOptions = _typeOptions.isEmpty
        ? kArtistTypeFilterOptions
        : _typeOptions;
    final sexOptions = _sexOptions.isEmpty
        ? kArtistSexFilterOptions
        : _sexOptions;
    final selectedType = _type.toString();
    final selectedSex = _sexType.toString();
    final selectedMusician = _musician.toString();
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outlineVariant.withValues(
              alpha: isDark ? .20 : .40,
            ),
            width: 1,
          ),
        ),
      ),
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ArtistChipBar(
            prefixLabel: '分类',
            options: [
              for (final option in typeOptions)
                ArtistChipOption(
                  value: option.value.toString(),
                  label: option.label,
                ),
            ],
            selectedValue: selectedType,
            onSelected: (value) => _onTypeSelected(int.tryParse(value) ?? 0),
            keyPrefix: 'artist-list-type',
          ),
          const SizedBox(height: 8),
          ArtistChipBar(
            prefixLabel: '性别',
            options: [
              for (final option in sexOptions)
                ArtistChipOption(
                  value: option.value.toString(),
                  label: option.label,
                ),
            ],
            selectedValue: selectedSex,
            onSelected: (value) => _onSexSelected(int.tryParse(value) ?? 0),
            keyPrefix: 'artist-list-sex',
          ),
          const SizedBox(height: 8),
          ArtistChipBar(
            prefixLabel: '身份',
            options: const [
              ArtistChipOption(value: '0', label: '全部'),
              ArtistChipOption(
                value: '1',
                label: '音乐人',
                icon: Icons.music_note_rounded,
              ),
            ],
            selectedValue: selectedMusician,
            onSelected: (value) =>
                _onMusicianSelected(int.tryParse(value) ?? 0),
            keyPrefix: 'artist-list-musician',
          ),
        ],
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    if (_initialLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return AppErrorView(
        title: '歌手列表加载失败',
        message: _error!,
        onRetry: () => _load(reset: true),
      );
    }
    if (_artists.isEmpty) {
      final filtered = _type != 0 || _sexType != 0 || _musician != 0;
      return AppEmptyState(
        icon: Icons.person_search_rounded,
        title: '暂无歌手',
        subtitle: filtered ? '换个分类或筛选条件试试' : '稍后再来看看吧',
        action: filtered
            ? TextButton(onPressed: _resetFilters, child: const Text('重置筛选'))
            : null,
      );
    }
    return CustomScrollView(
      key: const ValueKey('artist-list-scroll'),
      controller: _scrollController,
      slivers: [
        SliverLayoutBuilder(
          builder: (context, constraints) {
            final side = isDesktopFormFactor ? 20.0 : 16.0;
            final contentWidth = constraints.crossAxisExtent - side * 2;
            const spacing = 12.0;
            final columns = _gridColumns(contentWidth);
            final textScale =
                MediaQuery.textScalerOf(context).scale(13.0) / 13.0;
            final cellExtent = 108.0 + 36.0 * textScale;
            return SliverPadding(
              padding: EdgeInsets.fromLTRB(side, 12, side, 0),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: spacing,
                  mainAxisExtent: cellExtent,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  final artist = _artists[index];
                  final artistId = artist.id;
                  final cardKey = artistId.isNotEmpty
                      ? 'artist-list-card-$artistId'
                      : 'artist-list-card-$index';
                  return _ArtistListCard(
                    key: ValueKey(cardKey),
                    artist: artist,
                    onTap: () => _openArtist(artist),
                  );
                }, childCount: _artists.length),
              ),
            );
          },
        ),
        SliverToBoxAdapter(
          child: ArtistExtrasLoadMoreFooter(
            hasMore: _hasMore,
            loading: _loadingMore,
            errorMessage: _loadMoreError,
            onLoadMore: () => _load(reset: false),
            onRetry: () => _load(reset: false),
            moreLabel: '加载更多歌手',
            endLabel: '已加载全部歌手',
          ),
        ),
      ],
    );
  }

  int _gridColumns(double contentWidth) {
    if (contentWidth <= 0) return 2;
    return (contentWidth / 180).floor().clamp(2, 10);
  }
}

class _ArtistListCard extends StatelessWidget {
  const _ArtistListCard({super.key, required this.artist, required this.onTap});

  final ArtistListEntry artist;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Material(
      color: colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Artwork(
                url: artist.avatarUrl,
                size: 72,
                borderRadius: 36,
                icon: Icons.person_rounded,
              ),
              const SizedBox(height: 10),
              Text(
                artist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _artistSubtitle(artist),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _artistSubtitle(ArtistListEntry artist) {
  final parts = <String>[];
  if (artist.songCount != null && artist.songCount! > 0) {
    final count = artist.songCount!;
    parts.add('$count 首歌曲');
  }
  if (artist.area != null && artist.area!.trim().isNotEmpty) {
    parts.add(artist.area!.trim());
  }
  if (parts.isNotEmpty) return parts.join(' · ');
  if (artist.description != null && artist.description!.trim().isNotEmpty) {
    return artist.description!.trim();
  }
  if (artist.albumCount != null && artist.albumCount! > 0) {
    final count = artist.albumCount!;
    return '$count 张专辑';
  }
  return '歌手';
}
