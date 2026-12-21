// 「歌词设置」二级页（issue #51 一级入口）：页面聚合歌词动效 / 样式 /
// 偏移与设备开关，并保持弹层→控制器写回→副标题刷新链路。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/lyrics_settings_page.dart';

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  @override
  LyricMotionStyle lyricMotionStyle = LyricMotionStyle.standard;

  @override
  Duration globalLyricOffset = Duration.zero;

  @override
  bool lyricPageSkipButtonsEnabled = false;

  @override
  bool get isDesktopLyricsSupported => false;

  @override
  bool get isBluetoothLyricsSupported => true;

  @override
  bool get bluetoothLyricsEnabled => false;

  @override
  bool get bluetoothLyricsTitleSyncEnabled => false;

  @override
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings();

  int appearanceWrites = 0;
  int motionWrites = 0;

  @override
  Future<void> setLyricAppearance(LyricAppearance appearance) async {
    appearanceWrites++;
    lyricAppearance = appearance;
    notifyListeners();
  }

  @override
  Future<void> setLyricMotionStyle(LyricMotionStyle style) async {
    motionWrites++;
    lyricMotionStyle = style;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Future<void> pumpPage(WidgetTester tester, _FakePlayer player) async {
    debugDesktopFormFactorOverride = false;
    tester.view.physicalSize = const Size(480, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: LyricsSettingsPage(
          player: player,
          showLyricPageSkipButtons: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('页面聚合歌词页与设备同步两组入口', (tester) async {
    final player = _FakePlayer();
    await pumpPage(tester, player);

    expect(find.text('歌词设置'), findsOneWidget);
    expect(find.text('歌词页'), findsOneWidget);
    expect(find.text('设备与同步'), findsOneWidget);
    for (final title in const [
      '歌词动效',
      '歌词样式',
      '歌词页切歌键',
      '全局歌词偏移',
      '车载蓝牙歌词',
    ]) {
      expect(
        find.text(title),
        findsOneWidget,
        reason: '独立歌词设置页缺少「$title」',
      );
    }
  });

  testWidgets('歌词样式弹层保存后写回控制器并即时刷新副标题', (tester) async {
    final player = _FakePlayer();
    await pumpPage(tester, player);

    await tester.tap(find.text('歌词样式'));
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsOneWidget);

    await tester.tap(find.text('紧凑'));
    await tester.pump();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect(player.appearanceWrites, 1);
    expect(player.lyricAppearance.lineSpacing, LyricLineSpacing.compact);
    expect(find.text('标准 · 向左 · 行距紧凑'), findsOneWidget);
  });

  testWidgets('歌词动效选择后写回控制器并即时刷新副标题', (tester) async {
    final player = _FakePlayer();
    await pumpPage(tester, player);

    await tester.tap(find.text('歌词动效'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('灵动'));
    await tester.pumpAndSettle();

    expect(player.motionWrites, 1);
    expect(player.lyricMotionStyle, LyricMotionStyle.lively);
    expect(find.textContaining('灵动 · '), findsOneWidget);
  });
}
