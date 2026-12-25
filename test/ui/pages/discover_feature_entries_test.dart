// 发现页功能入口测试：媒体库 / 青春 / 歌单广场 · 曲谱 三个入口以及「新碟上架 · 全部」入口。
// 注：这里假播放器无当前歌曲（AI 推荐为引导态），发现页不会处于页面级空态，
// 顶部入口条在任一板块状态与空态下都保持可见。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/playlist.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/discover_page.dart';
import 'package:shiyin_music/ui/pages/media_library_page.dart';
import 'package:shiyin_music/ui/pages/new_albums_page.dart';
import 'package:shiyin_music/ui/pages/playlist_square_page.dart';
import 'package:shiyin_music/ui/pages/youth_page.dart';

Map<String, dynamic> _emptyMap() => <String, dynamic>{};
Map<String, dynamic> _emptyList() => {'data': <dynamic>[]};

class _FakeApi extends Fake implements MusicApi {
  // ---- 发现页 12 个板块（全部返回空，发现页进入页面级空态）----
  @override
  Future<Map<String, dynamic>> yuekuBanner() async => _emptyList();
  @override
  Future<Map<String, dynamic>> yueku() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> yuekuFm() async => _emptyList();
  @override
  Future<Map<String, dynamic>> everydayStyleRecommend() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> aiRecommend({String albumAudioIds = ''}) async =>
      _emptyMap();
  @override
  Future<Map<String, dynamic>> pcDiantai() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> everydayFriend() async => _emptyList();
  @override
  Future<Map<String, dynamic>> everydayHistory({
    String mode = 'list',
    String platform = 'ios',
    String? historyName,
    String? date,
  }) async => _emptyList();
  @override
  Future<Map<String, dynamic>> topIp() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> topCardYouth({
    int cardId = 3005,
    int pageSize = 30,
    String? tagId,
  }) async => _emptyMap();
  Future<Map<String, dynamic>> Function()? topAlbumsOverride;

  @override
  Future<Map<String, dynamic>> topAlbums({
    int page = 1,
    int pageSize = 30,
  }) async => topAlbumsOverride?.call() ?? _emptyMap();
  @override
  Future<Map<String, dynamic>> brush({
    int songPoolId = 0,
    String mode = 'normal',
  }) async => _emptyList();

  // ---- 媒体库 ----
  @override
  Future<Map<String, dynamic>> sceneVideoList({
    String? tagId,
    int page = 1,
    int pageSize = 30,
  }) async => _emptyList();
  @override
  Future<Map<String, dynamic>> longAudioDailyRecommend({
    int page = 1,
    int pageSize = 30,
  }) async => _emptyList();
  @override
  Future<Map<String, dynamic>> longAudioRankRecommend() async => _emptyList();
  @override
  Future<Map<String, dynamic>> longAudioVipRecommend() async => _emptyList();
  @override
  Future<Map<String, dynamic>> longAudioWeekRecommend() async => _emptyList();
  @override
  Future<Map<String, dynamic>> ipZone() async => _emptyList();
  @override
  Future<Map<String, dynamic>> sceneLists() async => _emptyList();
  @override
  Future<Map<String, dynamic>> sceneCollectionList({
    String? tagId,
    int page = 1,
    int pageSize = 30,
  }) async => _emptyList();
  @override
  Future<Map<String, dynamic>> themePlaylists() async => _emptyList();

  // ---- 青春 ----
  @override
  Future<Map<String, dynamic>> youthChannelAll({
    int page = 1,
    int pageSize = 30,
  }) async => _emptyMap();
  @override
  Future<Map<String, dynamic>> youthDynamic() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> youthDynamicRecent() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> youthUnionVip() async => _emptyMap();
  @override
  Future<Map<String, dynamic>> youthUserSongs({
    String? userId,
    int page = 1,
    int pageSize = 30,
    int listType = 0,
  }) async => _emptyMap();
  @override
  Future<Map<String, dynamic>> serverNow() async => _emptyMap();

  // ---- 歌单广场 · 曲谱 ----
  @override
  Future<Map<String, dynamic>> playlistTags() async => _emptyMap();
  @override
  Future<List<PlaylistSummary>> recommendedPlaylists({
    int categoryId = 0,
    int page = 1,
  }) async => const [];
  @override
  Future<Map<String, dynamic>> playlistEffect({
    int page = 1,
    int pageSize = 30,
  }) async => _emptyMap();
  @override
  Future<Map<String, dynamic>> sheetCollection({int position = 2}) async =>
      _emptyMap();
  @override
  Future<Map<String, dynamic>> sheetHot({int opernType = 1}) async =>
      _emptyMap();

  // ---- 新碟上架 ----
  @override
  Future<Map<String, dynamic>> albumShop() async => _emptyMap();
}

class _FakeAuth extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = true;

  @override
  String? currentUserId = 'user_1';

  @override
  int identityRevision = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  DownloadController? downloadController;

  @override
  Song? currentSong;

  @override
  List<Song> queue = [];

  @override
  bool isPlaying = false;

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
  }) async {}

  @override
  Future<void> togglePlay() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeApi api;
  late _FakeAuth auth;
  late _FakePlayer player;

  setUp(() {
    debugDesktopFormFactorOverride = false;
    api = _FakeApi();
    auth = _FakeAuth();
    player = _FakePlayer();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: DiscoverPage(api: api, auth: auth, player: player),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('发现页顶部展示三个功能入口', (tester) async {
    await pump(tester);

    expect(find.byKey(const Key('discover_entry_media_library')), findsOneWidget);
    expect(find.byKey(const Key('discover_entry_youth')), findsOneWidget);
    expect(
      find.byKey(const Key('discover_entry_playlist_square')),
      findsOneWidget,
    );
    expect(find.text('媒体库'), findsOneWidget);
    expect(find.text('青春'), findsOneWidget);
    expect(find.text('歌单广场'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击入口分别进入媒体库 / 青春 / 歌单广场页面', (tester) async {
    await pump(tester);

    await tester.tap(find.byKey(const Key('discover_entry_media_library')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaLibraryPage), findsOneWidget);
    expect(find.text('媒体库'), findsWidgets);
    Navigator.of(tester.element(find.byType(MediaLibraryPage))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('discover_entry_youth')));
    await tester.pumpAndSettle();
    expect(find.byType(YouthPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(YouthPage))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('discover_entry_playlist_square')));
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistSquarePage), findsOneWidget);
    Navigator.of(tester.element(find.byType(PlaylistSquarePage))).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('新碟上架有数据时显示「全部」入口并进入新碟上架页', (tester) async {
    api.topAlbumsOverride = () async => {
      'album_list': [
        {'album_id': 'al1', 'album_name': '新碟一', 'singer_name': '歌手甲'},
      ],
    };
    await pump(tester);

    expect(find.byKey(const Key('discover_albums_more')), findsOneWidget);
    await tester.tap(find.byKey(const Key('discover_albums_more')));
    await tester.pumpAndSettle();
    expect(find.byType(NewAlbumsPage), findsOneWidget);
  });
}
