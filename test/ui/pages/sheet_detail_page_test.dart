import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/sheet_detail_page.dart';
import 'package:shiyin_music/ui/pages/sheet_list_page.dart';

class _FakeApi extends Fake implements MusicApi {
  Future<Map<String, dynamic>> Function(String id, String? source)?
      onSheetDetail;
  Future<Map<String, dynamic>> Function(
    String albumAudioId,
    int opernType,
    int page,
    int pageSize,
  )?
  onSheetList;

  final List<Map<String, Object?>> sheetDetailCalls = [];
  final List<Map<String, Object?>> sheetListCalls = [];

  @override
  Future<Map<String, dynamic>> sheetDetail(
    String id, {
    String? source,
  }) async {
    sheetDetailCalls.add({'id': id, 'source': source});
    final handler = onSheetDetail;
    if (handler != null) return handler(id, source);
    return _detailPayload();
  }

  @override
  Future<Map<String, dynamic>> sheetList({
    String? albumAudioId,
    int opernType = 0,
    int page = 1,
    int pageSize = 30,
  }) async {
    sheetListCalls.add({
      'albumAudioId': albumAudioId,
      'opernType': opernType,
      'page': page,
      'pageSize': pageSize,
    });
    final handler = onSheetList;
    if (handler != null) {
      return handler(albumAudioId ?? '', opernType, page, pageSize);
    }
    return {
      'song': {
        'songname': '一路生花',
        'author_name': '温奕心',
        'album_audio_id': 317568292,
        'album_cover': 'http://imge.kugou.com/stdmusic/{size}/s.jpg',
      },
      'total': 1,
      'list': [
        {
          'id': 's1',
          'version_info': '智能钢琴谱',
          'opern_type': 1,
          'source': 5,
          'opern_tune': '',
          'avg_score': 0,
          'g_user': {'nickname': '曲谱助手'},
        },
      ],
    };
  }
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  bool showUnavailableSongs = false;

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
  DownloadController? downloadController;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  Song? lastPlayedSong;
  List<Song>? lastQueue;
  int playCalls = 0;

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
    playCalls++;
    lastPlayedSong = song;
    lastQueue = queue;
    this.queue = queue ?? [song];
    currentSong = song;
    isPlaying = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = false;

  @override
  String? currentUserId;

  @override
  int identityRevision = 0;

  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name != '/') pushed.add(route);
    super.didPush(route, previousRoute);
  }
}

Map<String, dynamic> _detailPayload({
  String hash = 'HASH_SHEET',
  bool withPics = true,
  bool withPreviewUrl = false,
  String? versionInfo = 'AI曲谱伴奏版',
  List<Map<String, dynamic>> aiOpern = const [
    {'tune': 'C', 'xml_file': 'https://yuekubssdlbig.kugou.com/a.xml'},
  ],
}) => {
  'opern_tune': 'C',
  'id': '1575308687008997376',
  'version_info': ?versionInfo,
  'released_at': '2022-01-21 08:58:38',
  'audio_id': 92351310,
  'opern_author': '温奕心',
  'opern_name': '一路生花',
  'ai_opern': aiOpern,
  'opern_type': 1,
  'source': 2,
  'view_num': 8888,
  'avg_score': 4.7,
  'pics': withPics
      ? [
          'https://webimg.kgimg.com/p1.jpg',
          'http://webimg.kgimg.com/p2.jpg',
        ]
      : <String>[],
  'song': {
    'is_publish': 1,
    'hash': hash,
    'author_name': '温奕心',
    'album_audio_id': 317568292,
    'album_id': 45305792,
    'audio_length': 256286,
    'album_cover': 'http://imge.kugou.com/stdmusic/{size}/s.jpg',
    'audio_id': 92351310,
    'songname': '一路生花',
  },
  'g_user': {
    'nickname': '曲谱助手',
    'avatar': 'http://imge.kugou.com/avatar.jpg',
  },
  if (withPreviewUrl)
    'third': {
      'preview_url': 'https://y.qq.com/m/client/guitar_community/x.html',
    },
};

void _usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(430, 1300);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _host(
  _FakeApi api,
  _FakePlayerController player,
  _FakeAuthController auth, {
  List<NavigatorObserver> observers = const [],
}) {
  return MaterialApp(
    navigatorObservers: observers,
    home: SheetDetailPage(
      api: api,
      auth: auth,
      player: player,
      sheetId: '1575308687008997376',
      source: '2',
      fallbackTitle: '回退标题',
      fallbackCoverUrl: 'http://fallback/cover.jpg',
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeApi api;
  late _FakePlayerController player;
  late _FakeAuthController auth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    debugDesktopFormFactorOverride = false;
    api = _FakeApi();
    player = _FakePlayerController();
    auth = _FakeAuthController();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('曲谱详情展示元信息/预览图，进入歌曲曲谱清单并播放歌曲', (tester) async {
    _usePhoneSurface(tester);
    final observer = _RecordingObserver();
    await tester.pumpWidget(_host(api, player, auth, observers: [observer]));
    await tester.pumpAndSettle();

    expect(api.sheetDetailCalls, [
      {'id': '1575308687008997376', 'source': '2'},
    ]);
    expect(find.text('一路生花'), findsOneWidget);
    expect(find.text('温奕心 · 发布者：曲谱助手'), findsOneWidget);
    expect(find.text('钢琴谱'), findsOneWidget);
    expect(find.text('选调 C'), findsOneWidget);
    expect(find.text('AI 曲谱'), findsOneWidget);
    expect(find.text('AI曲谱伴奏版'), findsOneWidget);
    expect(find.text('8888 次浏览 · 4.7 分 · 2022-01-21 08:58:38'), findsOneWidget);
    expect(find.text('曲谱预览'), findsOneWidget);
    expect(find.text('共 2 张预览图'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet-detail-play')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('sheet-detail-song-sheets')),
      findsOneWidget,
    );

    // 重复点击「查看该歌曲全部曲谱」只推入一次歌曲曲谱清单页。
    final songSheetsButton = find.byKey(
      const ValueKey('sheet-detail-song-sheets'),
    );
    await tester.tap(songSheetsButton);
    await tester.tap(songSheetsButton, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(observer.pushed, hasLength(1));
    expect(find.byType(SongSheetListPage), findsOneWidget);
    expect(api.sheetListCalls.first, {
      'albumAudioId': '317568292',
      'opernType': 0,
      'page': 1,
      'pageSize': 30,
    });
    expect(find.text('智能钢琴谱'), findsOneWidget);

    // 返回详情页后播放关联歌曲。
    Navigator.of(tester.element(find.byType(SongSheetListPage))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(SheetDetailPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sheet-detail-play')));
    await tester.pump();
    expect(player.playCalls, 1);
    expect(player.lastPlayedSong?.title, '一路生花');
    expect(player.lastPlayedSong?.hash, 'HASH_SHEET');
    expect(player.lastPlayedSong?.albumAudioId, '317568292');
    expect(player.lastQueue?.map((s) => s.hash).toList(), ['HASH_SHEET']);
  });

  testWidgets('曲谱详情失败信封与异常重试成功', (tester) async {
    _usePhoneSurface(tester);
    var calls = 0;
    api.onSheetDetail = (id, source) async {
      calls++;
      if (calls == 1) {
        return {
          'status': 0,
          'errcode': 50001,
          'error': '曲谱不存在',
          'data': <String, dynamic>{},
        };
      }
      if (calls == 2) throw Exception('network down');
      return _detailPayload();
    };

    await tester.pumpWidget(_host(api, player, auth));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('一路生花'), findsOneWidget);
    expect(find.text('曲谱预览'), findsOneWidget);
    expect(calls, 3);
  });

  testWidgets('曲谱详情空数据空态重试', (tester) async {
    _usePhoneSurface(tester);
    var empty = true;
    api.onSheetDetail = (id, source) async =>
        empty ? <String, dynamic>{} : _detailPayload();

    await tester.pumpWidget(_host(api, player, auth));
    await tester.pumpAndSettle();
    expect(find.text('暂无曲谱信息'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet-detail-empty-retry')), findsOneWidget);

    empty = false;
    await tester.tap(find.byKey(const ValueKey('sheet-detail-empty-retry')));
    await tester.pumpAndSettle();
    expect(find.text('一路生花'), findsOneWidget);
    expect(find.text('曲谱预览'), findsOneWidget);
  });

  testWidgets('无音源歌曲播放按钮禁用，在线预览提示与查看曲谱仍可用', (tester) async {
    _usePhoneSurface(tester);
    api.onSheetDetail = (id, source) async => _detailPayload(
      hash: '',
      withPics: false,
      withPreviewUrl: true,
      versionInfo: '智能钢琴谱',
      aiOpern: const [],
    );

    await tester.pumpWidget(_host(api, player, auth));
    await tester.pumpAndSettle();

    expect(find.text('支持在线预览'), findsOneWidget);
    expect(find.text('曲谱预览'), findsNothing);
    expect(
      find.text('该曲谱提供在线预览，完整内容请前往酷狗音乐查看'),
      findsOneWidget,
    );
    final playButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('sheet-detail-play')),
    );
    expect(playButton.onPressed, isNull);
    expect(find.text('暂无音源'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('sheet-detail-play')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(player.playCalls, 0);
    expect(
      find.byKey(const ValueKey('sheet-detail-song-sheets')),
      findsOneWidget,
    );
  });
}
