import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/rank_page.dart';

class _RankAudioCall {
  const _RankAudioCall(this.rankId, this.rankCid, this.page, this.pageSize);

  final int rankId;
  final int rankCid;
  final int page;
  final int pageSize;
}

class _RankAudioAllCall {
  const _RankAudioAllCall(this.rankId, this.rankCid, this.pageSize);

  final int rankId;
  final int rankCid;
  final int pageSize;
}

typedef _RankAudioHandler =
    Future<RankSongPage> Function(int rankId, int rankCid, int page);

class _FakeMusicApi implements MusicApi {
  final List<_RankAudioCall> audioCalls = [];
  final List<_RankAudioAllCall> audioAllCalls = [];
  final List<Map<String, Object?>> volCalls = [];
  final List<Map<String, Object?>> infoCalls = [];
  var topCalls = 0;
  List<RankCategory> rankListResult = const [];
  Map<String, dynamic> albumShopPayload = const {'album_list': []};
  int albumShopCalls = 0;

  _RankAudioHandler? onRankAudio;
  Future<dynamic> Function()? onRankVol;
  Future<dynamic> Function(int rankId, int rankCid)? onRankInfo;
  Future<dynamic> Function()? onRankTop;

  @override
  Future<RankSongPage> rankAudio({
    required int rankId,
    int rankCid = 0,
    int page = 1,
    int pageSize = 30,
  }) async {
    audioCalls.add(_RankAudioCall(rankId, rankCid, page, pageSize));
    final handler = onRankAudio;
    if (handler != null) return handler(rankId, rankCid, page);
    return const RankSongPage(songs: [], total: 0);
  }

  @override
  Future<List<Song>> rankAudioAll({
    required int rankId,
    int rankCid = 0,
    int pageSize = 50,
    int maxPages = 20,
  }) async {
    audioAllCalls.add(_RankAudioAllCall(rankId, rankCid, pageSize));
    return const [];
  }

  @override
  Future<Map<String, dynamic>> rankVol({int rankId = 0, int? rankCid}) async {
    volCalls.add({'rankId': rankId, 'rankCid': rankCid});
    final handler = onRankVol;
    if (handler != null) return asMap(await handler());
    return <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> rankInfo({
    int rankId = 0,
    int rankCid = 0,
    int albumImg = 1,
    String zone = '',
  }) async {
    infoCalls.add({'rankId': rankId, 'rankCid': rankCid});
    final handler = onRankInfo;
    if (handler != null) return asMap(await handler(rankId, rankCid));
    return <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> rankTop() async {
    topCalls++;
    final handler = onRankTop;
    if (handler != null) return asMap(await handler());
    return <String, dynamic>{};
  }

  @override
  Future<List<RankCategory>> rankList({int withSong = 0}) async =>
      rankListResult;

  @override
  Future<List<Song>> newSongs({int rankId = 0, int page = 1}) async =>
      const [];

  @override
  Future<Map<String, dynamic>> albumShop() async {
    albumShopCalls++;
    return albumShopPayload;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = Duration.zero;

  @override
  String? errorMessage;

  @override
  List<Song> queue = [];

  @override
  bool showUnavailableSongs = false;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  Song? lastPlayedSong;
  List<Song>? lastQueue;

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
    lastPlayedSong = song;
    lastQueue = queue;
    this.queue = queue ?? [song];
    currentSong = song;
    isPlaying = true;
    notifyListeners();
  }

  @override
  Future<void> replaceQueue(List<Song> songs) async {
    queue = List.of(songs);
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 真实依据：公开旧版 /api/v3/rank/vol 实测形态（rankid=6666）：
/// data.info[].vols[] 含 volid/volname/voltitle/volname2/voltime/outer_text；
/// 当前期第一项 volid=241087 与榜单歌曲的 rank_cid 一致，也就是切期时要传给
/// rankAudio/rankInfo 的 rankCid（rankId 保持 6666）。
const _testRank = RankCategory(
  rankId: 6666,
  rankName: '酷狗飙升榜',
  rankCid: 241087,
  updateFrequency: '每天更新',
);

Song _song(String id, String title) => Song(
  id: id,
  title: title,
  artist: '歌手$id',
  albumName: '专辑$id',
  duration: const Duration(seconds: 200),
  hash: 'hash_$id',
);

Map<String, dynamic> _realVolPayload() => {
  'info': [
    {
      'year': 2026,
      'vols': [
        {
          'volname2': '12月25日',
          'volid': 241087,
          'voltitle': '359期',
          'voltime': '2026-12-25 08:30:00',
          'volname': '359期',
          'outer_text': '2026-12-25 更新',
        },
        {
          'volname2': '12月24日',
          'volid': 239264,
          'voltitle': '358期',
          'voltime': '2026-12-24 08:30:00',
          'volname': '358期',
          'outer_text': '2026-12-24 更新',
        },
        {
          'volname2': '12月23日',
          'volid': 237422,
          'voltitle': '357期',
          'voltime': '2026-12-23 08:30:00',
          'volname': '357期',
          'outer_text': '2026-12-23 更新',
        },
      ],
    },
    {
      'year': 2025,
      'vols': [
        {
          'volname2': '1月2日',
          'volid': 213449,
          'voltitle': '200期',
          'voltime': '2025-01-02 08:30:00',
          'volname': '200期',
          'outer_text': '2025-01-02 更新',
        },
      ],
    },
  ],
};

void main() {
  late _FakeMusicApi api;
  late _FakeAuthController auth;
  late _FakePlayerController player;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    debugDesktopFormFactorOverride = false;
    api = _FakeMusicApi();
    auth = _FakeAuthController();
    player = _FakePlayerController();
    api.onRankAudio = (rankId, rankCid, page) async {
      if (rankCid == 239264) {
        return RankSongPage(songs: [_song('2', '历史期歌曲')], total: 1);
      }
      if (rankCid == 213449) {
        return RankSongPage(songs: [_song('3', '往年榜期歌曲')], total: 1);
      }
      return RankSongPage(songs: [_song('1', '当前榜首')], total: 1);
    };
    api.onRankVol = () async => _realVolPayload();
    api.onRankInfo = (rankId, rankCid) async => <String, dynamic>{};
    api.onRankTop = () async => {'info': []};
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Future<void> pumpSubject(
    WidgetTester tester, {
    RankCategory rank = _testRank,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RankDetailPage(
          api: api,
          auth: auth,
          player: player,
          rank: rank,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openVolSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('rank_vol_button')));
    await tester.pumpAndSettle();
  }

  Future<void> selectPeriod(WidgetTester tester, int index) async {
    await tester.tap(find.byKey(ValueKey('rank_vol_item_$index')));
    await tester.pumpAndSettle();
  }

  testWidgets('初始请求带 base rankCid；打开往期解析真实年份分组；切期按同 rankId + 该期 rankCid 请求并展示歌曲', (
    tester,
  ) async {
    await pumpSubject(tester);

    expect(find.text('当前榜首'), findsOneWidget);
    expect(api.audioCalls.single.rankId, 6666);
    expect(api.audioCalls.single.rankCid, 241087, reason: '初始请求应带 RankCategory.rankCid');
    expect(api.audioCalls.single.page, 1);
    expect(api.infoCalls.single['rankId'], 6666);
    expect(api.infoCalls.single['rankCid'], 241087);
    // 往期列表懒加载：打开弹层前不请求 rankVol。
    expect(api.volCalls, isEmpty);

    await openVolSheet(tester);
    expect(api.volCalls.length, 1);
    expect(api.volCalls.single['rankId'], 6666);
    expect(api.volCalls.single['rankCid'], 241087);
    expect(find.text('往期期数'), findsOneWidget);
    // 年份分组的 4 期均展开展示。
    expect(find.text('359期'), findsOneWidget);
    expect(find.text('358期'), findsOneWidget);
    expect(find.text('357期'), findsOneWidget);
    expect(find.text('200期'), findsOneWidget);
    expect(find.text('2026-12-25'), findsOneWidget);
    // 未显式标记 current：首项 volid=241087 与 base rankCid 相同 → 当前期。
    expect(find.text('当前期'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('rank_vol_item_0')),
        matching: find.byIcon(Icons.check_circle_rounded),
      ),
      findsOneWidget,
    );

    // 选择 358 期（volid=239264）：rankId 不变，rankCid 切到该期。
    await selectPeriod(tester, 1);
    expect(api.audioCalls.last.rankId, 6666);
    expect(api.audioCalls.last.rankCid, 239264);
    expect(api.audioCalls.last.page, 1);
    expect(find.text('历史期歌曲'), findsOneWidget);
    expect(find.text('当前榜首'), findsNothing);
    expect(find.textContaining('正在查看：358期 · 2026-12-24'), findsOneWidget);
    expect(api.infoCalls.last['rankId'], 6666);
    expect(api.infoCalls.last['rankCid'], 239264);

    // 再开弹层：358 期为选中态；选 359 期（当前期）切回 base rankCid。
    await openVolSheet(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('rank_vol_item_1')),
        matching: find.byIcon(Icons.check_circle_rounded),
      ),
      findsOneWidget,
    );
    await selectPeriod(tester, 0);
    expect(api.audioCalls.last.rankId, 6666);
    expect(api.audioCalls.last.rankCid, 241087);
    expect(find.text('当前榜首'), findsOneWidget);
    expect(find.textContaining('正在查看：'), findsNothing);

    // 选择 2025 年 200 期（volid=213449）。
    await openVolSheet(tester);
    await selectPeriod(tester, 3);
    expect(api.audioCalls.last.rankId, 6666);
    expect(api.audioCalls.last.rankCid, 213449);
    expect(find.text('往年榜期歌曲'), findsOneWidget);
    expect(find.textContaining('正在查看：200期 · 2025-01-02'), findsOneWidget);

    // 「返回当期」按钮。
    await tester.tap(find.byKey(const ValueKey('rank_vol_back_current')));
    await tester.pumpAndSettle();
    expect(api.audioCalls.last.rankId, 6666);
    expect(api.audioCalls.last.rankCid, 241087);
    expect(find.text('当前榜首'), findsOneWidget);
  });

  testWidgets('往期响应为 data 列表包裹的扁平 rank_cid 项时也能解析并切换', (tester) async {
    // MusicApi.rankVol 走 _asRawMap：Rust 解包后的裸 List 会被包成 {'data': [...]}。
    api.onRankVol = () async => {
      'data': [
        {
          'rank_id': 6666,
          'rank_cid': 239264,
          'vol_name': '358期',
          'vol_date': '2026-12-24',
        },
        {
          'rank_id': 6666,
          'rank_cid': 237422,
          'vol_name': '357期',
          'vol_date': '2026-12-23',
        },
      ],
    };
    await pumpSubject(tester);
    await openVolSheet(tester);
    expect(find.text('358期'), findsOneWidget);
    expect(find.text('357期'), findsOneWidget);
    expect(find.text('当前期'), findsNothing, reason: '均不是 base 期');

    await selectPeriod(tester, 0);
    expect(api.audioCalls.last.rankId, 6666);
    expect(api.audioCalls.last.rankCid, 239264);
    expect(find.text('历史期歌曲'), findsOneWidget);
  });

  testWidgets('往期项缺 volid/rank_cid 时提示不支持并禁用条目，不触发切换', (tester) async {
    api.onRankVol = () async => {
      'info': [
        {'volname': '358期', 'voltime': '2026-12-24 08:30:00'},
        {'volname': '357期', 'voltime': '2026-12-23 08:30:00'},
      ],
    };
    await pumpSubject(tester);
    final callsBefore = api.audioCalls.length;

    await openVolSheet(tester);
    expect(find.text('该榜单暂不支持切换往期歌曲，仅展示期数信息'), findsOneWidget);
    expect(find.text('暂不支持'), findsNWidgets(2));
    expect(find.text('358期'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('rank_vol_item_0')));
    await tester.pumpAndSettle();
    expect(find.text('往期期数'), findsOneWidget);
    expect(api.audioCalls.length, callsBefore);
    expect(find.text('当前榜首'), findsOneWidget);
  });

  testWidgets('rankVol 抛异常时弹层展示失败与重试，重试成功显示期数', (tester) async {
    var attempts = 0;
    api.onRankVol = () async {
      attempts++;
      if (attempts == 1) throw Exception('network down');
      return _realVolPayload();
    };
    await pumpSubject(tester);

    await openVolSheet(tester);
    expect(api.volCalls.length, 1);
    expect(find.text('往期加载失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('rank_vol_retry')), findsOneWidget);
    expect(find.text('358期'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('rank_vol_retry')));
    await tester.pumpAndSettle();
    expect(api.volCalls.length, 2);
    expect(find.text('往期加载失败'), findsNothing);
    expect(find.text('358期'), findsOneWidget);
  });

  testWidgets('rankVol 返回失败信封时弹层展示失败态', (tester) async {
    api.onRankVol = () async => {
      'status': 0,
      'err_code': 40001,
      'error': '榜单期数不可用',
    };
    await pumpSubject(tester);

    await openVolSheet(tester);
    expect(find.text('往期加载失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('rank_vol_retry')), findsOneWidget);
    expect(find.text('358期'), findsNothing);
  });

  testWidgets('rankVol 成功但为空时展示空态', (tester) async {
    api.onRankVol = () async => {'info': []};
    await pumpSubject(tester);

    await openVolSheet(tester);
    expect(find.text('暂无往期'), findsOneWidget);
    expect(find.byKey(const ValueKey('rank_vol_retry')), findsNothing);
  });

  testWidgets('历史期歌曲加载失败展示错误并可重试', (tester) async {
    var historyAttempts = 0;
    api.onRankAudio = (rankId, rankCid, page) async {
      if (rankCid == 239264) {
        historyAttempts++;
        if (historyAttempts == 1) throw Exception('network down');
        return RankSongPage(songs: [_song('2', '历史期歌曲')], total: 1);
      }
      return RankSongPage(songs: [_song('1', '当前榜首')], total: 1);
    };
    await pumpSubject(tester);
    await openVolSheet(tester);
    await selectPeriod(tester, 1);

    expect(api.audioCalls.last.rankCid, 239264);
    expect(find.text('暂时连接不上音乐服务'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.textContaining('正在查看：358期'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(historyAttempts, 2);
    expect(api.audioCalls.last.rankCid, 239264);
    expect(api.audioCalls.last.page, 1);
    expect(find.text('历史期歌曲'), findsOneWidget);
    expect(find.text('暂时连接不上音乐服务'), findsNothing);
  });

  testWidgets('切换期数后旧期迟到响应被丢弃，不覆盖新期歌曲', (tester) async {
    final oldPeriodCompleter = Completer<RankSongPage>();
    api.onRankAudio = (rankId, rankCid, page) async {
      if (rankCid == 239264) return oldPeriodCompleter.future;
      return RankSongPage(songs: [_song('1', '当前榜首')], total: 1);
    };
    await pumpSubject(tester);
    await openVolSheet(tester);

    await tester.tap(find.byKey(const ValueKey('rank_vol_item_1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.audioCalls.last.rankCid, 239264);
    expect(find.textContaining('正在查看：358期'), findsOneWidget);

    // 旧期仍挂起时再次打开弹层并切回当前期（359 期 / base rankCid）。
    await tester.tap(find.byKey(const ValueKey('rank_vol_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('rank_vol_item_0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(api.audioCalls.last.rankCid, 241087);
    expect(find.text('当前榜首'), findsOneWidget);
    expect(find.textContaining('正在查看：'), findsNothing);

    oldPeriodCompleter.complete(
      RankSongPage(songs: [_song('9', '旧期迟到歌曲')], total: 1),
    );
    await tester.pumpAndSettle();

    expect(find.text('旧期迟到歌曲'), findsNothing);
    expect(find.text('当前榜首'), findsOneWidget);
    expect(find.textContaining('正在查看：'), findsNothing);
  });

  testWidgets('历史期分页加载更多使用该期 rankId/rankCid 参数', (tester) async {
    api.onRankAudio = (rankId, rankCid, page) async {
      if (rankCid == 239264) {
        if (page == 1) {
          return RankSongPage(
            songs: List.generate(50, (i) => _song('h$i', '历史歌曲$i')),
            total: 100,
          );
        }
        return RankSongPage(
          songs: List.generate(5, (i) => _song('p$i', '第二页歌曲$i')),
          total: 100,
        );
      }
      return RankSongPage(songs: [_song('1', '当前榜首')], total: 1);
    };
    await pumpSubject(tester);
    await openVolSheet(tester);
    await selectPeriod(tester, 1);

    expect(api.audioCalls.last.page, 1);
    expect(api.audioCalls.last.rankCid, 239264);

    await tester.drag(
      find.byType(CustomScrollView),
      const Offset(0, -6000),
    );
    await tester.pumpAndSettle();

    final page2Calls = api.audioCalls
        .where((call) => call.page == 2)
        .toList();
    expect(page2Calls, isNotEmpty);
    expect(page2Calls.last.rankId, 6666);
    expect(page2Calls.last.rankCid, 239264);
    expect(page2Calls.last.pageSize, 50);
    // 第二页歌曲已追加。
    expect(find.text('第二页歌曲0'), findsOneWidget);
  });

  testWidgets('历史期播放全部后台补全队列使用该期 rankId/rankCid 参数', (tester) async {
    api.onRankAudio = (rankId, rankCid, page) async {
      if (rankCid == 239264) {
        return RankSongPage(
          songs: List.generate(50, (i) => _song('h$i', '历史歌曲$i')),
          total: 100,
        );
      }
      return RankSongPage(songs: [_song('1', '当前榜首')], total: 1);
    };
    await pumpSubject(tester);
    await openVolSheet(tester);
    await selectPeriod(tester, 1);

    await tester.tap(find.widgetWithText(FilledButton, '播放全部'));
    // 播放后悬浮唱片持续转动，不能 pumpAndSettle；固定 pump 等待后台补全微任务完成。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(player.lastPlayedSong?.hash, 'hash_h0');
    expect(player.lastQueue?.length, 50);
    expect(api.audioAllCalls, isNotEmpty);
    expect(api.audioAllCalls.last.rankId, 6666);
    expect(api.audioAllCalls.last.rankCid, 239264);
    expect(api.audioAllCalls.last.pageSize, 50);
  });

  testWidgets('rankInfo 增强（已解包裸 Map）：展示更新日期与简介，桌面端同步更新频率', (tester) async {
    debugDesktopFormFactorOverride = true;
    api.onRankInfo = (rankId, rankCid) async => {
      'rankid': rankId,
      'rank_cid': rankCid,
      'rankname': '酷狗飙升榜',
      'intro': '全曲库热度涨幅榜',
      'update_frequency': '每小时更新',
      'update_date': '2026-12-25',
    };
    await pumpSubject(tester);

    expect(find.text('酷狗飙升榜'), findsWidgets);
    expect(find.text('1 首歌曲 · 每小时更新'), findsOneWidget);
    expect(find.text('更新于 2026-12-25'), findsOneWidget);
    expect(find.text('全曲库热度涨幅榜'), findsOneWidget);
    expect(find.text('当前榜首'), findsOneWidget);
    expect(api.infoCalls.last['rankId'], 6666);
    expect(api.infoCalls.last['rankCid'], 241087);
    expect(api.topCalls, greaterThanOrEqualTo(1));
  });

  testWidgets('rankInfo 抛异常时用 rankTop 匹配当前期补全，失败也不影响歌曲', (tester) async {
    api.onRankInfo = (rankId, rankCid) async => throw Exception('info down');
    api.onRankTop = () async => {
      'info': [
        {
          'rankid': 1000,
          'rank_cid': 999,
          'rankname': '其他榜',
          'intro': '不应被匹配',
        },
        {
          'rankid': 6666,
          'rank_cid': 241087,
          'rankname': '酷狗飙升榜',
          'intro': '来自推荐榜的简介',
          'update_frequency': '每天更新',
          'update_date': '2026-12-24',
        },
      ],
    };
    await pumpSubject(tester);

    expect(find.text('当前榜首'), findsOneWidget);
    expect(find.text('来自推荐榜的简介'), findsOneWidget);
    expect(find.text('更新于 2026-12-24'), findsOneWidget);
    expect(find.text('不应被匹配'), findsNothing);
    expect(find.text('暂时连接不上音乐服务'), findsNothing);
  });

  testWidgets('历史期 rankInfo 失败：不按 base rankId 回退 rankTop，避免当前期简介串期', (tester) async {
    api.onRankInfo = (rankId, rankCid) async => throw Exception('info down');
    api.onRankTop = () async => {
      'info': [
        {
          'rankid': 6666,
          'rank_cid': 241087,
          'rankname': '酷狗飙升榜',
          'intro': '当前期简介（不应出现在历史期）',
          'update_date': '2026-12-25',
        },
      ],
    };
    await pumpSubject(tester);
    await openVolSheet(tester);
    await selectPeriod(tester, 1);

    expect(find.text('历史期歌曲'), findsOneWidget);
    expect(find.text('当前期简介（不应出现在历史期）'), findsNothing);
    expect(find.textContaining('更新于 '), findsNothing);
  });

  testWidgets('历史期 rankInfo 返回不匹配的 rank_cid 时忽略，防止串入当前期信息', (tester) async {
    api.onRankInfo = (rankId, rankCid) async {
      // 模拟接口忽略 rankCid 参数，返回当前期的信息。
      return {
        'rankid': rankId,
        'rank_cid': 241087,
        'rankname': '酷狗飙升榜',
        'intro': '当前期简介（串期）',
        'update_date': '2026-12-25',
      };
    };
    api.onRankTop = () async => {'info': []};
    await pumpSubject(tester);
    await openVolSheet(tester);
    await selectPeriod(tester, 1);

    expect(find.text('历史期歌曲'), findsOneWidget);
    expect(find.text('当前期简介（串期）'), findsNothing);
    expect(find.textContaining('更新于 '), findsNothing);
  });

  testWidgets('历史期 rankInfo 命中匹配 rank_cid 时展示该期简介；rankInfo 失败时 rankTop 按 rankCid 精确命中', (
    tester,
  ) async {
    // 1) rankInfo 成功且 rank_cid 匹配当前选中的 358 期。
    api.onRankInfo = (rankId, rankCid) async => {
      'rankid': rankId,
      'rank_cid': rankCid,
      'intro': '第358期官方简介',
      'update_date': '2026-12-24',
    };
    await pumpSubject(tester);
    await openVolSheet(tester);
    await selectPeriod(tester, 1);
    expect(find.text('第358期官方简介'), findsOneWidget);
    expect(find.text('更新于 2026-12-24'), findsOneWidget);

    // 2) 回到当期后再进 358 期，rankInfo 失败：rankTop 含当前期与历史期两条，
    //    必须按 rankCid 命中 239264 而不是按 rankId 命中当前期。
    api.onRankInfo = (rankId, rankCid) async => throw Exception('info down');
    api.onRankTop = () async => {
      'info': [
        {
          'rankid': 6666,
          'rank_cid': 241087,
          'rankname': '酷狗飙升榜',
          'intro': '当前期简介',
          'update_date': '2026-12-25',
        },
        {
          'rankid': 6666,
          'rank_cid': 239264,
          'rankname': '酷狗飙升榜',
          'intro': '来自 rankTop 的 358 期简介',
          'update_date': '2026-12-24',
        },
      ],
    };
    await tester.tap(find.byKey(const ValueKey('rank_vol_back_current')));
    await tester.pumpAndSettle();
    await openVolSheet(tester);
    await selectPeriod(tester, 1);

    expect(find.text('来自 rankTop 的 358 期简介'), findsOneWidget);
    expect(find.text('更新于 2026-12-24'), findsOneWidget);
    expect(find.text('当前期简介'), findsNothing);
  });

  testWidgets('rankInfo 与 rankTop 都失败时静默降级，保留原榜单头部与歌曲列表', (tester) async {
    debugDesktopFormFactorOverride = true;
    api.onRankInfo = (rankId, rankCid) async => {
      'status': 0,
      'err_code': 40001,
      'error': '失败信封',
      'data': {
        'rankid': 6666,
        'intro': '失败信封里的内容不应展示',
        'update_frequency': '不应生效',
      },
    };
    api.onRankTop = () async => throw Exception('top down');
    await pumpSubject(tester);

    expect(find.text('1 首歌曲 · 每天更新'), findsOneWidget);
    expect(find.text('失败信封里的内容不应展示'), findsNothing);
    expect(find.text('不应生效'), findsNothing);
    expect(find.text('当前榜首'), findsOneWidget);
    expect(find.byKey(const ValueKey('rank_vol_button')), findsOneWidget);
  });

  testWidgets('rankInfo 返回的 rankId 与当前榜单不匹配时忽略', (tester) async {
    api.onRankInfo = (rankId, rankCid) async => {
      'rankid': 9999,
      'intro': '不匹配榜单的简介',
      'update_date': '2026-12-25',
    };
    await pumpSubject(tester);
    expect(find.text('不匹配榜单的简介'), findsNothing);
    expect(find.textContaining('更新于 '), findsNothing);
    expect(find.text('当前榜首'), findsOneWidget);
  });
}
