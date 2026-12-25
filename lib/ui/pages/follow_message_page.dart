import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/model_parsing.dart';
import '../../models/song.dart';
import '../../models/user_activity.dart';
import '../../services/music_api.dart';
import '../../services/server_clock.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_section.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';
import 'login_page.dart';

/// 关注消息页面：展示某位已关注歌手的新歌消息/动态。
///
/// - 构造参数 [artistId] 由歌手页等入口直接传入；从通用入口进入时可留空，
///   页面提供按歌手 ID 查询的轻量输入引导，查询后可切换歌手。
/// - 未登录展示登录引导；登录/切号后自动重新加载并丢弃旧响应。
/// - 严格区分失败信封与空数据；支持刷新、失败重试。
/// - 消息若可映射为 [Song]（带 hash 与标题），点击即可播放。
/// - 相对时间使用 [ServerClock] 校准后的时间展示。
class FollowMessagePage extends StatefulWidget {
  const FollowMessagePage({
    super.key,
    required this.api,
    required this.auth,
    this.player,
    this.artistId = '',
    this.artistName,
    this.clock,
    this.pageSize = 30,
    this.loginPageBuilder,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController? player;

  /// 目标歌手 ID；为空时展示按歌手 ID 查询的输入引导。
  final String artistId;

  /// 可选歌手名，仅用于列表头部展示。
  final String? artistName;
  final ServerClock? clock;
  final int pageSize;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  @override
  State<FollowMessagePage> createState() => _FollowMessagePageState();
}

class _FollowMessagePageState extends State<FollowMessagePage> {
  final TextEditingController _artistController = TextEditingController();
  final List<FollowMessageItem> _items = <FollowMessageItem>[];
  late final ServerClock _clock;
  late String _artistId;

  bool _loading = false;
  String? _error;
  int _requestSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;

  @override
  void initState() {
    super.initState();
    _clock = widget.clock ?? ServerClock.instance;
    _artistId = widget.artistId.trim();
    _artistController.text = _artistId;
    _lastLoggedIn = _authIsLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    widget.auth.addListener(_onAuthChanged);
    if (_lastLoggedIn && _artistId.isNotEmpty) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    _artistController.dispose();
    super.dispose();
  }

  /// 防御式读取登录态：部分测试 Fake 未实现这些字段，统一按未登录处理。
  bool _authIsLoggedIn() {
    try {
      return widget.auth.isLoggedIn;
    } catch (_) {
      return false;
    }
  }

  String? _authUserId() {
    try {
      return widget.auth.currentUserId;
    } catch (_) {
      return null;
    }
  }

  int? _authIdentityRevision() {
    try {
      return widget.auth.identityRevision;
    } catch (_) {
      return null;
    }
  }

  void _onAuthChanged() {
    final loggedIn = _authIsLoggedIn();
    final userId = _authUserId();
    final revision = _authIdentityRevision();
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    // 身份变化：作废在途请求与旧账号数据。
    _requestSerial++;
    if (mounted) {
      setState(() {
        _items.clear();
        _loading = false;
        _error = null;
      });
    }
    if (loggedIn && _artistId.isNotEmpty) {
      unawaited(_load());
    }
  }

  void _triggerClock() {
    unawaited(
      _clock.ensureSynced(api: widget.api).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  Future<void> _load() async {
    final artistId = _artistId;
    if (!_authIsLoggedIn() || artistId.isEmpty) return;
    final serial = ++_requestSerial;
    setState(() {
      _loading = true;
      _error = null;
    });
    _triggerClock();
    try {
      final raw = await widget.api.userFollowMessage(
        artistId,
        pageSize: widget.pageSize,
      );
      if (!mounted || serial != _requestSerial) return;
      final result = parseFollowMessageResponse(raw);
      if (!result.isSuccess) {
        final message = result.errorMessage?.trim();
        setState(() {
          _loading = false;
          _items.clear();
          _error = (message != null && message.isNotEmpty)
              ? message
              : '加载失败，请稍后重试';
        });
        return;
      }
      setState(() {
        _loading = false;
        _error = null;
        _items
          ..clear()
          ..addAll(result.items);
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _loading = false;
        _items.clear();
        _error = friendlyServiceErrorMessage(error);
      });
    }
  }

  void _submitArtistId() {
    final id = _artistController.text.trim();
    if (id.isEmpty) {
      Toast.info('请输入歌手 ID');
      return;
    }
    FocusScope.of(context).unfocus();
    if (id == _artistId) {
      if (!_loading && _error != null) unawaited(_load());
      return;
    }
    setState(() {
      _artistId = id;
      _items.clear();
      _error = null;
      _loading = false;
    });
    unawaited(_load());
  }

  void _changeArtist() {
    _requestSerial++;
    setState(() {
      _artistId = '';
      _items.clear();
      _error = null;
      _loading = false;
    });
  }

  Future<void> _goLogin() async {
    final wasLoggedIn = _authIsLoggedIn();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    if (_authIsLoggedIn() && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _authUserId();
      _lastRevision = _authIdentityRevision();
      if (_artistId.isNotEmpty) unawaited(_load());
    }
  }

  void _play(FollowMessageItem item, Song song) {
    final player = widget.player;
    if (player == null) return;
    if (openPlayerIfSameSong(
      context,
      player: player,
      auth: widget.auth,
      song: song,
    )) {
      return;
    }
    final queue = <Song>[];
    for (final other in _items) {
      final mapped = other.toSong();
      if (mapped != null) queue.add(mapped);
    }
    if (!queue.any((s) => s.hash == song.hash && s.id == song.id)) {
      queue.add(song);
    }
    unawaited(player.playSong(song, queue: queue));
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _authIsLoggedIn();
    final hasFixedArtist = widget.artistId.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('关注消息'),
        actions: [
          if (loggedIn && _artistId.isNotEmpty && !hasFixedArtist)
            IconButton(
              tooltip: '切换歌手',
              onPressed: _changeArtist,
              icon: const Icon(Icons.person_search_rounded),
            ),
          if (loggedIn && _artistId.isNotEmpty)
            IconButton(
              tooltip: '刷新',
              onPressed: _loading ? null : () => unawaited(_load()),
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: AdaptiveContentPadding(
        child: loggedIn
            ? _buildLoggedInBody(context)
            : _buildLoginGuide(context),
      ),
    );
  }

  Widget _buildLoginGuide(BuildContext context) {
    return AppEmptyState(
      icon: Icons.notifications_active_outlined,
      title: '登录后查看关注消息',
      subtitle: '登录酷狗账号后，可查看关注歌手的新歌与动态消息',
      action: FilledButton.tonalIcon(
        onPressed: _goLogin,
        icon: const Icon(Icons.login_rounded),
        label: const Text('去登录'),
      ),
    );
  }

  Widget _buildLoggedInBody(BuildContext context) {
    if (_artistId.isEmpty) return _buildArtistInputGuide(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    final error = _error;
    if (error != null) {
      return AppErrorView(message: error, onRetry: () => unawaited(_load()));
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: AppEmptyState(
                  icon: Icons.notifications_none_rounded,
                  title: '暂无关注消息',
                  subtitle: '这位歌手最近还没有新歌或动态消息，稍后再来看看',
                  action: FilledButton.tonalIcon(
                    onPressed: () => unawaited(_load()),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('刷新'),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    final now = _clock.now();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.xl * 2 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _buildArtistHeader(context),
          for (final item in _items)
            _FollowMessageCard(
              item: item,
              now: now,
              onTap: widget.player == null || item.toSong() == null
                  ? null
                  : () => _play(item, item.toSong()!),
            ),
        ],
      ),
    );
  }

  Widget _buildArtistHeader(BuildContext context) {
    final name = widget.artistName?.trim();
    final label = (name != null && name.isNotEmpty) ? name : '歌手 $_artistId';
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: AppSectionHeader(title: label),
    );
  }

  Widget _buildArtistInputGuide(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.xl,
          AppSpacing.xl,
          AppSpacing.xl + MediaQuery.paddingOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.notifications_active_outlined,
                size: 56,
                color: colorScheme.primary,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                '查看关注消息',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '输入你关注的歌手 ID，查看这位歌手的新歌与动态消息',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              TextField(
                key: const ValueKey('follow-message-artist-input'),
                controller: _artistController,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _submitArtistId(),
                decoration: InputDecoration(
                  labelText: '歌手 ID',
                  hintText: '例如 3520',
                  prefixIcon: const Icon(Icons.person_search_rounded),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _submitArtistId,
                  icon: const Icon(Icons.search_rounded),
                  label: const Text('查看消息'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FollowMessageCard extends StatelessWidget {
  const _FollowMessageCard({
    required this.item,
    required this.now,
    required this.onTap,
  });

  final FollowMessageItem item;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final playable = onTap != null;
    final timeLabel = formatRelativeTime(item.time, now: now);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
    );
    final meta = <Widget>[
      if (timeLabel.isNotEmpty) Text(timeLabel, style: metaStyle),
      if (item.duration != null)
        Text(formatDuration(item.duration), style: metaStyle),
      if (playable)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.play_arrow_rounded,
              size: 15,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 2),
            Text(
              '点击播放',
              style: metaStyle?.copyWith(color: colorScheme.primary),
            ),
          ],
        ),
    ];
    final summary = item.summary;
    final artist = item.artistName?.trim();

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Artwork(
                  url: item.coverUrl,
                  size: 52,
                  borderRadius: AppRadius.sm,
                  icon: Icons.music_note_rounded,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      if (summary != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          summary,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (artist != null && artist.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: meta,
                        ),
                      ],
                    ],
                  ),
                ),
                if (playable) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Icon(
                    Icons.play_circle_fill_rounded,
                    color: colorScheme.primary,
                    size: 28,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
