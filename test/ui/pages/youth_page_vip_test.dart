import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/youth_page.dart';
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
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeYouthApi extends Fake implements MusicApi {
  int channelAllCalls = 0;
  int dynamicCalls = 0;
  int dynamicRecentCalls = 0;
  int userSongsCalls = 0;
  int unionVipCalls = 0;
  int vipCalls = 0;

  Future<Map<String, dynamic>> Function(int page, int pageSize)?
  channelAllHandler;
  Future<Map<String, dynamic>> Function()? dynamicHandler;
  Future<Map<String, dynamic>> Function()? dynamicRecentHandler;
  Future<Map<String, dynamic>> Function(
    String? userId,
    int page,
    int pageSize,
    int listType,
  )?
  userSongsHandler;
  Future<Map<String, dynamic>> Function()? unionVipHandler;
  Future<Map<String, dynamic>> Function()? vipHandler;

  @override
  Future<Map<String, dynamic>> youthChannelAll({
    int page = 1,
    int pageSize = 30,
  }) {
    channelAllCalls++;
    return channelAllHandler?.call(page, pageSize) ??
        Future.value(<String, dynamic>{
          'status': 1,
          'errcode': 0,
          'data': <String, dynamic>{'list': <dynamic>[], 'total': 0},
        });
  }

  @override
  Future<Map<String, dynamic>> youthChannelSub(
    String globalCollectionId, {
    int t = 1,
  }) async {
    return <String, dynamic>{'status': 1, 'errcode': 0};
  }

  @override
  Future<Map<String, dynamic>> youthChannelDetail(String globalCollectionIds) async =>
      <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> youthChannelSongs(
    String globalCollectionId, {
    int page = 1,
    int pageSize = 30,
  }) async => <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> youthChannelSimilar(String channelId) async =>
      <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> youthChannelAmway(String globalCollectionId) async =>
      <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> youthChannelSongDetail(
    String globalCollectionId,
    String fileid,
  ) async => <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> youthListenSong({int mixSongId = 666075191}) async =>
      <String, dynamic>{'status': 1, 'errcode': 0};

  @override
  Future<Map<String, dynamic>> youthDynamic() {
    dynamicCalls++;
    return dynamicHandler?.call() ?? Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthDynamicRecent() {
    dynamicRecentCalls++;
    return dynamicRecentHandler?.call() ?? Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthUserSongs({
    String? userId,
    int page = 1,
    int pageSize = 30,
    int listType = 0,
  }) {
    userSongsCalls++;
    return userSongsHandler?.call(userId, page, pageSize, listType) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthUnionVip() {
    unionVipCalls++;
    return unionVipHandler?.call() ?? Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthVip() {
    vipCalls++;
    return vipHandler?.call() ??
        Future.value(<String, dynamic>{'status': 1, 'errcode': 0});
  }
}

ThemeData _darkTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF5B8DEF),
    brightness: Brightness.dark,
  ),
);

Widget _wrap(Widget home, {ThemeData? theme, double textScale = 1.0}) {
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

Future<void> _tapTab(WidgetTester tester, String tabKey) async {
  final finder = find.byKey(ValueKey(tabKey));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _reportButton() => find.byKey(const ValueKey('youth_vip_report_button'));

void main() {
  group('会员 Tab', () {
    testWidgets('联合会员加载成功展示状态/类型/到期/键值；未登录上报按钮禁用并提供登录入口', (
      tester,
    ) async {
      final api = _FakeYouthApi();
      api.unionVipHandler = () async => <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{
          'is_vip': 1,
          'vip_type': 'SVIP',
          'expire_time': 1735689600,
          'remaining_days': 12,
        },
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(loggedIn: false),
            player: _FakePlayer(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_vip');

      expect(api.unionVipCalls, 1);
      expect(find.text('联合会员'), findsOneWidget);
      expect(find.text('联合会员生效中'), findsOneWidget);
      expect(find.text('会员类型：SVIP'), findsOneWidget);
      expect(find.text('剩余天数'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);
      expect(find.textContaining('到期时间：'), findsOneWidget);
      expect(find.text('登录后可上报会员广告播放'), findsOneWidget);
      expect(find.byKey(const ValueKey('youth_vip_go_login')), findsOneWidget);

      final button = tester.widget<FilledButton>(_reportButton());
      expect(button.onPressed, isNull);
      await tester.tap(_reportButton(), warnIfMissed: false);
      await tester.pump();
      expect(api.vipCalls, 0);
    });

    testWidgets('联合会员失败信封显示错误并可重试，重试后空数据展示空态', (tester) async {
      final api = _FakeYouthApi();
      var attempts = 0;
      api.unionVipHandler = () async {
        attempts++;
        if (attempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 10000,
            'error': '系统繁忙',
            'data': <String, dynamic>{},
          };
        }
        return <String, dynamic>{'status': 1, 'data': <String, dynamic>{}};
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_vip');

      expect(find.textContaining('联合会员状态加载失败'), findsOneWidget);
      expect(find.text('暂无联合会员信息'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('youth_vip_retry')));
      await tester.pumpAndSettle();
      expect(find.textContaining('联合会员状态加载失败'), findsNothing);
      expect(find.text('暂无联合会员信息'), findsOneWidget);
      expect(api.unionVipCalls, 2);
    });

    testWidgets('登录后上报会员广告播放成功：提示并刷新联合会员状态', (tester) async {
      final api = _FakeYouthApi();
      api.unionVipHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'is_vip': 1, 'vip_type': '概念版SVIP'},
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_vip');
      expect(api.unionVipCalls, 1);
      expect(find.text('登录后可上报会员广告播放'), findsNothing);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNotNull);

      await tester.tap(_reportButton());
      await tester.pumpAndSettle();
      expect(api.vipCalls, 1);
      expect(api.unionVipCalls, 2);
      expect(find.text('已上报会员广告播放'), findsOneWidget);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNotNull);
      await _flushToast(tester);
    });

    testWidgets('上报失败提示错误并恢复按钮，不刷新联合会员状态', (tester) async {
      final api = _FakeYouthApi();
      api.unionVipHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'is_vip': 1, 'vip_type': '概念版SVIP'},
      };
      api.vipHandler = () async =>
          throw ApiException('上报会员广告播放失败：上游异常');

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_vip');
      expect(api.unionVipCalls, 1);

      await tester.tap(_reportButton());
      await tester.pumpAndSettle();
      expect(api.vipCalls, 1);
      expect(api.unionVipCalls, 1);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNotNull);
      await _flushToast(tester);
    });

    testWidgets('上报忙碌态禁用按钮防重复点击', (tester) async {
      final api = _FakeYouthApi();
      final completer = Completer<Map<String, dynamic>>();
      api.unionVipHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'is_vip': 1, 'vip_type': '概念版SVIP'},
      };
      api.vipHandler = () => completer.future;

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_vip');

      await tester.tap(_reportButton());
      await tester.pump();
      expect(api.vipCalls, 1);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNull);
      expect(
        find.descendant(
          of: _reportButton(),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      await tester.tap(_reportButton(), warnIfMissed: false);
      await tester.pump();
      expect(api.vipCalls, 1);

      completer.complete(<String, dynamic>{'status': 1, 'errcode': 0});
      await tester.pumpAndSettle();
      expect(api.unionVipCalls, 2);
      expect(find.text('已上报会员广告播放'), findsOneWidget);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNotNull);
      await _flushToast(tester);
    });

    testWidgets('未登录点击去登录打开登录页，登录成功后重载联合会员状态并启用上报', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(loggedIn: false);
      api.unionVipHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'is_vip': auth.isLoggedIn ? 1 : 0,
          'vip_type': '概念版SVIP',
        },
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: auth,
            player: _FakePlayer(),
            loginPageBuilder: (context) => _FakeLoginPage(auth: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_vip');
      expect(api.unionVipCalls, 1);
      expect(find.text('暂未开通联合会员'), findsOneWidget);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('youth_vip_go_login')));
      await tester.pumpAndSettle();
      expect(find.text('模拟登录页'), findsOneWidget);
      await tester.tap(find.text('模拟登录成功'));
      await tester.pumpAndSettle();

      expect(find.text('模拟登录页'), findsNothing);
      expect(api.unionVipCalls, 2);
      expect(find.text('联合会员生效中'), findsOneWidget);
      expect(find.text('登录后可上报会员广告播放'), findsNothing);
      expect(tester.widget<FilledButton>(_reportButton()).onPressed, isNotNull);
    });

    testWidgets('切号后重载联合会员状态并丢弃旧响应', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(userId: 'u1', revision: 0);
      final oldResponse = Completer<Map<String, dynamic>>();
      final newResponse = Completer<Map<String, dynamic>>();
      var calls = 0;
      api.unionVipHandler = () {
        calls++;
        return calls == 1 ? oldResponse.future : newResponse.future;
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: auth, player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('youth_tab_vip')),
      );
      await tester.tap(find.byKey(const ValueKey('youth_tab_vip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(api.unionVipCalls, 1);

      auth.update(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pump();
      expect(api.unionVipCalls, 2);

      oldResponse.complete(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'is_vip': 1, 'vip_type': '旧账号会员'},
      });
      await tester.pump();
      await tester.pump();
      expect(find.text('旧账号会员'), findsNothing);
      expect(find.text('会员类型：旧账号会员'), findsNothing);

      newResponse.complete(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'is_vip': 0, 'vip_type': '新账号会员'},
      });
      await tester.pumpAndSettle();
      expect(find.text('暂未开通联合会员'), findsOneWidget);
      expect(find.text('会员类型：新账号会员'), findsOneWidget);
      expect(find.text('旧账号会员'), findsNothing);
    });
  });

  testWidgets('深色主题 + 大字号窄屏：频道/动态/我的歌曲/会员四个 Tab 不溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeYouthApi();
    api.channelAllHandler = (page, pageSize) async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'list': <dynamic>[
          <String, dynamic>{
            'global_collection_id': 'g1',
            'name': '一个名字非常非常长的青春概念版频道标题用于大字号测试',
            'description': '很长的频道描述文案，验证窄屏大字号下不会出现布局溢出。',
            'is_sub': 1,
            'song_count': 128,
            'nickname': '官方频道运营账号',
          },
        ],
        'total': 1,
      },
    };
    api.dynamicHandler = () async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'list': <dynamic>[
          <String, dynamic>{
            'id': 'd1',
            'title': '一个很长很长的动态标题用于验证大字号换行与省略',
            'content': '很长的动态正文内容，用来验证深色主题与大字号下的排版效果和可读性。',
            'create_time': 1700000000,
            'user': <String, dynamic>{'nickname': '昵称很长的用户'},
            'songs': <dynamic>[
              <String, dynamic>{
                'hash': 'hd1',
                'songname': '一首名字非常非常长的动态内嵌歌曲标题',
                'singername': '很长的歌手名字组合',
                'mixsongid': 5,
                'fileid': 'fd1',
              },
            ],
            'channel_id': 'c1',
            'channel_name': '动态关联频道',
          },
        ],
      },
    };
    api.dynamicRecentHandler = () async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'channels': <dynamic>[
          <String, dynamic>{
            'global_collection_id': 'c1',
            'name': '最近访问的频道名字也很长很长',
            'song_count': 8,
          },
        ],
        'users': <dynamic>[
          <String, dynamic>{
            'userid': 'u1',
            'nickname': '最近访问的用户昵称也很长很长',
            'signature': '个性签名也可能很长很长',
          },
        ],
      },
    };
    api.userSongsHandler = (userId, page, pageSize, listType) async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'songs': <dynamic>[
          <String, dynamic>{
            'hash': 'hu1',
            'songname': '一首名字非常非常长的我的青春歌曲标题',
            'singername': '很长的歌手名字组合',
            'mixsongid': 1,
            'fileid': 'fu1',
          },
        ],
        'total': 1,
      },
    };
    api.unionVipHandler = () async => <String, dynamic>{
      'status': 1,
      'data': <String, dynamic>{
        'is_vip': 1,
        'vip_type': '概念版联合会员超长名称',
        'expire_time': 1735689600,
        'remaining_days': 12,
      },
    };

    await tester.pumpWidget(
      _wrap(
        YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer()),
        theme: _darkTheme(),
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('青春概念版频道标题'), findsOneWidget);

    await _tapTab(tester, 'youth_tab_dynamics');
    expect(tester.takeException(), isNull);
    expect(find.textContaining('动态标题'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('youth_dynamics_list')),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await _tapTab(tester, 'youth_tab_user_songs');
    expect(tester.takeException(), isNull);
    expect(find.textContaining('我的青春歌曲标题'), findsOneWidget);

    await _tapTab(tester, 'youth_tab_vip');
    expect(tester.takeException(), isNull);
    expect(find.text('联合会员生效中'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('youth_vip_scroll')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('youth_vip_report_button')), findsOneWidget);
  });
}
