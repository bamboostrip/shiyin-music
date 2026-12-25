// 歌曲详情 / 播放页增强：Widget 测试（更多版本、MV、成绩单、K歌、图片、特权与失败降级）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/models/song_extras.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/mv_preview_page.dart';
import 'package:shiyin_music/ui/pages/song_detail_page.dart';
import 'package:shiyin_music/ui/pages/song_versions_sheet.dart';
import 'package:shiyin_music/ui/player/song_info_sheet.dart';
import 'package:shiyin_music/ui/widgets/song_extras_sections.dart';

const Map<String, dynamic> _failureEnvelope = {
  'status': 0,
  'err_code': -1,
  'error': 'failed',
};

typedef _JsonResponder = Map<String, dynamic> Function(Map<String, Object?> query);

class _ExtrasClient implements ApiClientInterface {
  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  final List<({String path, Map<String, Object?> query})> calls = [];
  bool throwExtras = false;
  bool failExtras = false;

  // 以下字段保存「已解包」形态，模拟真实 RustApiClient.get（unwrapData）：
  // 上游 {status:1, data:[...]} 解包为裸 List，{status:1, data:{...}} 解包为裸 Map。
  // 真实 MusicApi 再把裸 List 归一化为 {'data': raw}、裸 Map 原样透传。
  Map<String, dynamic>? audioRelatedTotal; // 裸 Map：{'total': N}
  _JsonResponder? audioRelatedList; // 裸 Map：{'total': N, 'info': [...]}
  List<dynamic>? kmrMv; // 裸二维数组
  List<dynamic>? privilege; // 裸数组
  Map<String, dynamic>? ranking; // 裸 Map
  _JsonResponder? rankingFilter; // 裸 Map
  Map<String, dynamic>? accompany; // 裸 Map
  Map<String, dynamic>? ktvTotal; // 裸 Map
  Object? images; // 裸 List 或裸 Map
  Object? audioImages; // 裸二维数组
  Object? videoDetail; // 裸数组（失败用例可放失败信封 Map）
  Object? videoUrl; // 裸 Map（失败用例可放失败信封 Map）

  Completer<Map<String, dynamic>>? audioRelatedListGate;
  Completer<Map<String, dynamic>>? rankingFilterGate;
  Completer<List<dynamic>>? videoDetailGate;

  Iterable<Map<String, Object?>> queriesFor(String path) =>
      calls.where((c) => c.path == path).map((c) => c.query);

  dynamic _respondPayload(Object? configured, Object fallback, String label) {
    if (throwExtras) throw StateError('$label boom');
    if (failExtras) return _failureEnvelope;
    return configured ?? fallback;
  }

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    calls.add((path: path, query: Map<String, Object?>.of(query)));
    switch (path) {
      case '/album/detail':
        // 真实通道会把 {status, data:[...]} 解包成裸数组。
        return [
          {
            'album_id': '777',
            'album_name': '专辑A',
            'publish_date': '2024-05-01',
            'author_name': '歌手A',
            'language': '国语',
            'intro': '专辑简介。',
          },
        ];
      case '/search/lyric':
        return {};
      case '/lyric':
        return {
          'decodedContent': '[00:00.00]作词：词人甲\n[00:05.00]作曲：曲人乙',
        };
      case '/comment/music':
        // 评论接口无 data 包裹，真实通道原样返回。
        return {'status': 1, 'count': 12, 'list': []};
      case '/audio/related':
        if (query['show_detail'] == true) {
          if (throwExtras) throw StateError('audioRelatedTotal boom');
          if (failExtras) return _failureEnvelope;
          // 裸 Map：{'total': N}
          return audioRelatedTotal ?? const {'total': 0};
        }
        final gate = audioRelatedListGate;
        if (gate != null) return gate.future;
        if (throwExtras) throw StateError('audioRelatedList boom');
        if (failExtras) return _failureEnvelope;
        final responder = audioRelatedList;
        if (responder != null) return responder(query);
        // 裸 Map：{'total': 0, 'info': []}
        return const {'total': 0, 'info': []};
      case '/kmr/audio/mv':
        return _respondPayload(kmrMv, const <dynamic>[], 'kmrAudioMv');
      case '/privilege/lite':
        return _respondPayload(privilege, const <dynamic>[], 'privilegeLite');
      case '/song/ranking':
        return _respondPayload(
          ranking,
          const <String, dynamic>{},
          'songRanking',
        );
      case '/song/ranking/filter':
        final gate = rankingFilterGate;
        if (gate != null) return gate.future;
        if (throwExtras) throw StateError('songRankingFilter boom');
        if (failExtras) return _failureEnvelope;
        final responder = rankingFilter;
        if (responder != null) return responder(query);
        return const {'total': 0, 'info': []};
      case '/audio/accompany/matching':
        return _respondPayload(
          accompany,
          const <String, dynamic>{},
          'accompanyMatching',
        );
      case '/audio/ktv/total':
        return _respondPayload(ktvTotal, const <String, dynamic>{}, 'ktvTotal');
      case '/images':
        return _respondPayload(images, const <dynamic>[], 'songImages');
      case '/images/audio':
        return _respondPayload(audioImages, const <dynamic>[], 'audioImages');
      case '/video/detail':
        final gate = videoDetailGate;
        if (gate != null) return gate.future;
        return _respondPayload(videoDetail, _failureEnvelope, 'videoDetail');
      case '/video/url':
        return _respondPayload(videoUrl, _failureEnvelope, 'videoUrl');
      default:
        throw ArgumentError('Unexpected path: $path');
    }
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => throw UnimplementedError();

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => get(path, query);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => post(path, query: query, body: body);

  @override
  void close() {}
}
class _ExtrasPlayer extends ChangeNotifier implements PlayerController {
  _ExtrasPlayer(this.api);

  @override
  final MusicApi api;

  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  final List<Song> played = [];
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
    played.add(song);
    lastQueue = queue;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ExtrasAuth extends ChangeNotifier implements AuthController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _testSong = Song(
  id: '9001',
  hash: 'HASH_CURRENT',
  title: '原曲',
  artist: '歌手A',
  artists: [ArtistRef(id: 'a1', name: '歌手A')],
  albumId: '777',
  albumName: '专辑A',
  albumAudioId: '9001',
  duration: Duration(minutes: 4),
);

Map<String, dynamic> _version({
  required String name,
  String? hash,
  String? albumAudioId,
  String? author,
  List<Map<String, dynamic>>? tags,
}) {
  return {
    'audio_name': name,
    'author_name': ?author,
    'hash': ?hash,
    'album_audio_id': ?albumAudioId,
    'audio_tags': ?tags,
    'timelength': 240000,
    'album_id': 777,
    'album_name': '专辑A',
    'sizable_cover': ?(hash == null ? null : 'https://img.example/$hash.jpg'),
  };
}

_ExtrasPlayer _playerFor(_ExtrasClient client) => _ExtrasPlayer(MusicApi(client));

void _useTallViewport(WidgetTester tester, {Size size = const Size(900, 1800)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

_ExtrasClient _configureRichClient() {
  final client = _ExtrasClient()
    ..audioRelatedTotal = const {'total': 3}
    ..audioRelatedList = (query) {
      return {
        'total': 3,
        'info': [
          _version(
            name: '原曲',
            hash: 'HASH_CURRENT',
            albumAudioId: '9001',
            author: '歌手A',
          ),
          _version(
            name: '原曲 (伴奏)',
            hash: 'HASH_ACC',
            albumAudioId: '9002',
            author: '歌手A',
            tags: [
              {'tag_name': '伴奏'},
            ],
          ),
        ],
      };
    }
    ..kmrMv = const [
        [
          {
            'video_id': 12345,
            'mv_name': '原曲 MV',
            'singer': '歌手A',
            'hdpic': 'https://img.example/{size}/mv.jpg',
            'duration': 245000,
            'have_mp4': 1,
          },
        ],
      ]
    ..privilege = const [
        {
          'hash': 'HASH_CURRENT',
          'privilege': 10,
          'quality': '320',
          'relate_goods': [
            {'quality': '128', 'privilege': 8},
            {'quality': 'flac', 'privilege': 10},
            {'quality': 'high', 'privilege': 10},
          ],
        },
      ]
    ..ranking = const {
        'total': 3,
        'info': [
          {
            'rank_id': 6666,
            'rank_name': '酷狗飙升榜',
            'rank': 5,
            'rank_change': 2,
            'rank_period': '第10期',
            'rank_date': '2026-12-20',
            'score': 12345,
          },
        ],
      }
    ..rankingFilter = (query) {
      if (query['page'] == 2) {
        return const {
            'total': 3,
            'info': [
              {
                'rank_name': '酷狗TOP500',
                'rank': 9,
                'rank_date': '2026-12-18',
              },
            ],
          };
      }
      return const {
          'total': 3,
          'info': [
            {
              'rank_name': '酷狗飙升榜',
              'rank': 5,
              'rank_change': 2,
              'rank_period': '第10期',
              'rank_date': '2026-12-20',
            },
            {
              'rank_name': '酷狗新歌榜',
              'rank': 1,
              'rank_date': '2026-12-19',
            },
          ],
        };
    }
    ..accompany = const {
        'songId': 43522508,
        'songHash': 'HASH_CURRENT',
        'singerName': '歌手A',
        'fileName': '歌手A - 原曲',
      }
    ..ktvTotal = const {'total': 12}
    ..images = const [
          {
            'album_name': '专辑A',
            'sizable_cover': 'https://img.example/song.jpg',
          },
        ]
    ..audioImages = const [
        [
          {
            'author_name': '歌手A',
            'imgs': {
              '1': [
                {'sizable_portrait': 'https://img.example/artist.jpg'},
              ],
            },
          },
        ],
      ]
    ..videoDetail = const [
        {
          'video_id': 12345,
          'h264': {'fhd_hash': 'FHD_HASH', 'hd_hash': 'HD_HASH'},
        },
      ]
    ..videoUrl = const {
        'url': ['https://cdn.example.com/mv.mp4'],
      };
  return client;
}

Widget _detailHost(_ExtrasPlayer player, {SongDetailTab initialTab = SongDetailTab.detail}) {
  return MaterialApp(
    home: Scaffold(
      body: SongDetailPage(
        api: player.api,
        auth: _ExtrasAuth(),
        player: player,
        song: _testSong,
        initialTab: initialTab,
      ),
    ),
  );
}

Widget _versionsHost(_ExtrasPlayer player, {double textScale = 1.0}) {
  return MaterialApp(
    builder: (context, child) {
      if (textScale == 1.0) return child!;
      return MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      );
    },
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => showSongVersionsSheet(
              context: context,
              api: player.api,
              player: player,
              song: _testSong,
            ),
            child: const Text('open-versions'),
          ),
        ),
      ),
    ),
  );
}

Widget _rankingHost(_ExtrasPlayer player) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SongRankingSection(
            api: player.api,
            albumAudioId: '9001',
            pageSize: 10,
          ),
        ),
      ),
    ),
  );
}

Widget _infoHost(_ExtrasPlayer player) {
  return MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => showSongInfoSheet(
              context: context,
              player: player,
              auth: _ExtrasAuth(),
              song: _testSong,
            ),
            child: const Text('open-info'),
          ),
        ),
      ),
    ),
  );
}

Widget _mvHost(
  _ExtrasClient client,
  SongMvInfo mv, {
  ExternalUrlOpener? opener,
}) {
  return MaterialApp(
    home: MvPreviewPage(
      api: MusicApi(client),
      song: _testSong,
      mv: mv,
      openExternal: opener,
    ),
  );
}

const _mvInfo = SongMvInfo(
  videoId: '12345',
  name: '原曲 MV',
  singer: '歌手A',
  coverUrl: 'https://img.example/mv.jpg',
  duration: Duration(milliseconds: 245000),
  hash: 'MV_FALLBACK_HASH',
);

void main() {
  group('SongDetailPage 增强区块', () {
    testWidgets('有数据时展示版本/MV/特权入口与成绩单、K歌、图片区块', (tester) async {
      _useTallViewport(tester);
      final client = _configureRichClient();
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // 原有主内容不受影响。
      expect(find.text('演唱者'), findsOneWidget);
      expect(find.text('歌手A'), findsWidgets);
      expect(find.text('专辑简介。'), findsOneWidget);

      // 头部快捷入口与特权徽标。
      expect(find.byKey(const ValueKey('song-versions-entry')), findsOneWidget);
      expect(find.text('更多版本 3'), findsOneWidget);
      expect(find.byKey(const ValueKey('song-mv-entry')), findsOneWidget);
      expect(find.text('MV'), findsOneWidget);
      expect(find.text('VIP'), findsOneWidget);
      expect(find.text('Hi-Res'), findsOneWidget);
      expect(find.text('无损'), findsOneWidget);

      // 成绩单概览。
      expect(find.text('歌曲成绩单'), findsOneWidget);
      expect(find.text('共 3 条上榜记录'), findsOneWidget);
      expect(find.text('酷狗飙升榜'), findsOneWidget);
      expect(find.textContaining('第5名'), findsOneWidget);

      // K 歌 / 伴奏。
      expect(find.text('K歌伴奏'), findsOneWidget);
      expect(find.text('K歌版 12 个'), findsOneWidget);
      expect(find.text('伴奏已匹配'), findsOneWidget);

      // 图片横滑集。
      expect(find.text('歌手与歌曲图片'), findsOneWidget);
      expect(find.byKey(const ValueKey('song-image-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('song-image-1')), findsOneWidget);

      // 请求参数核对。
      final related = client.queriesFor('/audio/related').toList();
      expect(related.length, 1);
      expect(related.single['show_detail'], isTrue);
      expect(related.single['album_audio_id'], 9001);
      expect(client.queriesFor('/kmr/audio/mv').single['album_audio_id'], '9001');
      expect(client.queriesFor('/privilege/lite').single['hash'], 'HASH_CURRENT');
      expect(client.queriesFor('/privilege/lite').single['album_id'], '777');
      expect(client.queriesFor('/song/ranking').single['album_audio_id'], '9001');
      final accompanyQuery = client.queriesFor('/audio/accompany/matching').single;
      expect(accompanyQuery['hash'], 'HASH_CURRENT');
      expect(accompanyQuery['mixId'], 9001);
      expect(accompanyQuery['fileName'], '歌手A - 原曲');
      final ktvQuery = client.queriesFor('/audio/ktv/total').single;
      expect(ktvQuery['songId'], 43522508);
      expect(ktvQuery['songHash'], 'HASH_CURRENT');
      expect(ktvQuery['singerName'], '歌手A');
      expect(client.queriesFor('/images').single['album_id'], '777');
      expect(client.queriesFor('/images/audio').single['audio_id'], '9001');

      // 展开成绩单明细 → 分页加载更多。
      await tester.tap(find.byKey(const ValueKey('song-ranking-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('酷狗新歌榜'), findsOneWidget);
      // 展开后以去重明细替换摘要：同一榜单只渲染一次（2 条记录 = 2 个奖杯图标）。
      expect(find.text('酷狗飙升榜'), findsOneWidget);
      expect(find.byIcon(Icons.emoji_events_rounded), findsNWidgets(2));
      var filterCalls = client.queriesFor('/song/ranking/filter').toList();
      expect(filterCalls.length, 1);
      expect(filterCalls.single['album_audio_id'], '9001');
      expect(filterCalls.single['page'], 1);
      expect(filterCalls.single['pagesize'], 10);
      expect(find.byKey(const ValueKey('song-ranking-load-more')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('song-ranking-load-more')));
      await tester.pumpAndSettle();
      expect(find.text('酷狗TOP500'), findsOneWidget);
      expect(find.text('没有更多上榜记录'), findsOneWidget);
      expect(find.text('酷狗飙升榜'), findsOneWidget);
      expect(find.byIcon(Icons.emoji_events_rounded), findsNWidgets(3));
      filterCalls = client.queriesFor('/song/ranking/filter').toList();
      expect(filterCalls.map((q) => q['page']).toList(), [1, 2]);

      // 收起后回到摘要视图（单条概览），明细列表隐藏。
      await tester.tap(find.byKey(const ValueKey('song-ranking-toggle')));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.emoji_events_rounded), findsOneWidget);
      expect(find.text('酷狗新歌榜'), findsNothing);
    });

    testWidgets('增强接口抛异常时静默降级，主内容与评论 tab 不受影响', (tester) async {
      _useTallViewport(tester);
      final client = _ExtrasClient()..throwExtras = true;
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('演唱者'), findsOneWidget);
      expect(find.text('歌手A'), findsWidgets);
      expect(find.byKey(const ValueKey('song-versions-entry')), findsNothing);
      expect(find.byKey(const ValueKey('song-mv-entry')), findsNothing);
      expect(find.text('歌曲成绩单'), findsNothing);
      expect(find.text('K歌伴奏'), findsNothing);
      expect(find.text('歌手与歌曲图片'), findsNothing);

      await tester.tap(find.byType(Tab).first);
      await tester.pumpAndSettle();
      expect(find.text('评论12'), findsOneWidget);
    });

    testWidgets('增强接口返回失败信封时同样静默降级', (tester) async {
      _useTallViewport(tester);
      final client = _ExtrasClient()..failExtras = true;
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('演唱者'), findsOneWidget);
      expect(find.byKey(const ValueKey('song-versions-entry')), findsNothing);
      expect(find.byKey(const ValueKey('song-mv-entry')), findsNothing);
      expect(find.text('歌曲成绩单'), findsNothing);
      expect(find.text('K歌伴奏'), findsNothing);
      expect(find.text('歌手与歌曲图片'), findsNothing);
    });

    testWidgets('仅 K 歌/图片失败时不影响成绩单与主内容', (tester) async {
      _useTallViewport(tester);
      final client = _ExtrasClient()
        ..ranking = const {
            'total': 1,
            'info': [
              {
                'rank_name': '酷狗飙升榜',
                'rank': 3,
                'rank_date': '2026-12-20',
              },
            ],
          }
        ..accompany = _failureEnvelope
        ..ktvTotal = _failureEnvelope
        ..images = _failureEnvelope
        ..audioImages = _failureEnvelope;
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('演唱者'), findsOneWidget);
      expect(find.text('歌曲成绩单'), findsOneWidget);
      expect(find.text('酷狗飙升榜'), findsOneWidget);
      expect(find.text('K歌伴奏'), findsNothing);
      expect(find.text('歌手与歌曲图片'), findsNothing);
    });
  });

  group('详情页 MV 入口', () {
    testWidgets('无 MV 数据时不显示 MV 入口', (tester) async {
      final client = _ExtrasClient()
        ..kmrMv = const [];
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('song-mv-entry')), findsNothing);
    });

    testWidgets('有 MV 时显示入口，双击只进入一个 MV 页面', (tester) async {
      _useTallViewport(tester, size: const Size(900, 1400));
      final client = _ExtrasClient()
        ..kmrMv = const [
            [
              {
                'video_id': 12345,
                'mv_name': '原曲 MV',
                'singer': '歌手A',
                'duration': 245000,
              },
            ],
          ];
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      final entry = find.byKey(const ValueKey('song-mv-entry'));
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.tap(entry, warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.byType(MvPreviewPage), findsOneWidget);
      expect(find.text('原曲 MV'), findsOneWidget);
      expect(find.text('在外部浏览器播放 MV'), findsOneWidget);
    });
  });

  group('MvPreviewPage 取链与外部打开', () {
    testWidgets('videoDetail → videoUrl → 外部打开器', (tester) async {
      _useTallViewport(tester, size: const Size(900, 1400));
      final client = _ExtrasClient()
        ..videoDetail = const [
            {
              'video_id': 12345,
              'h264': {'fhd_hash': 'FHD_HASH'},
            },
          ]
        ..videoUrl = const {
            'url': ['https://cdn.example.com/mv.mp4'],
          };
      final opened = <Uri>[];
      await tester.pumpWidget(
        _mvHost(client, _mvInfo, opener: (uri) async {
          opened.add(uri);
          return true;
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('原曲 MV'), findsOneWidget);
      expect(find.textContaining('04:05'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('mv-open-external')));
      await tester.pumpAndSettle();

      expect(client.queriesFor('/video/detail').length, 1);
      expect(client.queriesFor('/video/detail').single['id'], '12345');
      expect(client.queriesFor('/video/url').length, 1);
      expect(client.queriesFor('/video/url').single['hash'], 'FHD_HASH');
      expect(opened.map((u) => u.toString()).toList(), [
        'https://cdn.example.com/mv.mp4',
      ]);
      expect(find.byKey(const ValueKey('mv-error')), findsNothing);
    });

    testWidgets('videoDetail 失败时回退 MV 列表自带 hash', (tester) async {
      _useTallViewport(tester, size: const Size(900, 1400));
      final client = _ExtrasClient()
        ..videoDetail = _failureEnvelope
        ..videoUrl = const {
            'url': ['https://cdn.example.com/fallback.mp4'],
          };
      final opened = <Uri>[];
      await tester.pumpWidget(
        _mvHost(client, _mvInfo, opener: (uri) async {
          opened.add(uri);
          return true;
        }),
      );
      await tester.tap(find.byKey(const ValueKey('mv-open-external')));
      await tester.pumpAndSettle();

      expect(client.queriesFor('/video/url').single['hash'], 'MV_FALLBACK_HASH');
      expect(opened.single.toString(), 'https://cdn.example.com/fallback.mp4');
      expect(find.byKey(const ValueKey('mv-error')), findsNothing);
    });

    testWidgets('videoUrl 失败 / 打开器失败时展示错误提示，不抛异常', (tester) async {
      _useTallViewport(tester, size: const Size(900, 1400));
      final failUrl = _ExtrasClient()
        ..videoDetail = const [
            {'hash': 'FHD_HASH'},
          ]
        ..videoUrl = _failureEnvelope;
      await tester.pumpWidget(
        _mvHost(failUrl, _mvInfo, opener: (_) async => true),
      );
      await tester.tap(find.byKey(const ValueKey('mv-open-external')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('暂时无法获取 MV 播放地址，请稍后重试'), findsOneWidget);

      final failOpen = _ExtrasClient()
        ..videoDetail = const [
            {'hash': 'FHD_HASH'},
          ]
        ..videoUrl = const {
            'url': ['https://cdn.example.com/mv.mp4'],
          };
      final opened = <Uri>[];
      await tester.pumpWidget(
        _mvHost(failOpen, _mvInfo, opener: (uri) async {
          opened.add(uri);
          return false;
        }),
      );
      await tester.tap(find.byKey(const ValueKey('mv-open-external')));
      await tester.pumpAndSettle();
      expect(opened, isNotEmpty);
      expect(find.text('无法打开外部浏览器，请稍后重试'), findsOneWidget);
    });

    testWidgets('播放地址请求在途时忽略重复点击', (tester) async {
      _useTallViewport(tester, size: const Size(900, 1400));
      final gate = Completer<List<dynamic>>();
      final client = _ExtrasClient()..videoDetailGate = gate;
      final opened = <Uri>[];
      await tester.pumpWidget(
        _mvHost(client, _mvInfo, opener: (uri) async {
          opened.add(uri);
          return true;
        }),
      );
      final button = find.byKey(const ValueKey('mv-open-external'));
      await tester.tap(button);
      await tester.tap(button, warnIfMissed: false);
      await tester.pump();
      expect(client.queriesFor('/video/detail').length, 1);

      client.videoDetailGate = null;
      client.videoUrl = const {
          'url': ['https://cdn.example.com/mv.mp4'],
        };
      gate.complete(const [
          {'hash': 'FHD_HASH'},
        ]);
      await tester.pumpAndSettle();
      expect(opened.length, 1);
    });
  });

  group('更多版本弹窗', () {
    testWidgets('先查总数再分页列表；排序/分类切换；点击播放与不可播放提示', (tester) async {
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 3}
        ..audioRelatedList = (query) {
          final sort = query['sort'];
          final type = query['type'];
          if (sort == 'hot' && type == 2) {
            return {
                'total': 1,
                'info': [
                  _version(
                    name: '原曲 (热播伴奏)',
                    hash: 'HASH_HOT_ACC',
                    albumAudioId: '9005',
                    author: '歌手C',
                  ),
                ],
              };
          }
          if (sort == 'hot') {
            return {
                'total': 1,
                'info': [
                  _version(
                    name: '原曲 (热播版)',
                    hash: 'HASH_HOT',
                    albumAudioId: '9004',
                    author: '歌手C',
                  ),
                ],
              };
          }
          return {
              'total': 3,
              'info': [
                _version(
                  name: '原曲',
                  hash: 'HASH_CURRENT',
                  albumAudioId: '9001',
                  author: '歌手A',
                ),
                _version(
                  name: '原曲 (伴奏)',
                  hash: 'HASH_ACC',
                  albumAudioId: '9002',
                  author: '歌手A',
                  tags: [
                    {'tag_name': '伴奏'},
                  ],
                ),
                _version(
                  name: '原曲 (Live)',
                  albumAudioId: '9003',
                  author: '歌手B',
                ),
              ],
            };
        };
      final player = _playerFor(client);
      await tester.pumpWidget(_versionsHost(player));
      await tester.tap(find.text('open-versions'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      var related = client.queriesFor('/audio/related').toList();
      expect(related.length, 2);
      expect(related[0]['show_detail'], isTrue);
      expect(related[0]['album_audio_id'], 9001);
      expect(related[1]['show_detail'], isFalse);
      expect(related[1]['page'], 1);
      expect(related[1]['pagesize'], 20);
      expect(related[1]['sort'], 'all');
      expect(related[1]['type'], 0);

      expect(find.text('更多版本'), findsOneWidget);
      expect(find.text('共 3 个版本'), findsOneWidget);
      expect(find.text('原曲'), findsOneWidget);
      expect(find.text('原曲 (伴奏)'), findsOneWidget);
      expect(find.text('原曲 (Live)'), findsOneWidget);
      expect(find.text('当前'), findsOneWidget);
      // 版本标签「伴奏」+ 分类筛选 chip「伴奏」。
      expect(find.text('伴奏'), findsNWidgets(2));
      expect(find.text('暂无音源'), findsOneWidget);

      // 无音源版本点击不触发播放，弹窗保持打开。
      await tester.tap(find.text('原曲 (Live)'));
      await tester.pumpAndSettle();
      expect(player.played, isEmpty);
      expect(find.text('更多版本'), findsOneWidget);

      // 切换排序：hot。
      await tester.tap(find.byKey(const ValueKey('song-versions-sort-hot')));
      await tester.pumpAndSettle();
      related = client.queriesFor('/audio/related').toList();
      expect(related.length, 3);
      expect(related.last['show_detail'], isFalse);
      expect(related.last['sort'], 'hot');
      expect(related.last['type'], 0);
      expect(related.last['page'], 1);
      expect(find.text('原曲 (热播版)'), findsOneWidget);
      expect(find.text('共 1 个版本'), findsOneWidget);

      // 切换分类：type=2 伴奏。
      await tester.tap(find.byKey(const ValueKey('song-versions-type-2')));
      await tester.pumpAndSettle();
      related = client.queriesFor('/audio/related').toList();
      expect(related.length, 4);
      expect(related.last['sort'], 'hot');
      expect(related.last['type'], 2);
      expect(find.text('原曲 (热播伴奏)'), findsOneWidget);

      // 点击版本 → 主播放链路 playSong，带队列并关闭弹窗。
      await tester.tap(find.text('原曲 (热播伴奏)'));
      await tester.pumpAndSettle();
      expect(player.played.length, 1);
      expect(player.played.single.hash, 'HASH_HOT_ACC');
      expect(player.played.single.title, '原曲 (热播伴奏)');
      expect(player.lastQueue?.map((s) => s.hash).toList(), ['HASH_HOT_ACC']);
      expect(find.text('更多版本'), findsNothing);
    });

    testWidgets('列表加载中切换筛选被忽略（防重复加载），完成后可正常切换', (tester) async {
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 2}
        ..audioRelatedList = (query) => {
            'total': 2,
            'info': [
              _version(
                name: '版本X',
                hash: 'HX',
                albumAudioId: '9101',
                author: '歌手A',
              ),
            ],
          };
      final gate = Completer<Map<String, dynamic>>();
      client.audioRelatedListGate = gate;
      final player = _playerFor(client);
      await tester.pumpWidget(_versionsHost(player));
      await tester.tap(find.text('open-versions'));
      // 等弹窗滑入动画结束（列表请求仍挂在 gate 上）。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();

      List<Map<String, Object?>> listQueries() => client
          .queriesFor('/audio/related')
          .where((q) => q['show_detail'] == false)
          .toList();
      expect(listQueries().length, 1);

      await tester.tap(find.byKey(const ValueKey('song-versions-sort-hot')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('song-versions-sort-hot')));
      await tester.pump();
      expect(listQueries().length, 1);

      client.audioRelatedListGate = null;
      gate.complete({
          'total': 2,
          'info': [
            _version(
              name: '版本X',
              hash: 'HX',
              albumAudioId: '9101',
              author: '歌手A',
            ),
          ],
        });
      await tester.pumpAndSettle();
      expect(find.text('版本X'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('song-versions-sort-hot')));
      await tester.pumpAndSettle();
      expect(listQueries().length, 2);
      expect(listQueries().last['sort'], 'hot');
    });

    testWidgets('列表失败展示错误态，点击重试后恢复', (tester) async {
      var listCalls = 0;
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 1}
        ..audioRelatedList = (query) {
          listCalls++;
          if (listCalls == 1) return _failureEnvelope;
          return {
              'total': 1,
              'info': [
                _version(
                  name: '重试后的版本',
                  hash: 'H_RETRY',
                  albumAudioId: '9201',
                  author: '歌手A',
                ),
              ],
            };
        };
      final player = _playerFor(client);
      await tester.pumpWidget(_versionsHost(player));
      await tester.tap(find.text('open-versions'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('更多版本暂时无法获取'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(listCalls, 2);
      expect(find.text('重试后的版本'), findsOneWidget);
    });

    testWidgets('空列表展示空态', (tester) async {
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 0};
      final player = _playerFor(client);
      await tester.pumpWidget(_versionsHost(player));
      await tester.tap(find.text('open-versions'));
      await tester.pumpAndSettle();
      expect(find.text('暂无更多版本'), findsOneWidget);
      expect(find.text('换一个筛选条件试试'), findsNothing);
    });

    testWidgets('大字号下筛选行自适应高度不溢出且可正常切换', (tester) async {
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 1}
        ..audioRelatedList = (query) {
          return {
              'total': 1,
              'info': [
                _version(
                  name: '大字号版本',
                  hash: 'H_BIG',
                  albumAudioId: '9151',
                  author: '歌手A',
                ),
              ],
            };
        };
      final player = _playerFor(client);
      await tester.pumpWidget(_versionsHost(player, textScale: 2.0));
      await tester.tap(find.text('open-versions'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('song-versions-type-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('song-versions-type-2')), findsOneWidget);
      expect(find.text('大字号版本'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('song-versions-type-2')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        client
            .queriesFor('/audio/related')
            .where((q) => q['show_detail'] == false)
            .last['type'],
        2,
      );
    });

    testWidgets('分页加载更多与双击防抖', (tester) async {
      _useTallViewport(tester, size: const Size(900, 2000));
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 21}
        ..audioRelatedList = (query) {
          if (query['page'] == 2) {
            return {
                'total': 21,
                'info': [
                  _version(
                    name: '版本20',
                    hash: 'H20',
                    albumAudioId: '9220',
                    author: '歌手A',
                  ),
                ],
              };
          }
          return {
              'total': 21,
              'info': [
                for (var i = 0; i < 20; i++)
                  _version(
                    name: '版本$i',
                    hash: 'H$i',
                    albumAudioId: '${9100 + i}',
                    author: '歌手A',
                  ),
              ],
            };
        };
      final player = _playerFor(client);
      await tester.pumpWidget(_versionsHost(player));
      await tester.tap(find.text('open-versions'));
      await tester.pumpAndSettle();

      final loadMore = find.byKey(const ValueKey('song-versions-load-more'));
      expect(loadMore, findsOneWidget);
      final gate = Completer<Map<String, dynamic>>();
      client.audioRelatedListGate = gate;
      await tester.tap(loadMore);
      await tester.tap(loadMore, warnIfMissed: false);
      await tester.pump();

      List<Map<String, Object?>> listQueries() => client
          .queriesFor('/audio/related')
          .where((q) => q['show_detail'] == false)
          .toList();
      expect(
        listQueries().where((q) => q['page'] == 2).length,
        1,
      );

      client.audioRelatedListGate = null;
      gate.complete({
          'total': 21,
          'info': [
            _version(
              name: '版本20',
              hash: 'H20',
              albumAudioId: '9220',
              author: '歌手A',
            ),
          ],
        });
      await tester.pumpAndSettle();
      expect(find.text('版本20'), findsOneWidget);
      expect(find.text('没有更多了'), findsOneWidget);
      expect(listQueries().where((q) => q['page'] == 2).length, 1);
    });
  });

  group('详情页更多版本入口防抖', () {
    testWidgets('快速双击更多版本入口只弹出一个面板', (tester) async {
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 2}
        ..audioRelatedList = (query) => {
            'total': 2,
            'info': [
              _version(
                name: '面板版本A',
                hash: 'HA',
                albumAudioId: '9301',
                author: '歌手A',
              ),
            ],
          };
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      final entry = find.byKey(const ValueKey('song-versions-entry'));
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.tap(entry, warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('更多版本'), findsOneWidget);
      expect(find.text('面板版本A'), findsOneWidget);
      expect(
        client
            .queriesFor('/audio/related')
            .where((q) => q['show_detail'] == false)
            .length,
        1,
      );
    });
  });

  group('SongRankingSection 成绩单', () {
    testWidgets('展开加载明细、分页加载更多与双击防抖', (tester) async {
      final client = _ExtrasClient()
        ..ranking = const {
            'total': 3,
            'info': [
              {
                'rank_name': '酷狗飙升榜',
                'rank': 5,
                'rank_date': '2026-12-20',
              },
            ],
          }
        ..rankingFilter = (query) {
          if (query['page'] == 2) {
            return {
                'total': 3,
                'info': [
                  {
                    'rank_name': '酷狗TOP500',
                    'rank': 9,
                    'rank_date': '2026-12-18',
                  },
                ],
              };
          }
          return const {
              'total': 3,
              'info': [
                {
                  'rank_name': '酷狗飙升榜',
                  'rank': 5,
                  'rank_date': '2026-12-20',
                },
                {
                  'rank_name': '酷狗新歌榜',
                  'rank': 1,
                  'rank_date': '2026-12-19',
                },
              ],
            };
        };
      final player = _playerFor(client);
      await tester.pumpWidget(_rankingHost(player));
      await tester.pumpAndSettle();

      expect(find.text('歌曲成绩单'), findsOneWidget);
      expect(find.text('共 3 条上榜记录'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('song-ranking-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('酷狗新歌榜'), findsOneWidget);
      expect(find.text('酷狗飙升榜'), findsOneWidget);
      expect(find.byIcon(Icons.emoji_events_rounded), findsNWidgets(2));
      expect(client.queriesFor('/song/ranking/filter').length, 1);

      final loadMore = find.byKey(const ValueKey('song-ranking-load-more'));
      expect(loadMore, findsOneWidget);
      final gate = Completer<Map<String, dynamic>>();
      client.rankingFilterGate = gate;
      await tester.tap(loadMore);
      await tester.tap(loadMore, warnIfMissed: false);
      await tester.pump();
      expect(
        client
            .queriesFor('/song/ranking/filter')
            .where((q) => q['page'] == 2)
            .length,
        1,
      );

      client.rankingFilterGate = null;
      gate.complete({
          'total': 3,
          'info': [
            {
              'rank_name': '酷狗TOP500',
              'rank': 9,
              'rank_date': '2026-12-18',
            },
          ],
        });
      await tester.pumpAndSettle();
      expect(find.text('酷狗TOP500'), findsOneWidget);
      expect(find.text('没有更多上榜记录'), findsOneWidget);
      expect(find.text('酷狗飙升榜'), findsOneWidget);
      expect(find.byIcon(Icons.emoji_events_rounded), findsNWidgets(3));
      expect(
        client
            .queriesFor('/song/ranking/filter')
            .map((q) => q['page'])
            .toList(),
        [1, 2],
      );
    });

    testWidgets('明细加载失败展示重试，点击后恢复', (tester) async {
      var calls = 0;
      final client = _ExtrasClient()
        ..ranking = const {
            'total': 1,
            'info': [
              {
                'rank_name': '酷狗飙升榜',
                'rank': 5,
                'rank_date': '2026-12-20',
              },
            ],
          }
        ..rankingFilter = (query) {
          calls++;
          if (calls == 1) return _failureEnvelope;
          return {
              'total': 1,
              'info': [
                {
                  'rank_name': '重试上榜',
                  'rank': 2,
                  'rank_date': '2026-12-01',
                },
              ],
            };
        };
      final player = _playerFor(client);
      await tester.pumpWidget(_rankingHost(player));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('song-ranking-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('上榜记录加载失败，点击重试'), findsOneWidget);

      await tester.tap(find.text('上榜记录加载失败，点击重试'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('重试上榜'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('概览失败时整块隐藏且不抛异常', (tester) async {
      final client = _ExtrasClient()..ranking = _failureEnvelope;
      final player = _playerFor(client);
      await tester.pumpWidget(_rankingHost(player));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('歌曲成绩单'), findsNothing);
    });
  });

  group('播放页歌曲信息弹层增强入口', () {
    testWidgets('歌曲信息弹层展示版本/MV/特权入口，点击版本入口打开版本面板', (tester) async {
      _useTallViewport(tester, size: const Size(900, 2000));
      final client = _ExtrasClient()
        ..audioRelatedTotal = const {'total': 2}
        ..audioRelatedList = (query) {
          return {
              'total': 2,
              'info': [
                _version(
                  name: '信息页版本',
                  hash: 'INFO_HASH',
                  albumAudioId: '9401',
                  author: '歌手A',
                ),
              ],
            };
        }
        ..kmrMv = const [
            [
              {
                'video_id': 54321,
                'mv_name': '原曲 MV',
                'singer': '歌手A',
                'duration': 200000,
              },
            ],
          ]
        ..privilege = const [
            {
              'hash': 'HASH_CURRENT',
              'privilege': 10,
              'quality': 'flac',
              'relate_goods': [
                {'quality': '128', 'privilege': 8},
              ],
            },
          ];
      final player = _playerFor(client);
      await tester.pumpWidget(_infoHost(player));
      await tester.tap(find.text('open-info'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('歌曲：原曲'), findsOneWidget);
      expect(find.textContaining('歌手：歌手A'), findsOneWidget);
      expect(find.byKey(const ValueKey('song-versions-entry')), findsOneWidget);
      expect(find.text('更多版本 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('song-mv-entry')), findsOneWidget);
      expect(find.text('VIP'), findsOneWidget);
      expect(find.text('无损'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('song-versions-entry')));
      await tester.pumpAndSettle();
      expect(find.text('更多版本'), findsOneWidget);
      expect(find.text('信息页版本'), findsOneWidget);
    });
  });

  group('真实解包链路回归（裸 List / 裸 Map → 真实 MusicApi）', () {
    testWidgets('各 Raw 接口经真实 MusicApi 归一化后解析均不为空', (tester) async {
      final client = _configureRichClient();
      final api = MusicApi(client);

      final relatedTotal = await api.audioRelated(9001, showDetail: true);
      expect(parseAudioRelatedTotal(relatedTotal), 3);
      final relatedList = await api.audioRelated(9001, showDetail: false);
      expect(parseAudioRelatedPage(relatedList)?.versions.length, 2);

      final mvRaw = await api.kmrAudioMv('9001');
      expect(mvRaw['data'], isA<List<dynamic>>());
      final mvs = parseAudioMvList(mvRaw);
      expect(mvs, isNotEmpty);
      expect(mvs.first.videoId, '12345');

      final privilegeRaw = await api.privilegeLite(
        'HASH_CURRENT',
        albumIds: '777',
      );
      expect(privilegeRaw['data'], isA<List<dynamic>>());
      final privilege = parsePrivilegeLite(privilegeRaw, hash: 'HASH_CURRENT');
      expect(privilege, isNotNull);
      expect(privilege!.tierLabel, 'VIP');
      expect(privilege.qualityLabels, contains('无损'));

      final rankingRaw = await api.songRanking('9001');
      expect(parseSongRankingPage(rankingRaw)?.items, isNotEmpty);
      final filterRaw = await api.songRankingFilter(
        '9001',
        page: 1,
        pageSize: 10,
      );
      expect(parseSongRankingPage(filterRaw)?.items.length, 2);

      final songImagesRaw = await api.songImages(
        'HASH_CURRENT',
        albumIds: '777',
      );
      expect(songImagesRaw['data'], isA<List<dynamic>>());
      expect(parseSongImageList(songImagesRaw), isNotEmpty);

      final audioImagesRaw = await api.audioImages(
        'HASH_CURRENT',
        audioIds: '9001',
      );
      expect(audioImagesRaw['data'], isA<List<dynamic>>());
      expect(parseSongImageList(audioImagesRaw), isNotEmpty);

      final accompanyRaw = await api.audioAccompanyMatching(
        'HASH_CURRENT',
        mixId: 9001,
        fileName: '歌手A - 原曲',
      );
      final accompany = parseAccompanyMatching(accompanyRaw);
      expect(accompany, isNotNull);
      expect(accompany!.songId, 43522508);
      expect(accompany.singerName, '歌手A');

      final ktvRaw = await api.audioKtvTotal(
        songId: 43522508,
        songHash: 'HASH_CURRENT',
        singerName: '歌手A',
      );
      expect(parseAudioKtvTotal(ktvRaw), 12);

      final detailRaw = await api.videoDetail('12345');
      expect(detailRaw['data'], isA<List<dynamic>>());
      expect(parseVideoDetailHash(detailRaw), 'FHD_HASH');
      final urlRaw = await api.videoUrl('FHD_HASH');
      expect(parseVideoUrl(urlRaw), 'https://cdn.example.com/mv.mp4');
      expect(tester.takeException(), isNull);
    });

    testWidgets('裸数组/裸 Map 渠道下详情页增强区块与 MV 入口正常展示', (tester) async {
      _useTallViewport(tester);
      final client = _configureRichClient();
      final player = _playerFor(client);
      await tester.pumpWidget(_detailHost(player));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('song-versions-entry')), findsOneWidget);
      expect(find.byKey(const ValueKey('song-mv-entry')), findsOneWidget);
      expect(find.text('VIP'), findsOneWidget);
      expect(find.text('无损'), findsOneWidget);
      expect(find.text('歌曲成绩单'), findsOneWidget);
      expect(find.byKey(const ValueKey('song-image-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('song-image-1')), findsOneWidget);
      expect(find.text('K歌版 12 个'), findsOneWidget);
      expect(find.text('伴奏已匹配'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('song-mv-entry')));
      await tester.pumpAndSettle();
      expect(find.byType(MvPreviewPage), findsOneWidget);
      expect(find.text('原曲 MV'), findsOneWidget);
    });

    testWidgets('MvPreviewPage 在裸数组/裸 Map 解包链路下取链并外部打开', (tester) async {
      _useTallViewport(tester, size: const Size(900, 1400));
      final client = _configureRichClient();
      final opened = <Uri>[];
      await tester.pumpWidget(
        _mvHost(client, _mvInfo, opener: (uri) async {
          opened.add(uri);
          return true;
        }),
      );
      await tester.tap(find.byKey(const ValueKey('mv-open-external')));
      await tester.pumpAndSettle();

      expect(client.queriesFor('/video/detail').single['id'], '12345');
      expect(client.queriesFor('/video/url').single['hash'], 'FHD_HASH');
      expect(opened.map((u) => u.toString()).toList(), [
        'https://cdn.example.com/mv.mp4',
      ]);
      expect(find.byKey(const ValueKey('mv-error')), findsNothing);
    });
  });

}
