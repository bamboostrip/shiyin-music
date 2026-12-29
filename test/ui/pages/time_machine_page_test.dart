// 听歌时光机（概念版听歌排行）页面：
// - 未登录只显示登录引导，不发请求；
// - 登录后并发请求最近 7 天 / 全部时间两榜，切 tab 不重复请求；
// - 展示 listen_count、累计听歌次数、统计起始日期；周榜空是正常数据；
// - 失败信封/异常落到错误态，无页内刷新/重试入口；登录态变化后拉取/收起数据；
// - 点歌播放整榜队列。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/time_machine_page.dart';
import 'package:shiyin_music/ui/widgets/app_song_row.dart';
import 'package:shiyin_music/ui/widgets/home_collapsible_header.dart';
import 'package:shiyin_music/ui/widgets/mini_player.dart';
import 'package:shiyin_music/ui/widgets/now_playing_disc.dart';

class _FakeAuth extends Fake implements AuthController {
  _FakeAuth({bool loggedIn = true, String? userId = 'u1'})
    : _loggedIn = loggedIn,
      _userId = userId;

  bool _loggedIn;
  String? _userId;
  int _revision = 0;
  final List<VoidCallback> _listeners = <VoidCallback>[];

  @override
  bool get isLoggedIn => _loggedIn;

  @override
  String? get currentUserId => _userId;

  @override
  int get identityRevision => _revision;

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void update({required bool loggedIn, String? userId, int? revision}) {
    _loggedIn = loggedIn;
    _userId = userId;
    _revision = revision ?? _revision;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }
}

class _FakePlayer extends Fake implements PlayerController {
  final List<Song> played = <Song>[];
  final List<List<Song>?> queues = <List<Song>?>[];
  Song? currentSongValue;
  final ValueNotifier<Duration> _position = ValueNotifier<Duration>(
    Duration.zero,
  );

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  Song? get currentSong => currentSongValue;

  @override
  bool get isPlaying => false;

  @override
  ValueNotifier<Duration> get positionListenable => _position;

  @override
  Duration get duration => const Duration(minutes: 3);

  @override
  String? get errorMessage => null;

  @override
  DownloadController? get downloadController => null;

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
  }
}

class _FakeTimeMachineApi extends Fake implements MusicApi {
  final List<int> rankCalls = <int>[];
  final Map<int, Object?> responses = <int, Object?>{};
  final Map<int, Object> errors = <int, Object>{};
  final Set<int> failOnce = <int>{};

  @override
  Future<Map<String, dynamic>> youthListenRank({int type = 0}) async {
    rankCalls.add(type);
    if (failOnce.remove(type)) {
      throw Exception('network timeout');
    }
    final error = errors[type];
    if (error != null) throw error;
    final raw = responses[type];
    return raw is Map<String, dynamic>
        ? raw
        : asMap(raw);
  }
}

Map<String, dynamic> _rankResponse({
  required int type,
  required List<Map<String, dynamic>> lists,
  int totalWeek = 0,
  int totalHistory = 0,
  int listenTotal = 0,
  String? dataDate,
}) {
  return {
    'status': 1,
    'error_code': 0,
    'data': {
      'list_type': type,
      'total_week': totalWeek,
      'total_history': totalHistory,
      'listen_total': listenTotal,
      'data_date': ?dataDate,
      'lists': lists,
    },
  };
}

Map<String, dynamic> _song(
  String name, {
  required int mxid,
  required int count,
  String singer = '周杰伦',
}) {
  return {
    'hash': 'hash_$mxid',
    'mixsongid': mxid,
    'name': name,
    'singername': singer,
    'listen_count': count,
  };
}

final Map<String, dynamic> _weekRank = _rankResponse(
  type: 0,
  dataDate: '2022年',
  totalWeek: 2,
  totalHistory: 480,
  listenTotal: 12345,
  lists: [
    _song('晴天', mxid: 101, count: 67),
    _song('七里香', mxid: 102, count: 12),
  ],
);

final Map<String, dynamic> _allRank = _rankResponse(
  type: 1,
  dataDate: '2022年',
  totalWeek: 2,
  totalHistory: 480,
  listenTotal: 12345,
  lists: [
    _song('晴天', mxid: 101, count: 500),
    _song('稻香', mxid: 103, count: 233),
  ],
);

Widget _wrap(TimeMachinePage page) => MaterialApp(home: page);

void main() {
  testWidgets('未登录展示登录引导且不发排行请求；点去登录打开登录页', (tester) async {
    final api = _FakeTimeMachineApi();
    final auth = _FakeAuth(loggedIn: false, userId: null);
    await tester.pumpWidget(
      _wrap(
        TimeMachinePage(
          api: api,
          auth: auth,
          player: _FakePlayer(),
          loginPageBuilder: (_) => const Scaffold(
            body: Center(child: Text('模拟登录页')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('听歌时光机'), findsOneWidget);
    expect(find.text('登录后查看听歌时光机'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(api.rankCalls, isEmpty);

    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    expect(find.text('模拟登录页'), findsOneWidget);
  });

  testWidgets('登录后并发拉两榜，默认最近 7 天；切全部时间不再请求并展示 listen_count', (
    tester,
  ) async {
    final api = _FakeTimeMachineApi()
      ..responses[0] = _weekRank
      ..responses[1] = _allRank;
    await tester.pumpWidget(
      _wrap(
        TimeMachinePage(
          api: api,
          auth: _FakeAuth(),
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 进页同时拉两个榜，默认停在「最近 7 天」。
    expect(api.rankCalls, [0, 1]);
    expect(find.text('最近 7 天'), findsOneWidget);
    expect(find.text('全部时间'), findsOneWidget);
    final pageView = find.byKey(const Key('time_machine_tabs_page_view'));
    final weekPage = find.byKey(TimeMachinePage.weekRankPageKey);
    final allPage = find.byKey(TimeMachinePage.allRankPageKey);
    final pageRect = tester.getRect(pageView);
    expect(
      tester.getRect(weekPage).left,
      closeTo(pageRect.left, 1),
      reason: '默认落在最近 7 天分页',
    );
    // 接口每榜最多返回 120 首：文案是「最多展示」而不是「共 N 首」。
    expect(
      find.descendant(of: weekPage, matching: find.text('最多展示 120 首')),
      findsOneWidget,
    );
    expect(find.text('共 2 首歌曲'), findsNothing);
    expect(
      find.descendant(of: weekPage, matching: find.text('数据更新于 2022年')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('累计听歌 12345 次')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('晴天')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('七里香')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('67 次')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('12 次')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('稻香')),
      findsNothing,
    );

    await tester.tap(find.text('全部时间'));
    await tester.pumpAndSettle();

    expect(api.rankCalls, [0, 1], reason: '两榜已预取，切 tab 不重复请求');
    expect(
      tester.getRect(allPage).left,
      closeTo(pageRect.left, 1),
      reason: '点击胶囊后 PageView 滑到全部时间',
    );
    expect(
      find.descendant(of: allPage, matching: find.text('稻香')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: allPage, matching: find.text('七里香')),
      findsNothing,
    );
    expect(
      find.descendant(of: allPage, matching: find.text('500 次')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: allPage, matching: find.text('233 次')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页同款：胶囊绑定 PageController，左右滑动切换两榜且不重复请求', (
    tester,
  ) async {
    final api = _FakeTimeMachineApi()
      ..responses[0] = _weekRank
      ..responses[1] = _allRank;
    await tester.pumpWidget(
      _wrap(
        TimeMachinePage(
          api: api,
          auth: _FakeAuth(),
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<HomeCapsuleTabBar>(
      find.byType(HomeCapsuleTabBar),
    );
    expect(bar.pageTracker, isNotNull, reason: '胶囊指示器与首页一样跟手插值');
    final pageView = find.byKey(const Key('time_machine_tabs_page_view'));
    final weekPage = find.byKey(TimeMachinePage.weekRankPageKey);
    final allPage = find.byKey(TimeMachinePage.allRankPageKey);
    final pageRect = tester.getRect(pageView);

    await tester.drag(pageView, Offset(-pageRect.width * 0.8, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(allPage).left, closeTo(pageRect.left, 1));
    expect(api.rankCalls, [0, 1]);

    await tester.drag(pageView, Offset(pageRect.width * 0.8, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(weekPage).left, closeTo(pageRect.left, 1));
    expect(api.rankCalls, [0, 1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('周榜为空是正常空态，不掩盖全部时间的榜单', (tester) async {
    final api = _FakeTimeMachineApi()
      ..responses[0] = _rankResponse(
        type: 0,
        totalWeek: 0,
        totalHistory: 480,
        listenTotal: 12345,
        lists: const [],
      )
      ..responses[1] = _allRank;
    await tester.pumpWidget(
      _wrap(
        TimeMachinePage(
          api: api,
          auth: _FakeAuth(),
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('最近 7 天还没有听歌排行'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);

    await tester.tap(find.text('全部时间'));
    await tester.pumpAndSettle();
    expect(find.text('稻香'), findsOneWidget);
    expect(find.text('500 次'), findsOneWidget);
  });

  testWidgets('请求异常与失败信封展示错误态；无页内刷新/重试入口', (tester) async {
    final api = _FakeTimeMachineApi()
      ..responses[0] = _weekRank
      ..responses[1] = _allRank
      ..failOnce.add(0);
    await tester.pumpWidget(
      _wrap(
        TimeMachinePage(
          api: api,
          auth: _FakeAuth(),
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.byTooltip('刷新'), findsNothing);
    expect(find.text('请求超时，请检查网络后重试'), findsOneWidget);
    expect(api.rankCalls, [0, 1]);

    // 退出页面重新进入才触发新一轮加载；上游失败信封（status=0）同样落到错误态。
    await tester.pumpWidget(const SizedBox.shrink());
    final reopenedApi = _FakeTimeMachineApi()
      ..responses[0] = {'status': 0, 'error': '请先登录'}
      ..responses[1] = _allRank;
    await tester.pumpWidget(
      _wrap(
        TimeMachinePage(
          api: reopenedApi,
          auth: _FakeAuth(),
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reopenedApi.rankCalls, [0, 1]);
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('最近 7 天还没有听歌排行'), findsNothing);
  });

  testWidgets('点歌播放整榜队列；登出回到登录引导，换号重新拉取两榜', (tester) async {
    final api = _FakeTimeMachineApi()
      ..responses[0] = _weekRank
      ..responses[1] = _allRank;
    final auth = _FakeAuth();
    final player = _FakePlayer();
    await tester.pumpWidget(
      _wrap(TimeMachinePage(api: api, auth: auth, player: player)),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byKey(TimeMachinePage.weekRankPageKey),
        matching: find.text('晴天'),
      ),
    );
    await tester.pump();
    expect(player.played.single.title, '晴天');
    expect(player.queues.single?.map((s) => s.title).toList(), ['晴天', '七里香']);

    auth.update(loggedIn: false, userId: null, revision: 1);
    await tester.pumpAndSettle();
    expect(find.text('登录后查看听歌时光机'), findsOneWidget);
    expect(find.text('晴天'), findsNothing);

    auth.update(loggedIn: true, userId: 'u2', revision: 2);
    await tester.pumpAndSettle();
    expect(api.rankCalls, [0, 1, 0, 1]);
    expect(
      find.descendant(
        of: find.byKey(TimeMachinePage.weekRankPageKey),
        matching: find.text('晴天'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('页面底部挂载 mini 播放器：移动形态且有正在播放歌曲时显示悬浮唱片', (
    tester,
  ) async {
    debugDesktopFormFactorOverride = false;
    addTearDown(() => debugDesktopFormFactorOverride = null);
    final api = _FakeTimeMachineApi()
      ..responses[0] = _weekRank
      ..responses[1] = _allRank;
    final player = _FakePlayer()
      ..currentSongValue = const Song(
        id: 'playing-1',
        title: '正在播放',
        artist: '测试歌手',
        hash: 'hash_playing',
      );
    await tester.pumpWidget(
      _wrap(TimeMachinePage(api: api, auth: _FakeAuth(), player: player)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MiniPlayerSlot), findsOneWidget);
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(find.byType(NowPlayingDisc), findsOneWidget);
    // 圆盘贴着页面底部（bottomInset + 10），而不是被列表滚走。
    final pod = tester.getRect(find.byType(MiniPlayer));
    final scaffold = tester.getRect(find.byType(Scaffold));
    expect(pod.bottom, closeTo(scaffold.bottom - 10, 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('前三名与后续名次统一用歌曲列表行，不渲染封面卡片', (tester) async {
    final lists = [
      _song('第一名', mxid: 201, count: 90),
      _song('第二名', mxid: 202, count: 80),
      _song('第三名', mxid: 203, count: 70),
      _song('第四名', mxid: 204, count: 60),
    ];
    final api = _FakeTimeMachineApi()
      ..responses[0] = _rankResponse(
        type: 0,
        lists: lists,
        listenTotal: 300,
      )
      ..responses[1] = _rankResponse(
        type: 1,
        lists: lists,
        listenTotal: 300,
      );
    await tester.pumpWidget(
      _wrap(TimeMachinePage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
    );
    await tester.pumpAndSettle();

    final weekPage = find.byKey(TimeMachinePage.weekRankPageKey);
    expect(
      find.descendant(of: weekPage, matching: find.byType(AppSongRow)),
      findsNWidgets(4),
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('第一名')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: weekPage, matching: find.text('第四名')),
      findsOneWidget,
    );
    for (final rank in ['1', '2', '3', '4']) {
      expect(
        find.descendant(of: weekPage, matching: find.text(rank)),
        findsOneWidget,
      );
    }
    // 切到全部时间后同样保持 4 行列表，不渲染封面卡片。
    await tester.tap(find.text('全部时间'));
    await tester.pumpAndSettle();
    final allPage = find.byKey(TimeMachinePage.allRankPageKey);
    expect(
      find.descendant(of: allPage, matching: find.byType(AppSongRow)),
      findsNWidgets(4),
    );
    for (final rank in ['1', '2', '3', '4']) {
      expect(
        find.descendant(of: allPage, matching: find.text(rank)),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  });
}
