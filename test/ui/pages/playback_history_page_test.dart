// 「我的 → 最近」统一播放历史页：
// - 默认「全部」，本机与云端按歌曲合并去重、按较新播放时间倒序并标注来源；
// - 「本机」只看本机记录，清空不影响云端；
// - 「云端」未登录展示登录引导；登录后展示云端记录与删除入口；
// - 默认不自动上传；页面开关可开启并持久化；
// - 「同步本地到云端」只上传云端缺失/更旧的条目，完成后刷新云端列表。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cloud_history_cache.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/playback_history_service.dart';
import 'package:shiyin_music/services/playback_report_service.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/playback_history_page.dart';
import 'package:shiyin_music/ui/widgets/home_collapsible_header.dart';
import 'package:shiyin_music/ui/widgets/toast.dart';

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
  _FakePlayer({List<PlaybackHistoryEntry>? entries})
    : entries = List<PlaybackHistoryEntry>.of(entries ?? const []);

  List<PlaybackHistoryEntry> entries;
  final List<Song> played = <Song>[];
  final List<List<Song>?> queues = <List<Song>?>[];
  final List<Song> queuedNext = <Song>[];

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;

  @override
  DownloadController? get downloadController => null;

  @override
  AudioQuality get audioQuality => AudioQuality.standard;

  @override
  Future<List<PlaybackHistoryEntry>> getPlaybackHistoryEntries({
    int limit = 100,
  }) async => entries.take(limit).toList();

  @override
  Future<void> clearPlaybackHistory() async {
    entries = <PlaybackHistoryEntry>[];
  }

  @override
  Future<void> removePlaybackHistorySongs(Iterable<String> hashes) async {
    final targets = hashes.toSet();
    entries = entries
        .where((entry) => !targets.contains(entry.song.hash))
        .toList();
  }

  @override
  Future<int> addSongsToQueue(List<Song> songs) async {
    queuedNext.addAll(songs);
    return songs.length;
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
  }
}

class _FakeApi extends Fake implements MusicApi {
  final Map<String?, CloudPlayHistoryPage> pages =
      <String?, CloudPlayHistoryPage>{};
  final List<Map<String, Object?>> historyCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> uploadCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> deleteCalls = <Map<String, Object?>>[];
  Object? historyError;
  bool uploadAccepted = true;

  @override
  Future<CloudPlayHistoryPage> youthPlayHistory({
    String? bp,
    int deviceType = 1,
  }) async {
    historyCalls.add(<String, Object?>{'bp': bp, 'deviceType': deviceType});
    final error = historyError;
    if (error != null) throw error;
    return pages[bp] ?? const CloudPlayHistoryPage();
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
    return YouthPlayHistoryUploadResult(accepted: uploadAccepted);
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
    return const YouthPlayHistoryUploadResult(accepted: true);
  }
}

Song _song(String name, {required int mxid, String? hash}) => Song(
  id: '$mxid',
  title: name,
  artist: '歌手$name',
  hash: hash ?? 'hash$mxid',
  albumAudioId: '$mxid',
  albumName: '专辑',
  duration: const Duration(minutes: 3, seconds: 20),
);

CloudPlayHistoryItem _cloudItem({
  required int mxid,
  required String name,
  required int playedAt,
  String? hash,
}) {
  return CloudPlayHistoryItem(
    mixSongId: mxid,
    playedAtUnixSeconds: playedAt,
    playCount: 1,
    operation: 1,
    historyId: 'h$mxid',
    info: CloudPlayHistorySongInfo(
      name: name,
      singerText: '歌手$name',
      hash: hash ?? 'hash$mxid',
      durationMs: 200000,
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
  required _FakeAuth auth,
  required _FakeApi api,
  bool desktop = false,
}) async {
  debugDesktopFormFactorOverride = desktop;
  addTearDown(() => debugDesktopFormFactorOverride = null);
  await tester.binding.setSurfaceSize(const Size(800, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _wrap(
      PlaybackHistoryPage(
        api: api,
        auth: auth,
        player: player,
        cloudCache: MemoryCloudHistoryCache(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _tab(String label) => find.descendant(
  of: find.byType(HomeCapsuleTabBar),
  matching: find.text(label),
);

Future<void> _flushToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

Future<void> _tapUpload(
  WidgetTester tester, {
  bool confirm = true,
  bool dontAskAgain = false,
}) async {
  await tester.tap(find.byTooltip('上传本机记录到云端'));
  await tester.pumpAndSettle();
  if (!confirm) {
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    return;
  }
  if (dontAskAgain) {
    await tester.tap(find.text('下次不再提示'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text('上传'));
  await tester.pumpAndSettle();
}

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text)).dy;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await PlaybackReportService.instance.loadEnabled();
  });

  testWidgets('默认展示全部：本机与云端合并去重、按时间倒序并标注来源', (tester) async {
    final tA = DateTime(2026, 12, 30, 10);
    final tB = DateTime(2026, 12, 30, 9);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song('歌曲A', mxid: 101), playedAt: tA),
        PlaybackHistoryEntry(song: _song('歌曲B', mxid: 102), playedAt: tB),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        // 与 A 同一首，云端时间更新（10:05）；另有云端独有的 D（10:10）。
        _cloudItem(
          mxid: 101,
          name: '歌曲A',
          playedAt:
              DateTime(2026, 12, 30, 10, 5).millisecondsSinceEpoch ~/ 1000,
        ),
        _cloudItem(
          mxid: 104,
          name: '歌曲D',
          playedAt:
              DateTime(2026, 12, 30, 10, 10).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );

    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    expect(_tab('全部'), findsOneWidget);
    expect(_tab('本机'), findsOneWidget);
    expect(_tab('云端'), findsOneWidget);
    expect(find.text('3 首歌曲'), findsOneWidget);
    // 500 + 1219 这类计数会显式标出被合并的重复歌曲，避免误以为加法出错。
    expect(find.text('本机 2 · 云端 2 · 合并重复 1'), findsOneWidget);
    expect(find.byTooltip('刷新'), findsNothing);
    expect(find.byTooltip('上传本机记录到云端'), findsOneWidget);

    // 合并后 A 只出现一次，排序为 D(10:10) > A(10:05) > B(09:00)。
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsOneWidget);
    expect(find.text('歌曲D'), findsOneWidget);
    expect(_top(tester, '歌曲D'), lessThan(_top(tester, '歌曲A')));
    expect(_top(tester, '歌曲A'), lessThan(_top(tester, '歌曲B')));
    // 行尾不再展示来源角标，只在 Tab 上保留「本机」「云端」。
    expect(find.text('本机'), findsOneWidget);
    expect(find.text('云端'), findsOneWidget);
    expect(api.historyCalls.map((call) => call['bp']).toList(), <String?>[
      null,
    ]);

    // 本机 Tab 只显示本机歌曲。
    await tester.tap(_tab('本机'));
    await tester.pumpAndSettle();
    expect(find.text('2 首歌曲'), findsOneWidget);
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsOneWidget);
    expect(find.text('歌曲D'), findsNothing);

    // 云端 Tab 只显示云端记录，并带删除入口。
    await tester.tap(_tab('云端'));
    await tester.pumpAndSettle();
    expect(find.text('2 首歌曲'), findsOneWidget);
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲D'), findsOneWidget);
    expect(find.text('歌曲B'), findsNothing);
    expect(find.byTooltip('多选'), findsOneWidget);
  });

  testWidgets('清空本机历史不影响云端记录', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('本机歌曲', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 201,
          name: '云端歌曲',
          playedAt: DateTime(2026, 12, 30, 9).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    await tester.tap(_tab('本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清空本机记录'));
    await tester.pumpAndSettle();
    expect(find.text('清空本机播放历史'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();

    expect(player.entries, isEmpty);
    expect(find.text('还没有本机播放记录'), findsOneWidget);
    await _flushToast(tester);

    // 云端记录未受影响。
    await tester.tap(_tab('云端'));
    await tester.pumpAndSettle();
    expect(find.text('云端歌曲'), findsOneWidget);
    await tester.tap(_tab('全部'));
    await tester.pumpAndSettle();
    expect(find.text('云端歌曲'), findsOneWidget);
    expect(find.text('本机歌曲'), findsNothing);
  });

  testWidgets('未登录时云端 Tab 展示登录引导，全部仍展示本机记录', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('本机歌曲', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    await _pumpPage(
      tester,
      player: player,
      auth: _FakeAuth(loggedIn: false),
      api: api,
    );

    expect(find.text('本机歌曲'), findsOneWidget);
    expect(find.text('本机 1 首 · 登录后还能看到云端足迹'), findsOneWidget);

    await tester.tap(_tab('云端'));
    await tester.pumpAndSettle();
    expect(find.text('登录后查看云端播放记录'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(api.historyCalls, isEmpty);
  });

  testWidgets('同步本地到云端只上传缺失或更旧条目，完成后刷新云端列表', (tester) async {
    final tA = DateTime(2026, 12, 30, 10);
    final tB = DateTime(2026, 12, 30, 9);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song('歌曲A', mxid: 101), playedAt: tA),
        PlaybackHistoryEntry(song: _song('歌曲B', mxid: 102), playedAt: tB),
      ],
    );
    final api = _FakeApi();
    final cloudA = _cloudItem(
      mxid: 101,
      name: '歌曲A',
      playedAt: DateTime(2026, 12, 30, 10, 5).millisecondsSinceEpoch ~/ 1000,
    );
    final cloudC = _cloudItem(
      mxid: 103,
      name: '歌曲C',
      playedAt: DateTime(2026, 12, 30, 9, 30).millisecondsSinceEpoch ~/ 1000,
    );
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[cloudA, cloudC],
    );
    api.pages['bp1'] = CloudPlayHistoryPage(
      cursor: 'bp2',
      items: <CloudPlayHistoryItem>[
        cloudA,
        _cloudItem(
          mxid: 102,
          name: '歌曲B',
          playedAt: tB.millisecondsSinceEpoch ~/ 1000,
        ),
        cloudC,
      ],
    );

    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    // 默认不自动上传；页面不再展示自动上传开关与刷新图标。
    expect(PlaybackReportService.instance.enabled, isFalse);
    expect(find.text('自动上传新播放到云端'), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.byTooltip('刷新'), findsNothing);

    // 取消确认框时不上传。
    await _tapUpload(tester, confirm: false);
    expect(api.uploadCalls, isEmpty);

    // 确认后上传。
    await _tapUpload(tester);

    // A 云端已有更新的记录 → 跳过；B 缺失 → 按本机播放时间上传一次。
    expect(api.uploadCalls.length, 1);
    expect(api.uploadCalls.single['mixSongId'], '102');
    expect(
      api.uploadCalls.single['operatedAt'],
      tB.millisecondsSinceEpoch ~/ 1000,
    );
    expect(api.uploadCalls.single['playCount'], 1);
    expect(api.uploadCalls.single['operation'], 1);
    // 首次同步（bp=null）→ 上传后从断点 bp1 增量刷新一次。
    expect(api.historyCalls.map((call) => call['bp']).toList(), <String?>[
      null,
      'bp1',
    ]);
    // 手动同步不改动自动上传开关。
    expect(PlaybackReportService.instance.enabled, isFalse);
    // 刷新后云端 3 首，合并视图仍去重为 3 首。
    expect(find.text('3 首歌曲'), findsOneWidget);
    await tester.tap(_tab('云端'));
    await tester.pumpAndSettle();
    expect(find.text('3 首歌曲'), findsOneWidget);
    expect(find.text('歌曲B'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('本机记录全部已在云端时提示并跳过上传', (tester) async {
    final tA = DateTime(2026, 12, 30, 10);
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(song: _song('歌曲A', mxid: 101), playedAt: tA),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 101,
          name: '歌曲A',
          playedAt: tA.millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    await _tapUpload(tester);
    expect(api.uploadCalls, isEmpty);
    expect(find.text('本机记录已全部在云端'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('行尾改为歌单同款更多菜单，菜单内含歌曲操作与删除记录', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 104,
          name: '歌曲D',
          playedAt: DateTime(2026, 12, 30, 9).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    // 不再有行尾播放按钮，每行改为「更多」菜单按钮。
    expect(find.byTooltip('播放'), findsNothing);
    expect(find.byTooltip('更多'), findsNWidgets(2));
    await tester.tap(find.byTooltip('更多').first);
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('添加到歌单'), findsOneWidget);
    expect(find.text('查看歌手'), findsOneWidget);
    expect(find.text('删除播放记录'), findsOneWidget);
  });

  testWidgets('本机只有本地文件歌曲时提示没有可同步的在线歌曲', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: const Song(
            id: '/music/a.flac',
            title: '本地文件歌曲',
            artist: '本地歌手',
            hash: 'localhash',
            source: SongSource.local,
          ),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    await _tapUpload(tester);
    expect(api.uploadCalls, isEmpty);
    expect(find.text('本机记录里没有可同步到云端的在线歌曲'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('上传确认框勾选「下次不再提示」后，再次点击直接上传', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: const Song(
            id: '/music/a.flac',
            title: '本地文件歌曲',
            artist: '本地歌手',
            hash: 'localhash',
            source: SongSource.local,
          ),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    // 首次点击：出现确认弹窗，勾选「下次不再提示」后上传。
    await tester.tap(find.byTooltip('上传本机记录到云端'));
    await tester.pumpAndSettle();
    expect(find.text('上传本机记录到云端？'), findsOneWidget);
    expect(find.text('下次不再提示'), findsOneWidget);
    await tester.tap(find.text('下次不再提示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上传'));
    await tester.pumpAndSettle();
    expect(find.text('本机记录里没有可同步到云端的在线歌曲'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(PlaybackReportService.uploadPromptDisabledKey),
      isTrue,
    );
    expect(await PlaybackReportService().isUploadPromptDisabled(), isTrue);
    await _flushToast(tester);

    // 再次点击：不再弹确认框，直接执行上传流程。
    await tester.tap(find.byTooltip('上传本机记录到云端'));
    await tester.pumpAndSettle();
    expect(find.text('上传本机记录到云端？'), findsNothing);
    expect(find.text('本机记录里没有可同步到云端的在线歌曲'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('多选删除：全部 Tab 同时删除本机与云端记录', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
        PlaybackHistoryEntry(
          song: _song('歌曲B', mxid: 102),
          playedAt: DateTime(2026, 12, 30, 9),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 101,
          name: '歌曲A',
          playedAt: DateTime(2026, 12, 30, 10).millisecondsSinceEpoch ~/ 1000,
        ),
        _cloudItem(
          mxid: 103,
          name: '歌曲C',
          playedAt: DateTime(2026, 12, 30, 8).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);
    expect(find.text('3 首歌曲'), findsOneWidget);

    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('已选 0 首'), findsOneWidget);
    expect(find.text('下一首'), findsOneWidget);
    expect(find.text('加歌单'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);

    // A 本机+云端都有，C 仅云端；B 不选。
    await tester.tap(find.text('歌曲A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌曲C'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 首'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除播放记录'), findsOneWidget);
    expect(find.text('确定要删除选中的 2 条播放记录吗？同时存在于本机和云端的记录会一并删除。'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(Dialog), matching: find.text('删除')),
    );
    await tester.pumpAndSettle();

    // 本机 A 被删、B 保留；云端 A/C 都调用删除接口。
    expect(player.entries.map((entry) => entry.song.title), <String>['歌曲B']);
    expect(api.deleteCalls.map((call) => call['mixSongId']).toList(), <String>[
      '101',
      '103',
    ]);
    expect(find.text('已删除 2 条播放记录'), findsOneWidget);
    expect(find.text('全选'), findsNothing);
    expect(find.text('1 首歌曲'), findsOneWidget);
    expect(find.text('歌曲A'), findsNothing);
    expect(find.text('歌曲C'), findsNothing);
    expect(find.text('歌曲B'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('本机 Tab 多选删除只删本机记录，云端不受影响', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 101,
          name: '歌曲A',
          playedAt: DateTime(2026, 12, 30, 10).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);
    await tester.tap(_tab('本机'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌曲A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(Dialog), matching: find.text('删除')),
    );
    await tester.pumpAndSettle();

    expect(player.entries, isEmpty);
    expect(api.deleteCalls, isEmpty);
    expect(find.text('还没有本机播放记录'), findsOneWidget);
    await tester.tap(_tab('云端'));
    await tester.pumpAndSettle();
    expect(find.text('歌曲A'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('多选下一首播放把选中歌曲交给播放队列', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
        PlaybackHistoryEntry(
          song: _song('歌曲B', mxid: 102),
          playedAt: DateTime(2026, 12, 30, 9),
        ),
      ],
    );
    final api = _FakeApi();
    await _pumpPage(
      tester,
      player: player,
      auth: _FakeAuth(loggedIn: false),
      api: api,
    );
    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌曲A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌曲B'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 首'), findsOneWidget);

    await tester.tap(find.text('下一首'));
    await tester.pumpAndSettle();
    expect(player.queuedNext.map((song) => song.title).toList(), <String>[
      '歌曲A',
      '歌曲B',
    ]);
    expect(find.text('全选'), findsNothing);
    await _flushToast(tester);
  });

  testWidgets('移动端列表不展示日期分组与行内时间/时长', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 104,
          name: '歌曲D',
          playedAt:
              DateTime(2026, 12, 30, 10, 10).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    expect(find.text('2 首歌曲'), findsOneWidget);
    expect(find.text('2026年12月30日'), findsNothing);
    expect(find.textContaining('10:00'), findsNothing);
    expect(find.textContaining('10:10'), findsNothing);
    expect(find.textContaining('3:20'), findsNothing);
  });

  testWidgets('桌面端保留日期分组与行内时间/时长', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 104,
          name: '歌曲D',
          playedAt:
              DateTime(2026, 12, 30, 10, 10).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(
      tester,
      player: player,
      auth: _FakeAuth(),
      api: api,
      desktop: true,
    );

    expect(find.text('2026年12月30日'), findsOneWidget);
    expect(find.textContaining('10:00'), findsOneWidget);
    expect(find.textContaining('10:10'), findsOneWidget);
    expect(find.textContaining('3:20'), findsOneWidget);
  });

  testWidgets('左右滑动切换全部/本机/云端，胶囊标签跟随', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
        PlaybackHistoryEntry(
          song: _song('歌曲B', mxid: 102),
          playedAt: DateTime(2026, 12, 30, 9),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 103,
          name: '歌曲C',
          playedAt: DateTime(2026, 12, 30, 8).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);
    expect(find.text('3 首歌曲'), findsOneWidget);

    final pageView = find.byKey(const Key('playback_history_tabs_page_view'));
    await tester.drag(pageView, const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<HomeCapsuleTabBar>(find.byType(HomeCapsuleTabBar))
          .selectedIndex,
      1,
    );
    expect(find.text('2 首歌曲'), findsOneWidget);
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsOneWidget);
    expect(find.text('歌曲C'), findsNothing);

    await tester.drag(pageView, const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<HomeCapsuleTabBar>(find.byType(HomeCapsuleTabBar))
          .selectedIndex,
      0,
    );
    expect(find.text('3 首歌曲'), findsOneWidget);
    expect(find.text('歌曲C'), findsOneWidget);
  });

  testWidgets('多选时仍可左右滑动切 Tab，已选歌曲在各 Tab 间保留', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('歌曲A', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
        PlaybackHistoryEntry(
          song: _song('歌曲B', mxid: 102),
          playedAt: DateTime(2026, 12, 30, 9),
        ),
      ],
    );
    final api = _FakeApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 101,
          name: '歌曲A',
          playedAt: DateTime(2026, 12, 30, 10).millisecondsSinceEpoch ~/ 1000,
        ),
        _cloudItem(
          mxid: 103,
          name: '歌曲C',
          playedAt: DateTime(2026, 12, 30, 8).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌曲A'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 首'), findsOneWidget);

    final pageView = find.byKey(const Key('playback_history_tabs_page_view'));
    // 多选状态下左滑到「本机」：选择模式与已选的 A 都保留。
    await tester.drag(pageView, const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<HomeCapsuleTabBar>(find.byType(HomeCapsuleTabBar))
          .selectedIndex,
      1,
    );
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('已选 1 首'), findsOneWidget);
    expect(find.text('歌曲C'), findsNothing);

    // 继续左滑到「云端」：A 仍在云端列表中，保持选中；再选中仅云端的 C。
    await tester.drag(pageView, const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<HomeCapsuleTabBar>(find.byType(HomeCapsuleTabBar))
          .selectedIndex,
      2,
    );
    expect(find.text('已选 1 首'), findsOneWidget);
    await tester.tap(find.text('歌曲C'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 首'), findsOneWidget);

    // 滑回「全部」：A、C 仍处于选中状态。
    await tester.drag(pageView, const Offset(500, 0));
    await tester.pumpAndSettle();
    await tester.drag(pageView, const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<HomeCapsuleTabBar>(find.byType(HomeCapsuleTabBar))
          .selectedIndex,
      0,
    );
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('已选 2 首'), findsOneWidget);
  });

  testWidgets('云端加载失败时全部仍展示本机记录，可重试', (tester) async {
    final player = _FakePlayer(
      entries: <PlaybackHistoryEntry>[
        PlaybackHistoryEntry(
          song: _song('本机歌曲', mxid: 101),
          playedAt: DateTime(2026, 12, 30, 10),
        ),
      ],
    );
    final api = _FakeApi()..historyError = Exception('network timeout');
    await _pumpPage(tester, player: player, auth: _FakeAuth(), api: api);

    expect(find.text('本机歌曲'), findsOneWidget);
    expect(find.text('云端记录加载失败，当前仅显示本机记录'), findsOneWidget);

    api.historyError = null;
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      items: <CloudPlayHistoryItem>[
        _cloudItem(
          mxid: 201,
          name: '云端歌曲',
          playedAt: DateTime(2026, 12, 30, 9).millisecondsSinceEpoch ~/ 1000,
        ),
      ],
    );
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('云端记录加载失败，当前仅显示本机记录'), findsNothing);
    expect(find.text('云端歌曲'), findsOneWidget);
    expect(find.text('本机歌曲'), findsOneWidget);
    await _flushToast(tester);
  });
}
