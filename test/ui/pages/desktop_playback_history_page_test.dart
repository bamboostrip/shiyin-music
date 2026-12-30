// PC 端专属「播放历史」页：
// - 顶部统计胶囊 / 播放全部 / 同步本地到云端 / 刷新云端 / 清空本机；
// - 播放记录 / 听歌统计切换，来源（全部/本机/云端）与时间范围筛选；
// - 按天分组的记录列表与行内播放、更多菜单；
// - 本地与云端记录按歌曲合并，同一首歌只展示一行。
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cloud_history_cache.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/playback_history_service.dart';
import 'package:shiyin_music/services/playback_report_service.dart';
import 'package:shiyin_music/services/playback_stats_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/desktop_playback_history_page.dart';
import 'package:shiyin_music/ui/widgets/cover_play_overlay.dart';
import 'package:shiyin_music/ui/widgets/toast.dart';

class _FakeAuth extends Fake implements AuthController {
  _FakeAuth({bool loggedIn = true, String? userId = 'u1'})
    : _loggedIn = loggedIn,
      _userId = userId;

  final bool _loggedIn;
  final String? _userId;

  @override
  bool get isLoggedIn => _loggedIn;

  @override
  String? get currentUserId => _userId;

  @override
  int get identityRevision => 0;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  bool isLiked(Song song) => false;
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  _FakePlayer({
    List<PlaybackHistoryEntry>? entries,
    this.stats = const PlaybackStats(),
  }) : entries = List<PlaybackHistoryEntry>.of(
         entries ?? const <PlaybackHistoryEntry>[],
       );

  List<PlaybackHistoryEntry> entries;
  PlaybackStats stats;
  final List<Song> played = <Song>[];
  final List<List<Song>?> queues = <List<Song>?>[];
  final List<List<String>> removeCalls = <List<String>>[];
  Object? historyError;
  Object? statsError;
  int toggleCount = 0;

  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  DownloadController? get downloadController => null;

  @override
  AudioQuality get audioQuality => AudioQuality.standard;

  @override
  Future<List<PlaybackHistoryEntry>> getPlaybackHistoryEntries({
    int limit = 100,
  }) async {
    final error = historyError;
    if (error != null) throw error;
    return entries.take(limit).toList();
  }

  @override
  Future<PlaybackStats> getPlaybackStats() async {
    final error = statsError;
    if (error != null) throw error;
    return stats;
  }

  @override
  Future<void> clearPlaybackHistory() async {
    entries = <PlaybackHistoryEntry>[];
  }

  @override
  Future<void> removePlaybackHistorySongs(Iterable<String> hashes) async {
    final targets = hashes.toSet();
    removeCalls.add(targets.toList());
    entries = entries
        .where((entry) => !targets.contains(entry.song.hash))
        .toList();
  }

  @override
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
    int? expectedIntent,
  }) async {
    played.add(song);
    queues.add(queue);
    currentSong = song;
    isPlaying = true;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    toggleCount++;
    if (currentSong == null) return;
    isPlaying = !isPlaying;
    notifyListeners();
  }

  @override
  Future<int> addSongsToQueue(List<Song> songs) async => songs.length;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApi extends Fake implements MusicApi {
  _FakeApi({this.items = const <CloudPlayHistoryItem>[]});

  List<CloudPlayHistoryItem> items;
  int historyCalls = 0;
  Object? historyError;
  final List<Map<String, Object?>> uploadCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> deleteCalls = <Map<String, Object?>>[];
  bool deleteAccepted = true;

  @override
  Future<CloudPlayHistoryPage> youthPlayHistory({
    String? bp,
    int deviceType = 1,
  }) async {
    historyCalls++;
    final error = historyError;
    if (error != null) throw error;
    return CloudPlayHistoryPage(items: items);
  }

  @override
  Future<YouthPlayHistoryUploadResult> uploadYouthPlayHistory({
    required String mixSongId,
    int? operatedAt,
    int playCount = 1,
    int operation = 1,
  }) async {
    uploadCalls.add(<String, Object?>{
      'mixSongId': mixSongId,
      'operatedAt': operatedAt,
      'playCount': playCount,
      'operation': operation,
    });
    return const YouthPlayHistoryUploadResult(accepted: true);
  }

  @override
  Future<YouthPlayHistoryUploadResult> removeYouthPlayHistory(
    String mixSongId, {
    int? operatedAt,
  }) async {
    deleteCalls.add(<String, Object?>{
      'mixSongId': mixSongId,
      'operatedAt': operatedAt,
    });
    return YouthPlayHistoryUploadResult(accepted: deleteAccepted);
  }
}

Song _song(
  int id,
  String name, {
  String? artist,
  String? album,
  Duration? duration,
  String? hash,
  int? mxid,
}) => Song(
  id: '$id',
  title: name,
  artist: artist ?? '歌手$name',
  hash: hash ?? 'hash$id',
  albumAudioId: '${mxid ?? id}',
  albumName: album ?? '专辑$name',
  duration: duration ?? const Duration(minutes: 3, seconds: 49),
);

CloudPlayHistoryItem _cloudItem({
  required int mxid,
  required String name,
  required int playedAt,
  int playCount = 1,
  String? hash,
}) {
  return CloudPlayHistoryItem(
    mixSongId: mxid,
    playedAtUnixSeconds: playedAt,
    playCount: playCount,
    operation: 1,
    historyId: 'h$mxid',
    info: CloudPlayHistorySongInfo(
      name: name,
      singerText: '歌手$name',
      hash: hash ?? 'hash$mxid',
      albumName: '专辑$name',
      durationMs: 229000,
      mixSongId: mxid,
      singers: <CloudHistorySinger>[
        CloudHistorySinger(id: 's$mxid', name: '歌手$name'),
      ],
    ),
  );
}

Widget _wrap(Widget child) =>
    MaterialApp(navigatorKey: Toast.navigatorKey, home: child);

Future<void> _pumpPage(
  WidgetTester tester, {
  required _FakePlayer player,
  required _FakeApi api,
  _FakeAuth? auth,
  ValueListenable<int>? activationRevision,
  bool Function()? isActive,
  Size surfaceSize = const Size(1280, 900),
}) async {
  debugDesktopFormFactorOverride = true;
  addTearDown(() => debugDesktopFormFactorOverride = null);
  await tester.binding.setSurfaceSize(surfaceSize);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _wrap(
      DesktopPlaybackHistoryPage(
        api: api,
        auth: auth ?? _FakeAuth(),
        player: player,
        cloudCache: MemoryCloudHistoryCache(),
        activationRevision: activationRevision,
        isActive: isActive,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _byKey(String key) => find.byKey(ValueKey(key));

void main() {
  testWidgets('PC 布局：统计胶囊、操作按钮、筛选、分组与记录行', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final yesterday = today.subtract(const Duration(days: 1));
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song(1, '大梦归', artist: '周深', album: '反深代词'),
          playedAt: today,
        ),
        PlaybackHistoryEntry(
          song: _song(2, '落花流水', artist: '陈奕迅'),
          playedAt: today.subtract(const Duration(minutes: 1)),
        ),
        PlaybackHistoryEntry(
          song: _song(3, '月光', artist: '胡彦斌', album: '音乐斌潮'),
          playedAt: yesterday,
        ),
      ],
    );
    await _pumpPage(tester, player: player, api: _FakeApi());

    expect(find.text('播放历史'), findsOneWidget);
    expect(find.textContaining('今年 · 本机'), findsOneWidget);
    // 等级标签已移除：只展示云端记录数与真实时间跨度，不出现自造 Lv.。
    expect(find.textContaining('Lv.'), findsNothing);
    expect(find.text('云端记录 0 首 · 时间跨度 0 天'), findsOneWidget);
    expect(_byKey('desktop-history-play-all'), findsOneWidget);
    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('同步本地到云端'), findsOneWidget);
    expect(find.text('刷新云端'), findsOneWidget);
    expect(find.text('播放记录'), findsOneWidget);
    expect(find.text('听歌统计'), findsWidgets);
    expect(_byKey('desktop-history-filter-source-全部'), findsOneWidget);
    expect(_byKey('desktop-history-filter-range-近7天'), findsOneWidget);
    expect(find.text('大梦归'), findsOneWidget);
    expect(find.text('周深'), findsOneWidget);
    expect(find.text('反深代词'), findsOneWidget);
    expect(find.text('03:49'), findsNWidgets(3));
    // 今天两组记录、昨天一组：按天分组标题与歌曲数（本机历史按歌曲去重，
    // 不再宣称“播放 N 次”）。
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('2 首'), findsOneWidget);
    expect(find.text('昨天'), findsOneWidget);
    expect(find.text('1 首'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源筛选：本机/云端只显示对应记录', (tester) async {
    final now = DateTime.now();
    final played = DateTime(now.year, now.month, now.day, 10, 0);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song(1, '本地之歌'), playedAt: played),
      ],
    );
    final api = _FakeApi(
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 200,
          name: '云端之歌',
          playedAt: played.millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, api: api);

    // 全部：本地与云端各一行。
    expect(find.text('本地之歌'), findsOneWidget);
    expect(find.text('云端之歌'), findsOneWidget);

    await tester.tap(_byKey('desktop-history-filter-source-本机'));
    await tester.pumpAndSettle();
    expect(find.text('本地之歌'), findsOneWidget);
    expect(find.text('云端之歌'), findsNothing);

    await tester.tap(_byKey('desktop-history-filter-source-云端'));
    await tester.pumpAndSettle();
    expect(find.text('本地之歌'), findsNothing);
    expect(find.text('云端之歌'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('时间筛选：近7天 / 近30天过滤更早记录，全部恢复', (tester) async {
    final now = DateTime.now();
    final recent = DateTime(
      now.year,
      now.month,
      now.day,
      9,
      0,
    ).subtract(const Duration(days: 2));
    final old = DateTime(
      now.year,
      now.month,
      now.day,
      9,
      0,
    ).subtract(const Duration(days: 40));
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song(1, '最近的歌'), playedAt: recent),
        PlaybackHistoryEntry(song: _song(2, '很久以前'), playedAt: old),
      ],
    );
    await _pumpPage(tester, player: player, api: _FakeApi());

    expect(find.text('最近的歌'), findsOneWidget);
    expect(find.text('很久以前'), findsOneWidget);

    await tester.tap(_byKey('desktop-history-filter-range-近7天'));
    await tester.pumpAndSettle();
    expect(find.text('最近的歌'), findsOneWidget);
    expect(find.text('很久以前'), findsNothing);

    await tester.tap(_byKey('desktop-history-filter-range-近30天'));
    await tester.pumpAndSettle();
    expect(find.text('很久以前'), findsNothing);

    await tester.tap(_byKey('desktop-history-filter-range-全部'));
    await tester.pumpAndSettle();
    expect(find.text('很久以前'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全部视图把同一首歌的本地与云端记录合并为一行并显示云端次数', (tester) async {
    final now = DateTime.now();
    final localTime = DateTime(now.year, now.month, now.day, 11, 21);
    final cloudTime = DateTime(now.year, now.month, now.day, 11, 25);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song(1, '大梦归'), playedAt: localTime),
      ],
    );
    final api = _FakeApi(
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 1,
          name: '大梦归',
          playedAt: cloudTime.millisecondsSinceEpoch ~/ 1000,
          playCount: 2,
        ),
      ],
    );
    await _pumpPage(tester, player: player, api: api);

    expect(find.text('大梦归'), findsOneWidget);
    expect(find.text('x2'), findsOneWidget);
    expect(find.text('11:25'), findsOneWidget);
    // 同一首歌本地+云端合并为一行：分组只计 1 首，云端 pc=2 仍以 x2 标出。
    expect(find.text('1 首'), findsOneWidget);
    expect(find.text('2 次播放'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放全部按当前筛选顺序起播；当前歌曲行显示暂停并可切换', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final first = _song(1, '第一首');
    final second = _song(2, '第二首');
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: first, playedAt: today),
        PlaybackHistoryEntry(
          song: second,
          playedAt: today.subtract(const Duration(minutes: 1)),
        ),
      ],
    );
    await _pumpPage(tester, player: player, api: _FakeApi());

    await tester.tap(_byKey('desktop-history-play-all'));
    // 正在播放时封面上的 NowPlayingBadge 是循环动画，不能用 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(player.played, <Song>[first]);
    expect(player.queues.single, <Song>[first, second]);
    expect(player.currentSong, first);
    expect(player.isPlaying, isTrue);

    // 当前歌曲行：暂停按钮 + 标题高亮。
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.pause_rounded));
    // 行按钮与行级双击层是 Stack 兄弟层，单击无需等待双击超时。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(player.toggleCount, 1);
    expect(player.isPlaying, isFalse);
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('听歌统计视图：展示累计统计与筛选后的排行', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song(1, '大梦归', artist: '周深'),
          playedAt: today,
        ),
        PlaybackHistoryEntry(
          song: _song(2, '大梦归2', artist: '周深'),
          playedAt: today,
        ),
        PlaybackHistoryEntry(
          song: _song(3, '落花流水', artist: '陈奕迅'),
          playedAt: today,
        ),
      ],
      stats: const PlaybackStats(
        totalPlays: 104,
        totalListenTime: Duration(minutes: 42),
        firstPlayDate: null,
      ),
    );
    await _pumpPage(tester, player: player, api: _FakeApi());

    await tester.tap(find.text('听歌统计').first);
    await tester.pumpAndSettle();
    expect(find.text('本机累计播放'), findsOneWidget);
    expect(find.text('104 次'), findsOneWidget);
    expect(find.text('本机累计听歌时长'), findsOneWidget);
    expect(find.text('42分钟'), findsOneWidget);
    expect(find.text('常听歌手'), findsOneWidget);
    expect(find.text('常听歌曲'), findsOneWidget);
    // 歌手排行：周深 2 次，陈奕迅 1 次。
    expect(find.text('2 首'), findsWidgets);

    await tester.tap(find.text('播放记录'));
    await tester.pumpAndSettle();
    expect(find.text('大梦归'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未登录切到云端显示登录引导', (tester) async {
    final player = _FakePlayer();
    await _pumpPage(
      tester,
      player: player,
      api: _FakeApi(),
      auth: _FakeAuth(loggedIn: false, userId: null),
    );

    await tester.tap(_byKey('desktop-history-filter-source-云端'));
    await tester.pumpAndSettle();
    expect(find.text('登录后查看云端播放记录'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空状态与重置筛选', (tester) async {
    final player = _FakePlayer();
    await _pumpPage(tester, player: player, api: _FakeApi());
    expect(find.text('还没有播放记录'), findsOneWidget);

    await tester.tap(_byKey('desktop-history-filter-range-近7天'));
    await tester.pumpAndSettle();
    expect(find.text('当前时间范围内没有播放记录'), findsOneWidget);
    await tester.tap(find.text('查看全部时间'));
    await tester.pumpAndSettle();
    expect(find.text('还没有播放记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PC 交互：单击选中不播放，双击播放，悬停封面点击播放/暂停，右键菜单', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final first = _song(1, '第一首');
    final second = _song(2, '第二首');
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: first, playedAt: today),
        PlaybackHistoryEntry(
          song: second,
          playedAt: today.subtract(const Duration(minutes: 1)),
        ),
      ],
    );
    await _pumpPage(tester, player: player, api: _FakeApi());

    // 单击只选中，不播放。
    await tester.tap(find.text('第一首'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(player.played, isEmpty);

    // 双击播放，队列为当前筛选列表。
    await tester.tap(find.text('第一首'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('第一首'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(player.played, <Song>[first]);
    expect(player.queues.single, <Song>[first, second]);
    expect(player.currentSong, first);
    expect(player.isPlaying, isTrue);

    // 鼠标悬停到第二首封面：出现封面播放按钮，点击后切到第二首。
    final secondCover = find.descendant(
      of: _byKey('desktop-history-row-mxid:2'),
      matching: find.byType(CoverPlayOverlay),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await tester.pump();
    await mouse.moveTo(tester.getCenter(secondCover));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tapAt(tester.getCenter(secondCover));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(player.played, <Song>[first, second]);
    expect(player.currentSong, second);
    expect(player.isPlaying, isTrue);

    // 当前歌曲悬停封面时按钮变为暂停，再点一下暂停。
    await tester.tapAt(tester.getCenter(secondCover));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(player.isPlaying, isFalse);
    expect(player.toggleCount, 1);

    // 右键打开歌曲操作菜单（锚定鼠标位置）。
    final rightClick = await tester.startGesture(
      tester.getCenter(find.text('第一首')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await rightClick.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('删除播放记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色模式与自定义主题色：跟随主题背景与色板且不报错', (tester) async {
    debugDesktopFormFactorOverride = true;
    addTearDown(() => debugDesktopFormFactorOverride = null);
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final entries = <PlaybackHistoryEntry>[
      PlaybackHistoryEntry(
        song: _song(1, '大梦归', artist: '周深'),
        playedAt: today,
      ),
      PlaybackHistoryEntry(
        song: _song(2, '落花流水', artist: '陈奕迅'),
        playedAt: today.subtract(const Duration(minutes: 1)),
      ),
    ];
    final cases = <({ThemeData theme, bool transparent})>[
      (
        theme: AppTheme.light(seedColor: const Color(0xFF1478FF)),
        transparent: false,
      ),
      (
        theme: AppTheme.dark(seedColor: const Color(0xFF1478FF)),
        transparent: false,
      ),
      (
        theme: AppTheme.dark(seedColor: const Color(0xFFFF2D55)),
        transparent: false,
      ),
      (
        theme: AppTheme.light(
          seedColor: const Color(0xFF8B5CF6),
          transparentBackground: true,
        ),
        transparent: true,
      ),
    ];
    for (final item in cases) {
      final player = _FakePlayer(entries: entries);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: Toast.navigatorKey,
          theme: item.theme,
          home: DesktopPlaybackHistoryPage(
            api: _FakeApi(),
            auth: _FakeAuth(),
            player: player,
            cloudCache: MemoryCloudHistoryCache(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final theme = Theme.of(
        tester.element(find.byType(DesktopPlaybackHistoryPage)),
      );
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      // 普通模式用 surface，开启背景图时透明（透出全局背景）。
      expect(scaffold.backgroundColor, theme.scaffoldBackgroundColor);
      if (item.transparent) {
        expect(scaffold.backgroundColor, Colors.transparent);
      }
      expect(find.text('大梦归'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('保活页面切回分区时重新读取本机历史与统计', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final first = _song(1, '第一首');
    final second = _song(2, '第二首');
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: first, playedAt: today),
      ],
    );
    final revision = ValueNotifier<int>(0);
    addTearDown(revision.dispose);
    await _pumpPage(
      tester,
      player: player,
      api: _FakeApi(),
      activationRevision: revision,
      isActive: () => true,
    );
    expect(find.text('第一首'), findsOneWidget);

    // 页面被保活期间播放了另一首：切回本分区时重新读取本机历史/统计。
    player.entries = <PlaybackHistoryEntry>[
      PlaybackHistoryEntry(song: second, playedAt: today),
    ];
    player.stats = const PlaybackStats(
      totalPlays: 7,
      totalListenTime: Duration(minutes: 5),
    );
    revision.value++;
    await tester.pumpAndSettle();
    expect(find.text('第一首'), findsNothing);
    expect(find.text('第二首'), findsOneWidget);

    await tester.tap(find.text('听歌统计').first);
    await tester.pumpAndSettle();
    expect(find.text('7 次'), findsOneWidget);
  });

  testWidgets('同曲多条本机/云端记录合并一行，删除时全部下发', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final localA = _song(1, '大梦归', hash: 'ha', mxid: 1);
    final localB = _song(2, '大梦归', hash: 'hb', mxid: 1);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: localA, playedAt: today),
        PlaybackHistoryEntry(
          song: localB,
          playedAt: today.subtract(const Duration(minutes: 1)),
        ),
      ],
    );
    final ts = today.millisecondsSinceEpoch ~/ 1000;
    final api = _FakeApi(
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 1,
          name: '大梦归',
          playedAt: ts,
          playCount: 2,
          hash: 'ha',
        ),
        _cloudItem(
          mxid: 200,
          name: '大梦归',
          playedAt: ts,
          playCount: 1,
          hash: 'ha',
        ),
      ],
    );
    await _pumpPage(tester, player: player, api: api);

    // 三条记录（同曲不同 hash/不同云端 mxid）合并为一行，次数累加。
    expect(find.text('大梦归'), findsOneWidget);
    expect(find.text('x3'), findsOneWidget);
    expect(find.text('1 首'), findsOneWidget);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除播放记录'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(Dialog), matching: find.text('删除')),
    );
    await tester.pumpAndSettle();

    expect(player.removeCalls, hasLength(1));
    expect(player.removeCalls.single.toSet(), <String>{'ha', 'hb'});
    expect(api.deleteCalls.map((call) => call['mixSongId']).toSet(), <String>{
      '1',
      '200',
    });
    expect(player.entries, isEmpty);
    expect(find.text('还没有播放记录'), findsOneWidget);
    // 等 Toast 自动消失的定时器走完，避免测试结束仍挂起 Timer。
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('本机历史读取失败但有云端数据：顶部横幅提示并可重试', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final ts = today.millisecondsSinceEpoch ~/ 1000;
    final player = _FakePlayer()..historyError = Exception('本机读取失败');
    final api = _FakeApi(
      items: <CloudPlayHistoryItem>[
        _cloudItem(mxid: 1, name: '云端之歌', playedAt: ts),
      ],
    );
    await _pumpPage(tester, player: player, api: api);

    expect(find.textContaining('本机播放历史加载失败'), findsOneWidget);
    expect(find.text('云端之歌'), findsOneWidget);

    player.historyError = null;
    player.entries = <PlaybackHistoryEntry>[
      PlaybackHistoryEntry(song: _song(2, '本机之歌'), playedAt: today),
    ];
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本机播放历史加载失败'), findsNothing);
    expect(find.text('本机之歌'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('听歌统计读取失败显示错误横幅并可重试', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song(1, '大梦归'), playedAt: today),
      ],
    )..statsError = Exception('统计损坏');
    await _pumpPage(tester, player: player, api: _FakeApi());

    await tester.tap(find.text('听歌统计').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('本机听歌统计加载失败'), findsOneWidget);

    player.statsError = null;
    player.stats = const PlaybackStats(
      totalPlays: 3,
      totalListenTime: Duration(minutes: 2),
    );
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本机听歌统计加载失败'), findsNothing);
    expect(find.text('3 次'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本机来源无记录时显示本机空态而不是筛选空态', (tester) async {
    final player = _FakePlayer();
    await _pumpPage(tester, player: player, api: _FakeApi());

    await tester.tap(_byKey('desktop-history-filter-source-本机'));
    await tester.pumpAndSettle();
    expect(find.text('还没有本机播放记录'), findsOneWidget);
    expect(find.text('查看全部时间'), findsNothing);
  });

  testWidgets('往年日期头带年份，避免与今年同月日撞标题', (tester) async {
    final now = DateTime.now();
    final old = DateTime(now.year - 1, 12, 30, 11, 0);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song(1, '老歌'), playedAt: old),
      ],
    );
    await _pumpPage(tester, player: player, api: _FakeApi());

    const weekdays = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final label =
        '${now.year - 1}年12月30日 ${weekdays[DateTime(now.year - 1, 12, 30).weekday - 1]}';
    expect(find.text(label), findsOneWidget);
  });

  testWidgets('960 最小桌面窗口对应的内容宽度（751）下不溢出', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final ts = today.millisecondsSinceEpoch ~/ 1000;
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song(1, '大梦归', artist: '周深', album: '反深代词'),
          playedAt: today,
        ),
        PlaybackHistoryEntry(
          song: _song(2, '落花流水', artist: '陈奕迅'),
          playedAt: today.subtract(const Duration(minutes: 1)),
        ),
      ],
      stats: const PlaybackStats(
        totalPlays: 12,
        totalListenTime: Duration(minutes: 36),
      ),
    );
    final api = _FakeApi(
      items: <CloudPlayHistoryItem>[
        _cloudItem(mxid: 1, name: '大梦归', playedAt: ts, playCount: 2),
        _cloudItem(mxid: 2, name: '落花流水', playedAt: ts),
      ],
    );
    // 960 逻辑宽 - 侧栏 208 - 分隔线 1 = 751，验证最小桌面窗口的内容区。
    await _pumpPage(
      tester,
      player: player,
      api: api,
      surfaceSize: const Size(751, 600),
    );
    expect(find.text('大梦归'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('听歌统计').first);
    await tester.pumpAndSettle();
    expect(find.text('本机累计播放'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('云端历史加载失败时拒绝上传本机记录，不误报已同步', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await PlaybackReportService.instance.setUploadPromptDisabled(true);
    addTearDown(
      () => PlaybackReportService.instance.setUploadPromptDisabled(false),
    );

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 11, 21);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song(1, '在线歌曲'), playedAt: today),
      ],
    );
    final api = _FakeApi()..historyError = Exception('网络错误');
    await _pumpPage(tester, player: player, api: api);

    await tester.tap(_byKey('desktop-history-sync-local'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 云端历史都没加载成功，不能拿空列表去重后“全部上传”。
    expect(api.uploadCalls, isEmpty);
    expect(find.text('云端历史加载失败，已取消同步，请先刷新云端'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });
}
