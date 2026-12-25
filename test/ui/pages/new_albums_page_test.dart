import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cache_service.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/album_detail_page.dart';
import 'package:shiyin_music/ui/pages/new_albums_page.dart';
import 'package:shiyin_music/ui/pages/rank_page.dart';

class _FakeMusicApi implements MusicApi {
  var shopCalls = 0;
  final List<String> infoAlbumIds = [];
  Future<dynamic> Function()? onAlbumShop;
  Future<dynamic> Function(String albumId)? onAlbumInfo;

  @override
  Future<Map<String, dynamic>> albumShop() async {
    shopCalls++;
    final handler = onAlbumShop;
    if (handler != null) return asMap(await handler());
    return <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> albumInfo(
    String albumId, {
    String? fields,
  }) async {
    infoAlbumIds.add(albumId);
    final handler = onAlbumInfo;
    if (handler != null) return asMap(await handler(albumId));
    return <String, dynamic>{};
  }

  @override
  Future<SongPage> albumSongsPageAll(
    String id, {
    int startPage = 1,
    int pageSize = 50,
  }) async {
    return const SongPage(songs: [], rawItemCount: 0);
  }

  @override
  Future<List<RankCategory>> rankList({int withSong = 0}) async => [
    const RankCategory(
      rankId: 6666,
      rankName: '酷狗飙升榜',
      rankCid: 241087,
      updateFrequency: '每天更新',
    ),
  ];

  @override
  Future<List<Song>> newSongs({int rankId = 0, int page = 1}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = false;

  @override
  String? errorMessage;

  @override
  bool isLiked(Song song) => false;

  @override
  PlaylistSummary? findCollectedAlbum(String albumId) => null;

  @override
  Future<void> collectAlbum({
    required String name,
    required String albumId,
    String? singerId,
  }) async {}

  @override
  Future<void> deleteOrUncollectPlaylist(PlaylistSummary playlist) async {}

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
  DownloadController? downloadController;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 真实通道下 albumShop 返回已解包形态：data 为 Map 时是裸 Map
/// （如 {'album_list': [...]}）；data 为 List 时被 _asRawMap 包成 {'data': [...]}。
Map<String, dynamic> _shopPayload(List<Map<String, dynamic>> albums) => {
  'album_list': albums,
};

final _twoAlbums = [
  {
    'album_name': '新碟一',
    'singer_name': '歌手A',
    'media_id': 88001,
    'topic_id': 66,
    'pic': 'https://x/1.jpg',
    'price': 1200,
    'buy_num': 321,
  },
  {
    'album_name': '新碟二',
    'singer_name': '歌手B',
    'album_id': '88002',
    'cover': 'https://x/2.jpg',
    'price': 1250,
  },
];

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
    api.onAlbumShop = () async => _shopPayload(_twoAlbums);
    api.onAlbumInfo = (albumId) async => {
      'album_id': albumId,
      'album_name': '新碟一详情',
      'author_name': '歌手A',
      'author_id': '3520',
      'intro': '来自专辑详情的内容',
      'songs': [
        {
          'hash': 'hash_detail',
          'audio_name': '专辑曲',
          'author_name': '歌手A',
        },
      ],
    };
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Widget buildSubject({TextScaler? textScaler}) {
    Widget page = NewAlbumsPage(api: api, auth: auth, player: player);
    if (textScaler != null) {
      page = MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 800),
          textScaler: textScaler,
        ),
        child: page,
      );
    }
    return MaterialApp(home: page);
  }

  testWidgets('加载新碟列表展示专辑名/歌手/价格，点击卡片进入专辑详情页并加载详情', (tester) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(api.shopCalls, 1);
    expect(find.text('新碟上架'), findsOneWidget);
    expect(find.text('新碟一'), findsOneWidget);
    expect(find.text('歌手A'), findsOneWidget);
    expect(find.text('¥12'), findsOneWidget);
    expect(find.text('新碟二'), findsOneWidget);
    expect(find.text('歌手B'), findsOneWidget);
    expect(find.text('¥12.50'), findsOneWidget);

    await tester.tap(find.text('新碟一'));
    await tester.pumpAndSettle();

    expect(find.byType(AlbumDetailPage), findsOneWidget);
    expect(api.infoAlbumIds, ['88001']);
    expect(find.text('新碟一详情'), findsWidgets);
    expect(find.text('来自专辑详情的内容'), findsOneWidget);
    expect(find.text('专辑曲'), findsOneWidget);
  });

  testWidgets('albumShop 以 data 列表包裹（MusicApi 列表包裹形态）时也能展示', (tester) async {
    api.onAlbumShop = () async => {'data': _twoAlbums};
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('新碟一'), findsOneWidget);
    expect(find.text('新碟二'), findsOneWidget);
  });

  testWidgets('加载异常展示错误态与重试，重试成功显示列表', (tester) async {
    var attempts = 0;
    api.onAlbumShop = () async {
      attempts++;
      if (attempts == 1) throw Exception('boom');
      return _shopPayload([
        {
          'album_name': '重试后新碟',
          'singer_name': '歌手R',
          'media_id': 99001,
          'pic': 'https://x/r.jpg',
        },
      ]);
    };
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('新碟加载失败'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('重试后新碟'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('新碟加载失败'), findsNothing);
    expect(find.text('重试后新碟'), findsOneWidget);
  });

  testWidgets('失败信封展示错误态而不是空态', (tester) async {
    api.onAlbumShop = () async => {
      'status': 0,
      'err_code': 40003,
      'error': '唱片店维护中',
    };
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('新碟加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('暂无新碟'), findsNothing);
  });

  testWidgets('成功但列表为空展示空态，可点击刷新重试', (tester) async {
    api.onAlbumShop = () async => _shopPayload([]);
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('暂无新碟'), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);

    api.onAlbumShop = () async => _shopPayload(_twoAlbums);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();

    expect(api.shopCalls, 2);
    expect(find.text('暂无新碟'), findsNothing);
    expect(find.text('新碟一'), findsOneWidget);
  });

  testWidgets('缺专辑 ID 的条目仍展示但点击不进入详情并提示', (tester) async {
    api.onAlbumShop = () async => _shopPayload([
      {
        'album_name': '无 ID 新碟',
        'singer_name': '歌手C',
        'pic': 'https://x/none.jpg',
      },
    ]);
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('无 ID 新碟'), findsOneWidget);
    await tester.tap(find.text('无 ID 新碟'));
    await tester.pumpAndSettle();

    expect(find.byType(AlbumDetailPage), findsNothing);
    expect(find.text('该专辑暂不支持查看详情'), findsOneWidget);
    expect(api.infoAlbumIds, isEmpty);
  });

  testWidgets('刷新失败保留已有列表并提示友好错误', (tester) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();
    expect(find.text('新碟一'), findsOneWidget);

    api.onAlbumShop = () async => throw Exception('boom');
    await tester.tap(find.byKey(const ValueKey('new_albums_refresh')));
    await tester.pumpAndSettle();

    expect(api.shopCalls, 2);
    expect(find.text('新碟一'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
    expect(find.text('新碟加载失败'), findsNothing);
  });

  testWidgets('窄屏大字体下网格卡片不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.onAlbumShop = () async => _shopPayload([
      {
        'album_name': '一张名字特别特别长的新碟标题用于验证大字体下两行省略不会溢出',
        'singer_name': '歌手名字也很长很长很长很长',
        'media_id': 88001,
        'pic': 'https://x/1.jpg',
        'price': 1200,
      },
      {
        'album_name': '新碟二',
        'singer_name': '歌手B',
        'media_id': 88002,
        'pic': 'https://x/2.jpg',
        'price': 1250,
      },
    ]);
    await tester.pumpWidget(
      buildSubject(textScaler: const TextScaler.linear(1.4)),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('一张名字特别特别长的新碟标题'), findsOneWidget);
  });

  testWidgets('RankPage 排行榜标题行「新碟上架」入口进入新碟页', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RankPage(
            api: api,
            auth: auth,
            player: player,
            cache: CacheService(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('rank_open_new_albums'));
    expect(entry, findsOneWidget);
    expect(find.text('新碟上架'), findsOneWidget);

    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(NewAlbumsPage), findsOneWidget);
    expect(api.shopCalls, 1);
    expect(find.text('新碟一'), findsOneWidget);
  });
}
