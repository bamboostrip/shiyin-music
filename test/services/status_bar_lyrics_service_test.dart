// 状态栏悬浮歌词（issue #45）：
//   1. update/updateSettings/hide 按约定字段透传到原生通道；
//   2. 设置 JSON roundtrip，越界值与非法枚举安全回落；
//   3. 权限查询/申请走原生；非 Android 平台全部 no-op。
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('shiyin_music/status_bar_lyrics');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'hasOverlayPermission' => true,
            'requestOverlayPermission' => true,
            _ => null,
          };
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('update 透传文本与全部设置字段', () async {
    final service = StatusBarLyricsService();
    const settings = StatusBarLyricsSettings(
      enabled: true,
      tapToToggle: true,
      showWhenPaused: true,
      contentMode: StatusBarLyricsContentMode.songName,
      alignment: StatusBarLyricsAlignment.left,
      offsetX: 12,
      offsetY: 20,
      width: 300,
      textOpacity: .8,
      fontSize: 18,
      textColor: 0xFF112233,
    );

    await service.update(text: '晴天', settings: settings);

    final call = calls.single;
    expect(call.method, 'update');
    expect(call.arguments['text'], '晴天');
    expect(call.arguments['enabled'], isTrue);
    expect(call.arguments['tapToToggle'], isTrue);
    expect(call.arguments['showWhenPaused'], isTrue);
    expect(call.arguments['contentMode'], 'song_name');
    expect(call.arguments['alignment'], 'left');
    expect(call.arguments['offsetX'], 12.0);
    expect(call.arguments['offsetY'], 20.0);
    expect(call.arguments['width'], 300.0);
    expect(call.arguments['textOpacity'], .8);
    expect(call.arguments['fontSize'], 18.0);
    expect(call.arguments['textColor'], 0xFF112233);
  });

  test('updateSettings 只发设置，hide 撤下', () async {
    final service = StatusBarLyricsService();

    await service.updateSettings(const StatusBarLyricsSettings());
    expect(calls.single.method, 'updateSettings');
    expect(calls.single.arguments['alignment'], 'center');

    calls.clear();
    await service.hide();
    expect(calls.single.method, 'hide');
  });

  test('权限查询与申请走原生', () async {
    final service = StatusBarLyricsService();

    expect(await service.hasOverlayPermission(), isTrue);
    expect(await service.requestOverlayPermission(), isTrue);
    expect(calls.map((c) => c.method), [
      'hasOverlayPermission',
      'requestOverlayPermission',
    ]);
  });

  test('设置序列化 roundtrip 并钳制越界值', () {
    const original = StatusBarLyricsSettings(
      enabled: true,
      tapToToggle: true,
      showWhenPaused: true,
      contentMode: StatusBarLyricsContentMode.songName,
      alignment: StatusBarLyricsAlignment.left,
      offsetX: 10,
      offsetY: 30,
      width: 200,
      textOpacity: .5,
      fontSize: 20,
      textColor: 0xFF123456,
    );
    expect(StatusBarLyricsSettings.fromMap(original.toMap()), original);

    final clamped = StatusBarLyricsSettings.fromMap({
      'width': 9999,
      'fontSize': 0,
      'textOpacity': 5,
      'offsetX': -999,
    });
    expect(clamped.width, StatusBarLyricsSettings.widthMax);
    expect(clamped.fontSize, StatusBarLyricsSettings.fontSizeMin);
    expect(clamped.textOpacity, StatusBarLyricsSettings.textOpacityMax);
    expect(clamped.offsetX, StatusBarLyricsSettings.offsetXMin);
  });

  test('非法枚举值回落默认', () {
    final restored = StatusBarLyricsSettings.fromMap({
      'contentMode': 'nope',
      'alignment': 'nope',
    });

    expect(restored.contentMode, StatusBarLyricsContentMode.lyric);
    expect(restored.alignment, StatusBarLyricsAlignment.center);
  });

  test('默认值：水平居中、避开前置挖孔、绿色歌词', () {
    const settings = StatusBarLyricsSettings();

    expect(settings.alignment, StatusBarLyricsAlignment.center);
    expect(settings.offsetX, 0);
    expect(settings.offsetY, 40);
    expect(settings.textColor, statusBarLyricColorPresets.first);
  });

  test('非 Android 平台不碰平台通道', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final service = StatusBarLyricsService();

    expect(await service.hasOverlayPermission(), isFalse);
    expect(await service.requestOverlayPermission(), isFalse);
    await service.update(
      text: '晴天',
      settings: const StatusBarLyricsSettings(enabled: true),
    );
    await service.updateSettings(const StatusBarLyricsSettings());
    await service.hide();

    expect(calls, isEmpty);
  });
}
