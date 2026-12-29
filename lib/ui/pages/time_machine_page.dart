import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../core/api_client.dart';
import '../../models/music_models.dart';
import '../../models/user_activity.dart'
    show envelopeErrorMessage, isSuccessEnvelope;
import '../../services/music_api.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_song_row.dart';
import '../widgets/home_collapsible_header.dart';
import '../widgets/mini_player.dart';
import 'login_page.dart';

/// 听歌时光机：酷狗概念版「听歌排行」同款视图。
///
/// 数据来自 listenservice `v3/get_list`（`/youth/listen/rank` 透传）：
/// - 「最近 7 天」/「全部时间」两榜，进入页面同时拉取；
/// - 每首歌的次数是服务端按榜单周期独立统计的 `listen_count`，
///   不是云同步播放记录（`/youth/playhistory`）里的 `pc`；
/// - 累计听歌次数取 `listen_total`（缺省回退 `total_history`），数据日期取
///   `data_date`（展示为「数据更新于 …」）。
///
/// 云端播放记录是另一套服务，仍在「设置 → 播放设置 → 云端播放记录」查看。
class TimeMachinePage extends StatefulWidget {
  /// 两个榜的分页标识：供测试与 PageStorage 精准定位，不影响视觉。
  static const Key weekRankPageKey = ValueKey<String>(
    'time_machine_week_rank_page',
  );
  static const Key allRankPageKey = ValueKey<String>(
    'time_machine_all_rank_page',
  );

  const TimeMachinePage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  @override
  State<TimeMachinePage> createState() => _TimeMachinePageState();
}

class _TimeMachinePageState extends State<TimeMachinePage> {
  static const int _weekRankType = 0;
  static const int _allRankType = 1;

  /// 当前选中的榜单：0 = 最近 7 天，1 = 全部时间。
  int _rankType = _weekRankType;
  late PageController _pageController;

  ListenRanking? _weekRanking;
  ListenRanking? _allRanking;
  Object? _weekError;
  Object? _allError;
  bool _weekLoading = false;
  bool _allLoading = false;

  /// 加载代次：登出 / 切号后旧响应返回时直接丢弃。
  int _loadSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _rankType);
    _lastLoggedIn = _authIsLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    widget.auth.addListener(_onAuthChanged);
    if (_lastLoggedIn) {
      // 概念版同页并发拉两个榜，切 tab 不再等待请求。
      // 首帧前直接置位，不在 initState 里调用 setState。
      _weekLoading = true;
      _allLoading = true;
      _kickOffLoads();
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    super.dispose();
    // 先让 PageView / ListenableBuilder 完成 detach，再释放控制器，
    // 避免卸载过程中访问到已 dispose 的 PageController。
    _pageController.dispose();
  }

  /// 防御式读取登录态：部分测试 Fake 未实现 [AuthController.isLoggedIn]。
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

  /// 回到周榜并重置分页控制器。
  /// PageView 挂载时直接 jump，离树时重建控制器，保证下次进页仍从周榜开始。
  void _resetPageController() {
    if (_pageController.hasClients) {
      _pageController.jumpToPage(_weekRankType);
    } else {
      _pageController.dispose();
      _pageController = PageController(initialPage: _weekRankType);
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
    if (!mounted) return;
    if (!loggedIn) {
      _loadSerial++;
      _rankType = _weekRankType;
      _resetPageController();
      setState(() {
        _weekRanking = null;
        _allRanking = null;
        _weekError = null;
        _allError = null;
        _weekLoading = false;
        _allLoading = false;
      });
      return;
    }
    // 换号：清掉上一个账号的榜单与错误，重新并发拉两榜。
    _rankType = _weekRankType;
    _resetPageController();
    _weekRanking = null;
    _allRanking = null;
    _weekError = null;
    _allError = null;
    _loadRanks();
  }

  Future<ListenRanking> _fetchRank(int type) async {
    final raw = await widget.api.youthListenRank(type: type);
    if (!isSuccessEnvelope(raw)) {
      throw ApiException(envelopeErrorMessage(raw) ?? '听歌排行加载失败');
    }
    return ListenRanking.fromJson(raw, type: type);
  }

  /// 进页 / 切号时并发拉取两个榜。两榜各自处理成功/失败，
  /// 一个榜失败不影响另一个榜的数据（切换 tab 仍能看到）；
  /// 页面内无手动刷新入口，想刷新请退出页面重新进入。
  void _loadRanks() {
    if (!_authIsLoggedIn()) return;
    setState(() {
      _weekLoading = true;
      _allLoading = true;
      _weekError = null;
      _allError = null;
    });
    _kickOffLoads();
  }

  /// 以新的代次并发启动两榜请求；旧代次的响应回来会被丢弃。
  void _kickOffLoads() {
    final serial = ++_loadSerial;
    unawaited(_loadOne(_weekRankType, serial));
    unawaited(_loadOne(_allRankType, serial));
  }

  Future<void> _loadOne(int type, int serial) async {
    try {
      final ranking = await _fetchRank(type);
      if (!mounted || serial != _loadSerial) return;
      setState(() {
        if (type == _weekRankType) {
          _weekRanking = ranking;
          _weekLoading = false;
        } else {
          _allRanking = ranking;
          _allLoading = false;
        }
      });
    } catch (error) {
      if (!mounted || serial != _loadSerial) return;
      setState(() {
        if (type == _weekRankType) {
          _weekError = error;
          _weekLoading = false;
        } else {
          _allError = error;
          _allLoading = false;
        }
      });
    }
  }

  void _switchRankType(int type) {
    if (!_authIsLoggedIn()) return;
    // 与首页一致：点胶囊驱动 PageView 飞过去，胶囊背景由 pageTracker 跟手插值。
    _pageController.animateToPage(
      type,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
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
    // 登录页返回后登录态已变为已登录、但 auth 监听尚未处理（测试替身只改
    // 状态不 notify）时补一次加载，避免页面停在登录引导。
    if (_authIsLoggedIn() && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _authUserId();
      _lastRevision = _authIdentityRevision();
      _rankType = _weekRankType;
      _resetPageController();
      _loadRanks();
    }
  }

  void _play(Song song, List<Song> queue) {
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: song,
    )) {
      return;
    }
    unawaited(widget.player.playSong(song, queue: queue));
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _authIsLoggedIn();
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(title: const Text('听歌时光机')),
      body: Stack(
        children: [
          Column(
            children: [
              if (loggedIn) ...[
                const SizedBox(height: 4),
                // 与首页顶部分类共用同一胶囊标签栏，视觉语言保持一致。
                HomeCapsuleTabBar(
                  selectedIndex: _rankType,
                  pageTracker: _pageController,
                  onTabSelected: _switchRankType,
                  tabs: const ['最近 7 天', '全部时间'],
                  height: 40,
                ),
              ],
              Expanded(
                child: loggedIn
                    ? _buildLoggedInBody(context)
                    : _buildLoginGuide(),
              ),
            ],
          ),
          // 底部悬浮唱片：与播放历史 / 云盘等二级页同款挂载方式。桌面形态
          // 由 MiniPlayerSlot 自动收敛，车机横屏由 MiniPlayer 自身隐藏。
          Positioned(
            left: 0,
            right: 0,
            bottom: bottomInset + 10,
            child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginGuide() {
    return AppEmptyState(
      icon: Icons.hourglass_top_rounded,
      title: '登录后查看听歌时光机',
      subtitle: '登录酷狗账号后，可查看最近 7 天与全部时间的听歌排行',
      action: FilledButton.tonalIcon(
        onPressed: _goLogin,
        icon: const Icon(Icons.login_rounded),
        label: const Text('去登录'),
      ),
    );
  }

  Widget _buildLoggedInBody(BuildContext context) {
    // 与首页三分区一致：两榜横向分页，手势左右滑动切换、胶囊随页面位置插值。
    // 两个子页各自用 PageStorageKey 保存滚动位置，来回切榜不回顶。
    return PageView(
      key: const Key('time_machine_tabs_page_view'),
      controller: _pageController,
      onPageChanged: (index) {
        if (index != _rankType) setState(() => _rankType = index);
      },
      children: [
        KeyedSubtree(
          key: TimeMachinePage.weekRankPageKey,
          child: _buildRankBody(_weekRankType),
        ),
        KeyedSubtree(
          key: TimeMachinePage.allRankPageKey,
          child: _buildRankBody(_allRankType),
        ),
      ],
    );
  }

  Widget _buildRankBody(int type) {
    final loading = type == _weekRankType ? _weekLoading : _allLoading;
    final error = type == _weekRankType ? _weekError : _allError;
    final ranking = type == _weekRankType ? _weekRanking : _allRanking;
    if (loading && ranking == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (error != null) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(error),
      );
    }
    if (ranking == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return _RankingContent(
      ranking: ranking,
      rankType: type,
      player: widget.player,
      onPlay: _play,
    );
  }
}

/// 榜单内容：摘要卡 + 按名次排列的歌曲列表（对齐首页视觉语言）。
class _RankingContent extends StatelessWidget {
  const _RankingContent({
    required this.ranking,
    required this.rankType,
    required this.player,
    required this.onPlay,
  });

  final ListenRanking ranking;
  final int rankType;
  final PlayerController player;
  final void Function(Song song, List<Song> queue) onPlay;

  @override
  Widget build(BuildContext context) {
    final songs = ranking.songs;
    if (songs.isEmpty) {
      return AppEmptyState(
        icon: Icons.headphones_rounded,
        title: rankType == 0 ? '最近 7 天还没有听歌排行' : '还没有听歌排行数据',
        subtitle: rankType == 0
            ? '多听几首歌，或切到「全部时间」看看累计的听歌足迹'
            : '在酷狗概念版或时音多听几首歌，这里会记录你的听歌排行',
      );
    }
    final queue = [for (final ranked in songs) ranked.song];
    final cs = Theme.of(context).colorScheme;
    return CustomScrollView(
      key: PageStorageKey<String>('time_machine_rank_$rankType'),
      slivers: [
        SliverToBoxAdapter(
          child: _RankSummary(
            ranking: ranking,
            onPlayAll: () => onPlay(queue.first, queue),
          ),
        ),
        const SliverToBoxAdapter(child: _RankListHeader()),
        // 所有名次统一用歌曲列表（含前三名，不做封面卡片）；前三名只把
        // 名次数字染成主题色，保持排行感。
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final ranked = songs[index];
                return AppSongRow(
                  song: ranked.song,
                  player: player,
                  leading: SizedBox(
                    width: 30,
                    child: Text(
                      '${index + 1}',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: index < 3 ? cs.primary : cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  trailing: [
                    if (ranked.playCount > 0)
                      _ListenCountBadge(count: ranked.playCount),
                  ],
                  onTap: () => onPlay(ranked.song, queue),
                );
              },
              childCount: songs.length,
            ),
          ),
        ),
        // 悬浮唱片 / 系统手势区的底部留白，避免最后一行被遮挡。
        // 唱片底边在 bottomInset + 10、直径 58，这里再多留 28 的呼吸间距。
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 96),
        ),
      ],
    );
  }
}

/// 榜单小标题：首页同款粗体标题 + 右侧「最多展示 120 首」说明
/// （接口每榜最多返回 120 首，不代表账号总共只听过这么多）。
class _RankListHeader extends StatelessWidget {
  const _RankListHeader();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '听歌排行',
              style: theme.textTheme.titleMedium?.copyWith(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: cs.onSurface,
              ),
            ),
          ),
          Text(
            '最多展示 120 首',
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12,
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶部白卡摘要：渐变时光机图标块 + 累计听歌次数 / 更新时间 + 首页同款
/// 圆形「播放全部」按钮。
class _RankSummary extends StatelessWidget {
  const _RankSummary({required this.ranking, required this.onPlayAll});

  final ListenRanking ranking;
  final VoidCallback onPlayAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final dataDate = ranking.dataDateLabel;
    final total = ranking.listenTotal;
    return Container(
      margin: const EdgeInsets.fromLTRB(18, 4, 18, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: .06) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: .10)
              : Colors.white.withValues(alpha: .92),
          width: 1.1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .18 : .06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFB39DDB), Color(0xFF7C4DFF)],
              ),
              borderRadius: BorderRadius.circular(15),
              boxShadow: [
                BoxShadow(
                  color: const Color(
                    0xFF7C4DFF,
                  ).withValues(alpha: isDark ? .45 : .28),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: const Icon(
              Icons.hourglass_top_rounded,
              color: Colors.white,
              size: 27,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  total > 0 ? '累计听歌 $total 次' : '我的听歌排行',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  dataDate != null ? '数据更新于 $dataDate' : '按周期播放次数排序',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _CirclePlayButton(tooltip: '播放全部', onTap: onPlayAll),
        ],
      ),
    );
  }
}

/// 首页同款圆形播放按钮：primary@.12 圆底 + primary 图标。
class _CirclePlayButton extends StatelessWidget {
  const _CirclePlayButton({required this.onTap, this.tooltip});

  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final button = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: colorScheme.primary.withValues(alpha: isDark ? .18 : .12),
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.play_arrow_rounded,
        color: colorScheme.primary,
        size: 22,
      ),
    );
    final ink = Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        mouseCursor: SystemMouseCursors.click,
        child: button,
      ),
    );
    if (tooltip == null) return ink;
    return Tooltip(message: tooltip!, child: ink);
  }
}

/// 歌曲行尾的周期听歌次数（服务端 `listen_count`）。
class _ListenCountBadge extends StatelessWidget {
  const _ListenCountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$count 次',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: cs.primary,
          fontWeight: FontWeight.w700,
          fontSize: 11,
          height: 1.1,
        ),
      ),
    );
  }
}
