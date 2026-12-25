import 'dart:async';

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
import 'package:shiyin_music/ui/pages/artist_detail_page.dart';
import 'package:shiyin_music/ui/pages/artist_list_page.dart';

class _FakeApi extends Fake implements MusicApi {
  Future<Map<String, dynamic>> Function({
    required int musician,
    required int sexType,
    required int type,
    required int hotSize,
  })?
  onArtistLists;

  Future<ArtistDetail> Function(String id)? onArtistDetail;
  final List<Map<String, int>> listCalls = [];
  final List<String> detailCalls = [];

  @override
  Future<Map<String, dynamic>> artistLists({
    int musician = 0,
    int sexType = 0,
    int type = 0,
    int hotSize = 30,
  }) async {
    listCalls.add({
      'musician': musician,
      'sexType': sexType,
      'type': type,
      'hotSize': hotSize,
    });
    final handler = onArtistLists;
    if (handler == null) return const {'info': []};
    return handler(
      musician: musician,
      sexType: sexType,
      type: type,
      hotSize: hotSize,
    );
  }

  @override
  Future<ArtistDetail> artistDetail(String artistId) async {
    detailCalls.add(artistId);
    final handler = onArtistDetail;
    if (handler != null) return handler(artistId);
    return ArtistDetail(id: artistId, name: '详情歌手');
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
  Future<bool> isArtistFollowed(String artistId) async => false;

  @override
  Future<Map<String, dynamic>> artistExtendImages(String authorId) async =>
      const {'data': []};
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
    currentSong = song;
    this.queue = queue ?? [song];
    isPlaying = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool get isLoggedIn => false;

  @override
  String? get currentUserId => null;

  @override
  int get identityRevision => 0;

  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _typeOptions = [
  {'id': 0, 'name': '全部'},
  {'id': 2, 'name': '华语'},
  {'id': 3, 'name': '欧美'},
];

const _sexOptions = [
  {'id': 0, 'name': '全部'},
  {'id': 1, 'name': '男'},
  {'id': 2, 'name': '女'},
];

Map<String, dynamic> artistMap(int i, {String? name}) => {
  'singerid': i.toString(),
  'singername': name ?? '歌手$i',
  'sizable_avatar': 'https://example.com/$i.jpg',
  'song_count': i * 10,
  'area': '华语',
};

void main() {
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

  Widget buildSubject() {
    return MaterialApp(
      home: ArtistListPage(api: api, auth: auth, player: player),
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

  Finder listScrollable() => find
      .descendant(
        of: find.byKey(const ValueKey('artist-list-scroll')),
        matching: find.byType(Scrollable),
      )
      .first;

  Future<void> scrollTo(WidgetTester tester, Finder target) async {
    await tester.scrollUntilVisible(target, 400, scrollable: listScrollable());
    await tester.pumpAndSettle();
  }

  group('ArtistListPage 歌手分类列表', () {
    testWidgets('首次加载展示筛选项与歌手网格，默认参数正确', (tester) async {
      useDesktopSurface(tester);
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async => {
            'info': [artistMap(1), artistMap(2)],
            'total': 2,
            'type': _typeOptions,
            'sextype': _sexOptions,
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(api.listCalls, [
        {'musician': 0, 'sexType': 0, 'type': 0, 'hotSize': 30},
      ]);
      expect(find.text('歌手分类'), findsOneWidget);
      expect(find.text('歌手1'), findsOneWidget);
      expect(find.text('歌手2'), findsOneWidget);
      expect(find.text('10 首歌曲 · 华语'), findsOneWidget);
      expect(find.byKey(const ValueKey('artist-list-type-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('artist-list-sex-2')), findsOneWidget);
      expect(find.text('已加载全部歌手'), findsOneWidget);
    });

    testWidgets('分类 / 性别 / 音乐人筛选触发重新加载并传递对应参数，重复点击不请求', (tester) async {
      useDesktopSurface(tester);
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async {
            if (musician == 1) {
              return {
                'info': [artistMap(30)],
                'total': 1,
              };
            }
            if (sexType == 2) {
              return {
                'info': [artistMap(20)],
                'total': 1,
              };
            }
            if (type == 2) {
              return {
                'info': [artistMap(10)],
                'total': 1,
              };
            }
            return {
              'info': [artistMap(1)],
              'total': 1,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(find.text('歌手1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('artist-list-type-2')));
      await tester.pumpAndSettle();
      expect(api.listCalls.last, {
        'musician': 0,
        'sexType': 0,
        'type': 2,
        'hotSize': 30,
      });
      expect(find.text('歌手10'), findsOneWidget);

      // 重复点击已选中的 chip 不再请求。
      final callsBefore = api.listCalls.length;
      await tester.tap(find.byKey(const ValueKey('artist-list-type-2')));
      await tester.pumpAndSettle();
      expect(api.listCalls.length, callsBefore);

      await tester.tap(find.byKey(const ValueKey('artist-list-sex-2')));
      await tester.pumpAndSettle();
      expect(api.listCalls.last, {
        'musician': 0,
        'sexType': 2,
        'type': 2,
        'hotSize': 30,
      });
      expect(find.text('歌手20'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('artist-list-musician-1')));
      await tester.pumpAndSettle();
      expect(api.listCalls.last, {
        'musician': 1,
        'sexType': 2,
        'type': 2,
        'hotSize': 30,
      });
      expect(find.text('歌手30'), findsOneWidget);
    });

    testWidgets('加载更多通过增大 hotSize 追加去重，加载更多失败可重试', (tester) async {
      useDesktopSurface(tester);
      var hotSize60Attempts = 0;
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async {
            if (hotSize == 30) {
              return {
                'info': List.generate(30, (i) => artistMap(i + 1)),
                'total': 32,
              };
            }
            hotSize60Attempts++;
            if (hotSize60Attempts == 1) {
              return const {'status': 0, 'error_code': 500, 'error': '上游失败'};
            }
            return {
              'info': List.generate(32, (i) => artistMap(i + 1)),
              'total': 32,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(find.text('歌手1'), findsOneWidget);

      await scrollTo(tester, find.text('加载更多歌手'));
      await tester.tap(find.text('加载更多歌手'));
      await tester.pumpAndSettle();
      expect(api.listCalls.last['hotSize'], 60);
      expect(find.text('加载失败，点击重试'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

      await scrollTo(tester, find.text('加载失败，点击重试'));
      await tester.tap(find.text('加载失败，点击重试'));
      await tester.pumpAndSettle();
      expect(api.listCalls.last['hotSize'], 60);
      await scrollTo(tester, find.text('已加载全部歌手'));
      expect(find.text('已加载全部歌手'), findsOneWidget);
      await scrollTo(tester, find.text('歌手32'));
      expect(find.text('歌手32'), findsOneWidget);
    });

    testWidgets('失败信封展示错误与重试，重试成功后恢复列表', (tester) async {
      useDesktopSurface(tester);
      var attempts = 0;
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async {
            attempts++;
            if (attempts == 1) {
              return const {'status': 0, 'error_code': 500, 'error': '上游失败'};
            }
            return {
              'info': [artistMap(1)],
              'total': 1,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(find.text('歌手列表加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('歌手1'), findsOneWidget);
      expect(find.text('歌手列表加载失败'), findsNothing);
    });

    testWidgets('空态展示并可通过「重置筛选」恢复', (tester) async {
      useDesktopSurface(tester);
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async {
            if (type == 2) {
              return const {'info': [], 'total': 0};
            }
            return {
              'info': [artistMap(1)],
              'total': 1,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('artist-list-type-2')));
      await tester.pumpAndSettle();
      expect(find.text('暂无歌手'), findsOneWidget);
      expect(find.text('重置筛选'), findsOneWidget);

      await tester.tap(find.text('重置筛选'));
      await tester.pumpAndSettle();
      expect(api.listCalls.last['type'], 0);
      expect(find.text('歌手1'), findsOneWidget);
    });

    testWidgets('点击歌手卡片进入 ArtistDetailPage 并传入歌手 id', (tester) async {
      useDesktopSurface(tester);
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async => {
            'info': [artistMap(3520, name: '周杰伦')],
            'total': 1,
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('artist-list-card-3520')));
      await tester.pumpAndSettle();

      expect(find.byType(ArtistDetailPage), findsOneWidget);
      expect(api.detailCalls, ['3520']);
      expect(find.text('详情歌手'), findsWidgets);
    });

    testWidgets('旧筛选响应迟到不覆盖新筛选结果', (tester) async {
      useDesktopSurface(tester);
      final slowType2 = Completer<Map<String, dynamic>>();
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) {
            if (type == 2) return slowType2.future;
            if (type == 3) {
              return Future.value({
                'info': [artistMap(3)],
                'total': 1,
              });
            }
            return Future.value({
              'info': [artistMap(1)],
              'total': 1,
            });
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('artist-list-type-2')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('artist-list-type-3')));
      await tester.pumpAndSettle();
      expect(find.text('歌手3'), findsOneWidget);

      slowType2.complete({
        'info': [artistMap(2)],
        'total': 1,
      });
      await tester.pumpAndSettle();
      expect(find.text('歌手3'), findsOneWidget);
      expect(find.text('歌手2'), findsNothing);
    });

    testWidgets('移动端窄屏：筛选条横向滚动不溢出，可切换筛选', (tester) async {
      useMobileSurface(tester);
      api.onArtistLists =
          ({
            required musician,
            required sexType,
            required type,
            required hotSize,
          }) async {
            if (sexType == 1) {
              return {
                'info': [artistMap(7)],
                'total': 1,
              };
            }
            return {
              'info': [artistMap(1), artistMap(2)],
              'total': 2,
              'type': _typeOptions,
              'sextype': _sexOptions,
            };
          };

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('歌手1'), findsOneWidget);

      final sexChip = find.byKey(const ValueKey('artist-list-sex-1'));
      await tester.ensureVisible(sexChip);
      await tester.pumpAndSettle();
      await tester.tap(sexChip);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(api.listCalls.last['sexType'], 1);
      expect(find.text('歌手7'), findsOneWidget);
    });
  });
}
