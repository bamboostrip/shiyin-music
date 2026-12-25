import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/artist_detail_page.dart';
import 'package:shiyin_music/ui/pages/mv_preview_page.dart';

class _FakeApi extends Fake implements MusicApi {
  bool followed = false;
  Future<Map<String, dynamic>> Function(String artistId)? onExtendImages;
  Future<Map<String, dynamic>> Function({
    required int lastAlbumId,
    required int pageSize,
    required int optSort,
  })?
  onNewsongs;
  Future<Map<String, dynamic>> Function(
    String id,
    int page,
    int pageSize,
    String tag,
  )?
  onVideos;
  Future<Map<String, dynamic>> Function(String id, int page, int pageSize)?
  onHonours;
  Future<Map<String, dynamic>> Function(String id)? onVideoDetail;
  Future<Map<String, dynamic>> Function(String hash)? onVideoUrl;

  final List<String> extendCalls = [];
  final List<Map<String, int>> newsongCalls = [];
  final List<Map<String, Object>> videoCalls = [];
  final List<Map<String, int>> honourCalls = [];
  final List<String> videoDetailCalls = [];
  final List<String> videoUrlCalls = [];

  @override
  Future<ArtistDetail> artistDetail(String artistId) async {
    return ArtistDetail(
      id: artistId,
      name: '周杰伦',
      avatarUrl: 'https://example.com/jay.jpg',
    );
  }

  @override
  Future<List<Song>> artistAudios(
    String artistId, {
    int page = 1,
    int pageSize = 30,
    String sort = 'hot',
  }) async => const [];

  @override
  Future<ArtistAlbumPage> artistAlbumsPage(
    String artistId, {
    int page = 1,
    int pageSize = 30,
  }) async => const ArtistAlbumPage();

  @override
  Future<bool> isArtistFollowed(String artistId) async => followed;

  @override
  Future<void> artistFollow(String id) async {
    followed = true;
  }

  @override
  Future<void> artistUnfollow(String id) async {
    followed = false;
  }

  @override
  Future<Map<String, dynamic>> artistExtendImages(String authorId) async {
    extendCalls.add(authorId);
    final handler = onExtendImages;
    if (handler == null) return const {'data': []};
    return handler(authorId);
  }

  @override
  Future<Map<String, dynamic>> artistFollowNewsongs({
    int lastAlbumId = 0,
    int pageSize = 30,
    int optSort = 1,
  }) async {
    newsongCalls.add({
      'lastAlbumId': lastAlbumId,
      'pageSize': pageSize,
      'optSort': optSort,
    });
    final handler = onNewsongs;
    if (handler == null) return const {'info': []};
    return handler(
      lastAlbumId: lastAlbumId,
      pageSize: pageSize,
      optSort: optSort,
    );
  }

  @override
  Future<Map<String, dynamic>> artistVideos(
    String id, {
    int page = 1,
    int pageSize = 30,
    String tag = 'all',
  }) async {
    videoCalls.add({'id': id, 'page': page, 'pageSize': pageSize, 'tag': tag});
    final handler = onVideos;
    if (handler == null) return const {'info': []};
    return handler(id, page, pageSize, tag);
  }

  @override
  Future<Map<String, dynamic>> artistHonour(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    honourCalls.add({'page': page, 'pageSize': pageSize});
    final handler = onHonours;
    if (handler == null) return const {'info': []};
    return handler(id, page, pageSize);
  }

  @override
  Future<Map<String, dynamic>> videoDetail(String id) async {
    videoDetailCalls.add(id);
    final handler = onVideoDetail;
    if (handler != null) return handler(id);
    return {
      'data': [
        {'hash': 'detail-hash-$id'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> videoUrl(String hash) async {
    videoUrlCalls.add(hash);
    final handler = onVideoUrl;
    if (handler != null) return handler(hash);
    return {
      'data': {'url': 'https://example.com/video/$hash.mp4'},
    };
  }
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
  DownloadController? downloadController;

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

class _RawArrayClient extends Fake implements ApiClientInterface {
  _RawArrayClient(this.extendResponse);

  final List<Object?> extendResponse;
  final List<String> requestedPaths = [];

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
    requestedPaths.add(path);
    switch (path) {
      case '/artist/extend':
        // 真实传输层把 {status, data: [...]} 解包成裸数组后交给 MusicApi。
        return extendResponse;
      case '/artist/detail':
        return {
          'author_name': '周杰伦',
          'sizable_avatar': 'https://example.com/jay.jpg',
        };
      case '/artist/audios':
        return const <dynamic>[];
      case '/artist/albums':
        return {'data': <dynamic>[]};
      default:
        return const <String, dynamic>{};
    }
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => get(path, query);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => get(path, query);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => get(path, query);

  @override
  void close() {}
}

Map<String, dynamic> albumGroup({
  required String albumId,
  required String albumName,
  required String songName,
  String author = '周杰伦',
}) {
  return {
    'album_id': albumId,
    'album_name': albumName,
    'author_name': author,
    'sizable_cover': 'https://example.com/cover-$albumId.jpg',
    'publish_time': '2024-01-01',
    'songs': [
      {
        'mixsongid': 'm-$albumId',
        'songname': songName,
        'hash': 'hash-$albumId',
        'singername': author,
        'Duration': 200,
      },
    ],
  };
}

Map<String, dynamic> videoItem({
  required String id,
  required String name,
  String? hash,
  String? tag,
}) {
  return {
    'video_id': id,
    'video_name': name,
    'video_hash': hash ?? 'hash-$id',
    'sizable_cover': 'https://example.com/v-$id.jpg',
    'duration': 120,
    'author_name': '周杰伦',
    'tag_name': ?tag,
  };
}

void main() {
  const testArtist = ArtistRef(
    id: '3520',
    name: '周杰伦',
    avatarUrl: 'https://example.com/jay.jpg',
  );

  late _FakeApi api;
  late _FakePlayerController player;
  late _FakeAuthController auth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    api = _FakeApi();
    player = _FakePlayerController();
    auth = _FakeAuthController();
    debugDesktopFormFactorOverride = true;
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Widget buildSubject({Key? key, WidgetBuilder? loginPageBuilder}) {
    return MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(1600, 1000)),
        child: Scaffold(
          body: ArtistDetailPage(
            key: key,
            api: api,
            auth: auth,
            player: player,
            artist: testArtist,
            loginPageBuilder: loginPageBuilder,
          ),
        ),
      ),
    );
  }

  void useDesktopSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  void useMobileSurface(WidgetTester tester) {
    debugDesktopFormFactorOverride = false;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  void loginAs({String userId = 'user-1', int revision = 0}) {
    auth
      ..isLoggedIn = true
      ..currentUserId = userId
      ..identityRevision = revision;
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  group('关注新歌 tab', () {
    testWidgets('未登录显示登录引导且不请求；登录/退出时按身份切换', (tester) async {
      useDesktopSurface(tester);
      loginAs(userId: 'user-1');
      auth.isLoggedIn = false;
      api.onNewsongs =
          ({
            required lastAlbumId,
            required pageSize,
            required optSort,
          }) async => {
            'info': [
              albumGroup(albumId: '101', albumName: '专辑A', songName: '专辑A 新歌'),
            ],
            'last_album_id': '500',
            'has_next': 0,
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(find.text('视频'), findsOneWidget);
      expect(find.text('荣誉'), findsOneWidget);

      await tester.tap(find.text('关注新歌'));
      await tester.pumpAndSettle();
      expect(find.text('登录后查看关注新歌'), findsOneWidget);
      expect(find.text('去登录'), findsOneWidget);
      expect(api.newsongCalls, isEmpty);

      // 登录后自动加载。
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';
      auth.notifyListeners();
      await tester.pumpAndSettle();
      expect(api.newsongCalls, [
        {'lastAlbumId': 0, 'pageSize': 30, 'optSort': 1},
      ]);
      expect(find.text('专辑A'), findsOneWidget);
      expect(find.text('专辑A 新歌'), findsOneWidget);

      // 退出登录：清空旧账号数据并回到登录引导。
      auth.isLoggedIn = false;
      auth.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('登录后查看关注新歌'), findsOneWidget);
      expect(find.text('专辑A'), findsNothing);
    });

    testWidgets('未登录关注新歌展示「去登录」，注入登录页登录成功后自动重载且不重复请求', (tester) async {
      useDesktopSurface(tester);
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) async =>
              {
                'info': [
                  albumGroup(
                    albumId: '101',
                    albumName: '登录后新歌',
                    songName: '登录后新单曲',
                  ),
                ],
                'last_album_id': '500',
                'has_next': 0,
              };

      await tester.pumpWidget(
        buildSubject(
          loginPageBuilder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey('fake-login-submit'),
                onPressed: () {
                  auth
                    ..isLoggedIn = true
                    ..currentUserId = 'user-1'
                    ..identityRevision = 0;
                  auth.notifyListeners();
                  Navigator.of(context).pop();
                },
                child: const Text('模拟登录成功'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('关注新歌'));
      await tester.pumpAndSettle();
      expect(find.text('去登录'), findsOneWidget);
      expect(api.newsongCalls, isEmpty);

      await tester.tap(find.byKey(const ValueKey('artist-follow-login')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fake-login-submit')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('fake-login-submit')));
      await tester.pumpAndSettle();
      expect(api.newsongCalls, [
        {'lastAlbumId': 0, 'pageSize': 30, 'optSort': 1},
      ]);
      expect(find.text('登录后新歌'), findsOneWidget);
      expect(find.text('登录后查看关注新歌'), findsNothing);
    });

    testWidgets('登录页只改登录状态未 notify 时，返回后兜底补加载关注新歌', (tester) async {
      useDesktopSurface(tester);
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) async =>
              {
                'info': [
                  albumGroup(
                    albumId: '102',
                    albumName: '兜底加载新歌',
                    songName: '兜底新单曲',
                  ),
                ],
                'last_album_id': '501',
                'has_next': 0,
              };

      await tester.pumpWidget(
        buildSubject(
          loginPageBuilder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey('fake-login-silent'),
                onPressed: () {
                  // 只改字段不 notify，模拟测试替身不触发 auth 监听。
                  auth
                    ..isLoggedIn = true
                    ..currentUserId = 'user-9'
                    ..identityRevision = 3;
                  Navigator.of(context).pop();
                },
                child: const Text('静默登录'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('关注新歌'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('artist-follow-login')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('fake-login-silent')));
      await tester.pumpAndSettle();
      expect(api.newsongCalls.length, 1);
      expect(find.text('兜底加载新歌'), findsOneWidget);
    });

    testWidgets('游标翻页、点击歌曲播放、切换排序重置游标', (tester) async {
      useDesktopSurface(tester);
      loginAs();
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) async {
            if (optSort == 2) {
              return {
                'info': [
                  albumGroup(
                    albumId: '103',
                    albumName: '专辑C',
                    songName: '专辑C 新歌',
                  ),
                ],
                'last_album_id': '700',
                'has_next': 0,
              };
            }
            if (lastAlbumId == 0) {
              return {
                'info': [
                  albumGroup(
                    albumId: '101',
                    albumName: '专辑A',
                    songName: '专辑A 新歌',
                  ),
                ],
                'last_album_id': '500',
                'has_next': 1,
              };
            }
            return {
              'info': [
                albumGroup(
                  albumId: '102',
                  albumName: '专辑B',
                  songName: '专辑B 新歌',
                ),
              ],
              'last_album_id': '600',
              'has_next': 0,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(api.newsongCalls, isEmpty, reason: '未切到关注新歌前不请求');

      await tester.tap(find.text('关注新歌'));
      await tester.pumpAndSettle();
      expect(api.newsongCalls, [
        {'lastAlbumId': 0, 'pageSize': 30, 'optSort': 1},
      ]);
      expect(find.text('专辑A'), findsOneWidget);

      // 点击新歌播放（映射为 Song）。
      await tester.tap(find.text('专辑A 新歌'));
      await tester.pump();
      expect(player.lastPlayedSong?.hash, 'hash-101');
      expect(player.lastQueue?.map((s) => s.hash), ['hash-101']);
      // 播中律动徽标是循环动画，测试继续 pumpAndSettle 前先复位播放态。
      player
        ..isPlaying = false
        ..currentSong = null;
      player.notifyListeners();
      await tester.pump();

      // 游标翻页。
      await tapVisible(tester, find.text('加载更多新歌'));
      expect(api.newsongCalls.last, {
        'lastAlbumId': 500,
        'pageSize': 30,
        'optSort': 1,
      });
      expect(find.text('专辑A'), findsOneWidget);
      expect(find.text('专辑B'), findsOneWidget);
      expect(find.text('已加载全部新歌'), findsOneWidget);

      // 切换亲密度排序：重置游标并替换列表。
      await tapVisible(
        tester,
        find.byKey(const ValueKey('artist-follow-sort-2')),
      );
      expect(api.newsongCalls.last, {
        'lastAlbumId': 0,
        'pageSize': 30,
        'optSort': 2,
      });
      expect(find.text('专辑C'), findsOneWidget);
      expect(find.text('专辑A'), findsNothing);
      expect(find.text('专辑B'), findsNothing);
    });

    testWidgets('失败信封区分空态与失败：首屏失败可重试，加载更多失败可重试', (tester) async {
      useDesktopSurface(tester);
      loginAs();
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) async {
            if (lastAlbumId == 0 && api.newsongCalls.length == 1) {
              return const {'status': 0, 'error_code': 5000, 'error': '上游失败'};
            }
            if (lastAlbumId == 0) {
              return {
                'info': [
                  albumGroup(
                    albumId: '101',
                    albumName: '专辑A',
                    songName: '专辑A 新歌',
                  ),
                ],
                'last_album_id': '500',
                'has_next': 1,
              };
            }
            if (api.newsongCalls.length == 3) {
              return const {'status': 0, 'err_code': 5001, 'error': '翻页失败'};
            }
            return {
              'info': [
                albumGroup(
                  albumId: '102',
                  albumName: '专辑B',
                  songName: '专辑B 新歌',
                ),
              ],
              'last_album_id': '600',
              'has_next': 0,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('关注新歌'));
      await tester.pumpAndSettle();

      expect(find.text('关注新歌加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('专辑A'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('专辑A'), findsOneWidget);

      await tapVisible(tester, find.text('加载更多新歌'));
      expect(api.newsongCalls.length, 3);
      expect(find.text('专辑A'), findsOneWidget);
      expect(find.text('加载失败，点击重试'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

      await tapVisible(tester, find.text('加载失败，点击重试'));
      expect(api.newsongCalls.length, 4);
      expect(find.text('专辑B'), findsOneWidget);
      expect(find.text('已加载全部新歌'), findsOneWidget);
    });

    testWidgets('切排序后旧排序响应迟到不覆盖新列表', (tester) async {
      useDesktopSurface(tester);
      loginAs();
      final slowSort1 = Completer<Map<String, dynamic>>();
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) {
            if (optSort == 1) return slowSort1.future;
            return Future.value({
              'info': [
                albumGroup(
                  albumId: '202',
                  albumName: '排序二专辑',
                  songName: '排序二新歌',
                ),
              ],
              'last_album_id': '800',
              'has_next': 0,
            });
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('关注新歌'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('artist-follow-sort-2')));
      await tester.pumpAndSettle();
      expect(find.text('排序二专辑'), findsOneWidget);

      slowSort1.complete({
        'info': [
          albumGroup(albumId: '201', albumName: '排序一专辑', songName: '排序一新歌'),
        ],
        'last_album_id': '900',
        'has_next': 0,
      });
      await tester.pumpAndSettle();
      expect(find.text('排序二专辑'), findsOneWidget);
      expect(find.text('排序一专辑'), findsNothing);
    });

    testWidgets('切号 / identityRevision 回滚时关注新歌重新加载并丢弃在途旧响应', (tester) async {
      useDesktopSurface(tester);
      loginAs(userId: 'user-1', revision: 0);
      final staleUser1 = Completer<Map<String, dynamic>>();
      final staleUser2 = Completer<Map<String, dynamic>>();
      var callIndex = 0;
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) {
            callIndex++;
            if (callIndex == 1) return staleUser1.future;
            if (callIndex == 2) return staleUser2.future;
            return Future.value({
              'info': [
                albumGroup(
                  albumId: '900',
                  albumName: '回滚A新歌',
                  songName: '回滚A单曲',
                ),
              ],
              'last_album_id': '901',
              'has_next': 0,
            });
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('关注新歌'));
      await tester.pump();
      expect(api.newsongCalls.length, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // A→B 切号：立即按新身份重新请求（挂起）。
      auth
        ..currentUserId = 'user-2'
        ..identityRevision = 1;
      auth.notifyListeners();
      await tester.pump();
      expect(api.newsongCalls.length, 2);
      expect(api.newsongCalls.last, {
        'lastAlbumId': 0,
        'pageSize': 30,
        'optSort': 1,
      });

      // 再回滚到 A（userId 回到初始值，但 identityRevision 变化）→ 再次重载成功。
      auth
        ..currentUserId = 'user-1'
        ..identityRevision = 2;
      auth.notifyListeners();
      await tester.pumpAndSettle();
      expect(api.newsongCalls.length, 3);
      expect(find.text('回滚A新歌'), findsOneWidget);
      expect(find.text('回滚A单曲'), findsOneWidget);

      // 旧身份在途响应迟到：均被代次守卫丢弃，不得覆盖当前列表。
      staleUser1.complete({
        'info': [
          albumGroup(albumId: '902', albumName: '旧A新歌', songName: '旧A单曲'),
        ],
        'last_album_id': '999',
        'has_next': 0,
      });
      staleUser2.complete({
        'info': [
          albumGroup(albumId: '903', albumName: '旧B新歌', songName: '旧B单曲'),
        ],
        'last_album_id': '998',
        'has_next': 0,
      });
      await tester.pumpAndSettle();
      expect(find.text('回滚A新歌'), findsOneWidget);
      expect(find.text('回滚A单曲'), findsOneWidget);
      expect(find.text('旧A新歌'), findsNothing);
      expect(find.text('旧B新歌'), findsNothing);
    });

    testWidgets('空数据展示空态而非失败', (tester) async {
      useDesktopSurface(tester);
      loginAs();
      api.onNewsongs =
          ({required lastAlbumId, required pageSize, required optSort}) async =>
              {'status': 1, 'info': []};

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('关注新歌'));
      await tester.pumpAndSettle();
      expect(find.text('暂无关注新歌'), findsOneWidget);
      expect(find.text('关注新歌加载失败'), findsNothing);
    });
  });

  group('写真图集', () {
    testWidgets('横轨展示、点击进入全屏预览并左右切换/放大', (tester) async {
      useDesktopSurface(tester);
      api.onExtendImages = (_) async => {
        'data': [
          {
            'base': {'author_id': 3520, 'author_name': '周杰伦'},
            'imgs': [
              {
                'id': 1,
                'file': 'https://example.com/p1.jpg',
                'publish_time': '2015-01-01',
              },
              {
                'id': 2,
                'file': 'https://example.com/p2.jpg',
                'publish_time': '2012-01-01',
              },
            ],
          },
        ],
      };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(api.extendCalls, ['3520']);
      expect(find.text('写真'), findsOneWidget);
      expect(find.text('2 张'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('artist-photo-thumb-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('artist-photo-thumb-1')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('artist-photo-thumb-0')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('artist-photo-viewer')), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.text('2015-01-01'), findsOneWidget);
      expect(find.byKey(const ValueKey('artist-photo-page-0')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('artist-photo-next')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.text('2012-01-01'), findsOneWidget);

      // 左右滑动切回第一张（桌面测试视口宽 1600，需要足够位移与速度触发翻页）。
      await tester.fling(
        find.byKey(const ValueKey('artist-photo-page-1')),
        const Offset(900, 0),
        1800,
      );
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      // 放大 / 还原。
      await tester.tap(find.byKey(const ValueKey('artist-photo-zoom')));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('artist-photo-zoom')));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('artist-photo-viewer')), findsNothing);
      expect(find.byType(ArtistDetailPage), findsOneWidget);
    });

    testWidgets('真实 MusicApi 裸数组链路：/artist/extend 解包后写真区可解析并展示', (
      tester,
    ) async {
      useDesktopSurface(tester);
      final client = _RawArrayClient([
        {
          'base': {'author_id': 3520, 'author_name': '周杰伦'},
          'imgs': [
            {
              'id': 551578,
              'file': 'https://example.com/raw-extend-1.jpg',
              'publish_time': '2015-01-01',
            },
            {
              'id': 551579,
              'file': 'https://example.com/raw-extend-2.jpg',
              'publish_time': '2012-01-01',
            },
          ],
        },
      ]);
      final realApi = MusicApi(client);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(1600, 1000)),
            child: Scaffold(
              body: ArtistDetailPage(
                api: realApi,
                auth: auth,
                player: player,
                artist: testArtist,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(client.requestedPaths, contains('/artist/extend'));
      expect(find.text('写真'), findsOneWidget);
      expect(find.text('2 张'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('artist-photo-thumb-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('artist-photo-thumb-1')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('artist-photo-thumb-0')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('artist-photo-viewer')), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
    });
    testWidgets('写真失败信封或空数据时隐藏整块，不显示错误也不影响歌手内容', (tester) async {
      useDesktopSurface(tester);
      api.onExtendImages = (_) async => const {
        'status': 0,
        'error_code': 40001,
        'data': [
          {'file': 'https://example.com/p1.jpg'},
        ],
      };

      await tester.pumpWidget(buildSubject(key: const ValueKey('first')));
      await tester.pumpAndSettle();
      expect(api.extendCalls, ['3520']);
      expect(find.text('写真'), findsNothing);
      expect(tester.takeException(), isNull);
      expect(find.text('暂无歌曲'), findsOneWidget);

      api.onExtendImages = (_) async => const {'status': 1, 'data': []};
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(buildSubject(key: const ValueKey('second')));
      await tester.pumpAndSettle();
      expect(api.extendCalls, ['3520', '3520']);
      expect(find.text('写真'), findsNothing);

      api.onExtendImages = (_) async => throw StateError('network');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(buildSubject(key: const ValueKey('third')));
      await tester.pumpAndSettle();
      expect(find.text('写真'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('视频 tab', () {
    testWidgets('按 tag 分页加载、标签切换防抖、点击视频经 MvPreviewPage 外部打开', (tester) async {
      useDesktopSurface(tester);
      api.onVideos = (id, page, pageSize, tag) async {
        if (tag == 'official') {
          return {
            'info': [
              videoItem(id: 'ov1', name: '官方MV', hash: 'oh1', tag: '官方'),
            ],
            'has_next': 0,
          };
        }
        if (page == 1) {
          return {
            'info': [
              videoItem(id: 'v1', name: '视频一'),
              videoItem(id: 'v2', name: '视频二'),
            ],
            'has_next': 1,
          };
        }
        return {
          'info': [videoItem(id: 'v3', name: '视频三')],
          'has_next': 0,
        };
      };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(api.videoCalls, isEmpty);

      await tester.tap(find.text('视频'));
      await tester.pumpAndSettle();
      expect(api.videoCalls.first, {
        'id': '3520',
        'page': 1,
        'pageSize': 30,
        'tag': 'all',
      });
      expect(find.text('视频一'), findsOneWidget);
      expect(find.text('视频二'), findsOneWidget);

      await tapVisible(tester, find.text('加载更多视频'));
      expect(api.videoCalls.last, {
        'id': '3520',
        'page': 2,
        'pageSize': 30,
        'tag': 'all',
      });
      expect(find.text('视频三'), findsOneWidget);
      expect(find.text('已加载全部视频'), findsOneWidget);

      // 切换标签：220ms 防抖期间不请求，防抖结束后请求。
      final callsBeforeTagSwitch = api.videoCalls.length;
      await tester.tap(find.byKey(const ValueKey('artist-video-tag-official')));
      await tester.pump();
      expect(api.videoCalls.length, callsBeforeTagSwitch);
      await tester.pump(const Duration(milliseconds: 100));
      expect(api.videoCalls.length, callsBeforeTagSwitch);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(api.videoCalls.length, callsBeforeTagSwitch + 1);
      expect(api.videoCalls.last, {
        'id': '3520',
        'page': 1,
        'pageSize': 30,
        'tag': 'official',
      });
      expect(find.text('官方MV'), findsOneWidget);
      expect(find.text('视频一'), findsNothing);

      // 点击视频进入 MvPreviewPage，再由其取链并尝试外部打开。
      await tester.tap(find.text('官方MV'));
      await tester.pumpAndSettle();
      expect(find.byType(MvPreviewPage), findsOneWidget);
      expect(find.text('在外部浏览器播放 MV'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mv-open-external')));
      // 外部打开依赖 url_launcher，在纯 widget 测试里不会返回；只 pump 推进
      // 到取链完成，断言 videoDetail / videoUrl 已按视频 id 调用（spinner 为循环动画，
      // 不能 pumpAndSettle）。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(api.videoDetailCalls, ['ov1']);
      expect(api.videoUrlCalls, ['detail-hash-ov1']);
      expect(find.byType(MvPreviewPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('快速切换标签只发最后标签；失败可重试；空标签展示空态；旧请求迟到丢弃', (tester) async {
      useDesktopSurface(tester);
      final slowOfficial = Completer<Map<String, dynamic>>();
      var liveAttempts = 0;
      api.onVideos = (id, page, pageSize, tag) {
        if (tag == 'official') return slowOfficial.future;
        if (tag == 'live') {
          liveAttempts++;
          if (liveAttempts == 1) {
            return Future.value(const {
              'status': 0,
              'error_code': 501,
              'error': '视频服务不可用',
            });
          }
          return Future.value({
            'info': [videoItem(id: 'lv1', name: '现场LIVE', hash: 'lh1')],
            'has_next': 0,
          });
        }
        if (tag == 'fan') {
          return Future.value(const {'status': 1, 'info': []});
        }
        return Future.value(const {'info': []});
      };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('视频'));
      await tester.pumpAndSettle();
      expect(find.text('暂无相关视频'), findsOneWidget);

      // 快速点官方再点现场：官方请求尚未发出即被取消防抖。
      await tester.tap(find.byKey(const ValueKey('artist-video-tag-official')));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byKey(const ValueKey('artist-video-tag-live')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(api.videoCalls.map((c) => c['tag']), ['all', 'live']);
      expect(find.text('视频加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('现场LIVE'), findsOneWidget);

      // 空的饭制标签展示空态。
      await tester.tap(find.byKey(const ValueKey('artist-video-tag-fan')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('暂无相关视频'), findsOneWidget);

      // 切入官方请求（挂起），再切回现场并成功，最后官方旧响应迟到 -> 丢弃。
      await tester.tap(find.byKey(const ValueKey('artist-video-tag-official')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.videoCalls.last['tag'], 'official');

      await tester.tap(find.byKey(const ValueKey('artist-video-tag-live')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('现场LIVE'), findsOneWidget);

      slowOfficial.complete({
        'info': [videoItem(id: 'old1', name: '旧的官方MV', hash: 'oldh')],
        'has_next': 0,
      });
      await tester.pumpAndSettle();
      expect(find.text('现场LIVE'), findsOneWidget);
      expect(find.text('旧的官方MV'), findsNothing);
    });
  });

  group('荣誉 tab', () {
    testWidgets('分页展示荣誉条目并支持加载更多', (tester) async {
      useDesktopSurface(tester);
      api.onHonours = (id, page, pageSize) async {
        if (page == 1) {
          return {
            'info': [
              {
                'honour_id': 'h1',
                'honour_name': '金曲奖最佳男歌手',
                'honour_desc': '第19届金曲奖',
                'year': '2008',
              },
            ],
            'has_next': 1,
          };
        }
        return {
          'info': [
            {'honour_id': 'h2', 'honour_name': '全球华语榜', 'year': '2010'},
          ],
          'has_next': 0,
        };
      };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(api.honourCalls, isEmpty);

      await tester.tap(find.text('荣誉'));
      await tester.pumpAndSettle();
      expect(api.honourCalls, [
        {'page': 1, 'pageSize': 30},
      ]);
      expect(find.text('金曲奖最佳男歌手'), findsOneWidget);
      expect(find.text('第19届金曲奖'), findsOneWidget);
      expect(find.text('2008'), findsOneWidget);

      await tapVisible(tester, find.text('加载更多荣誉'));
      expect(api.honourCalls.last, {'page': 2, 'pageSize': 30});
      expect(find.text('全球华语榜'), findsOneWidget);
      expect(find.text('已加载全部荣誉'), findsOneWidget);
    });

    testWidgets('荣誉失败降级展示错误与重试，不影响切换回单曲 tab', (tester) async {
      useDesktopSurface(tester);
      var attempts = 0;
      api.onHonours = (id, page, pageSize) async {
        attempts++;
        if (attempts == 1) {
          return const {'status': 0, 'error_code': 500, 'error': '荣誉服务异常'};
        }
        return const {'status': 1, 'info': []};
      };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('荣誉'));
      await tester.pumpAndSettle();
      expect(find.text('荣誉加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      await tester.tap(find.text('精选单曲'));
      await tester.pumpAndSettle();
      expect(find.text('暂无歌曲'), findsOneWidget);
      expect(find.text('荣誉加载失败'), findsNothing);

      await tester.tap(find.text('荣誉'));
      await tester.pumpAndSettle();
      expect(attempts, 1, reason: '失败后不自动重试');
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('暂无荣誉记录'), findsOneWidget);
    });
  });

  group('移动端与桌面端 tab 布局', () {
    testWidgets('移动端窄屏 tab 栏可横向滚动并切换荣誉 tab，无溢出异常', (tester) async {
      useMobileSurface(tester);
      api.onHonours = (id, page, pageSize) async => {
        'info': [
          {'honour_id': 'h1', 'honour_name': '荣誉条目'},
        ],
        'has_next': 0,
      };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final honoursTab = find.text('荣誉');
      expect(honoursTab, findsOneWidget);
      await tester.ensureVisible(honoursTab);
      await tester.pumpAndSettle();
      await tester.tap(honoursTab);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(api.honourCalls.length, 1);
      expect(find.text('荣誉条目'), findsOneWidget);
    });

    testWidgets('桌面宽屏一屏展开全部 tab 且可切换', (tester) async {
      useDesktopSurface(tester);
      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(find.text('精选单曲'), findsOneWidget);
      expect(find.text('所有专辑'), findsOneWidget);
      expect(find.text('关注新歌'), findsOneWidget);
      expect(find.text('视频'), findsOneWidget);
      expect(find.text('荣誉'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
