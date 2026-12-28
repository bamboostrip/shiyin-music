import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/discover_page.dart';
import 'package:shiyin_music/ui/widgets/mini_player.dart';

// ---------------------------------------------------------------------------
// 测试数据：对齐真实解包后的形态
// - Map 数据被传输层/后端提升到顶层（裸 Map）；
// - List 数据变裸数组后再经 MusicApi._asRawMap 包成 {'data': [...]}；
// - 失败信封保留原始 {status: 0, errcode: ..., data: {}}。
// ---------------------------------------------------------------------------

Map<String, dynamic> _songJson(
  String name, {
  String? artist,
  String? hash,
  String? albumAudioId,
}) {
  return {
    'songname': name,
    'author_name': artist ?? '$name歌者',
    'hash': hash ?? 'hash_$name',
    'album_audio_id': albumAudioId ?? 'aa_$name',
  };
}

Map<String, dynamic> _emptyPayload() => <String, dynamic>{};

Map<String, dynamic> _emptyListPayload() => {'data': <dynamic>[]};

Map<String, dynamic> _bannerPayload() => {
  'banners': [
    {
      'title': 'Banner一',
      'sub_title': '精选横幅',
      'song_list': [_songJson('Banner歌曲')],
    },
  ],
  'total': 1,
};

Map<String, dynamic> _yuekuPayload() => {
  'data': [
    {
      'module_name': '悦库模块',
      'songs': [_songJson('悦库歌曲')],
    },
  ],
};

Map<String, dynamic> _yuekuFmPayload() => {
  'data': [_songJson('FM歌曲')],
};

Map<String, dynamic> _stylePayload() => {
  'style_list': [
    {
      'style_name': '民谣',
      'songs': [_songJson('民谣歌'), _songJson('民谣歌二')],
    },
    {
      'style_name': '摇滚',
      'songs': [_songJson('摇滚歌')],
    },
  ],
};

Map<String, dynamic> _aiPayload() => {
  'song_list': [_songJson('AI歌曲')],
};

Map<String, dynamic> _pcDiantaiPayload() => {
  'list': [
    {'title': 'PC电台一'},
    {
      'title': 'PC电台二',
      'song_list': [_songJson('电台歌曲')],
    },
  ],
};

Map<String, dynamic> _friendPayload() => {
  'data': [
    {
      'user_name': '好友小明',
      'song_list': [_songJson('小明分享歌')],
    },
    {
      'nickname': '好友小红',
      'songs': [_songJson('小红分享歌')],
    },
  ],
};

Map<String, dynamic> _historyPayload() => {
  'data': [
    {
      'date': '2026-12-24',
      'song_list': [_songJson('历史歌曲')],
    },
  ],
};

Map<String, dynamic> _topIpPayload() => {
  'list': [
    {'title': 'Top IP 一'},
    {
      'title': 'Top IP 二',
      'songs': [_songJson('精选歌曲')],
    },
  ],
};

Map<String, dynamic> _youthPayload() => {
  'song_list': [_songJson('青春歌曲')],
};

Map<String, dynamic> _albumsPayload() => {
  'album_list': [
    {
      'album_id': 'al1',
      'album_name': '新碟一',
      'singer_name': '新碟歌手',
      'publish_time': '2026-12-20',
      'songs': [_songJson('新碟歌曲')],
    },
    {
      'album_id': 'al2',
      'album_name': '新碟二',
      'singer_name': '歌手二',
    },
  ],
};

Map<String, dynamic> _brushPayload() => {
  'data': [_songJson('刷刷歌曲')],
};

// ---------------------------------------------------------------------------
// 测试替身
// ---------------------------------------------------------------------------

class _FakeDiscoverApi extends Fake implements MusicApi {
  Map<String, dynamic> banner = _bannerPayload();
  Map<String, dynamic> yuekuData = _yuekuPayload();
  Map<String, dynamic> yuekuFmData = _yuekuFmPayload();
  Map<String, dynamic> style = _stylePayload();
  Map<String, dynamic> ai = _aiPayload();
  Map<String, dynamic> pcDiantaiData = _pcDiantaiPayload();
  Map<String, dynamic> friend = _friendPayload();
  Map<String, dynamic> history = _historyPayload();
  Map<String, dynamic> topIpData = _topIpPayload();
  Map<String, dynamic> youth = _youthPayload();
  Map<String, dynamic> albums = _albumsPayload();
  Map<String, dynamic> brushData = _brushPayload();

  Object? bannerError;
  Object? yuekuError;
  Object? friendError;

  /// 设置后对应接口挂起直到 Completer 完成（用于验证在途请求 / 刷新守卫）。
  Completer<Map<String, dynamic>>? friendGate;
  Completer<Map<String, dynamic>>? historyGate;
  Completer<Map<String, dynamic>>? brushGate;

  int bannerCalls = 0;
  int yuekuCalls = 0;
  int yuekuFmCalls = 0;
  int styleCalls = 0;
  int aiCalls = 0;
  int pcCalls = 0;
  int friendCalls = 0;
  int historyCalls = 0;
  int topIpCalls = 0;
  int youthCalls = 0;
  int albumsCalls = 0;
  int brushCalls = 0;

  String? lastAiAlbumAudioIds;

  @override
  Future<Map<String, dynamic>> yuekuBanner() async {
    bannerCalls++;
    final error = bannerError;
    if (error != null) throw error;
    return banner;
  }

  @override
  Future<Map<String, dynamic>> yueku() async {
    yuekuCalls++;
    final error = yuekuError;
    if (error != null) throw error;
    return yuekuData;
  }

  @override
  Future<Map<String, dynamic>> yuekuFm() async {
    yuekuFmCalls++;
    return yuekuFmData;
  }

  @override
  Future<Map<String, dynamic>> everydayStyleRecommend() async {
    styleCalls++;
    return style;
  }

  @override
  Future<Map<String, dynamic>> aiRecommend({String albumAudioIds = ''}) async {
    aiCalls++;
    lastAiAlbumAudioIds = albumAudioIds;
    return ai;
  }

  @override
  Future<Map<String, dynamic>> pcDiantai() async {
    pcCalls++;
    return pcDiantaiData;
  }

  @override
  Future<Map<String, dynamic>> everydayFriend() async {
    friendCalls++;
    final error = friendError;
    if (error != null) throw error;
    final gate = friendGate;
    if (gate != null) return gate.future;
    return friend;
  }

  @override
  Future<Map<String, dynamic>> everydayHistory({
    String mode = 'list',
    String platform = 'ios',
    String? historyName,
    String? date,
  }) async {
    historyCalls++;
    final gate = historyGate;
    if (gate != null) return gate.future;
    return history;
  }

  @override
  Future<Map<String, dynamic>> topIp() async {
    topIpCalls++;
    return topIpData;
  }

  @override
  Future<Map<String, dynamic>> topCardYouth({
    int cardId = 3005,
    int pageSize = 30,
    String? tagId,
  }) async {
    youthCalls++;
    return youth;
  }

  @override
  Future<Map<String, dynamic>> topAlbums({
    int page = 1,
    int pageSize = 30,
  }) async {
    albumsCalls++;
    return albums;
  }

  @override
  Future<Map<String, dynamic>> brush({
    int songPoolId = 0,
    String mode = 'normal',
  }) async {
    brushCalls++;
    final gate = brushGate;
    if (gate != null) return gate.future;
    return brushData;
  }
}

/// 真实解包链路的 ApiClient 替身：Map 数据直接提升为顶层裸 Map，List 数据
/// 返回裸 List（经真实 MusicApi._asRawMap 包成 {'data': [...]}）；失败信封
/// 原样保留。
class _UnwrappedFakeClient extends Fake implements ApiClientInterface {
  final List<String> requested = [];

  @override
  String? token;

  @override
  String? t1;

  @override
  String? sessionId;

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    requested.add(path);
    switch (path) {
      case '/yueku':
        return [
          {
            'module_name': '悦库模块',
            'songs': [_songJson('真实悦库歌曲')],
          },
        ];
      case '/yueku/banner':
        return {
          'banners': [
            {'title': '真实Banner'},
          ],
        };
      case '/yueku/fm':
        return [_songJson('真实FM歌曲')];
      case '/everyday/style/recommend':
        return {
          'song_list': [_songJson('真实风格歌曲')],
        };
      case '/ai/recommend':
        return {
          'song_list': [_songJson('真实AI歌曲')],
        };
      case '/pc/diantai':
        return {
          'list': [
            {'title': '真实PC电台'},
          ],
        };
      case '/top/ip':
        return {
          'list': [
            {'title': '真实TopIP'},
          ],
        };
      case '/top/card/youth':
        return [_songJson('真实青春歌曲')];
      case '/top/album':
        return {
          'album_list': [
            {
              'album_id': 'real1',
              'album_name': '真实新碟',
              'singer_name': '真实歌手',
            },
          ],
        };
      case '/brush':
        return [_songJson('真实刷刷歌曲')];
    }
    return <String, dynamic>{};
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    return get(path, query);
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    requested.add(path);
    switch (path) {
      case '/everyday/friend':
        return [
          {
            'user_name': '真实好友',
            'song_list': [_songJson('真实好友歌曲')],
          },
          {
            'nickname': '真实好友二',
            'song_list': [_songJson('真实好友二歌曲')],
          },
        ];
      case '/everyday/history':
        // 失败信封原样保留，验证真实链路下失败与其它板块隔离。
        return {
          'status': 0,
          'errcode': 1001,
          'error': '历史不可用',
          'data': <String, dynamic>{},
        };
    }
    return <String, dynamic>{};
  }

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    return post(path, query: query, body: body);
  }

  @override
  void close() {}
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = true;

  @override
  String? currentUserId = 'user_1';

  @override
  int identityRevision = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoAuthMethodController extends ChangeNotifier implements AuthController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  Song? currentSong;

  @override
  List<Song> queue = [];

  @override
  bool isPlaying = false;

  @override
  Duration duration = const Duration(minutes: 4);

  @override
  String? errorMessage;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier<Duration>(
    Duration.zero,
  );

  final List<Song> playedSongs = [];
  final List<List<Song>> playedQueues = [];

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
    playedSongs.add(song);
    playedQueues.add(queue == null ? [song] : List<Song>.of(queue));
    currentSong = song;
    this.queue = queue == null ? [song] : List<Song>.of(queue);
  }

  @override
  Future<void> togglePlay() async {}

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ---------------------------------------------------------------------------
// 测试入口
// ---------------------------------------------------------------------------

const Song _currentSong = Song(
  id: 'cur',
  title: '当前歌',
  artist: '当前歌手',
  hash: 'hash_cur',
  albumAudioId: '111',
);

const Song _queuedSong = Song(
  id: 'q1',
  title: '队列歌',
  artist: '队列歌手',
  hash: 'hash_q1',
  albumAudioId: '222',
);

Future<void> _pumpDiscover(
  WidgetTester tester, {
  required MusicApi api,
  required AuthController auth,
  required _FakePlayerController player,
  ThemeData? theme,
  Size size = const Size(800, 4200),
  double textScale = 1.0,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: DiscoverPage(api: api, auth: auth, player: player),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  late _FakeDiscoverApi api;
  late _FakeAuthController auth;
  late _FakePlayerController player;

  setUp(() {
    debugDesktopFormFactorOverride = false;
    api = _FakeDiscoverApi();
    auth = _FakeAuthController();
    player = _FakePlayerController()
      ..currentSong = _currentSong
      ..queue = [_queuedSong];
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('正常数据：12 个板块分组各自渲染', (tester) async {
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    // AppBar 与各板块标题
    expect(find.text('发现'), findsOneWidget);
    for (final title in const [
      '悦库精选',
      '悦库',
      '悦库 FM',
      '每日风格推荐',
      'AI 推荐',
      'PC 电台',
      '每日好友推荐',
      '历史推荐',
      'Top IP',
      '青春卡片',
      '新碟上架',
      '刷刷',
    ]) {
      expect(find.text(title), findsOneWidget, reason: '缺少板块：$title');
    }

    // 各板块内容
    expect(find.text('Banner一'), findsOneWidget);
    expect(find.text('悦库歌曲'), findsOneWidget);
    expect(find.text('FM歌曲'), findsOneWidget);
    expect(find.text('民谣'), findsOneWidget);
    expect(find.text('摇滚'), findsOneWidget);
    expect(find.text('AI歌曲'), findsOneWidget);
    expect(find.text('PC电台一'), findsOneWidget);
    expect(find.text('PC电台二'), findsOneWidget);
    expect(find.text('好友小明'), findsOneWidget);
    expect(find.text('好友小红'), findsOneWidget);
    expect(find.text('历史歌曲'), findsOneWidget);
    expect(find.text('Top IP 一'), findsOneWidget);
    expect(find.text('Top IP 二'), findsOneWidget);
    expect(find.text('青春歌曲'), findsOneWidget);
    expect(find.text('新碟一'), findsOneWidget);
    expect(find.text('新碟二'), findsOneWidget);
    expect(find.text('刷刷歌曲'), findsOneWidget);

    // 每个接口各调用一次；AI 携带当前播放 + 队列的 albumAudioId
    expect(api.bannerCalls, 1);
    expect(api.yuekuCalls, 1);
    expect(api.yuekuFmCalls, 1);
    expect(api.styleCalls, 1);
    expect(api.aiCalls, 1);
    expect(api.lastAiAlbumAudioIds, '111,222');
    expect(api.pcCalls, 1);
    expect(api.friendCalls, 1);
    expect(api.historyCalls, 1);
    expect(api.topIpCalls, 1);
    expect(api.youthCalls, 1);
    expect(api.albumsCalls, 1);
    expect(api.brushCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单板块异常 / 失败信封不影响其他板块，且可独立重试', (tester) async {
    api.bannerError = Exception('socket error');
    api.yuekuData = {
      'status': 0,
      'errcode': 9,
      'error': '服务不可用',
      'data': <String, dynamic>{},
    };
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    final bannerSection = find.byKey(const Key('discover_section_banner'));
    final yuekuSection = find.byKey(const Key('discover_section_yueku'));

    expect(
      find.descendant(of: bannerSection, matching: find.textContaining('加载失败')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bannerSection, matching: find.textContaining('网络连接失败')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: bannerSection,
        matching: find.widgetWithText(TextButton, '重试'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: yuekuSection, matching: find.textContaining('加载失败')),
      findsOneWidget,
    );
    expect(find.text('Banner一'), findsNothing);
    expect(find.text('悦库歌曲'), findsNothing);

    // 其余板块照常展示
    expect(find.text('FM歌曲'), findsOneWidget);
    expect(find.text('民谣'), findsOneWidget);
    expect(find.text('AI歌曲'), findsOneWidget);
    expect(find.text('PC电台一'), findsOneWidget);
    expect(find.text('好友小明'), findsOneWidget);
    expect(find.text('历史歌曲'), findsOneWidget);
    expect(find.text('Top IP 一'), findsOneWidget);
    expect(find.text('青春歌曲'), findsOneWidget);
    expect(find.text('新碟一'), findsOneWidget);
    expect(find.text('刷刷歌曲'), findsOneWidget);

    // 只重试 Banner：悦库保持失败态
    api.bannerError = null;
    api.banner = _bannerPayload();
    await tester.tap(
      find.descendant(
        of: bannerSection,
        matching: find.widgetWithText(TextButton, '重试'),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.bannerCalls, 2);
    expect(find.text('Banner一'), findsOneWidget);
    expect(
      find.descendant(of: yuekuSection, matching: find.textContaining('加载失败')),
      findsOneWidget,
    );

    // 再重试悦库：失败态消失并展示内容
    api.yuekuData = _yuekuPayload();
    await tester.tap(
      find.descendant(
        of: yuekuSection,
        matching: find.widgetWithText(TextButton, '重试'),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.yuekuCalls, 2);
    expect(find.text('悦库歌曲'), findsOneWidget);
    expect(
      find.descendant(of: yuekuSection, matching: find.textContaining('加载失败')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('空数据板块隐藏且不影响其他板块', (tester) async {
    api.banner = _emptyListPayload();
    api.yuekuData = _emptyPayload();
    api.brushData = _emptyListPayload();
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    expect(find.text('悦库精选'), findsNothing);
    expect(find.text('Banner一'), findsNothing);
    expect(find.text('悦库'), findsNothing);
    expect(find.text('刷刷'), findsNothing);
    expect(find.text('刷刷歌曲'), findsNothing);
    // 其他板块正常
    expect(find.text('FM歌曲'), findsOneWidget);
    expect(find.text('AI歌曲'), findsOneWidget);
    expect(find.text('暂时没有发现内容'), findsNothing);
  });

  testWidgets('全部为空展示页面级空态', (tester) async {
    api.banner = _emptyListPayload();
    api.yuekuData = _emptyPayload();
    api.yuekuFmData = _emptyListPayload();
    api.style = _emptyPayload();
    api.ai = _emptyPayload();
    api.pcDiantaiData = _emptyPayload();
    api.friend = _emptyListPayload();
    api.history = _emptyListPayload();
    api.topIpData = _emptyPayload();
    api.youth = _emptyPayload();
    api.albums = _emptyPayload();
    api.brushData = _emptyListPayload();
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    expect(find.text('暂时没有发现内容'), findsOneWidget);
    expect(find.text('悦库精选'), findsNothing);
    expect(find.text('悦库'), findsNothing);
    expect(find.text('刷刷'), findsNothing);
    expect(find.widgetWithText(TextButton, '重试'), findsNothing);
    expect(find.text('加载中…'), findsNothing);
  });

  testWidgets('未登录：好友 / 历史展示登录提示且不发请求，登录后自动补载', (tester) async {
    auth.isLoggedIn = false;
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    expect(api.friendCalls, 0);
    expect(api.historyCalls, 0);
    expect(find.text('登录后查看每日好友推荐'), findsOneWidget);
    expect(find.text('登录后查看历史推荐'), findsOneWidget);
    expect(find.text('好友小明'), findsNothing);
    expect(find.text('历史歌曲'), findsNothing);
    // 其余板块照常加载
    expect(find.text('AI歌曲'), findsOneWidget);
    expect(find.text('刷刷歌曲'), findsOneWidget);

    auth.isLoggedIn = true;
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 1);
    expect(api.historyCalls, 1);
    expect(find.text('好友小明'), findsOneWidget);
    expect(find.text('历史歌曲'), findsOneWidget);
    expect(find.text('登录后查看每日好友推荐'), findsNothing);
    expect(find.text('登录后查看历史推荐'), findsNothing);
  });

  testWidgets('Fake Auth 未实现 isLoggedIn 时按未登录降级且不崩溃', (tester) async {
    final noAuth = _NoAuthMethodController();
    await _pumpDiscover(tester, api: api, auth: noAuth, player: player);

    expect(api.friendCalls, 0);
    expect(api.historyCalls, 0);
    expect(find.text('登录后查看每日好友推荐'), findsOneWidget);
    expect(find.text('登录后查看历史推荐'), findsOneWidget);
    expect(find.text('AI歌曲'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 推荐：无 albumAudioIds 展示引导不请求；有歌曲后刷新携带 ids', (tester) async {
    player.currentSong = null;
    player.queue = [];
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    expect(api.aiCalls, 0);
    expect(find.text('AI 推荐'), findsOneWidget);
    expect(find.text('播放几首歌后，为你生成 AI 推荐'), findsOneWidget);
    expect(find.text('AI歌曲'), findsNothing);

    player.currentSong = const Song(
      id: 'new',
      title: '新歌',
      artist: '新歌手',
      hash: 'hash_new',
      albumAudioId: '555',
    );
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(api.aiCalls, 1);
    expect(api.lastAiAlbumAudioIds, '555');
    expect(find.text('AI歌曲'), findsOneWidget);
    expect(find.text('播放几首歌后，为你生成 AI 推荐'), findsNothing);
  });

  testWidgets('AI 推荐：albumAudioIds 去重并最多取 8 个', (tester) async {
    player.currentSong = const Song(
      id: 'c',
      title: 'c',
      artist: 'c',
      hash: 'hc',
      albumAudioId: '1',
    );
    player.queue = [
      for (var i = 1; i <= 10; i++)
        Song(
          id: 'q$i',
          title: 'q$i',
          artist: 'q',
          hash: 'hq$i',
          albumAudioId: '$i',
        ),
    ];
    await _pumpDiscover(tester, api: api, auth: auth, player: player);
    expect(api.lastAiAlbumAudioIds, '1,2,3,4,5,6,7,8');
  });

  testWidgets('点击歌曲 / 分组 / Banner / 新碟经播放入口播放并携带队列', (tester) async {
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    await tester.tap(find.text('刷刷歌曲'));
    await tester.pump();
    expect(player.playedSongs, hasLength(1));
    expect(player.playedSongs.last.title, '刷刷歌曲');
    expect(player.playedQueues.last.map((s) => s.title), ['刷刷歌曲']);

    // 分组卡片点击播放首曲，队列为组内全部歌曲
    await tester.tap(find.text('民谣'));
    await tester.pump();
    expect(player.playedSongs, hasLength(2));
    expect(player.playedSongs.last.title, '民谣歌');
    expect(
      player.playedQueues.last.map((s) => s.title),
      ['民谣歌', '民谣歌二'],
    );

    // Banner 内嵌歌曲可播放
    await tester.tap(find.text('Banner一'));
    await tester.pump();
    expect(player.playedSongs, hasLength(3));
    expect(player.playedSongs.last.title, 'Banner歌曲');

    // 新碟含歌曲时可播放
    await tester.tap(find.text('新碟一'));
    await tester.pump();
    expect(player.playedSongs, hasLength(4));
    expect(player.playedSongs.last.title, '新碟歌曲');

    // 无歌曲的新碟/卡片无点击回调：点击不触发播放
    await tester.tap(find.text('新碟二'), warnIfMissed: false);
    await tester.pump();
    expect(player.playedSongs, hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('整页刷新：下拉刷新与 AppBar 刷新按钮重新加载全部板块', (tester) async {
    await _pumpDiscover(tester, api: api, auth: auth, player: player);
    expect(api.brushCalls, 1);
    expect(api.bannerCalls, 1);

    api.brushData = {
      'data': [_songJson('刷新后歌曲')],
    };
    api.banner = {
      'banners': [
        {'title': 'Banner二'},
      ],
    };

    final indicator = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    await indicator.onRefresh();
    await tester.pumpAndSettle();

    expect(api.brushCalls, 2);
    expect(api.bannerCalls, 2);
    expect(api.aiCalls, 2);
    expect(find.text('刷新后歌曲'), findsOneWidget);
    expect(find.text('刷刷歌曲'), findsNothing);
    expect(find.text('Banner二'), findsOneWidget);

    api.banner = {
      'banners': [
        {'title': 'Banner三'},
      ],
    };
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(api.bannerCalls, 3);
    expect(api.brushCalls, 3);
    expect(find.text('Banner三'), findsOneWidget);
    expect(find.text('Banner二'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A→B 切号：好友 / 历史重载且 A 的在途响应被丢弃', (tester) async {
    final friendGateA = Completer<Map<String, dynamic>>();
    final historyGateA = Completer<Map<String, dynamic>>();
    api.friendGate = friendGateA;
    api.historyGate = historyGateA;
    await _pumpDiscover(
      tester,
      api: api,
      auth: auth,
      player: player,
      settle: false,
    );
    expect(api.friendCalls, 1);
    expect(api.historyCalls, 1);
    expect(find.text('好友小明'), findsNothing);
    expect(find.text('历史歌曲'), findsNothing);

    // A → B 切号：放开闸门并换成 B 的数据，身份变化触发重载。
    api.friendGate = null;
    api.historyGate = null;
    api.friend = {
      'data': [
        {
          'user_name': 'B的好友',
          'song_list': [_songJson('B好友歌曲')],
        },
        {
          'nickname': 'B的好友二',
          'song_list': [_songJson('B好友二歌曲')],
        },
      ],
    };
    api.history = {
      'data': [
        {
          'date': '2026-12-25',
          'song_list': [_songJson('B历史歌曲')],
        },
      ],
    };
    auth.currentUserId = 'user_B';
    auth.identityRevision = 1;
    auth.notifyListeners();
    await tester.pump();
    await tester.pump();

    expect(api.friendCalls, 2);
    expect(api.historyCalls, 2);
    expect(find.text('B的好友'), findsOneWidget);
    expect(find.text('B历史歌曲'), findsOneWidget);
    expect(find.text('好友小明'), findsNothing);
    expect(find.text('历史歌曲'), findsNothing);

    // A 的旧请求此时才返回：必须因代数不匹配被丢弃，不得覆盖 B 的数据。
    friendGateA.complete(_friendPayload());
    historyGateA.complete(_historyPayload());
    await tester.pumpAndSettle();
    expect(api.friendCalls, 2);
    expect(api.historyCalls, 2);
    expect(find.text('B的好友'), findsOneWidget);
    expect(find.text('B历史歌曲'), findsOneWidget);
    expect(find.text('好友小明'), findsNothing);
    expect(find.text('历史歌曲'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切号回滚 / 相同身份通知 / 登出：按身份三元组正确处理', (tester) async {
    await _pumpDiscover(tester, api: api, auth: auth, player: player);
    expect(api.friendCalls, 1);
    expect(api.historyCalls, 1);
    expect(find.text('好友小明'), findsOneWidget);
    expect(find.text('历史歌曲'), findsOneWidget);

    // 同一身份三元组的其它通知：不重复加载。
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 1);
    expect(api.historyCalls, 1);

    // 切到 B：userId + identityRevision 变化 → 重载 B 数据。
    api.friend = {
      'data': [
        {
          'user_name': 'B的好友',
          'song_list': [_songJson('B好友歌曲')],
        },
        {
          'nickname': 'B的好友二',
          'song_list': [_songJson('B好友二歌曲')],
        },
      ],
    };
    api.history = {
      'data': [
        {
          'date': '2026-12-25',
          'song_list': [_songJson('B历史歌曲')],
        },
      ],
    };
    auth.currentUserId = 'user_B';
    auth.identityRevision = 1;
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 2);
    expect(api.historyCalls, 2);
    expect(find.text('B的好友'), findsOneWidget);
    expect(find.text('B历史歌曲'), findsOneWidget);

    // 切号失败回滚：userId 变回 A、修订号继续递增 → 重载 A 数据。
    api.friend = _friendPayload();
    api.history = _historyPayload();
    auth.currentUserId = 'user_1';
    auth.identityRevision = 2;
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 3);
    expect(api.historyCalls, 3);
    expect(find.text('好友小明'), findsOneWidget);
    expect(find.text('历史歌曲'), findsOneWidget);
    expect(find.text('B的好友'), findsNothing);

    // 仅修订号变化（userId 不变）也必须重载。
    auth.identityRevision = 3;
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 4);
    expect(api.historyCalls, 4);

    // 相同三元组再次通知：不重复加载。
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 4);
    expect(api.historyCalls, 4);

    // 登出：清空旧账号数据并置登录提示，不再请求。
    auth.isLoggedIn = false;
    auth.identityRevision = 4;
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(api.friendCalls, 4);
    expect(api.historyCalls, 4);
    expect(find.text('好友小明'), findsNothing);
    expect(find.text('历史歌曲'), findsNothing);
    expect(find.text('登录后查看每日好友推荐'), findsOneWidget);
    expect(find.text('登录后查看历史推荐'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新在途时禁用刷新按钮并忽略重复触发', (tester) async {
    await _pumpDiscover(tester, api: api, auth: auth, player: player);
    expect(api.brushCalls, 1);
    expect(api.bannerCalls, 1);
    final refreshButton = find.byKey(const Key('discover_refresh_button'));
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNotNull);

    final gate = Completer<Map<String, dynamic>>();
    api.brushGate = gate;
    await tester.tap(refreshButton);
    await tester.pump();
    expect(api.brushCalls, 2);
    expect(api.bannerCalls, 2);
    // 在途：按钮禁用并显示进度。
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNull);
    expect(
      find.descendant(
        of: refreshButton,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );

    // 连点按钮无效。
    await tester.tap(refreshButton, warnIfMissed: false);
    await tester.pump();
    // 下拉刷新回调同样被守卫拦截。
    final indicator = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    await indicator.onRefresh();
    await tester.pump();
    expect(api.brushCalls, 2);
    expect(api.bannerCalls, 2);

    // 完成后重新启用并展示刷新数据。
    final refreshedPayload = {
      'data': [_songJson('刷新后歌曲')],
    };
    api.brushData = refreshedPayload;
    api.brushGate = null;
    gate.complete(refreshedPayload);
    await tester.pumpAndSettle();
    expect(api.brushCalls, 2);
    expect(find.text('刷新后歌曲'), findsOneWidget);
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNotNull);
    expect(
      find.descendant(
        of: refreshButton,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 MusicApi 解包链路：裸 List → _asRawMap 与裸 Map 正常渲染', (tester) async {
    final client = _UnwrappedFakeClient();
    final realApi = MusicApi(client);
    await _pumpDiscover(tester, api: realApi, auth: auth, player: player);

    expect(find.text('真实Banner'), findsOneWidget);
    expect(find.text('真实悦库歌曲'), findsOneWidget);
    expect(find.text('真实FM歌曲'), findsOneWidget);
    expect(find.text('真实风格歌曲'), findsOneWidget);
    expect(find.text('真实AI歌曲'), findsOneWidget);
    expect(find.text('真实PC电台'), findsOneWidget);
    expect(find.text('真实好友'), findsOneWidget);
    expect(find.text('真实好友二'), findsOneWidget);
    expect(find.text('真实TopIP'), findsOneWidget);
    expect(find.text('真实青春歌曲'), findsOneWidget);
    expect(find.text('真实新碟'), findsOneWidget);
    expect(find.text('真实刷刷歌曲'), findsOneWidget);
    // 失败信封原样透传：历史推荐独立失败，不拖累其它板块。
    expect(
      find.descendant(
        of: find.byKey(const Key('discover_section_history')),
        matching: find.textContaining('加载失败'),
      ),
      findsOneWidget,
    );
    expect(
      client.requested,
      containsAll([
        '/yueku',
        '/yueku/banner',
        '/yueku/fm',
        '/everyday/style/recommend',
        '/ai/recommend',
        '/pc/diantai',
        '/everyday/friend',
        '/everyday/history',
        '/top/ip',
        '/top/card/youth',
        '/top/album',
        '/brush',
      ]),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('历史推荐展示可读日期标题，不暴露 RT_ 内部名称', (tester) async {
    api.history = {
      'status': 1,
      'error_code': 0,
      'data': {
        'lists': [
          {
            'history_name': 'RT_414439786_20261224',
            'date': '20261224',
            'history_title': '2026.12.24 推荐歌单',
            'song_list': [_songJson('历史歌曲一')],
          },
          {
            'history_name': 'RT_414439786_20261223',
            'date': '20261223',
            'history_title': '2026.12.23 推荐歌单',
            'song_list': [_songJson('历史歌曲二')],
          },
        ],
      },
    };
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    final section = find.byKey(const Key('discover_section_history'));
    expect(
      find.descendant(of: section, matching: find.text('2026.12.24 推荐歌单')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: section, matching: find.text('2026.12.23 推荐歌单')),
      findsOneWidget,
    );
    expect(find.textContaining('RT_414439786'), findsNothing);
  });

  testWidgets('好友推荐 401 时显示不支持提示，而不是误导为网络失败', (tester) async {
    api.friendError = Exception(
      'ApiException(500): Upstream API error: 上游 HTTP 状态异常: 401',
    );
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    final section = find.byKey(const Key('discover_section_friend'));
    expect(
      find.descendant(of: section, matching: find.textContaining('好友推荐暂不可用')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: section, matching: find.textContaining('网络连接失败')),
      findsNothing,
    );
    expect(
      find.descendant(of: section, matching: find.text('重试')),
      findsNothing,
    );
  });

  testWidgets('好友推荐失败信封同样降级为不可用提示', (tester) async {
    api.friend = {
      'status': 0,
      'error_code': 401,
      'error': 'Upstream API error: 上游 HTTP 状态异常: 401',
    };
    await _pumpDiscover(tester, api: api, auth: auth, player: player);

    final section = find.byKey(const Key('discover_section_friend'));
    expect(
      find.descendant(of: section, matching: find.textContaining('好友推荐暂不可用')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: section, matching: find.textContaining('网络连接失败')),
      findsNothing,
    );
  });

  testWidgets('移动端播放中在发现页底部悬浮 MiniPlayer，桌面形态隐藏', (tester) async {
    await _pumpDiscover(tester, api: api, auth: auth, player: player);
    expect(find.byType(MiniPlayer), findsOneWidget);

    debugDesktopFormFactorOverride = true;
    await _pumpDiscover(tester, api: api, auth: auth, player: player);
    expect(find.byType(MiniPlayer), findsNothing);
  });

  testWidgets('发现页可垂直滚动，MiniPlayer 悬浮层不拦截内容滚动', (tester) async {
    await _pumpDiscover(
      tester,
      api: api,
      auth: auth,
      player: player,
      size: const Size(390, 800),
    );
    final scrollable = find
        .descendant(
          of: find.byKey(const Key('discover_scroll_view')),
          matching: find.byType(Scrollable),
        )
        .first;
    final before = tester.state<ScrollableState>(scrollable).position.pixels;
    await tester.drag(
      find.byKey(const Key('discover_scroll_view')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    final after = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(after, greaterThan(before));
  });

  testWidgets('深色主题 + 1.3 倍字号窄屏渲染不溢出', (tester) async {
    await _pumpDiscover(
      tester,
      api: api,
      auth: auth,
      player: player,
      theme: AppTheme.dark(),
      size: const Size(390, 3800),
      textScale: 1.3,
    );
    expect(find.text('悦库精选'), findsOneWidget);
    expect(find.text('悦库歌曲'), findsOneWidget);
    expect(find.text('新碟一'), findsOneWidget);
    expect(find.text('刷刷歌曲'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
