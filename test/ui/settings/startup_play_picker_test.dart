// 启动播放来源选择器（issue #43）：
//   1. 选「每日推荐」直接落盘；
//   2. 选「指定歌单」走二级列表，落盘歌单 id + 展示名；
//   3. 未登录点需要登录的来源：只提示，不落盘、弹层不关闭。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/settings/startup_play_picker.dart';

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  StartupPlaySelection startupPlaySelection = const StartupPlaySelection();

  final List<StartupPlaySelection> saved = [];

  @override
  Future<void> setStartupPlaySelection(StartupPlaySelection selection) async {
    startupPlaySelection = selection;
    saved.add(selection);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuth extends ChangeNotifier implements AuthController {
  _FakeAuth({this.loggedIn = true});

  bool loggedIn;

  @override
  bool get isLoggedIn => loggedIn;

  @override
  List<PlaylistSummary> createdPlaylists = const [
    PlaylistSummary(id: 'pl_1', title: '我的歌单', songCount: 3),
  ];

  @override
  List<PlaylistSummary> collectedPlaylists = const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMusicApi implements MusicApi {
  @override
  Future<List<RankCategory>> rankList({int withSong = 0}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _openPicker(
  WidgetTester tester, {
  required _FakePlayer player,
  required _FakeAuth auth,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showStartupPlayPicker(
              context,
              player: player,
              auth: auth,
              api: _FakeMusicApi(),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('选每日推荐：直接落盘', (tester) async {
    final player = _FakePlayer();
    addTearDown(player.dispose);
    final auth = _FakeAuth();
    addTearDown(auth.dispose);

    await _openPicker(tester, player: player, auth: auth);
    await tester.tap(find.text('每日推荐'));
    await tester.pumpAndSettle();

    expect(player.saved, hasLength(1));
    expect(player.saved.single.source, StartupPlaySource.dailyRecommend);
  });

  testWidgets('选指定歌单：二级列表回填 id 与展示名', (tester) async {
    final player = _FakePlayer();
    addTearDown(player.dispose);
    final auth = _FakeAuth();
    addTearDown(auth.dispose);

    await _openPicker(tester, player: player, auth: auth);
    await tester.tap(find.text('指定歌单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的歌单'));
    await tester.pumpAndSettle();

    expect(player.saved, hasLength(1));
    final selection = player.saved.single;
    expect(selection.source, StartupPlaySource.playlist);
    expect(selection.targetId, 'pl_1');
    expect(selection.targetName, '我的歌单');
  });

  testWidgets('未登录点需要登录的来源：只提示，不落盘', (tester) async {
    final player = _FakePlayer();
    addTearDown(player.dispose);
    final auth = _FakeAuth(loggedIn: false);
    addTearDown(auth.dispose);

    await _openPicker(tester, player: player, auth: auth);
    await tester.tap(find.text('我喜欢的音乐'));
    // Toast 自带自动消失的定时器，不能 pumpAndSettle；推一帧看弹层仍在。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(player.saved, isEmpty);
    expect(find.text('启动播放内容'), findsOneWidget, reason: '弹层应保持打开');
  });
}
