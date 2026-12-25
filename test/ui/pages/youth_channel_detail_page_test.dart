import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/models/youth_extras.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/youth_channel_detail_page.dart';
import 'package:shiyin_music/ui/widgets/toast.dart';

class _FakeAuth extends Fake implements AuthController {
  _FakeAuth({bool loggedIn = true, String? userId = 'u1', int revision = 0})
    : _loggedIn = loggedIn,
      _userId = userId,
      _revision = revision;

  bool _loggedIn;
  String? _userId;
  int _revision;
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

class _FakeLoginPage extends StatelessWidget {
  const _FakeLoginPage({required this.auth});

  final _FakeAuth auth;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('模拟登录页')),
      body: Center(
        child: FilledButton(
          onPressed: () {
            auth.update(loggedIn: true, userId: 'u1', revision: 1);
            Navigator.of(context).pop(true);
          },
          child: const Text('模拟登录成功'),
        ),
      ),
    );
  }
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  final List<Song> played = <Song>[];
  final List<List<Song>?> queues = <List<Song>?>[];

  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;

  @override
  DownloadController? get downloadController => null;

  @override
  Future<void> togglePlay() async {}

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

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeYouthApi extends Fake implements MusicApi {
  final List<String> detailCalls = <String>[];
  final List<Map<String, Object?>> songsCalls = <Map<String, Object?>>[];
  final List<String> similarCalls = <String>[];
  final List<String> amwayCalls = <String>[];
  final List<Map<String, Object?>> subCalls = <Map<String, Object?>>[];
  final List<int> listenCalls = <int>[];
  final List<Map<String, String>> songDetailCalls = <Map<String, String>>[];

  Future<Map<String, dynamic>> Function(String id)? detailHandler;
  Future<Map<String, dynamic>> Function(String gid, int page, int pageSize)?
  songsHandler;
  Future<Map<String, dynamic>> Function(String channelId)? similarHandler;
  Future<Map<String, dynamic>> Function(String gid)? amwayHandler;
  Future<Map<String, dynamic>> Function(String id, int t)? subHandler;
  Future<Map<String, dynamic>> Function(int mixSongId)? listenHandler;
  Future<Map<String, dynamic>> Function(String gid, String fileid)?
  songDetailHandler;

  @override
  Future<Map<String, dynamic>> youthChannelDetail(String globalCollectionIds) {
    detailCalls.add(globalCollectionIds);
    return detailHandler?.call(globalCollectionIds) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSongs(
    String globalCollectionId, {
    int page = 1,
    int pageSize = 30,
  }) {
    songsCalls.add(<String, Object?>{
      'id': globalCollectionId,
      'page': page,
      'pageSize': pageSize,
    });
    return songsHandler?.call(globalCollectionId, page, pageSize) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSimilar(String channelId) {
    similarCalls.add(channelId);
    return similarHandler?.call(channelId) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelAmway(String globalCollectionId) {
    amwayCalls.add(globalCollectionId);
    return amwayHandler?.call(globalCollectionId) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSub(
    String globalCollectionId, {
    int t = 1,
  }) {
    subCalls.add(<String, Object?>{'id': globalCollectionId, 't': t});
    return subHandler?.call(globalCollectionId, t) ??
        Future.value(<String, dynamic>{
          'status': 1,
          'errcode': 0,
          'data': <String, dynamic>{},
        });
  }

  @override
  Future<Map<String, dynamic>> youthListenSong({int mixSongId = 666075191}) {
    listenCalls.add(mixSongId);
    return listenHandler?.call(mixSongId) ??
        Future.value(<String, dynamic>{'status': 1, 'errcode': 0});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSongDetail(
    String globalCollectionId,
    String fileid,
  ) {
    songDetailCalls.add(<String, String>{
      'gid': globalCollectionId,
      'fileid': fileid,
    });
    return songDetailHandler?.call(globalCollectionId, fileid) ??
        Future.value(<String, dynamic>{});
  }
}

const YouthChannel _channel = YouthChannel(
  globalCollectionId: 'g1',
  channelId: 'c1',
  title: '深夜电台',
  description: '治愈系音乐故事合集',
  creator: '小酷',
  songCount: 3,
);

Map<String, dynamic> _channelJson(
  String id, {
  String? title,
  String? channelId,
  Object? isSub,
  String? desc,
}) {
  return <String, dynamic>{
    'global_collection_id': id,
    'channel_id': ?channelId,
    'name': title ?? '频道$id',
    'description': ?desc,
    'is_sub': ?isSub,
  };
}

Map<String, dynamic> _songJson(
  String title, {
  required String hash,
  int? mixsongid,
  String? fileid,
  String singer = '歌手',
}) {
  return <String, dynamic>{
    'hash': hash,
    'songname': title,
    'singername': singer,
    'mixsongid': ?mixsongid,
    'fileid': ?fileid,
  };
}

Map<String, dynamic> _songsPage(
  List<Map<String, dynamic>> songs, {
  int? total,
}) {
  return <String, dynamic>{
    'status': 1,
    'errcode': 0,
    'data': <String, dynamic>{
      'songs': songs,
      'total': ?total,
    },
  };
}

ThemeData _darkTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF5B8DEF),
    brightness: Brightness.dark,
  ),
);

Widget _wrap(
  Widget home, {
  ThemeData? theme,
  double textScale = 1.0,
}) {
  return MaterialApp(
    navigatorKey: Toast.navigatorKey,
    theme:
        theme ??
        ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF5B8DEF)),
        ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: home,
  );
}

Future<void> _flushToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

Finder _detailSubscribeButton(Type type) => find.descendant(
  of: find.byKey(const ValueKey('youth_subscribe_detail')),
  matching: find.byType(type),
);

void main() {
  group('初始加载与播放', () {
    testWidgets('详情补全订阅态、安利、相似频道、歌曲列表，点播并上报收听，歌曲详情弹层', (
      tester,
    ) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth();
      final player = _FakePlayer();
      api.detailHandler = (id) async => <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': _channelJson('g1', title: '深夜电台（更新）', channelId: 'c1', isSub: 1),
      };
      api.songsHandler = (gid, page, pageSize) async => _songsPage([
        _songJson('夜曲', hash: 'h1', mixsongid: 9001, fileid: 'f1'),
        _songJson('晴天', hash: 'h2', mixsongid: 9002, fileid: 'f2'),
      ]);
      api.amwayHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'content': '编辑精选安利文案'},
      };
      api.similarHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'list': [_channelJson('g2', title: '相似频道A', channelId: 'c2')],
        },
      };
      api.songDetailHandler = (gid, fileid) async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'fileid': fileid,
          'hash': 'h1',
          'songname': '夜曲',
          'singername': '周杰伦',
          'album_name': '十一月的萧邦',
          'timelen': 225000,
          'description': '歌曲背后的故事',
        },
      };

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: auth,
            player: player,
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.detailCalls, ['g1']);
      expect(api.songsCalls.single, <String, Object?>{
        'id': 'g1',
        'page': 1,
        'pageSize': 20,
      });
      expect(api.amwayCalls, ['g1']);
      expect(api.similarCalls, ['c1']);
      expect(find.text('深夜电台（更新）'), findsWidgets);
      expect(find.text('编辑精选安利文案'), findsOneWidget);
      expect(find.text('相似频道A'), findsOneWidget);
      expect(find.text('夜曲'), findsOneWidget);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('没有更多歌曲了'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_song_h:h1')));
      await tester.pumpAndSettle();
      expect(player.played.single.title, '夜曲');
      expect(
        player.queues.single?.map((song) => song.title).toList(),
        ['夜曲', '晴天'],
      );
      expect(api.listenCalls, [9001]);

      await tester.tap(find.byTooltip('歌曲详情').first);
      await tester.pumpAndSettle();
      expect(api.songDetailCalls.single, <String, String>{
        'gid': 'g1',
        'fileid': 'f1',
      });
      expect(find.text('音乐故事'), findsOneWidget);
      expect(find.text('歌曲背后的故事'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('歌曲背后的故事'), findsNothing);
    });

    testWidgets('播放上报失败静默不影响播放，也不弹出错误提示', (tester) async {
      final api = _FakeYouthApi();
      final player = _FakePlayer();
      api.songsHandler = (gid, page, pageSize) async => _songsPage([
        _songJson('夜曲', hash: 'h1', mixsongid: 9001, fileid: 'f1'),
      ]);
      api.listenHandler = (mix) async => throw Exception('network down');

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: player,
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youth_song_h:h1')));
      await tester.pumpAndSettle();

      expect(player.played, hasLength(1));
      expect(player.played.single.title, '夜曲');
      expect(api.listenCalls, [9001]);
      expect(tester.takeException(), isNull);
      expect(find.text('服务暂时不可用，请稍后重试'), findsNothing);
    });

    testWidgets('未登录播放不上报收听；无 mixsongid 的歌曲也不上报', (tester) async {
      final api = _FakeYouthApi();
      final player = _FakePlayer();
      api.songsHandler = (gid, page, pageSize) async => _songsPage([
        _songJson('夜曲', hash: 'h1', mixsongid: 9001, fileid: 'f1'),
        _songJson('无编号歌曲', hash: 'h2'),
      ]);

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(loggedIn: false),
            player: player,
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youth_song_h:h1')));
      await tester.pumpAndSettle();
      expect(player.played, hasLength(1));
      expect(api.listenCalls, isEmpty);

      // 已登录但歌曲无 mixsongid：不调用上报；无 fileid 不显示详情按钮。
      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            key: const ValueKey('page_logged_in'),
            api: api,
            auth: _FakeAuth(),
            player: player,
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('歌曲详情'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('youth_song_h:h2')));
      await tester.pumpAndSettle();
      expect(player.played, hasLength(2));
      expect(api.listenCalls, isEmpty);
    });
  });

  group('歌曲分页与失败重试', () {
    testWidgets('分页加载更多追加下一页并显示没有更多', (tester) async {
      final api = _FakeYouthApi();
      api.songsHandler = (gid, page, pageSize) async {
        if (page == 1) {
          return _songsPage([
            _songJson('歌曲A', hash: 'hA'),
            _songJson('歌曲B', hash: 'hB'),
          ], total: 3);
        }
        return _songsPage([_songJson('歌曲C', hash: 'hC')], total: 3);
      };

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
            pageSize: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('歌曲A'), findsOneWidget);
      expect(find.text('歌曲C'), findsNothing);
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_load_more_button')));
      await tester.pumpAndSettle();
      expect(api.songsCalls, <Map<String, Object?>>[
        <String, Object?>{'id': 'g1', 'page': 1, 'pageSize': 2},
        <String, Object?>{'id': 'g1', 'page': 2, 'pageSize': 2},
      ]);
      expect(find.text('歌曲A'), findsOneWidget);
      expect(find.text('歌曲B'), findsOneWidget);
      expect(find.text('歌曲C'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing);
      expect(find.text('没有更多歌曲了'), findsOneWidget);
    });

    testWidgets('加载更多失败展示重试，重试成功后追加', (tester) async {
      final api = _FakeYouthApi();
      var page2Attempts = 0;
      api.songsHandler = (gid, page, pageSize) async {
        if (page == 1) {
          return _songsPage([
            _songJson('歌曲A', hash: 'hA'),
            _songJson('歌曲B', hash: 'hB'),
          ], total: 3);
        }
        page2Attempts++;
        if (page2Attempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 500,
            'error': '分页失败',
            'data': <String, dynamic>{},
          };
        }
        return _songsPage([_songJson('歌曲C', hash: 'hC')], total: 3);
      };

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
            pageSize: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youth_load_more_button')));
      await tester.pumpAndSettle();
      expect(find.text('加载更多失败'), findsOneWidget);
      expect(find.text('歌曲C'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('youth_load_more_retry')));
      await tester.pumpAndSettle();
      expect(find.text('歌曲C'), findsOneWidget);
      expect(find.text('加载更多失败'), findsNothing);
      expect(page2Attempts, 2);
    });

    testWidgets('首屏失败信封显示错误与重试（不当作空数据），重试成功展示歌曲', (tester) async {
      final api = _FakeYouthApi();
      var attempts = 0;
      api.songsHandler = (gid, page, pageSize) async {
        attempts++;
        if (attempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 1001,
            'error': '上游校验失败',
            'data': <String, dynamic>{},
          };
        }
        return _songsPage([_songJson('重试成功歌曲', hash: 'hOk')]);
      };

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('歌曲加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('频道里还没有歌曲'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('歌曲加载失败'), findsNothing);
      expect(find.text('重试成功歌曲'), findsOneWidget);
      expect(attempts, 2);
    });

    testWidgets('空歌曲显示空态', (tester) async {
      final api = _FakeYouthApi();
      api.songsHandler = (gid, page, pageSize) async =>
          _songsPage(<Map<String, dynamic>>[]);

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('频道里还没有歌曲'), findsOneWidget);
      expect(find.text('没有更多歌曲了'), findsNothing);
    });
  });

  group('订阅 / 取消订阅', () {
    testWidgets('订阅与取消订阅成功后本地刷新按钮状态并提示', (tester) async {
      final api = _FakeYouthApi();
      api.detailHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': _channelJson('g1', title: '深夜电台', isSub: 1),
      };
      api.songsHandler = (gid, page, pageSize) async =>
          _songsPage([_songJson('夜曲', hash: 'h1')]);

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已订阅'), findsOneWidget);

      await tester.tap(_detailSubscribeButton(OutlinedButton));
      await tester.pumpAndSettle();
      expect(api.subCalls, <Map<String, Object?>>[
        <String, Object?>{'id': 'g1', 't': 0},
      ]);
      expect(find.text('订阅'), findsOneWidget);
      expect(find.text('已取消订阅'), findsOneWidget);
      await _flushToast(tester);

      await tester.tap(_detailSubscribeButton(FilledButton));
      await tester.pumpAndSettle();
      expect(api.subCalls.last, <String, Object?>{'id': 'g1', 't': 1});
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('已订阅频道'), findsOneWidget);
      await _flushToast(tester);
    });

    testWidgets('订阅失败提示错误并保持原状态', (tester) async {
      final api = _FakeYouthApi();
      api.detailHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': _channelJson('g1', title: '深夜电台', isSub: 1),
      };
      api.songsHandler = (gid, page, pageSize) async => _songsPage([
        _songJson('夜曲', hash: 'h1'),
      ]);
      api.subHandler = (id, t) async =>
          throw ApiException('取消订阅频道失败：上游异常');

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已订阅'), findsOneWidget);

      await tester.tap(_detailSubscribeButton(OutlinedButton));
      await tester.pumpAndSettle();
      expect(api.subCalls, hasLength(1));
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('订阅'), findsNothing);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      await _flushToast(tester);
    });

    testWidgets('忙碌态禁用按钮防重复点击', (tester) async {
      final api = _FakeYouthApi();
      final completer = Completer<Map<String, dynamic>>();
      api.songsHandler = (gid, page, pageSize) async => _songsPage([
        _songJson('夜曲', hash: 'h1'),
      ]);
      api.subHandler = (id, t) => completer.future;

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(_detailSubscribeButton(FilledButton));
      await tester.pump();
      expect(api.subCalls, hasLength(1));
      final busyButton = tester.widget<FilledButton>(
        _detailSubscribeButton(FilledButton),
      );
      expect(busyButton.onPressed, isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('youth_subscribe_detail')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      await tester.tap(
        _detailSubscribeButton(FilledButton),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(api.subCalls, hasLength(1));

      completer.complete(<String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{},
      });
      await tester.pumpAndSettle();
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('已订阅频道'), findsOneWidget);
      await _flushToast(tester);
    });

    testWidgets('未登录点击订阅提示并打开登录页，登录成功后重载详情与歌曲', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(loggedIn: false);
      api.detailHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': _channelJson(
          'g1',
          title: '深夜电台',
          isSub: api.detailCalls.length == 1 ? 0 : 1,
        ),
      };
      api.songsHandler = (gid, page, pageSize) async => _songsPage([
        _songJson('夜曲', hash: 'h1'),
      ]);

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: auth,
            player: _FakePlayer(),
            channel: _channel,
            loginPageBuilder: (context) => _FakeLoginPage(auth: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('登录后可订阅频道并同步订阅状态'), findsOneWidget);
      expect(find.text('订阅'), findsOneWidget);
      expect(api.detailCalls, hasLength(1));
      expect(api.songsCalls, hasLength(1));

      await tester.tap(_detailSubscribeButton(FilledButton));
      await tester.pumpAndSettle();
      expect(api.subCalls, isEmpty);
      expect(find.text('模拟登录页'), findsOneWidget);
      expect(find.text('请先登录后订阅频道'), findsOneWidget);

      await tester.tap(find.text('模拟登录成功'));
      await tester.pumpAndSettle();
      expect(find.text('模拟登录页'), findsNothing);
      expect(api.detailCalls, hasLength(2));
      expect(api.songsCalls, hasLength(2));
      expect(find.text('已订阅'), findsOneWidget);
      expect(api.subCalls, isEmpty);
      await _flushToast(tester);
    });

    testWidgets('切号后重载详情与歌曲并丢弃旧响应', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(userId: 'u1', revision: 0);
      final oldSongs = Completer<Map<String, dynamic>>();
      final newSongs = Completer<Map<String, dynamic>>();
      var songCalls = 0;
      api.songsHandler = (gid, page, pageSize) {
        songCalls++;
        return songCalls == 1 ? oldSongs.future : newSongs.future;
      };
      api.detailHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': _channelJson('g1', title: '深夜电台', isSub: 0),
      };

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: auth,
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pump();
      expect(api.songsCalls, hasLength(1));
      expect(api.detailCalls, hasLength(1));

      auth.update(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pump();
      expect(api.songsCalls, hasLength(2));
      expect(api.detailCalls, hasLength(2));

      oldSongs.complete(_songsPage([_songJson('旧账号歌曲', hash: 'hOld')]));
      await tester.pump();
      await tester.pump();
      expect(find.text('旧账号歌曲'), findsNothing);

      newSongs.complete(_songsPage([_songJson('新账号歌曲', hash: 'hNew')]));
      await tester.pumpAndSettle();
      expect(find.text('新账号歌曲'), findsOneWidget);
      expect(find.text('旧账号歌曲'), findsNothing);
    });

    testWidgets('切号后清空旧账号订阅态：详情失败时不显示旧账号的「已订阅」', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(userId: 'u1', revision: 0);
      var detailCalls = 0;
      api.detailHandler = (id) async {
        detailCalls++;
        if (detailCalls == 1) {
          return <String, dynamic>{
            'status': 1,
            'data': _channelJson('g1', title: '深夜电台', isSub: 1),
          };
        }
        return <String, dynamic>{
          'status': 0,
          'err_code': 20010,
          'error': '上游风控',
          'data': <String, dynamic>{},
        };
      };
      api.songsHandler = (gid, page, pageSize) async =>
          _songsPage(<Map<String, dynamic>>[]);

      const entry = YouthChannel(
        globalCollectionId: 'g1',
        channelId: 'c1',
        title: '深夜电台',
        subscribed: true,
      );

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: auth,
            player: _FakePlayer(),
            channel: entry,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已订阅'), findsOneWidget);

      // 切号后详情请求失败：订阅态必须清空为未知，不能沿用旧账号的「已订阅」。
      auth.update(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pumpAndSettle();
      expect(detailCalls, 2);
      expect(find.text('已订阅'), findsNothing);
      expect(find.text('订阅'), findsOneWidget);
      expect(find.text('订阅频道，随时收听频道里的音乐故事'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('安利与相似频道', () {
    testWidgets('安利与相似频道失败后重试成功；点击相似频道进入新详情页', (tester) async {
      final api = _FakeYouthApi();
      var similarAttempts = 0;
      var amwayAttempts = 0;
      api.songsHandler = (gid, page, pageSize) async =>
          _songsPage(<Map<String, dynamic>>[]);
      api.amwayHandler = (gid) async {
        amwayAttempts++;
        if (amwayAttempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 500,
            'data': <String, dynamic>{},
          };
        }
        return <String, dynamic>{
          'status': 1,
          'data': <String, dynamic>{'content': '安利重试成功文案'},
        };
      };
      api.similarHandler = (channelId) async {
        similarAttempts++;
        if (similarAttempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 500,
            'data': <String, dynamic>{},
          };
        }
        return <String, dynamic>{
          'status': 1,
          'data': <String, dynamic>{
            'list': [_channelJson('g2', title: '相似频道B', channelId: 'c2')],
          },
        };
      };
      api.detailHandler = (id) async => <String, dynamic>{
        'status': 1,
        'data': _channelJson(id, title: id == 'g2' ? '相似频道B' : '深夜电台'),
      };

      await tester.pumpWidget(
        _wrap(
          YouthChannelDetailPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            channel: _channel,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('安利内容加载失败'), findsOneWidget);
      expect(find.textContaining('相似频道加载失败'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_amway_retry')));
      await tester.pumpAndSettle();
      expect(find.text('安利重试成功文案'), findsOneWidget);
      expect(find.textContaining('安利内容加载失败'), findsNothing);

      await tester.ensureVisible(
        find.byKey(const ValueKey('youth_similar_retry')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('youth_similar_retry')));
      await tester.pumpAndSettle();
      expect(find.text('相似频道B'), findsOneWidget);
      expect(amwayAttempts, 2);
      expect(similarAttempts, 2);

      await tester.ensureVisible(find.text('相似频道B'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('相似频道B'));
      await tester.pumpAndSettle();
      expect(api.detailCalls, contains('g2'));
      expect(
        api.songsCalls.any((call) => call['id'] == 'g2'),
        isTrue,
      );
      expect(find.text('相似频道B'), findsWidgets);
    });
  });

  testWidgets('深色主题 + 大字号窄屏滚动不溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeYouthApi();
    api.detailHandler = (id) async => <String, dynamic>{
      'status': 1,
      'data': _channelJson(
        'g1',
        title: '一个名字很长很长的青春概念版频道标题用于测试大字号布局',
        isSub: 1,
        desc: '这是一段很长的频道描述文案，用来验证大字号和深色主题下不会出现布局溢出。',
      ),
    };
    api.songsHandler = (gid, page, pageSize) async => _songsPage([
      _songJson('一首名字非常非常长的歌曲标题用于验证行内省略', hash: 'h1', mixsongid: 1, fileid: 'f1', singer: '很长的歌手名字组合'),
      _songJson('第二首歌', hash: 'h2', fileid: 'f2'),
    ], total: 2);
    api.amwayHandler = (gid) async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'content': '很长的频道安利文案，用来验证多行截断和大字号下的排版效果。',
        'list': [
          _channelJson('g3', title: '安利推荐频道名字也很长很长', channelId: 'c3'),
        ],
      },
    };
    api.similarHandler = (channelId) async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'list': [_channelJson('g2', title: '相似频道名字也很长很长', channelId: 'c2')],
      },
    };

    await tester.pumpWidget(
      _wrap(
        YouthChannelDetailPage(
          api: api,
          auth: _FakeAuth(),
          player: _FakePlayer(),
          channel: _channel,
        ),
        theme: _darkTheme(),
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    for (var i = 0; i < 3; i++) {
      await tester.drag(
        find.byKey(const ValueKey('youth_channel_detail_scroll')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    expect(find.text('相似频道名字也很长很长'), findsOneWidget);
  });
}
