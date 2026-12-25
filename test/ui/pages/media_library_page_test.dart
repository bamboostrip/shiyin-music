// 媒体库主页面 widget 测试：
// - 五个分类 Tab 懒加载（只加载当前 Tab）、各板块独立加载/失败重试/空态；
// - 视频外部打开（videoUrl -> openExternal）、长音频专辑 / IP 专区 / 场景 / 主题跳转；
// - 深色主题 + 大字号窄屏不溢出。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/media_ip_pages.dart';
import 'package:shiyin_music/ui/pages/media_library_page.dart';
import 'package:shiyin_music/ui/pages/media_long_audio_page.dart';
import 'package:shiyin_music/ui/pages/media_scene_pages.dart';
import 'package:shiyin_music/ui/pages/media_theme_page.dart';
import 'package:shiyin_music/ui/widgets/media_video_launcher.dart';
import 'package:shiyin_music/ui/widgets/toast.dart';

Map<String, dynamic> _failure([String error = '上游风控']) => {
  'status': 0,
  'err_code': 20010,
  'error': error,
  'data': <String, dynamic>{},
};

class _FakeMediaApi extends Fake implements MusicApi {
  final List<String> calls = [];
  final List<String> videoUrlHashes = [];

  Map<String, dynamic> videos = {
    'data': [
      {
        'video_id': 'V1',
        'video_name': '视频一',
        'hash': 'VH1',
        'author_name': '作者甲',
      },
      {
        'video_id': 'V2',
        'video_name': '视频二',
        'hash': 'VH2',
        'author_name': '作者乙',
      },
    ],
  };
  Map<String, dynamic> videoUrlResponse = {
    'url': 'https://cdn.example/video.mp4',
  };
  Map<String, dynamic> daily = {
    'data': {
      'info': [
        {
          'album_id': '501',
          'album_name': '深夜电台',
          'author_name': '主播甲',
          'audio_count': 36,
        },
      ],
    },
  };
  Map<String, dynamic> rank = {
    'data': [
      {
        'card_name': '热播榜',
        'album_list': [
          {'album_id': 'r1', 'album_name': '榜单听书', 'author_name': '主播乙'},
        ],
      },
    ],
  };
  Map<String, dynamic> vip = _failure('会员推荐不可用');
  Map<String, dynamic> week = {'data': <dynamic>[]};
  Map<String, dynamic> zones = {
    'data': [
      {
        'zone_id': 'z1',
        'zone_name': '国风专区',
        'zone_icon': 'https://img.example/480/z1.png',
        'description': '国风音乐',
      },
    ],
  };
  Map<String, dynamic> scenes = {
    'data': {
      'info': [
        {
          'scene_id': 'sc1',
          'scene_name': '睡前',
          'scene_icon': 'https://img.example/480/sc1.png',
        },
      ],
    },
  };
  Map<String, dynamic> collections = {
    'data': {
      'info': [
        {
          'specialid': 'sp1',
          'specialname': '场景歌单一',
          'songcount': 12,
        },
      ],
    },
  };
  Map<String, dynamic> themes = {
    'data': {
      'info': [
        {
          'theme_id': 't1',
          'theme_name': '治愈系',
          'theme_pic': 'https://img.example/480/t1.jpg',
          'song_count': 15,
        },
      ],
    },
  };

  @override
  Future<Map<String, dynamic>> sceneVideoList({
    String? tagId,
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('sceneVideoList');
    return videos;
  }

  Future<Map<String, dynamic>> Function()? onDaily;

  @override
  Future<Map<String, dynamic>> longAudioDailyRecommend({
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('longAudioDailyRecommend');
    final handler = onDaily;
    if (handler != null) return handler();
    return daily;
  }

  @override
  Future<Map<String, dynamic>> longAudioRankRecommend() async {
    calls.add('longAudioRankRecommend');
    return rank;
  }

  @override
  Future<Map<String, dynamic>> longAudioVipRecommend() async {
    calls.add('longAudioVipRecommend');
    return vip;
  }

  @override
  Future<Map<String, dynamic>> longAudioWeekRecommend() async {
    calls.add('longAudioWeekRecommend');
    return week;
  }

  @override
  Future<Map<String, dynamic>> ipZone() async {
    calls.add('ipZone');
    return zones;
  }

  @override
  Future<Map<String, dynamic>> sceneLists() async {
    calls.add('sceneLists');
    return scenes;
  }

  @override
  Future<Map<String, dynamic>> sceneCollectionList({
    String? tagId,
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('sceneCollectionList');
    return collections;
  }

  @override
  Future<Map<String, dynamic>> themePlaylists() async {
    calls.add('themePlaylists');
    return themes;
  }

  @override
  Future<Map<String, dynamic>> videoUrl(String hash) async {
    videoUrlHashes.add(hash);
    return videoUrlResponse;
  }

  @override
  Future<Map<String, dynamic>> videoDetail(String id) async {
    calls.add('videoDetail:$id');
    return {
      'data': [
        {'video_id': id, 'hash': 'DETAIL_HASH'},
      ],
    };
  }

  // ---- 详情页用到的接口：默认返回空数据 ----
  @override
  Future<Map<String, dynamic>> longAudioAlbumDetail(String albumId) async {
    calls.add('longAudioAlbumDetail:$albumId');
    return {
      'data': {'album_id': albumId, 'album_name': '深夜电台', 'author_name': '主播甲'},
    };
  }

  @override
  Future<Map<String, dynamic>> longAudioAlbumAudios(
    String albumId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('longAudioAlbumAudios:$albumId');
    return {
      'data': {
        'info': [
          {'audio_id': 'au1', 'audio_name': '第一章', 'hash': 'AH1'},
        ],
        'total': 1,
      },
    };
  }

  @override
  Future<Map<String, dynamic>> ipZoneHome(String id) async {
    calls.add('ipZoneHome:$id');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> ipDetail(String id) async {
    calls.add('ipDetail:$id');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> ipResources(
    String id, {
    String type = 'audios',
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('ipResources:$id:$type');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> ipPlaylist(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('ipPlaylist:$id');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> sceneMusic(
    String sceneId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('sceneMusic:$sceneId');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> sceneAudioList(
    String sceneId, {
    String? moduleId,
    String? tag,
    int page = 1,
    int pageSize = 30,
  }) async {
    calls.add('sceneAudioList:$sceneId');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> sceneModule(String sceneId) async {
    calls.add('sceneModule:$sceneId');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> sceneModuleInfo(
    String sceneId,
    String moduleId,
  ) async {
    calls.add('sceneModuleInfo:$sceneId:$moduleId');
    return {'data': <String, dynamic>{}};
  }

  @override
  Future<Map<String, dynamic>> sceneListsV2(
    String sceneId, {
    int page = 1,
    int pageSize = 30,
    String sort = 'rec',
  }) async {
    calls.add('sceneListsV2:$sceneId');
    return {
      'data': {'list': <dynamic>[]},
    };
  }

  @override
  Future<Map<String, dynamic>> themePlaylistTrack(String themeId) async {
    calls.add('themePlaylistTrack:$themeId');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> themeMusic(String ids) async {
    calls.add('themeMusic:$ids');
    return {'data': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> themeMusicDetail(String id) async {
    calls.add('themeMusicDetail:$id');
    return {
      'data': {'theme_id': id, 'theme_name': '治愈系', 'songs': <dynamic>[]},
    };
  }
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = false;

  @override
  String? currentUserId;

  @override
  int identityRevision = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  DownloadController? downloadController;

  @override
  Song? currentSong;

  @override
  List<Song> queue = [];

  @override
  bool isPlaying = false;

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 等 Toast 自动消失并把定时器跑完，避免测试收尾遗留 pending timer。
Future<void> _flushToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

Future<void> _pumpMedia(
  WidgetTester tester, {
  required MusicApi api,
  required AuthController auth,
  required _FakePlayerController player,
  int initialTab = 0,
  MediaUrlOpener? openExternal,
  ThemeData? theme,
  Size size = const Size(800, 1400),
  double textScale = 1.0,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: Toast.navigatorKey,
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: MediaLibraryPage(
          api: api,
          auth: auth,
          player: player,
          initialTab: initialTab,
          openExternal: openExternal,
        ),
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
  late _FakeMediaApi api;
  late _FakeAuthController auth;
  late _FakePlayerController player;

  setUp(() {
    debugDesktopFormFactorOverride = false;
    api = _FakeMediaApi();
    auth = _FakeAuthController();
    player = _FakePlayerController();
  });

  group('视频 Tab', () {
    testWidgets('正常加载精选视频，点击视频经 videoUrl 后外部打开', (tester) async {
      final opened = <Uri>[];
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        openExternal: (uri) async {
          opened.add(uri);
          return true;
        },
      );

      expect(find.text('媒体库'), findsOneWidget);
      expect(find.text('精选视频'), findsOneWidget);
      expect(find.text('视频一'), findsOneWidget);
      expect(find.text('视频二'), findsOneWidget);

      await tester.tap(find.text('视频一'));
      await tester.pumpAndSettle();

      expect(api.videoUrlHashes, ['VH1']);
      expect(opened.map((u) => u.toString()), ['https://cdn.example/video.mp4']);
    });

    testWidgets('懒加载：初始只加载当前 Tab 接口，不并发拉取其他分类', (tester) async {
      await _pumpMedia(tester, api: api, auth: auth, player: player);
      expect(api.calls, ['sceneVideoList']);
      expect(api.calls, isNot(contains('longAudioDailyRecommend')));
      expect(api.calls, isNot(contains('ipZone')));
      expect(api.calls, isNot(contains('sceneLists')));
      expect(api.calls, isNot(contains('themePlaylists')));
    });

    testWidgets('失败信封显示重试，重试成功后展示数据', (tester) async {
      api.videos = _failure();
      await _pumpMedia(tester, api: api, auth: auth, player: player);

      expect(find.textContaining('加载失败'), findsOneWidget);
      expect(find.text('视频一'), findsNothing);

      api.videos = {
        'data': [
          {'video_id': 'V9', 'video_name': '重试视频', 'hash': 'VH9'},
        ],
      };
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(find.text('重试视频'), findsOneWidget);
      expect(find.textContaining('加载失败'), findsNothing);
    });

    testWidgets('空数据展示可刷新的空态', (tester) async {
      api.videos = {'data': <dynamic>[]};
      await _pumpMedia(tester, api: api, auth: auth, player: player);

      expect(find.byKey(const ValueKey('media_video_empty')), findsOneWidget);
      expect(find.text('暂无视频内容'), findsOneWidget);
    });

    testWidgets('videoUrl 无地址时提示失败且不崩溃', (tester) async {
      api.videoUrlResponse = {'data': <dynamic>[]};
      final opened = <Uri>[];
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        openExternal: (uri) async {
          opened.add(uri);
          return true;
        },
      );

      await tester.tap(find.text('视频一'));
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(find.text('视频地址获取失败，请稍后重试'), findsOneWidget);
      await _flushToast(tester);
    });
  });

  group('长音频 Tab', () {
    testWidgets('四个板块独立加载：会员精选失败只影响自身，每周新碟空数据隐藏', (tester) async {
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 1,
      );

      expect(find.text('每日推荐'), findsOneWidget);
      expect(find.text('排行榜推荐'), findsOneWidget);
      expect(find.text('会员精选'), findsOneWidget);
      // 每周新碟为空：整块隐藏
      expect(find.text('每周新碟'), findsNothing);

      expect(find.text('深夜电台'), findsOneWidget);
      expect(find.text('榜单听书'), findsOneWidget);
      // 会员精选失败：仅一块重试行
      expect(find.textContaining('加载失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('首屏加载在途时下拉刷新仍会重新请求，且旧的慢响应被丢弃', (tester) async {
      final gate = Completer<Map<String, dynamic>>();
      var dailyCalls = 0;
      api.onDaily = () {
        dailyCalls++;
        if (dailyCalls == 1) return gate.future;
        return Future.value({
          'data': {
            'info': [
              {'album_id': '502', 'album_name': '刷新后的专辑', 'author_name': '主播丙'},
            ],
          },
        });
      };

      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 1,
        settle: false,
      );
      await tester.pump();
      expect(
        api.calls.where((c) => c == 'longAudioDailyRecommend').length,
        1,
      );

      // 首屏在途时触发下拉刷新：不能被 _refreshing 锁静默忽略。
      final indicator = tester.widget<RefreshIndicator>(
        find.byKey(const ValueKey('media_longaudio_refresh')),
      );
      final refreshFuture = indicator.onRefresh();
      await tester.pump();
      expect(
        api.calls.where((c) => c == 'longAudioDailyRecommend').length,
        2,
      );
      await refreshFuture;
      await tester.pump();
      expect(find.text('刷新后的专辑'), findsOneWidget);

      // 旧的首屏请求迟到返回：代际不匹配，不得覆盖刷新后的数据。
      gate.complete({
        'data': {
          'info': [
            {'album_id': '501', 'album_name': '旧专辑', 'author_name': '主播甲'},
          ],
        },
      });
      await tester.pumpAndSettle();
      expect(find.text('刷新后的专辑'), findsOneWidget);
      expect(find.text('旧专辑'), findsNothing);
    });

    testWidgets('点击长音频专辑进入专辑详情页', (tester) async {
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 1,
      );

      await tester.tap(find.text('深夜电台'));
      await tester.pumpAndSettle();

      expect(find.byType(MediaLongAudioAlbumPage), findsOneWidget);
      expect(api.calls, contains('longAudioAlbumAudios:501'));
      expect(find.text('第一章'), findsOneWidget);
    });
  });

  group('IP Tab', () {
    testWidgets('展示精选专区并进入专区页', (tester) async {
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 2,
      );

      expect(find.text('精选专区'), findsOneWidget);
      expect(find.text('国风专区'), findsOneWidget);

      await tester.tap(find.text('国风专区'));
      await tester.pumpAndSettle();

      expect(find.byType(MediaIpZonePage), findsOneWidget);
      expect(api.calls, contains('ipZoneHome:z1'));
    });

    testWidgets('空数据展示空态', (tester) async {
      api.zones = {'data': <dynamic>[]};
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 2,
      );

      expect(find.byKey(const ValueKey('media_ip_empty')), findsOneWidget);
      expect(find.text('暂无 IP 专区'), findsOneWidget);
    });
  });

  group('场景 Tab', () {
    testWidgets('展示场景分类 / 场景合集并进入场景详情页', (tester) async {
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 3,
      );

      expect(find.text('场景分类'), findsOneWidget);
      expect(find.text('场景合集'), findsOneWidget);
      expect(find.text('睡前'), findsOneWidget);
      expect(find.text('场景歌单一'), findsOneWidget);

      await tester.tap(find.text('睡前'));
      await tester.pumpAndSettle();

      expect(find.byType(MediaSceneDetailPage), findsOneWidget);
      expect(api.calls, contains('sceneMusic:sc1'));
    });
  });

  group('主题 Tab', () {
    testWidgets('展示主题歌单并进入主题详情页', (tester) async {
      await _pumpMedia(
        tester,
        api: api,
        auth: auth,
        player: player,
        initialTab: 4,
      );

      expect(find.text('主题歌单'), findsOneWidget);
      expect(find.text('治愈系'), findsOneWidget);

      await tester.tap(find.text('治愈系'));
      await tester.pumpAndSettle();

      expect(find.byType(MediaThemeDetailPage), findsOneWidget);
      expect(api.calls, contains('themePlaylistTrack:t1'));
    });
  });

  testWidgets('Tab 切换会按需加载对应分类接口', (tester) async {
    await _pumpMedia(tester, api: api, auth: auth, player: player);

    await tester.tap(find.text('主题'));
    await tester.pumpAndSettle();

    expect(api.calls, contains('themePlaylists'));
    expect(api.calls, isNot(contains('ipZone')));
  });

  testWidgets('深色主题 + 大字号窄屏：五个 Tab 不溢出', (tester) async {
    await _pumpMedia(
      tester,
      api: api,
      auth: auth,
      player: _FakePlayerController(),
      theme: AppTheme.dark(seedColor: AppTheme.gold),
      size: const Size(360, 800),
      textScale: 1.3,
    );
    for (final label in MediaLibraryPage.tabLabels) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
}
