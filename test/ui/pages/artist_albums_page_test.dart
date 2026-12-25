import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/album_detail_page.dart';
import 'package:shiyin_music/ui/pages/artist_albums_page.dart';
import 'package:shiyin_music/ui/widgets/album_grid.dart';

class _FakeMusicApi implements MusicApi {
  final Map<int, ArtistAlbumPage> pages = {};
  final Map<int, Object> errors = {};
  final List<int> requestedPages = [];
  final List<String> albumInfoIds = [];

  @override
  Future<Map<String, dynamic>> albumInfo(
    String albumId, {
    String? fields,
  }) async {
    albumInfoIds.add(albumId);
    return {'album_id': albumId, 'album_name': '专辑详情$albumId', 'author_name': '周杰伦'};
  }

  @override
  Future<ArtistAlbumPage> artistAlbumsPage(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    requestedPages.add(page);
    final error = errors[page];
    if (error != null) throw error;
    return pages[page] ?? const ArtistAlbumPage();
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

class _FakePlayerController extends ChangeNotifier
    implements PlayerController {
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ArtistAlbum _album(int id) =>
    ArtistAlbum(id: '$id', name: '专辑$id', coverUrl: 'https://x/$id.jpg');

void main() {
  late _FakeMusicApi api;
  late _FakeAuthController auth;
  late _FakePlayerController player;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    api = _FakeMusicApi();
    auth = _FakeAuthController();
    player = _FakePlayerController();
  });

  Widget buildSubject({List<ArtistAlbum> initial = const []}) => MaterialApp(
    home: ArtistAlbumsPage(
      api: api,
      auth: auth,
      player: player,
      artistId: '3520',
      artistName: '周杰伦',
      initialAlbums: initial,
    ),
  );

  testWidgets('首屏复用已加载专辑，分页追加去重并按元数据加载更多', (tester) async {
    api.pages[1] = ArtistAlbumPage(
      albums: [_album(2), _album(3)],
      hasMore: true,
    );
    api.pages[2] = ArtistAlbumPage(albums: [_album(4)], hasMore: false);

    await tester.pumpWidget(buildSubject(initial: [_album(1), _album(2)]));
    await tester.pumpAndSettle();

    expect(api.requestedPages, [1]);
    expect(find.byType(AlbumGridCard), findsNWidgets(3));
    expect(find.text('专辑4'), findsNothing);
    expect(find.text('加载更多专辑'), findsOneWidget);

    await tester.tap(find.text('加载更多专辑'));
    await tester.pumpAndSettle();

    expect(api.requestedPages, [1, 2]);
    expect(find.byType(AlbumGridCard), findsNWidgets(4));
    expect(find.text('专辑4'), findsOneWidget);
    expect(find.text('加载更多专辑'), findsNothing, reason: 'hasMore=false 不再展示加载更多');
  });

  testWidgets('加载失败展示重试，点击重试重新请求该页', (tester) async {
    api.errors[1] = Exception('network down');

    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('专辑加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    api.errors.remove(1);
    api.pages[1] = ArtistAlbumPage(albums: [_album(9)], hasMore: false);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(api.requestedPages, [1, 1]);
    expect(find.byType(AlbumGridCard), findsOneWidget);
    expect(find.text('专辑9'), findsOneWidget);
    expect(find.text('专辑加载失败'), findsNothing);
  });

  testWidgets('点击专辑卡片进入 AlbumDetailPage 并加载专辑信息（不再回退旧歌单页）', (tester) async {
    api.pages[1] = ArtistAlbumPage(albums: [_album(7)], hasMore: false);

    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.text('专辑7'));
    await tester.pumpAndSettle();

    expect(find.byType(AlbumDetailPage), findsOneWidget);
    expect(api.albumInfoIds, ['7']);
    expect(find.text('专辑详情7'), findsWidgets);
  });
}
