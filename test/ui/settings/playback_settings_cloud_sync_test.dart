// 设置页「播放」分节：云端播放记录入口 + 「同步播放记录」开关。
//   1. 默认关闭，文案说明默认关闭/需登录；
//   2. 点击开关后持久化到 SharedPreferences，并可被新实例恢复；
//   3. 已持久化为开启时展示为开；
//   4. 点击「云端播放记录」进入云端记录页（未登录展示登录引导，不崩溃）。
//
// 用 Fake PlayerController 隔离播放器依赖（与 unavailable_songs_display_setting_test.dart
// 同口径：本节只消费只读 getter 与回调，不创建 AudioPlayer）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/playback_report_service.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';
import 'package:shiyin_music/ui/settings/playback_settings_section.dart';
import 'package:shiyin_music/ui/settings/settings_widgets.dart';

class _FakeAuthController extends Fake implements AuthController {
  @override
  bool get isLoggedIn => false;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

class _FakeMusicApi extends Fake implements MusicApi {}

class _FakePlayerController extends Fake implements PlayerController {
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  @override
  Duration globalLyricOffset = Duration.zero;

  @override
  bool showUnavailableSongs = false;

  @override
  bool get isBluetoothLyricsSupported => true;

  @override
  bool get isDesktopLyricsSupported => true;

  @override
  bool get isAudioEffectsSupported => true;

  @override
  String get audioEffectsLabel => '无';

  @override
  bool get loudnessEnabled => false;

  @override
  bool get smartQualityEnabled => false;

  @override
  bool get adaptiveQualityEnabled => true;

  @override
  bool get allowLosslessOnBluetooth => false;

  @override
  Future<void> setAdaptiveQualityEnabled(bool enabled) async {}

  @override
  Future<void> setAllowLosslessOnBluetooth(bool enabled) async {}

  @override
  bool get searchPlayReplaceQueue => false;

  @override
  String get voiceSearchMode => 'all';

  @override
  Future<void> setVoiceSearchMode(String mode) async {}

  @override
  bool get bluetoothLyricsEnabled => false;

  @override
  bool get bluetoothLyricsTitleSyncEnabled => false;

  @override
  bool get allowCellularPrecache => false;

  @override
  bool get autoPlayOnStartupEnabled => false;

  @override
  bool get autoPlayOnDeviceConnected => false;

  @override
  bool get desktopLyricsEnabled => false;

  @override
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings();

  @override
  bool get lyricPageSkipButtonsEnabled => false;

  @override
  LyricMotionStyle get lyricMotionStyle => LyricMotionStyle.standard;

  @override
  AudioQuality get audioQuality => AudioQuality.standard;
}

Future<void> _pumpSection(WidgetTester tester, _FakePlayerController player) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PlaybackSettingsSection(
            api: _FakeMusicApi(),
            auth: _FakeAuthController(),
            player: player,
            onSelectDefaultAudioQuality: () {},
          ),
        ),
      ),
    ),
  );
}

Finder _syncSwitchFinder() {
  final tile = find.ancestor(
    of: find.text('同步播放记录'),
    matching: find.byType(SettingsSwitchTile),
  );
  return find.descendant(of: tile, matching: find.byType(Switch));
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await PlaybackReportService.instance.loadEnabled();
  });

  testWidgets('同步播放记录默认关闭并展示说明', (tester) async {
    await _pumpSection(tester, _FakePlayerController());
    await tester.pumpAndSettle();

    expect(find.text('云端播放记录'), findsOneWidget);
    expect(find.text('同步播放记录'), findsOneWidget);
    expect(find.text('默认关闭；开启后播放会上报云端（需登录）'), findsOneWidget);
    expect(tester.widget<Switch>(_syncSwitchFinder()).value, isFalse);
    expect(PlaybackReportService.instance.enabled, isFalse);
  });

  testWidgets('切换同步播放记录开关后持久化，可被新实例恢复', (tester) async {
    await _pumpSection(tester, _FakePlayerController());
    await tester.pumpAndSettle();

    final switchFinder = _syncSwitchFinder();
    await tester.ensureVisible(switchFinder);
    await tester.pumpAndSettle();
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();

    expect(PlaybackReportService.instance.enabled, isTrue);
    expect(tester.widget<Switch>(_syncSwitchFinder()).value, isTrue);
    expect(find.text('播放时会向酷狗云端同步记录（需登录）'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PlaybackReportService.syncSettingKey), isTrue);

    final restored = PlaybackReportService();
    await restored.loadEnabled();
    expect(restored.enabled, isTrue);

    // 再点一次关掉并落盘 false。
    await tester.tap(_syncSwitchFinder());
    await tester.pumpAndSettle();
    expect(PlaybackReportService.instance.enabled, isFalse);
    expect(prefs.getBool(PlaybackReportService.syncSettingKey), isFalse);
  });

  testWidgets('已持久化为开启时展示为开', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      PlaybackReportService.syncSettingKey: true,
    });
    await PlaybackReportService.instance.loadEnabled();

    await _pumpSection(tester, _FakePlayerController());
    await tester.pumpAndSettle();

    expect(tester.widget<Switch>(_syncSwitchFinder()).value, isTrue);
    expect(find.text('播放时会向酷狗云端同步记录（需登录）'), findsOneWidget);
  });

  testWidgets('点击云端播放记录入口进入页面（未登录展示引导）', (tester) async {
    await _pumpSection(tester, _FakePlayerController());
    await tester.pumpAndSettle();

    final entryFinder = find.text('云端播放记录');
    await tester.ensureVisible(entryFinder);
    await tester.pumpAndSettle();
    await tester.tap(entryFinder);
    await tester.pumpAndSettle();

    expect(find.text('登录后查看云端播放记录'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
  });
}
