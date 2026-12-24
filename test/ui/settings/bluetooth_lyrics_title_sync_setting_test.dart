// 「歌词设置」分节（issue #51 统一入口）：车载蓝牙歌词 / 手环同步 /
// 全局偏移 / 歌词样式 / 歌词页切歌键等入口与交互。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/settings/lyrics_settings_section.dart';
import 'package:shiyin_music/ui/settings/settings_widgets.dart';

class _FakePlayer extends Fake implements PlayerController {
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  @override
  Duration globalLyricOffset = Duration.zero;

  bool bluetoothLyricsEnabledValue = false;
  bool bluetoothLyricsTitleSyncEnabledValue = true;
  bool desktopLyricsEnabledValue = false;
  bool lyricPageSkipButtonsEnabledValue = false;
  final List<bool> titleSyncToggles = <bool>[];
  final List<bool> skipButtonToggles = <bool>[];

  @override
  LyricMotionStyle get lyricMotionStyle => LyricMotionStyle.standard;

  @override
  bool get isDesktopLyricsSupported => true;

  @override
  bool get desktopLyricsEnabled => desktopLyricsEnabledValue;

  @override
  bool get isBluetoothLyricsSupported => true;

  @override
  bool get bluetoothLyricsEnabled => bluetoothLyricsEnabledValue;

  @override
  bool get bluetoothLyricsTitleSyncEnabled =>
      bluetoothLyricsTitleSyncEnabledValue;

  @override
  Future<void> setBluetoothLyricsTitleSyncEnabled(bool enabled) async {
    titleSyncToggles.add(enabled);
    bluetoothLyricsTitleSyncEnabledValue = enabled;
  }

  @override
  Future<void> setBluetoothLyricsEnabled(bool enabled) async {
    bluetoothLyricsEnabledValue = enabled;
  }

  @override
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings();

  @override
  bool get lyricPageSkipButtonsEnabled => lyricPageSkipButtonsEnabledValue;

  @override
  Future<void> setLyricPageSkipButtonsEnabled(bool enabled) async {
    skipButtonToggles.add(enabled);
    lyricPageSkipButtonsEnabledValue = enabled;
  }
}

Future<void> _pumpSection(
  WidgetTester tester,
  _FakePlayer player, {
  bool showLyricPageSkipButtons = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: LyricsSettingsSection(
            player: player,
            showLyricPageSkipButtons: showLyricPageSkipButtons,
          ),
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('车载蓝牙歌词关闭时，手环/AVRCP 标题同步开关隐藏', (tester) async {
    final player = _FakePlayer()
      ..bluetoothLyricsEnabledValue = false
      ..bluetoothLyricsTitleSyncEnabledValue = true;

    await _pumpSection(tester, player);

    expect(find.text('歌词页'), findsOneWidget);
    expect(find.text('设备与同步'), findsOneWidget);
    expect(find.text('车载蓝牙歌词'), findsOneWidget);
    expect(
      find.text('手环 / AVRCP 歌词同步'),
      findsNothing,
      reason: '车载蓝牙歌词关闭时标题同步不可用，必须隐藏',
    );
  });

  testWidgets('车载蓝牙歌词开启时显示开关，默认开启', (tester) async {
    final player = _FakePlayer()..bluetoothLyricsEnabledValue = true;

    await _pumpSection(tester, player);

    expect(find.text('手环 / AVRCP 歌词同步'), findsOneWidget);
    expect(find.text('将实时歌词同步为媒体标题，供手环、手表与车机仪表盘显示'), findsOneWidget);
    final switchTile = tester.widget<Switch>(
      find.descendant(
        of: find.ancestor(
          of: find.text('手环 / AVRCP 歌词同步'),
          matching: find.byType(SettingsSwitchTile),
        ),
        matching: find.byType(Switch),
      ),
    );
    expect(switchTile.value, isTrue, reason: '默认开启：普通车机多只读 AVRCP 标题');
  });

  testWidgets('点击开关调用控制器 setter（落盘与下发由 controller 负责）', (tester) async {
    final player = _FakePlayer()
      ..bluetoothLyricsEnabledValue = true
      ..bluetoothLyricsTitleSyncEnabledValue = false;

    await _pumpSection(tester, player);
    // 分节内容超出一屏，先滚到开关再点。
    await tester.ensureVisible(find.text('手环 / AVRCP 歌词同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手环 / AVRCP 歌词同步'));
    await tester.pump();

    expect(player.titleSyncToggles, [true]);
  });

  testWidgets('显示「全局歌词偏移」入口与当前值（issue #51）', (tester) async {
    final player = _FakePlayer()
      ..globalLyricOffset = const Duration(milliseconds: 500);

    await _pumpSection(tester, player);

    expect(find.text('全局歌词偏移'), findsOneWidget);
    expect(find.text('所有歌曲生效 · 歌词提前 0.5 秒'), findsOneWidget);
  });

  testWidgets('非桌面形态显示「歌词样式」入口，桌面形态隐藏', (tester) async {
    debugDesktopFormFactorOverride = false;
    await _pumpSection(tester, _FakePlayer());
    expect(find.text('歌词样式'), findsOneWidget);
    expect(find.text('标准 · 向左 · 行距标准'), findsOneWidget);

    debugDesktopFormFactorOverride = true;
    await _pumpSection(tester, _FakePlayer());
    expect(
      find.text('歌词样式'),
      findsNothing,
      reason: 'PC 分栏歌词不消费 LyricAppearance，入口应隐藏',
    );
  });

  testWidgets('歌词页切歌键仅在 showLyricPageSkipButtons 为 true 时显示', (tester) async {
    final player = _FakePlayer();
    await _pumpSection(tester, player);
    expect(find.text('歌词页切歌键'), findsNothing);

    await _pumpSection(tester, player, showLyricPageSkipButtons: true);
    expect(find.text('歌词页切歌键'), findsOneWidget);
    await tester.tap(find.text('歌词页切歌键'));
    await tester.pump();
    expect(player.skipButtonToggles, [true]);
  });

  testWidgets('桌面歌词开启后显示「桌面歌词设置」入口（不与一级入口重名）', (
    tester,
  ) async {
    final player = _FakePlayer()..desktopLyricsEnabledValue = true;
    await _pumpSection(tester, player);

    expect(find.text('桌面歌词设置'), findsOneWidget);
    expect(find.text('歌词设置'), findsNothing);
  });
}
