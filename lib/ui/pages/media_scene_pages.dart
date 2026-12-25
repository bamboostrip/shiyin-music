import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../models/song.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/media_paged_view.dart';
import '../widgets/media_section_widgets.dart';

/// 场景详情页（`sceneLists` 分类 → 场景）。
///
/// 四个 Tab 各自独立加载 / 分页 / 重试 / 空态（仅当前 Tab 激活加载）：
/// - 场景音乐：`sceneMusic(sceneId)` 推荐歌曲；
/// - 音频列表：`sceneAudioList(sceneId)` 场景音频；
/// - 场景模块：`sceneModule(sceneId)` 模块列表 → [MediaSceneModulePage]
///   （模块内用 `sceneModuleInfo` 取标签、`sceneAudioList(moduleId, tag)` 取歌曲）；
/// - 讨论区：`sceneListsV2(sceneId, sort)`，支持 推荐 / 最热 / 最新 切换。
class MediaSceneDetailPage extends StatefulWidget {
  const MediaSceneDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.sceneId,
    this.sceneName,
    this.pageSize = 30,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String sceneId;
  final String? sceneName;
  final int pageSize;

  @override
  State<MediaSceneDetailPage> createState() => _MediaSceneDetailPageState();
}

class _MediaSceneDetailPageState extends State<MediaSceneDetailPage>
    with SingleTickerProviderStateMixin {
  static const List<String> _tabLabels = ['场景音乐', '音频列表', '场景模块', '讨论区'];

  late final TabController _tabController;
  int _tabIndex = 0;
  String _sort = 'rec';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabLabels.length, vsync: this);
    _tabController.addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabController.index == _tabIndex) return;
    setState(() => _tabIndex = _tabController.index);
  }

  String? _songKey(Song song) => song.hash.isNotEmpty
      ? 'h:${song.hash}'
      : (song.albumAudioId ?? song.id);

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final rawTitle = widget.sceneName?.trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : '场景详情';
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelColor: colorScheme.primary,
          unselectedLabelColor: colorScheme.onSurfaceVariant,
          indicatorColor: colorScheme.primary,
          tabs: [for (final label in _tabLabels) Tab(text: label)],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          MediaPagedView<Song>(
            key: const ValueKey('media_scene_music'),
            active: _tabIndex == 0,
            refreshIndicatorKey: const ValueKey('media_scene_music_refresh'),
            fetch: (page, pageSize) => widget.api.sceneMusic(
              widget.sceneId,
              page: page,
              pageSize: pageSize,
            ),
            parse: parseMediaSongResult,
            pageSize: widget.pageSize,
            emptyIcon: Icons.music_note_rounded,
            emptyTitle: '暂无场景音乐',
            emptySubtitle: '这个场景暂时没有推荐歌曲，下拉可刷新',
            keyOf: _songKey,
            itemBuilder: (context, song, index, items) => MediaSongRow(
              song: song,
              queue: items,
              player: widget.player,
            ),
          ),
          MediaPagedView<Song>(
            key: const ValueKey('media_scene_audio'),
            active: _tabIndex == 1,
            refreshIndicatorKey: const ValueKey('media_scene_audio_refresh'),
            fetch: (page, pageSize) => widget.api.sceneAudioList(
              widget.sceneId,
              page: page,
              pageSize: pageSize,
            ),
            parse: parseMediaSongResult,
            pageSize: widget.pageSize,
            emptyIcon: Icons.queue_music_rounded,
            emptyTitle: '暂无场景音频',
            emptySubtitle: '这个场景暂时没有音频内容，下拉可刷新',
            keyOf: _songKey,
            itemBuilder: (context, song, index, items) => MediaSongRow(
              song: song,
              queue: items,
              player: widget.player,
            ),
          ),
          MediaPagedView<MediaSceneModule>(
            key: const ValueKey('media_scene_modules'),
            active: _tabIndex == 2,
            refreshIndicatorKey: const ValueKey('media_scene_modules_refresh'),
            singlePage: true,
            fetch: (page, pageSize) => widget.api.sceneModule(widget.sceneId),
            parse: parseMediaSceneModules,
            emptyIcon: Icons.widgets_outlined,
            emptyTitle: '暂无场景模块',
            emptySubtitle: '这个场景暂时没有分类模块，下拉可刷新',
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            separator: const SizedBox(height: AppSpacing.sm),
            keyOf: (module) => module.id,
            itemBuilder: (context, module, index, items) => MediaListCard(
              title: module.title,
              subtitle: module.subtitle,
              coverUrl: module.coverUrl,
              icon: Icons.widgets_outlined,
              onTap: () => _openModule(module),
            ),
          ),
          _buildDiscussTab(),
        ],
      ),
    );
  }

  Widget _buildDiscussTab() {
    return Column(
      children: [
        _buildSortBar(),
        Expanded(
          child: MediaPagedView<MediaSceneFeedItem>(
            key: ValueKey('media_scene_feed_$_sort'),
            active: _tabIndex == 3,
            refreshIndicatorKey: const ValueKey('media_scene_feed_refresh'),
            fetch: (page, pageSize) => widget.api.sceneListsV2(
              widget.sceneId,
              page: page,
              pageSize: pageSize,
              sort: _sort,
            ),
            parse: parseMediaSceneFeed,
            pageSize: widget.pageSize,
            emptyIcon: Icons.forum_outlined,
            emptyTitle: '暂无讨论内容',
            emptySubtitle: '换个排序或下拉刷新试试',
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            separator: const SizedBox(height: AppSpacing.sm),
            keyOf: (item) => item.id.isNotEmpty ? 'id:${item.id}' : null,
            itemBuilder: (context, item, index, items) => MediaFeedCard(item: item),
          ),
        ),
      ],
    );
  }

  Widget _buildSortBar() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: SegmentedButton<String>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'rec', label: Text('推荐')),
          ButtonSegment(value: 'hot', label: Text('最热')),
          ButtonSegment(value: 'new', label: Text('最新')),
        ],
        selected: {_sort},
        onSelectionChanged: (selection) {
          if (selection.isEmpty || selection.first == _sort) return;
          setState(() => _sort = selection.first);
        },
      ),
    );
  }

  void _openModule(MediaSceneModule module) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaSceneModulePage(
          api: widget.api,
          player: widget.player,
          sceneId: widget.sceneId,
          moduleId: module.id,
          moduleName: module.title,
        ),
      ),
    );
  }
}

/// 场景模块页：`sceneModuleInfo(sceneId, moduleId)` 取模块标签（可切换筛选），
/// `sceneAudioList(sceneId, moduleId, tag)` 分页取模块歌曲并支持播放。
///
/// 模块信息与歌曲列表相互独立：模块信息失败只显示行内重试，不阻断歌曲加载；
/// 切换标签时以新的 key 重建分页视图，旧请求响应随旧 State 销毁自动丢弃。
class MediaSceneModulePage extends StatefulWidget {
  const MediaSceneModulePage({
    super.key,
    required this.api,
    required this.player,
    required this.sceneId,
    required this.moduleId,
    this.moduleName,
    this.pageSize = 30,
  });

  final MusicApi api;
  final PlayerController player;
  final String sceneId;
  final String moduleId;
  final String? moduleName;
  final int pageSize;

  @override
  State<MediaSceneModulePage> createState() => _MediaSceneModulePageState();
}

class _MediaSceneModulePageState extends State<MediaSceneModulePage> {
  MediaSectionLoad<MediaSceneModuleInfo> _info =
      const MediaSectionLoad<MediaSceneModuleInfo>.loading();
  int _infoGen = 0;
  String? _selectedTagId;

  @override
  void initState() {
    super.initState();
    _loadInfo();
  }

  @override
  void dispose() {
    _infoGen++;
    super.dispose();
  }

  Future<void> _loadInfo({bool silent = false}) async {
    final gen = ++_infoGen;
    if (!silent) {
      setState(
        () => _info = const MediaSectionLoad<MediaSceneModuleInfo>.loading(),
      );
    }
    final result = await loadMediaSection<MediaSceneModuleInfo>(
      request: () =>
          widget.api.sceneModuleInfo(widget.sceneId, widget.moduleId),
      parse: parseMediaSceneModuleInfo,
      isEmpty: (info) => info.isEmpty,
    );
    if (!mounted || gen != _infoGen) return;
    setState(() => _info = result);
  }

  void _selectTag(String? tagId) {
    if (_selectedTagId == tagId) return;
    setState(() => _selectedTagId = tagId);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final info = _info.data;
    final rawTitle = info?.module?.title.trim() ?? '';
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : ((widget.moduleName?.trim().isNotEmpty ?? false)
              ? widget.moduleName!.trim()
              : '场景模块');
    final description = info?.module?.description?.trim() ?? '';
    final tags = info?.tags ?? const <MediaSceneTag>[];
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_info.status == MediaSectionStatus.loading)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '正在加载模块标签…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          if (_info.status == MediaSectionStatus.failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: MediaInlineRetry(
                message:
                    '模块信息加载失败，${friendlyServiceErrorMessage(_info.message ?? '')}',
                onRetry: () => _loadInfo(),
              ),
            ),
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Text(
                description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ),
          if (tags.isNotEmpty) _buildTagChips(tags),
          Expanded(
            child: MediaPagedView<Song>(
              key: ValueKey(
                'media_scene_module_audio_${widget.moduleId}_${_selectedTagId ?? 'all'}',
              ),
              refreshIndicatorKey: const ValueKey('media_scene_module_refresh'),
              fetch: (page, pageSize) => widget.api.sceneAudioList(
                widget.sceneId,
                moduleId: widget.moduleId,
                tag: _selectedTagId,
                page: page,
                pageSize: pageSize,
              ),
              parse: parseMediaSongResult,
              pageSize: widget.pageSize,
              emptyIcon: Icons.queue_music_rounded,
              emptyTitle: '该模块暂无音频',
              emptySubtitle: '换个标签或下拉刷新试试',
              onRefresh: () => _loadInfo(silent: true),
              keyOf: (song) => song.hash.isNotEmpty
                  ? 'h:${song.hash}'
                  : (song.albumAudioId ?? song.id),
              itemBuilder: (context, song, index, items) => MediaSongRow(
                song: song,
                queue: items,
                player: widget.player,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTagChips(List<MediaSceneTag> tags) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Row(
        children: [
          ChoiceChip(
            label: const Text('全部'),
            selected: _selectedTagId == null,
            onSelected: (_) => _selectTag(null),
          ),
          for (final tag in tags)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: ChoiceChip(
                label: Text(tag.name),
                selected: _selectedTagId == tag.id,
                onSelected: (_) => _selectTag(tag.id),
              ),
            ),
        ],
      ),
    );
  }
}
