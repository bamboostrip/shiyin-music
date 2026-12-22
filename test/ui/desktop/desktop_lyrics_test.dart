import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/services/desktop_lyrics_position_store.dart';
import 'package:shiyin_music/services/desktop_lyrics_service.dart';
import 'package:shiyin_music/services/windows_desktop_lyrics_bridge.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/desktop/lyrics_karaoke_line.dart';
import 'package:shiyin_music/ui/desktop/lyrics_overlay_window.dart';
import 'package:window_manager/window_manager.dart'
    show DragToMoveArea, kWindowEventBlur;

/// 快捷菜单测试假具：窗口 780x408 画布（恒定窗口高）、窗口原点 (0,0)，
/// hover 由光标轮询 mock 驱动（未锁定态命中测试不再走 MouseRegion）。
class _QuickSettingsHarness {
  _QuickSettingsHarness({required this.moveCursor});
  final void Function(Offset pos) moveCursor;
}

/// 位置小文件的内存替身：生产由主窗读写
/// `%AppData%/<org>/<app>/desktop_lyrics_window.json`（见 OverlayPositionStore）。
class _FakeOverlayPositionStore extends OverlayPositionStore {
  Offset? value;
  final List<Offset> writes = <Offset>[];

  @override
  Future<Offset?> read() async => value;

  @override
  Future<void> write(Offset bottomLeft) async {
    value = bottomLeft;
    writes.add(bottomLeft);
  }
}

late _FakeOverlayPositionStore _positionStore;

/// 模拟主窗对子窗 `overlayPosition` 上报的落盘处理：把子窗上报的底边左角
/// 交给 [WindowsDesktopLyricsBridge.persistOverlayPosition]（生产路径：子窗
/// 只发消息，主窗写独立位置小文件）。测试里两引擎同处一个 isolate，
/// 用这个桩把「子窗上报 → 主窗落盘」完整链路接起来，沿用既有断言写法。
void _installOverlayPositionSink(
  TestDefaultBinaryMessengerBinding binding, {
  List<Map<String, dynamic>>? reports,
  bool persist = true,
}) {
  const windowEventChannel = MethodChannel(
    'mixin.one/flutter_multi_window_channel',
  );
  binding.defaultBinaryMessenger.setMockMethodCallHandler(
    windowEventChannel,
    (call) async {
      if (call.method == 'overlayPosition') {
        final args = ((call.arguments as Map)['arguments'] as Map)
            .cast<String, dynamic>();
        reports?.add(args);
        if (persist) {
          await WindowsDesktopLyricsBridge.persistOverlayPosition(
            left: (args['left'] as num).toDouble(),
            bottom: (args['bottom'] as num).toDouble(),
          );
        }
      }
      return null;
    },
  );
  addTearDown(
    () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
      windowEventChannel,
      null,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _positionStore = _FakeOverlayPositionStore();
    OverlayPositionStore.instance = _positionStore;
  });

  group('WindowsDesktopLyricsBridge dimensions', () {
    test('悬浮窗尺寸为宽 780、常驻高 336（菜单带 212 + 卡片带 124）', () {
      expect(WindowsDesktopLyricsBridge.overlayWidth, 780);
      // 历史 88 高度下 30px 按钮（y2~36）与双行歌词（约 y20~74）恒重叠
      // 约 16px，故卡片带顶部辟出工具栏专属带（36 + 88 = 124）。
      expect(WindowsDesktopLyricsBridge.lyricsTopInset, 36);
      expect(WindowsDesktopLyricsBridge.overlayLyricsHeight, 88);
      expect(WindowsDesktopLyricsBridge.overlayHeight, 124);
      // 常驻菜单带 + 卡片带 = 窗口常驻总高度：菜单收展纯 Flutter 动画，
      // 窗口不再 resize（消除 DWM 拉伸中间帧导致的"点设置闪一下"）。
      // 菜单带 212：新增「歌词进度」行后比历史 172 高一档。
      expect(WindowsDesktopLyricsBridge.overlayMenuPanelHeight, 212);
      expect(WindowsDesktopLyricsBridge.overlayWindowHeight, 336);
    });

    test('歌词带随模式与字号在 Flutter 层伸缩：单行恒 88，双行 48 → 135.68；窗口恒高 408', () {
      // 单行：歌词带恒 88（历史行为不变）。
      const single = DesktopLyricsSettings(singleLine: true, fontSize: 48);
      expect(WindowsDesktopLyricsBridge.overlayLyricsHeightFor(single), 88);

      // 双行默认字号 24：公式落在钳制下限 → 存量用户默认观感零变化。
      const dualDefault = DesktopLyricsSettings();
      expect(WindowsDesktopLyricsBridge.overlayLyricsHeightFor(dualDefault), 88);

      // 双行 48（滑杆上限）：上行 48 + 下行 43.2 两行行高（1.4 设计系数）
      // + 间距呼吸 8 = 135.68，歌词带在窗口内长高，双行大字号不再被
      // FittedBox 压扁（历史 88 带高把双行每行物理封顶在 ~30px）。
      const dualMax = DesktopLyricsSettings(singleLine: false, fontSize: 48);
      expect(
        WindowsDesktopLyricsBridge.overlayLyricsHeightFor(dualMax),
        closeTo(48 * 1.4 * 1.9 + 8, 0.001),
      );

      // 上限钳制：极端字号歌词带不再增长（FittedBox 兜底等比缩小）。
      const huge = DesktopLyricsSettings(singleLine: false, fontSize: 72);
      expect(WindowsDesktopLyricsBridge.overlayLyricsHeightFor(huge), 160);

      // 卡片带 = 工具栏 36 + 歌词带。
      expect(WindowsDesktopLyricsBridge.overlayHeightFor(dualMax),
          closeTo(36 + 48 * 1.4 * 1.9 + 8, 0.001));
      expect(WindowsDesktopLyricsBridge.overlayHeightFor(huge), 36 + 160);

      // 窗口恒高：容纳最大卡片（菜单带 212 + 工具栏 36 + 歌词带上限 160）。
      // 原生窗口不随设置 resize——透明无框窗原生 resize 会 DWM 旧帧拉伸，
      // 步进连点一卡一卡（历史上菜单收展闪帧同源）。
      expect(WindowsDesktopLyricsBridge.overlayFixedWindowHeight, 408);
      // 336 是 v3.0.10 存量位置对应的窗口高度，仅迁移（四）换算用。
      expect(WindowsDesktopLyricsBridge.overlayWindowHeight, 336);
    });
  });

  group('DesktopLyricsSettings', () {
    test('默认配置为透明悬浮、标准字号与默认布局/色彩', () {
      const settings = DesktopLyricsSettings();
      expect(settings.opacity, 0.0);
      expect(settings.locked, isFalse);
      expect(settings.passthrough, isFalse);
      expect(settings.textColor, 0xFF00BFFF);
      expect(settings.unplayedTextColor, 0xFF00BFFF);
      expect(settings.playedTextColor, 0xFFFFD700);
      expect(settings.fontSize, 24.0);
      // 桌面默认双行两端对齐（split）：正在唱的上行居左、下一句下行居右。
      expect(settings.singleLine, isFalse);
      // 默认左右分离：单行下与居中渲染一致，双行下即 QQ 音乐经典对角交错。
      expect(settings.alignment, DesktopLyricsAlignment.split);
      expect(settings.textOpacity, 1.0);
      expect(settings.backgroundColor, 0xFF1A1A2E);
      // 显示翻译默认关闭（issue #36）：存量用户升级后悬浮窗观感不变。
      expect(settings.showTranslation, isFalse);
      // 暂停隐藏默认关闭（issue #45）：不改变存量用户的悬浮窗行为。
      expect(settings.hideOnPause, isFalse);
      expect(
        DesktopLyricsSettings.platformDefault(isDesktop: false).showTranslation,
        isFalse,
      );
    });

    test('移动端默认左对齐：split 在原生悬浮窗归一化为 left', () {
      final mobile = DesktopLyricsSettings.platformDefault(isDesktop: false);
      expect(mobile.alignment, DesktopLyricsAlignment.left);
      // 新安装默认锁定（issue #45）：先只显示歌词，解锁后才出现操作按钮。
      expect(mobile.locked, isTrue);
      expect(DesktopLyricsSettings.platformDefault(isDesktop: true).locked, isTrue);
      expect(mobile.opacity, DesktopLyricsSettings.defaultMobileOpacity);
      expect(
        const DesktopLyricsSettings()
            .withDefaultMobileAppearance()
            .alignment,
        DesktopLyricsAlignment.left,
      );
      // 存量 split（旧默认）与合法值在移动端的归一化。
      expect(
        DesktopLyricsAlignment.forMobile(DesktopLyricsAlignment.split),
        DesktopLyricsAlignment.left,
      );
      expect(
        DesktopLyricsAlignment.forMobile(DesktopLyricsAlignment.center),
        DesktopLyricsAlignment.center,
      );
      // 桌面默认仍是左右分离，不受移动端默认影响。
      expect(
        DesktopLyricsSettings.platformDefault(isDesktop: true).alignment,
        DesktopLyricsAlignment.split,
      );
    });

    test('序列化与反序列化完整保持所有新旧字段', () {
      const original = DesktopLyricsSettings(
        opacity: 0.8,
        locked: true,
        passthrough: true,
        backgroundColor: 0xFF141823,
        fontSize: 22.0,
        singleLine: false,
        alignment: 'left',
        textOpacity: 0.85,
        playedTextColor: 0xFFFF0000,
        unplayedTextColor: 0xFF00FF00,
        showTranslation: true,
        hideOnPause: true,
      );

      final map = original.toMap();
      expect(map['singleLine'], isFalse);
      expect(map['alignment'], 'left');
      expect(map['textOpacity'], 0.85);
      expect(map['playedTextColor'], 0xFFFF0000);
      expect(map['unplayedTextColor'], 0xFF00FF00);
      expect(map['textColor'], 0xFF00FF00);
      expect(map['showTranslation'], isTrue);
      expect(map['hideOnPause'], isTrue);

      final restored = DesktopLyricsSettings.fromMap(map);

      expect(restored.opacity, original.opacity);
      expect(restored.locked, original.locked);
      expect(restored.passthrough, original.passthrough);
      expect(restored.backgroundColor, original.backgroundColor);
      expect(restored.fontSize, original.fontSize);
      expect(restored.singleLine, original.singleLine);
      expect(restored.alignment, original.alignment);
      expect(restored.textOpacity, original.textOpacity);
      expect(restored.playedTextColor, original.playedTextColor);
      expect(restored.unplayedTextColor, original.unplayedTextColor);
      expect(restored.textColor, original.unplayedTextColor);
      expect(restored.showTranslation, isTrue);
      expect(restored.hideOnPause, isTrue);
      expect(restored, original);
    });

    test(
      '兼容旧持久化字段：passthrough 保留，缺失字段取默认值，unplayedTextColor 回退到 textColor',
      () {
        // 旧版本 JSON：locked + passthrough 同时存在。
        final legacy = DesktopLyricsSettings.fromMap(const {
          'opacity': 0.5,
          'locked': true,
          'passthrough': true,
          'fontSize': 20.0,
        });
        expect(legacy.locked, isTrue);
        expect(legacy.passthrough, isTrue);
        expect(legacy.opacity, 0.5);
        expect(legacy.fontSize, 20.0);
        expect(legacy.singleLine, isFalse);
        expect(legacy.alignment, DesktopLyricsAlignment.split);
        expect(legacy.textOpacity, 1.0);
        expect(legacy.playedTextColor, 0xFFFFD700);
        expect(legacy.unplayedTextColor, 0xFF00BFFF);
        // 旧持久化没有 showTranslation 键：按默认关闭解析（issue #36）。
        expect(legacy.showTranslation, isFalse);
        // 旧持久化没有 hideOnPause 键：按默认关闭解析（issue #45）。
        expect(legacy.hideOnPause, isFalse);

        // 旧配置仅含 textColor：unplayedTextColor 自动回退并同步 textColor
        final legacyTextColor = DesktopLyricsSettings.fromMap(const {
          'textColor': 0xFF123456,
        });
        expect(legacyTextColor.unplayedTextColor, 0xFF123456);
        expect(legacyTextColor.textColor, 0xFF123456);

        // 同时包含 unplayedTextColor 与 textColor 时，unplayedTextColor 优先
        final dualColorMap = DesktopLyricsSettings.fromMap(const {
          'textColor': 0xFF111111,
          'unplayedTextColor': 0xFF222222,
        });
        expect(dualColorMap.unplayedTextColor, 0xFF222222);
        expect(dualColorMap.textColor, 0xFF222222);

        // 字段全缺失时不抛异常，逐项取默认值。
        final minimal = DesktopLyricsSettings.fromMap(const {'locked': true});
        expect(minimal.locked, isTrue);
        expect(minimal.passthrough, isFalse);
        expect(minimal.opacity, 0.0);
        expect(minimal.fontSize, 24.0);
        expect(minimal.singleLine, isFalse);
        expect(minimal.alignment, DesktopLyricsAlignment.split);
        expect(minimal.textOpacity, 1.0);
        expect(minimal.playedTextColor, 0xFFFFD700);
        expect(minimal.unplayedTextColor, 0xFF00BFFF);
      },
    );

    test('相等性与 copyWith 完整覆盖所有新旧字段', () {
      const base = DesktopLyricsSettings();

      // copyWith 各个新字段
      expect(base.copyWith(singleLine: true).singleLine, isTrue);
      expect(base.copyWith(alignment: 'right').alignment, 'right');
      expect(base.copyWith(textOpacity: 0.5).textOpacity, 0.5);
      expect(
        base.copyWith(playedTextColor: 0xFF123456).playedTextColor,
        0xFF123456,
      );
      expect(
        base.copyWith(unplayedTextColor: 0xFF654321).unplayedTextColor,
        0xFF654321,
      );
      expect(base.copyWith(textColor: 0xFF778899).textColor, 0xFF778899);
      expect(
        base.copyWith(textColor: 0xFF778899).unplayedTextColor,
        0xFF778899,
      );
      expect(base.copyWith(showTranslation: true).showTranslation, isTrue);

      // 相等性对比
      final modifiedSingleLine = base.copyWith(singleLine: true);
      expect(modifiedSingleLine, isNot(base));
      expect(modifiedSingleLine.hashCode, isNot(base.hashCode));

      final modifiedAlignment = base.copyWith(alignment: 'left');
      expect(modifiedAlignment, isNot(base));
      expect(modifiedAlignment.hashCode, isNot(base.hashCode));

      final modifiedTextOpacity = base.copyWith(textOpacity: 0.8);
      expect(modifiedTextOpacity, isNot(base));
      expect(modifiedTextOpacity.hashCode, isNot(base.hashCode));

      final modifiedPlayedColor = base.copyWith(playedTextColor: 0xFF111111);
      expect(modifiedPlayedColor, isNot(base));
      expect(modifiedPlayedColor.hashCode, isNot(base.hashCode));

      final modifiedUnplayedColor = base.copyWith(
        unplayedTextColor: 0xFF222222,
      );
      expect(modifiedUnplayedColor, isNot(base));
      expect(modifiedUnplayedColor.hashCode, isNot(base.hashCode));

      // 显示翻译参与相等性：仅翻转它就是一份新设置（设置页据此刷新预览）。
      final modifiedShowTranslation = base.copyWith(showTranslation: true);
      expect(modifiedShowTranslation, isNot(base));
      expect(modifiedShowTranslation.hashCode, isNot(base.hashCode));

      // 「恢复默认外观」把显示翻译一并还原（与显示行数同属外观）。
      expect(modifiedShowTranslation.showTranslation, isTrue);
      expect(
        modifiedShowTranslation.withDefaultMobileAppearance().showTranslation,
        isFalse,
      );
      expect(
        modifiedShowTranslation.withDefaultAppearance().showTranslation,
        isFalse,
      );

      const locked = DesktopLyricsSettings(locked: true);
      expect(const DesktopLyricsSettings(locked: true), locked);
      expect(
        const DesktopLyricsSettings(locked: false, passthrough: true),
        isNot(locked),
      );

      final unlocked = locked.copyWith(locked: false);
      expect(unlocked.locked, isFalse);
      expect(unlocked, const DesktopLyricsSettings());
      // passthrough 字段保留解析，但 UI 已无该开关；锁定语义吸收穿透。
      expect(locked.copyWith(locked: false).passthrough, isFalse);
    });
  });

  group('DesktopLyricsColorScheme 歌词配色方案', () {
    test('内置方案非空、命名唯一，且歌词色与高亮色两两不同', () {
      expect(DesktopLyricsColorScheme.presets, isNotEmpty);

      final names = DesktopLyricsColorScheme.presets.map((s) => s.name);
      expect(names.toSet().length, DesktopLyricsColorScheme.presets.length);

      for (final scheme in DesktopLyricsColorScheme.presets) {
        // 两色相同会让卡拉OK进度完全不可见——方案必须保证对比。
        expect(
          scheme.unplayedTextColor,
          isNot(scheme.playedTextColor),
          reason: '方案「${scheme.name}」歌词色与高亮色相同',
        );
      }
    });

    test('首个方案即出厂默认配色，命中默认设置', () {
      final first = DesktopLyricsColorScheme.presets.first;
      const defaults = DesktopLyricsSettings();
      expect(first.unplayedTextColor, defaults.unplayedTextColor);
      expect(first.playedTextColor, defaults.playedTextColor);
      expect(DesktopLyricsColorScheme.matchFor(defaults)?.name, first.name);
    });

    test('matchFor：命中方案返回方案，自定义颜色返回 null', () {
      final gilded = DesktopLyricsColorScheme.presets[1];
      final applied = const DesktopLyricsSettings().copyWith(
        unplayedTextColor: gilded.unplayedTextColor,
        playedTextColor: gilded.playedTextColor,
      );
      expect(DesktopLyricsColorScheme.matchFor(applied)?.name, '鎏金');

      // 只换其中一色（设置页细调过）即不再命中任何方案。
      final halfCustom = applied.copyWith(playedTextColor: 0xFF123456);
      expect(DesktopLyricsColorScheme.matchFor(halfCustom), isNull);
      final allCustom = const DesktopLyricsSettings().copyWith(
        unplayedTextColor: 0xFF111111,
        playedTextColor: 0xFF222222,
      );
      expect(DesktopLyricsColorScheme.matchFor(allCustom), isNull);
    });
  });

  group('DesktopLyricsService PlaybackAction', () {
    const channel = MethodChannel('shiyin_music/desktop_lyrics');

    test('支持注册与触发 controlPlayback 播控指令', () async {
      final service = DesktopLyricsService();
      final receivedActions = <String>[];

      service.setPlaybackActionHandler((action) {
        receivedActions.add(action);
      });

      // 模拟平台通道下发播控事件
      final binding =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const codec = StandardMethodCodec();

      await binding.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('controlPlayback', 'previous')),
        (ByteData? data) {},
      );
      await binding.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('controlPlayback', 'togglePlay'),
        ),
        (ByteData? data) {},
      );
      await binding.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('controlPlayback', 'next')),
        (ByteData? data) {},
      );

      expect(receivedActions, ['previous', 'togglePlay', 'next']);

      service.setPlaybackActionHandler(null);
    });

    test('支持注册与注销 setSettingsChangedHandler 与 setOpenSettingsHandler', () {
      final service = DesktopLyricsService();
      DesktopLyricsSettings? changedSettings;
      var openSettingsCalled = false;

      service.setSettingsChangedHandler((s) => changedSettings = s);
      service.setOpenSettingsHandler(() => openSettingsCalled = true);

      service.setSettingsChangedHandler(null);
      service.setOpenSettingsHandler(null);
      expect(changedSettings, isNull);
      expect(openSettingsCalled, isFalse);
    });
  });

  group('DesktopLyricsService hide', () {
    const channel = MethodChannel('shiyin_music/desktop_lyrics');

    test('hide 会透传 transient 标记（切前台临时隐藏 vs 显式关闭）', () async {
      // 伪装 Android 走 MethodChannel 分支（宿主是桌面系统时会走子窗桥接）。
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final service = DesktopLyricsService();
      await service.hide();
      await service.hide(transient: true);

      expect(calls.map((c) => c.method).toList(), ['hide', 'hide']);
      expect(calls[0].arguments, {'transient': false});
      expect(calls[1].arguments, {'transient': true});
    });
  });

  group('DesktopLyricsService show', () {
    const channel = MethodChannel('shiyin_music/desktop_lyrics');

    /// 伪装 Android 走 MethodChannel 分支并记录通道调用。
    List<MethodCall> mockChannel() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });
      return calls;
    }

    test('show 请求自带最近一次歌词内容（回桌面重建窗口即刻有字）', () async {
      final calls = mockChannel();
      final service = DesktopLyricsService();

      // 悬浮窗可见期间正常推送，主窗侧缓存随之更新。
      await service.updateLyrics(current: '第一句', next: '第二句', activeOnBottom: false);
      // App 切前台：悬浮窗被隐藏，此期间只更新主窗侧缓存（不发平台调用）。
      service.cacheLyrics(current: '第三句', next: '第四句', activeOnBottom: true);
      await service.show(title: '歌名', artist: '歌手');

      expect(calls.map((c) => c.method).toList(), ['updateLyrics', 'show']);
      // 缓存期间不得产生平台调用：前台推送 updateLyrics 会把悬浮窗弹到应用上。
      expect(calls.first.arguments['current'], '第一句');
      expect(calls.last.arguments, {
        'title': '歌名',
        'artist': '歌手',
        'current': '第三句',
        'next': '第四句',
        'activeOnBottom': true,
        // 未传翻译时按「无翻译」下发：原生不会沿用上一首的翻译行。
        'currentTranslation': '',
        'hasTranslation': false,
        'lyricPayload': true,
      });
    });

    test('show 请求自带当前句翻译与「本歌带翻译」（回桌面重建即带翻译行）', () async {
      final calls = mockChannel();
      final service = DesktopLyricsService();

      await service.updateLyrics(
        current: 'の道を進めば坂も山も',
        next: '続く',
        activeOnBottom: false,
        currentTranslation: '沿着这条道路前进 坡道与群山绵延不绝',
        hasTranslation: true,
      );
      // 切前台隐藏期间换到一句没有翻译的歌词：只更新主窗侧缓存。
      service.cacheLyrics(
        current: '間奏',
        next: '続く',
        activeOnBottom: true,
        currentTranslation: '',
        hasTranslation: true,
      );
      await service.show(title: '芽吹きの唄', artist: '大原ゆい子');

      expect(calls.first.arguments['currentTranslation'], '沿着这条道路前进 坡道与群山绵延不绝');
      expect(calls.first.arguments['hasTranslation'], isTrue);
      // 翻译缓存跟随换句（空串 = 这句没有翻译），本歌带翻译的标记保留。
      expect(calls.last.arguments['currentTranslation'], '');
      expect(calls.last.arguments['hasTranslation'], isTrue);
    });

    test('切到无翻译的歌：翻译缓存清空，不残留上一首的标记', () async {
      final calls = mockChannel();
      final service = DesktopLyricsService();

      await service.updateLyrics(
        current: '第一句',
        next: '第二句',
        activeOnBottom: false,
        currentTranslation: '翻译',
        hasTranslation: true,
      );
      // 新歌推送不带翻译参数（缺省）：主窗侧缓存必须回落到无翻译。
      service.cacheLyrics(current: '新歌', next: '', activeOnBottom: false);
      await service.show(title: '新歌', artist: '歌手');

      expect(calls.last.arguments['currentTranslation'], '');
      expect(calls.last.arguments['hasTranslation'], isFalse);
    });

    test('updateSettings 把 showTranslation 同名透传给原生悬浮窗', () async {
      final calls = mockChannel();
      final service = DesktopLyricsService();

      await service.updateSettings(
        const DesktopLyricsSettings(showTranslation: true),
      );

      expect(calls.single.method, 'updateSettings');
      // 键名与原生 LyricsOverlayService.EXTRA_SHOW_TRANSLATION 一致。
      expect(calls.single.arguments['showTranslation'], isTrue);
      await service.updateSettings(const DesktopLyricsSettings());
      expect(calls.last.arguments['showTranslation'], isFalse);
    });

    test('无歌词时 show 仍标记 lyricPayload，避免原生回退到上一首的缓存', () async {
      final calls = mockChannel();
      final service = DesktopLyricsService();

      await service.updateLyrics(current: '上一首', next: '', activeOnBottom: false);
      service.cacheLyrics(current: '', next: '', activeOnBottom: false);
      await service.show(title: '纯音乐', artist: '');

      final showCall = calls.last;
      expect(showCall.arguments['current'], '');
      expect(showCall.arguments['next'], '');
      expect(showCall.arguments['lyricPayload'], true);
    });

    test('cacheNativeLyrics 只下发 cacheLyrics（原生只缓存、不建窗）', () async {
      final calls = mockChannel();
      final service = DesktopLyricsService();

      await service.cacheNativeLyrics(
        current: '第三句',
        next: '第四句',
        activeOnBottom: true,
      );
      // 缓存也要写进主窗侧镜像：随后 show 重建窗口带的就是这一句。
      await service.show(title: '歌名', artist: '歌手');

      expect(calls.map((c) => c.method).toList(), ['cacheLyrics', 'show']);
      expect(calls.first.arguments, {
        'current': '第三句',
        'next': '第四句',
        'activeOnBottom': true,
        'currentTranslation': '',
        'hasTranslation': false,
      });
      expect(calls.last.arguments['current'], '第三句');
    });
  });

  group('isLyricsOverlayWindowArgs', () {
    test('正确识别 multi_window 子窗口启动参数', () {
      expect(isLyricsOverlayWindowArgs(['multi_window', '1']), isTrue);
      expect(isLyricsOverlayWindowArgs(['multi_window', '1', '{}']), isTrue);
      expect(isLyricsOverlayWindowArgs(['multi_window']), isFalse);
      expect(isLyricsOverlayWindowArgs(['main']), isFalse);
      expect(isLyricsOverlayWindowArgs([]), isFalse);
    });
  });

  group('WindowsDesktopLyricsBridge 就绪门控', () {
    // 与 desktop_multi_window 0.2.1 源码（src/channels.dart）一致：
    // - mixin.one/flutter_multi_window：窗口控制通道（createWindow/setFrame/close）。
    // - mixin.one/flutter_multi_window_channel：窗口间消息通道
    //   （主->子 invokeMethod；子->主经 setMethodHandler 分发，
    //   入站信封为 {fromWindowId, arguments}）。
    const multiWindowChannel = MethodChannel('mixin.one/flutter_multi_window');
    const windowEventChannel = MethodChannel(
      'mixin.one/flutter_multi_window_channel',
    );
    const fakeWindowId = 42;

    /// 记录主窗 -> 原生窗口控制通道的全部调用（含 createWindow 的初始
    /// 参数：新建悬浮窗时红心状态就随参数下发，窗口一出来就是正确状态）。
    final windowControlCalls = <MethodCall>[];

    /// 记录主窗 -> 子窗的全部消息（即被门控的推送路径）。
    final outgoing = <MethodCall>[];

    void setUpMultiWindowMocks(TestDefaultBinaryMessengerBinding binding) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        multiWindowChannel,
        (call) async {
          windowControlCalls.add(call);
          // createWindow 返回固定窗口ID，其余窗口控制调用一律成功。
          return call.method == 'createWindow' ? fakeWindowId : null;
        },
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowEventChannel,
        (call) async {
          outgoing.add(call);
          return null;
        },
      );
    }

    void clearMultiWindowMocks(TestDefaultBinaryMessengerBinding binding) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        multiWindowChannel,
        null,
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowEventChannel,
        null,
      );
      outgoing.clear();
      windowControlCalls.clear();
    }

    /// 模拟子引擎经 windowEventChannel 向主窗上报消息
    /// （desktop_multi_window 包装层从信封取 fromWindowId/arguments）。
    Future<void> simulateChildMessage(
      TestDefaultBinaryMessengerBinding binding,
      String method, [
      dynamic arguments,
    ]) async {
      const codec = StandardMethodCodec();
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        windowEventChannel.name,
        codec.encodeMethodCall(
          MethodCall(method, <String, dynamic>{
            'fromWindowId': fakeWindowId,
            'arguments': arguments,
          }),
        ),
        (ByteData? data) {},
      );
    }

    List<MethodCall> pushesOf(String method) =>
        outgoing.where((c) => c.method == method).toList();

    dynamic pushPayload(MethodCall call) =>
        (call.arguments as Map)['arguments'] as Map;

    test('overlayReady 之前 updateLyrics 不 invoke 通道，就绪后补发缓存歌词与设置', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      final bridge = WindowsDesktopLyricsBridge();
      final shown = await bridge.show(title: '标题', artist: '歌手');
      expect(shown, isTrue);
      expect(bridge.isVisible, isTrue);

      // 冷启动窗口期（子引擎未上报 overlayReady）：推送只更新缓存，
      // 不产生任何通道调用，不再触发 MissingPluginException。
      await bridge.updateLyrics(
        current: '第一句',
        next: '第二句',
        activeOnBottom: true,
      );
      await bridge.updatePlayState(isPlaying: true);
      await bridge.updateSettings(const DesktopLyricsSettings(fontSize: 28.0));
      expect(pushesOf('updateLyric'), isEmpty);
      expect(pushesOf('updateSettings'), isEmpty);

      // 子引擎完成初始化并注册 handler 后上报 overlayReady。
      await simulateChildMessage(binding, 'overlayReady');

      // 就绪后主窗补发缓存歌词与设置。
      final lyricPushes = pushesOf('updateLyric');
      expect(lyricPushes, hasLength(1));
      final lyricPayload = pushPayload(lyricPushes.single);
      expect(lyricPayload['current'], '第一句');
      expect(lyricPayload['next'], '第二句');
      expect(lyricPayload['isPlaying'], isTrue);
      // 双行交替高亮标志随歌词一起下发（子窗据此决定哪一行带动画进度）。
      expect(lyricPayload['activeOnBottom'], isTrue);

      final settingsPushes = pushesOf('updateSettings');
      expect(settingsPushes, hasLength(1));
      expect(
        (pushPayload(settingsPushes.single)['fontSize'] as num).toDouble(),
        28.0,
      );
    });

    test('windowClosed 复位门控，重建子窗需新一轮 overlayReady 握手', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      final bridge = WindowsDesktopLyricsBridge();
      await bridge.show(title: '标题', artist: '歌手');

      // 首轮握手前：推送只更新缓存，不产生通道调用。
      await bridge.updateLyrics(current: 'A', next: 'B', activeOnBottom: false);
      expect(pushesOf('updateLyric'), isEmpty);

      // 首轮握手：补发当时缓存。
      await simulateChildMessage(binding, 'overlayReady');
      expect(pushesOf('updateLyric'), hasLength(1));
      expect(pushPayload(pushesOf('updateLyric').single)['current'], 'A');

      // 用户手动关闭子窗：就绪门控与可见性同步复位。
      await simulateChildMessage(binding, 'windowClosed');
      expect(bridge.isVisible, isFalse);

      // 重新展示（重建子窗）：新引擎握手前推送仍被门控（缓存已更新为 C）。
      final reshow = await bridge.show(title: '标题', artist: '歌手');
      expect(reshow, isTrue);
      await bridge.updateLyrics(current: 'C', next: 'D', activeOnBottom: false);
      expect(pushesOf('updateLyric'), hasLength(1));

      // 新一轮握手后补发最新缓存。
      await simulateChildMessage(binding, 'overlayReady');
      expect(pushesOf('updateLyric'), hasLength(2));
      final latest = pushesOf('updateLyric').last;
      expect(pushPayload(latest)['current'], 'C');
    });

    test('已展示时重复 show 复用旧窗，就绪状态不被误重置', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      final bridge = WindowsDesktopLyricsBridge();
      await bridge.show(title: '标题', artist: '歌手');
      // 首轮握手：空缓存也照常补发一次（以此次数为基线）。
      await simulateChildMessage(binding, 'overlayReady');
      final baseline = pushesOf('updateLyric').length;
      expect(baseline, 1);

      await bridge.updateLyrics(
        current: '第一句',
        next: '第二句',
        activeOnBottom: true,
      );
      expect(pushesOf('updateLyric').length, baseline + 1);

      // 重复 show：走复用分支并直接推送（若误重置门控，此处不会再推送）。
      final again = await bridge.show(title: '标题', artist: '歌手');
      expect(again, isTrue);
      expect(pushesOf('updateLyric').length, baseline + 2);
      expect(pushPayload(pushesOf('updateLyric').last)['current'], '第一句');
    });

    test('updatePlayState 走专用消息，不重发会清进度的 updateLyric', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      final bridge = WindowsDesktopLyricsBridge();
      await bridge.show(title: '标题', artist: '歌手');
      await bridge.updateLyrics(
        current: '第一句',
        next: '第二句',
        activeOnBottom: false,
      );
      await simulateChildMessage(binding, 'overlayReady');
      outgoing.clear();

      // 播放态变化必须走专用 updatePlayState 消息：复用 updateLyric 的话，
      // 子窗的"换句重置进度"会顺带清掉当前句已唱的逐字高亮。
      await bridge.updatePlayState(isPlaying: false);
      expect(pushesOf('updatePlayState'), hasLength(1));
      expect(
        pushPayload(pushesOf('updatePlayState').single)['isPlaying'],
        isFalse,
      );
      expect(pushesOf('updateLyric'), isEmpty);

      // 换句仍走 updateLyric 全量推送（isPlaying 随歌词一起下发）。
      await bridge.updateLyrics(
        current: '第三句',
        next: '第四句',
        activeOnBottom: true,
      );
      expect(pushesOf('updateLyric'), hasLength(1));
      expect(pushPayload(pushesOf('updateLyric').single)['current'], '第三句');
      expect(pushPayload(pushesOf('updateLyric').single)['isPlaying'], isFalse);
    });

    test('setLyricsLocked 转发回调；主窗处理后的 updateSettings 回推子窗', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      final reported = <bool>[];
      final bridge = WindowsDesktopLyricsBridge(onLockChanged: reported.add);
      await bridge.show(title: '标题', artist: '歌手');
      await simulateChildMessage(binding, 'overlayReady');
      outgoing.clear();

      // 子窗工具栏锁定按钮上报 setLyricsLocked=true → 主窗回调。
      await simulateChildMessage(binding, 'setLyricsLocked', true);
      expect(reported, [true]);

      // 模拟主窗侧（PlayerController）处理回调：落盘 + 回推新设置，
      // 子窗不本地直改锁定状态，统一经 updateSettings 重建。
      await bridge.updateSettings(const DesktopLyricsSettings(locked: true));
      final pushes = pushesOf('updateSettings');
      expect(pushes, hasLength(1));
      expect(pushPayload(pushes.single)['locked'], isTrue);

      // 子窗请求解锁同样转发。
      await simulateChildMessage(binding, 'setLyricsLocked', false);
      expect(reported, [true, false]);
    });

    test(
      'updateKaraokeProgress 就绪时推送 updateProgress，未就绪时缓存并由 overlayReady 补发',
      () async {
        final binding = TestDefaultBinaryMessengerBinding.instance;
        setUpMultiWindowMocks(binding);
        addTearDown(() => clearMultiWindowMocks(binding));

        final bridge = WindowsDesktopLyricsBridge();
        await bridge.show(title: '标题', artist: '歌手');

        // 未就绪时调用 updateKaraokeProgress：只更新缓存，不推送
        await bridge.updateKaraokeProgress(
          progress: 0.35,
          lineDuration: const Duration(seconds: 4),
          isPlaying: true,
        );
        expect(pushesOf('updateProgress'), isEmpty);

        // overlayReady 握手后补发缓存进度
        await simulateChildMessage(binding, 'overlayReady');
        final progressPushes = pushesOf('updateProgress');
        expect(progressPushes, hasLength(1));
        final payload = pushPayload(progressPushes.single);
        expect(payload['progress'], 0.35);
        expect(payload['isPlaying'], isTrue);

        // 就绪后再次调用：立即推送
        await bridge.updateKaraokeProgress(
          progress: 0.75,
          lineDuration: const Duration(seconds: 4),
          isPlaying: false,
        );
        expect(pushesOf('updateProgress'), hasLength(2));
        final nextPayload = pushPayload(pushesOf('updateProgress').last);
        expect(nextPayload['progress'], 0.75);
        expect(nextPayload['isPlaying'], isFalse);
      },
    );

    test('子窗发送 updateOverlaySettings 触发 onSettingsChanged 回调且正确反序列化', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      final settingsList = <DesktopLyricsSettings>[];
      final bridge = WindowsDesktopLyricsBridge(
        onSettingsChanged: settingsList.add,
      );
      await bridge.show(title: '标题', artist: '歌手');
      await simulateChildMessage(binding, 'overlayReady');

      await simulateChildMessage(
        binding,
        'updateOverlaySettings',
        <String, dynamic>{
          'fontSize': 32.0,
          'opacity': 0.6,
          'singleLine': false,
          'alignment': 'left',
          'playedTextColor': 0xFFFF0000,
          'unplayedTextColor': 0xFF00FF00,
        },
      );

      expect(settingsList, hasLength(1));
      final received = settingsList.single;
      expect(received.fontSize, 32.0);
      expect(received.opacity, 0.6);
      expect(received.singleLine, isFalse);
      expect(received.alignment, 'left');
      expect(received.playedTextColor, 0xFFFF0000);
      expect(received.unplayedTextColor, 0xFF00FF00);
    });

    test('子窗发送 openLyricsSettings 触发 onOpenSettings 回调', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      setUpMultiWindowMocks(binding);
      addTearDown(() => clearMultiWindowMocks(binding));

      var openSettingsTriggered = false;
      final bridge = WindowsDesktopLyricsBridge(
        onOpenSettings: () {
          openSettingsTriggered = true;
        },
      );
      await bridge.show(title: '标题', artist: '歌手');
      await simulateChildMessage(binding, 'overlayReady');

      await simulateChildMessage(binding, 'openLyricsSettings');
      expect(openSettingsTriggered, isTrue);
    });

    test(
      '收藏红心：updateLikeState 未就绪只缓存（随建窗参数/握手补发），子窗 toggleLike 带 hash 转发',
      () async {
        final binding = TestDefaultBinaryMessengerBinding.instance;
        setUpMultiWindowMocks(binding);
        addTearDown(() => clearMultiWindowMocks(binding));

        final toggled = <String>[];
        final bridge = WindowsDesktopLyricsBridge(onToggleLike: toggled.add);

        // 建窗前已知道收藏态：随 createWindow 初始参数下发。
        await bridge.updateLikeState(
          liked: true,
          canLike: true,
          songHash: 'hash-a',
        );
        await bridge.show(title: '标题', artist: '歌手');
        final createCall = windowControlCalls.firstWhere(
          (call) => call.method == 'createWindow',
        );
        final initialArgs =
            jsonDecode(createCall.arguments as String) as Map<String, dynamic>;
        expect(initialArgs['liked'], isTrue);
        expect(initialArgs['canLike'], isTrue);
        expect(initialArgs['songHash'], 'hash-a');

        // 就绪前再变：只进缓存，不产生通道调用。
        await bridge.updateLikeState(
          liked: false,
          canLike: true,
          songHash: 'hash-a',
        );
        expect(pushesOf('updateLikeState'), isEmpty);

        // 握手后补发最新缓存。
        await simulateChildMessage(binding, 'overlayReady');
        final likePushes = pushesOf('updateLikeState');
        expect(likePushes, hasLength(1));
        expect(pushPayload(likePushes.single)['liked'], isFalse);
        expect(pushPayload(likePushes.single)['canLike'], isTrue);
        expect(pushPayload(likePushes.single)['songHash'], 'hash-a');

        // 子窗红心：带点击时刻的歌曲 hash 上报，由主窗校验后切换收藏。
        await simulateChildMessage(binding, 'toggleLike', 'hash-a');
        expect(toggled, ['hash-a']);

        // 就绪后变化立即推送。
        await bridge.updateLikeState(
          liked: true,
          canLike: true,
          songHash: 'hash-a',
        );
        expect(pushesOf('updateLikeState'), hasLength(2));
        expect(
          pushPayload(pushesOf('updateLikeState').last)['liked'],
          isTrue,
        );
      },
    );
  });

  group('锁定态纯歌词子树（QQ 音乐式全穿透）', () {
    final contentKey = GlobalKey();

    Future<void> pumpContent(
      WidgetTester tester, {
      required DesktopLyricsSettings settings,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: KeyedSubtree(
            key: contentKey,
            child: DesktopLyricsOverlayContent(
              settings: settings,
              current: '第一句歌词',
              next: '第二句歌词',
              isPlaying: true,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pump();
    }

    testWidgets('锁定：只渲染歌词文字与悬浮解锁胶囊，无播控工具栏', (tester) async {
      await pumpContent(
        tester,
        settings: const DesktopLyricsSettings(locked: true, singleLine: false),
      );

      // 歌词文字仍在（含下一句）。
      expect(find.text('第一句歌词'), findsWidgets);
      expect(find.text('第二句歌词'), findsWidgets);

      // 无工具栏 Tooltip。
      final content = find.byKey(contentKey);
      expect(
        find.descendant(of: content, matching: find.byType(Tooltip)),
        findsNothing,
      );
      // 悬浮播控栏全部图标在锁定子树中一律不存在。
      const playbackToolbarIcons = [
        Icons.lock_open_rounded,
        Icons.close_rounded,
        Icons.play_arrow_rounded,
        Icons.pause_rounded,
        Icons.skip_previous_rounded,
        Icons.skip_next_rounded,
        Icons.settings_rounded,
      ];
      expect(
        find.descendant(
          of: content,
          matching: find.byWidgetPredicate(
            (w) => w is Icon && playbackToolbarIcons.contains(w.icon),
          ),
        ),
        findsNothing,
      );
      // 包含解锁胶囊（Icons.lock_rounded + 解锁文字），初始透明度为 0.0
      expect(find.text('解锁'), findsOneWidget);
      final opacityWidget = tester.widget<AnimatedOpacity>(
        find.descendant(of: content, matching: find.byType(AnimatedOpacity)),
      );
      expect(opacityWidget.opacity, 0.0);
    });

    testWidgets('未锁定：保留工具栏与锁按钮（悬停 UI 只属于非锁定态）', (tester) async {
      await pumpContent(tester, settings: const DesktopLyricsSettings());

      expect(find.text('第一句歌词'), findsWidgets);
      expect(find.byType(Tooltip), findsWidgets);
      expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    });
  });

  group('applyDesktopLyricsPassthrough 锁定即穿透', () {
    const windowManagerChannel = MethodChannel('window_manager');

    test('locked ⇒ setIgnoreMouseEvents(true)；解锁不整体开启（交由区域轮询）', () async {
      final binding = TestDefaultBinaryMessengerBinding.instance;
      final ignoreCalls = <bool>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowManagerChannel,
        (call) async {
          if (call.method == 'setIgnoreMouseEvents') {
            final args = call.arguments as Map;
            ignoreCalls.add(args['ignore'] as bool);
          }
          return null;
        },
      );
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windowManagerChannel,
          null,
        ),
      );

      // 锁定即全穿透：不再受旧 passthrough 字段影响。
      await applyDesktopLyricsPassthrough(
        const DesktopLyricsSettings(locked: true, passthrough: false),
      );
      await applyDesktopLyricsPassthrough(
        const DesktopLyricsSettings(locked: true, passthrough: true),
      );
      // 解锁：不再整体开启接收 —— 窗口常驻展开高度后上方菜单带平时必须
      // 穿透（不挡下层应用点击），命中区域由未锁定态的光标轮询管理。
      await applyDesktopLyricsPassthrough(
        const DesktopLyricsSettings(locked: false),
      );

      expect(ignoreCalls, [true, true]);
    });
  });

  group('OverlayPassthroughScheduler（穿透延迟到窗口显示后）', () {
    test('显示前只登记不施加，markShown 后 flushPending 施加最后一笔', () async {
      final applied = <bool>[];
      final scheduler = OverlayPassthroughScheduler(
        onApply: (settings) async => applied.add(settings.locked),
      );

      // 窗口隐藏期间（插件创建子窗后默认 SW_HIDE）到达的设置：
      // 只登记，绝不触碰原生层（隐藏期加 WS_EX_LAYERED 会让内容面
      // 永久空白——锁定重开后歌词消失的根因）。
      await scheduler.apply(const DesktopLyricsSettings(locked: true));
      await scheduler.apply(const DesktopLyricsSettings(locked: false));
      await scheduler.apply(const DesktopLyricsSettings(locked: true));
      expect(applied, isEmpty);

      scheduler.markShown();
      await scheduler.flushPending();
      expect(applied, [true]);
    });

    test('markShown 之后的 apply 立即施加（工具栏解锁/重锁路径）', () async {
      final applied = <bool>[];
      final scheduler = OverlayPassthroughScheduler(
        onApply: (settings) async => applied.add(settings.locked),
      );
      scheduler.markShown();

      await scheduler.apply(const DesktopLyricsSettings(locked: true));
      await scheduler.apply(const DesktopLyricsSettings(locked: false));
      expect(applied, [true, false]);

      // 无遗留 pending。
      await scheduler.flushPending();
      expect(applied, [true, false]);
    });
  });

  group('歌词主体高度自适应（防溢出黄黑条纹）', () {
    // 悬浮窗固定 780x88：系统字体缩放（make text bigger）或设置页大字号
    // （上限 48sp）下两行总高可能超过窗高。修复前 Column 直接溢出，
    // 窗口底部常驻 RenderFlex 黄黑条纹。
    Future<void> pumpOverlay(
      WidgetTester tester, {
      required DesktopLyricsSettings settings,
      double textScale = 1.0,
      double progress = 0.0,
    }) async {
      const windowSize = Size(
        WindowsDesktopLyricsBridge.overlayWidth,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );
      tester.view.physicalSize = windowSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: const Size(
              WindowsDesktopLyricsBridge.overlayWidth,
              WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
            ),
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            home: DesktopLyricsOverlayContent(
              settings: settings,
              current: '当前句歌词内容',
              next: '下一句歌词内容',
              isPlaying: true,
              progress: progress,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();
    }

    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('锁定态 textScale=$scale 不溢出', (tester) async {
        await pumpOverlay(
          tester,
          settings: const DesktopLyricsSettings(locked: true),
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('锁定态设置页最大字号 48sp 不溢出', (tester) async {
      await pumpOverlay(
        tester,
        settings: const DesktopLyricsSettings(locked: true, fontSize: 48),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('当前句歌词内容'), findsWidgets);
    });

    testWidgets('未锁定态悬停卡片内同样不溢出（48sp + 1.5 倍缩放）', (tester) async {
      await pumpOverlay(
        tester,
        settings: const DesktopLyricsSettings(locked: false, fontSize: 48),
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('锁定态歌词文字无双黄下划线（decoration 为 none 且具备 Material 祖先）', (
      tester,
    ) async {
      await pumpOverlay(
        tester,
        settings: const DesktopLyricsSettings(locked: true),
      );
      final textWidget = tester.widget<Text>(find.text('当前句歌词内容').first);
      expect(textWidget.style?.decoration, TextDecoration.none);
      expect(find.byType(Material), findsWidgets);
    });
  });

  group('桌面歌词排版（单行居中与 QQ 音乐双行交错）', () {
    Future<void> pumpCustomOverlay(
      WidgetTester tester, {
      required DesktopLyricsSettings settings,
      required String current,
      required String next,
      double progress = 0.0,
      bool activeOnBottom = false,
    }) async {
      const windowSize = Size(
        WindowsDesktopLyricsBridge.overlayWidth,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );
      tester.view.physicalSize = windowSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(
              WindowsDesktopLyricsBridge.overlayWidth,
              WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
            ),
          ),
          child: MaterialApp(
            home: DesktopLyricsOverlayContent(
              settings: settings,
              current: current,
              next: next,
              isPlaying: true,
              progress: progress,
              activeOnBottom: activeOnBottom,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// 歌词主体所在的 Column（限定在卡片带内：菜单常驻菜单带后，
    /// 树里还有菜单自己的 Column，不能直接按类型找；卡片带是全树唯一
    /// bottom: 0 的 Positioned，高度随模式/字号动态故不比对固定值）。
    final lyricsColumnFinder = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is Positioned && w.bottom == 0.0,
      ),
      matching: find.byType(Column),
    );

    testWidgets('单行模式 (singleLine: true)：仅渲染当前句，不渲染下一句', (tester) async {
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: true),
        current: '当前句歌词内容',
        next: '下一句歌词内容',
      );
      expect(find.text('当前句歌词内容'), findsWidgets);
      expect(find.text('下一句歌词内容'), findsNothing);

      final karaokeLines = tester
          .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
          .toList();
      expect(karaokeLines.length, 1);
      expect(karaokeLines.first.text, '当前句歌词内容');
      expect(karaokeLines.first.fontWeight, FontWeight.bold);
    });

    testWidgets('歌词显式复用主窗字体族与 CJK 回退链（子窗独立引擎不继承主题）', (
      tester,
    ) async {
      // 桌面歌词子窗是独立 Flutter 引擎：Windows 上必须显式带上主窗字体，
      // 否则中文字形逐字落到不同系统回退字体（「字体没覆盖全」）。
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await pumpCustomOverlay(
          tester,
          settings: const DesktopLyricsSettings(singleLine: true),
          current: '当前句歌词内容',
          next: '',
        );

        final line = tester.widget<LyricsKaraokeLine>(
          find.byType(LyricsKaraokeLine),
        );
        expect(line.fontFamily, AppTheme.windowsFontFamily);
        expect(line.fontFamilyFallback, AppTheme.fontFamilyFallback);
      } finally {
        // 测试框架会在测试体结束时校验 foundation 调试变量已复位。
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('双行交错模式 (singleLine: false)：当前句居左交错，下一句居右交错', (tester) async {
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: false),
        current: '当前句歌词内容',
        next: '下一句歌词内容',
      );
      expect(find.text('当前句歌词内容'), findsWidgets);
      expect(find.text('下一句歌词内容'), findsWidgets);

      final karaokeLines = tester
          .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
          .toList();
      expect(karaokeLines.length, 2);

      final currentLine = karaokeLines[0];
      final nextLine = karaokeLines[1];

      expect(currentLine.text, '当前句歌词内容');
      expect(currentLine.alignment, TextAlign.left);
      expect(currentLine.fontWeight, FontWeight.bold);

      expect(nextLine.text, '下一句歌词内容');
      expect(nextLine.alignment, TextAlign.right);
      expect(nextLine.progress, 0.0);

      final column = tester.widget<Column>(lyricsColumnFinder);
      final line1Align = column.children[0] as Align;
      final line2Align = column.children[2] as Align;
      expect(line1Align.alignment, Alignment.centerLeft);
      expect(line2Align.alignment, Alignment.centerRight);
    });

    testWidgets('双行交错模式 (singleLine: false)：上行原字号、下行 ×0.9 错落', (tester) async {
      const fontSize = 24.0;
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(
          singleLine: false,
          fontSize: fontSize,
        ),
        current: '当前句歌词内容',
        next: '下一句歌词内容',
      );

      final karaokeLines = tester
          .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
          .toList();
      expect(karaokeLines.length, 2);
      final currentLine = karaokeLines[0];
      final nextLine = karaokeLines[1];

      // 字号按行位置错落：上行（当前句）取设置字号原值，下行（下一句）
      // 打 dualLineStaggerFactor 折扣；不再乘历史 0.82（窗口高度已随
      // 字号动态增长，大字号双行不再被 FittedBox 压扁）。
      expect(currentLine.fontWeight, FontWeight.bold);
      expect(nextLine.fontWeight, FontWeight.bold);
      expect(currentLine.fontSize, closeTo(fontSize, 0.001));
      expect(
        nextLine.fontSize,
        closeTo(
          fontSize * WindowsDesktopLyricsBridge.dualLineStaggerFactor,
          0.001,
        ),
      );
      // 基础（未播放）色 RGB 一致，"下一句"轻度弱化（0.85）但保持可读，
      // 不再叠 textOpacity 折扣（背景全透明的悬浮窗上双重压暗会看不清）。
      expect(currentLine.unplayedColor.r, nextLine.unplayedColor.r);
      expect(currentLine.unplayedColor.g, nextLine.unplayedColor.g);
      expect(currentLine.unplayedColor.b, nextLine.unplayedColor.b);
      expect(currentLine.unplayedColor.a, closeTo(1.0, 0.001));
      expect(nextLine.unplayedColor.a, closeTo(0.85, 0.001));
      expect(currentLine.textOpacity, 1.0);
      expect(nextLine.textOpacity, 1.0);
    });

    testWidgets('双行行字号随行位置恒定：乒乓换句（activeOnBottom 翻转）不跳字号', (tester) async {
      Future<List<double>> pumpAndCollect({required bool activeOnBottom}) async {
        await pumpCustomOverlay(
          tester,
          settings: const DesktopLyricsSettings(singleLine: false, fontSize: 48),
          current: '当前句歌词内容',
          next: '下一句歌词内容',
          activeOnBottom: activeOnBottom,
        );
        return tester
            .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
            .map((line) => line.fontSize)
            .toList();
      }

      // 正在唱的句在哪一行，哪一行就带该行的字号——行字号只由行位置
      // 决定，换句瞬间正在唱的文字不会变大变小（历史 0.85/0.75 按角色
      // 定字号的观感问题）。
      final topActive = await pumpAndCollect(activeOnBottom: false);
      expect(topActive[0], closeTo(48, 0.001));
      expect(topActive[1], closeTo(48 * 0.9, 0.001));

      final bottomActive = await pumpAndCollect(activeOnBottom: true);
      expect(bottomActive[0], closeTo(48, 0.001));
      expect(bottomActive[1], closeTo(48 * 0.9, 0.001));
    });

    testWidgets('双行交替高亮：当前句在下行时，上行让位给下一句（文字不搬家）', (tester) async {
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: false),
        current: '当前句歌词内容',
        next: '下一句歌词内容',
        progress: 0.5,
        activeOnBottom: true,
      );

      final karaokeLines = tester
          .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
          .toList();
      expect(karaokeLines.length, 2);

      // 上行 = 下一句（未播放、轻度弱化、无进度），下行 = 当前句（带动画进度）
      final topLine = karaokeLines[0];
      final bottomLine = karaokeLines[1];
      expect(topLine.text, '下一句歌词内容');
      expect(topLine.progress, 0.0);
      expect(topLine.unplayedColor.a, closeTo(0.85, 0.001));
      expect(bottomLine.text, '当前句歌词内容');
      expect(bottomLine.progress, 0.5);
      expect(bottomLine.unplayedColor.a, closeTo(1.0, 0.001));

      // 交错锚点不随高亮位置变化：上行恒居左、下行恒居右
      final column = tester.widget<Column>(lyricsColumnFinder);
      expect((column.children[0] as Align).alignment, Alignment.centerLeft);
      expect((column.children[2] as Align).alignment, Alignment.centerRight);

      // 高亮交替而文字位置不变：两次换句后"当前句"仍在下行同一位置
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: false),
        current: '当前句歌词内容',
        next: '下一句歌词内容',
        progress: 0.9,
        activeOnBottom: true,
      );
      final afterScroll = tester
          .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
          .toList();
      expect(afterScroll.length, 2);
      expect(afterScroll[1].text, '当前句歌词内容');
      expect(afterScroll[1].progress, 0.9);
    });

    testWidgets('双行对齐：居中/左/右时两行同侧锚点；split 时上下分居两侧', (tester) async {
      Future<void> expectDualAnchors({
        required String alignment,
        required Alignment expectedTop,
        required Alignment expectedBottom,
        required TextAlign expectedTopText,
        required TextAlign expectedBottomText,
      }) async {
        await pumpCustomOverlay(
          tester,
          settings: DesktopLyricsSettings(
            singleLine: false,
            alignment: alignment,
          ),
          current: '当前句歌词内容',
          next: '下一句歌词内容',
        );
        final lines = tester
            .widgetList<LyricsKaraokeLine>(find.byType(LyricsKaraokeLine))
            .toList();
        expect(lines.length, 2);
        expect(lines[0].alignment, expectedTopText);
        expect(lines[1].alignment, expectedBottomText);
        final column = tester.widget<Column>(lyricsColumnFinder);
        expect((column.children[0] as Align).alignment, expectedTop);
        expect((column.children[2] as Align).alignment, expectedBottom);
      }

      await expectDualAnchors(
        alignment: DesktopLyricsAlignment.split,
        expectedTop: Alignment.centerLeft,
        expectedBottom: Alignment.centerRight,
        expectedTopText: TextAlign.left,
        expectedBottomText: TextAlign.right,
      );
      await expectDualAnchors(
        alignment: DesktopLyricsAlignment.center,
        expectedTop: Alignment.center,
        expectedBottom: Alignment.center,
        expectedTopText: TextAlign.center,
        expectedBottomText: TextAlign.center,
      );
      await expectDualAnchors(
        alignment: DesktopLyricsAlignment.left,
        expectedTop: Alignment.centerLeft,
        expectedBottom: Alignment.centerLeft,
        expectedTopText: TextAlign.left,
        expectedBottomText: TextAlign.left,
      );
      await expectDualAnchors(
        alignment: DesktopLyricsAlignment.right,
        expectedTop: Alignment.centerRight,
        expectedBottom: Alignment.centerRight,
        expectedTopText: TextAlign.right,
        expectedBottomText: TextAlign.right,
      );
    });

    testWidgets('歌词带顶部预留工具栏专属带：padding.top == lyricsTopInset，按钮区与歌词不重叠', (
      tester,
    ) async {
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: false),
        current: '当前句歌词内容',
        next: '下一句歌词内容',
      );

      // 歌词主体最外层的 Padding 必须预留顶部工具栏带高度
      final bodyPaddingFinder = find.byWidgetPredicate(
        (w) =>
            w is Padding &&
            w.padding ==
                const EdgeInsets.only(
                  top: WindowsDesktopLyricsBridge.lyricsTopInset,
                  bottom: 2.0,
                  left: 24.0,
                  right: 24.0,
                ),
      );
      expect(bodyPaddingFinder, findsOneWidget);

      // 工具栏按钮（30px 高、top 2）底边 32 < 歌词带顶边 36 → 不重叠
      const toolbarButtonSize = 30.0;
      const toolbarTop = 2.0;
      expect(
        toolbarTop + toolbarButtonSize <=
            WindowsDesktopLyricsBridge.lyricsTopInset,
        isTrue,
      );
    });

    testWidgets('修改 progress 更新 DesktopLyricsOverlayContent 变色进度', (
      tester,
    ) async {
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: true),
        current: '变色测试',
        next: '',
        progress: 0.25,
      );

      var karaokeLine = tester.widget<LyricsKaraokeLine>(
        find.byType(LyricsKaraokeLine),
      );
      expect(karaokeLine.progress, 0.25);

      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: true),
        current: '变色测试',
        next: '',
        progress: 0.75,
      );

      karaokeLine = tester.widget<LyricsKaraokeLine>(
        find.byType(LyricsKaraokeLine),
      );
      expect(karaokeLine.progress, 0.75);
    });

    testWidgets('单行模式下 settings.alignment 生效', (tester) async {
      for (final alignStr in ['left', 'right', 'center']) {
        final expected = alignStr == 'left'
            ? TextAlign.left
            : (alignStr == 'right' ? TextAlign.right : TextAlign.center);
        await pumpCustomOverlay(
          tester,
          settings: DesktopLyricsSettings(
            singleLine: true,
            alignment: alignStr,
          ),
          current: '对齐测试',
          next: '',
        );
        final line = tester.widget<LyricsKaraokeLine>(
          find.byType(LyricsKaraokeLine),
        );
        expect(line.alignment, expected);
      }
    });

    testWidgets('当前歌词为空时渲染“暂无歌词”', (tester) async {
      await pumpCustomOverlay(
        tester,
        settings: const DesktopLyricsSettings(singleLine: true),
        current: '',
        next: '',
      );

      expect(find.text('暂无歌词'), findsWidgets);
    });

    testWidgets('双行模式下 48sp 与 2.0 textScale 同样不溢出', (tester) async {
      tester.view.physicalSize = const Size(
        WindowsDesktopLyricsBridge.overlayWidth,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(
              WindowsDesktopLyricsBridge.overlayWidth,
              WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
            ),
            textScaler: TextScaler.linear(2.0),
          ),
          child: MaterialApp(
            home: DesktopLyricsOverlayContent(
              settings: const DesktopLyricsSettings(
                singleLine: false,
                fontSize: 48,
              ),
              current: '超大字号当前句歌词内容',
              next: '超大字号下一句歌词内容',
              isPlaying: true,
              progress: 0.5,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('悬浮工具栏快捷调节菜单（字号、配色、单双行）', () {
    Future<_QuickSettingsHarness> pumpQuickSettings(
      WidgetTester tester, {
      required Widget child,
      Future<dynamic>? Function(MethodCall call)? windowManagerHandler,
    }) async {
      tester.view.physicalSize = const Size(
        WindowsDesktopLyricsBridge.overlayWidth,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      var cursor = const Offset(390, 340);
      const windowManagerChannel = MethodChannel('window_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowManagerChannel, (call) async {
            if (windowManagerHandler != null) {
              final result = await windowManagerHandler(call);
              if (result != null) return result;
            }
            if (call.method == 'getCursorScreenPoint') {
              // vendored window_manager 返回 dx/dy/scale（scale=1 → 逻辑坐标原样）。
              return {'dx': cursor.dx, 'dy': cursor.dy, 'scale': 1.0};
            }
            if (call.method == 'getBounds' || call.method == 'getPosition') {
              return {
                'x': 0.0,
                'y': 0.0,
                'width': WindowsDesktopLyricsBridge.overlayWidth,
                'height':
                    WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(windowManagerChannel, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.transparent,
            body: Align(alignment: Alignment.topLeft, child: child),
          ),
        ),
      );
      // 首个轮询拍（80ms）让光标命中生效、工具栏淡入完成。
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpAndSettle();

      return _QuickSettingsHarness(moveCursor: (pos) => cursor = pos);
    }

    /// 菜单可见性 = 菜单带内「字体大小」文本所在 AnimatedOpacity 的值
    /// （菜单常驻菜单带、收起时以 opacity 0 隐藏）。
    double menuOpacity(WidgetTester tester) {
      final finder = find
          .ancestor(
            of: find.text('字体大小'),
            matching: find.byType(AnimatedOpacity),
          )
          .first;
      return tester.widget<AnimatedOpacity>(finder).opacity;
    }

    testWidgets('工具栏包含设置按钮 (Icons.settings_rounded)', (tester) async {
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );
      expect(find.byIcon(Icons.settings_rounded), findsOneWidget);
    });

    testWidgets('工具栏红心：可收藏 + 已收藏时实心粉色，点击上报主窗', (tester) async {
      var taps = 0;
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          canLike: true,
          isLiked: true,
          onToggleLike: () => taps++,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsNothing);
      final heart = tester.widget<Icon>(find.byIcon(Icons.favorite_rounded));
      expect(heart.color, const Color(0xFFFF5C8A));
      await tester.tap(find.byIcon(Icons.favorite_rounded));
      expect(taps, 1);
    });

    testWidgets('工具栏红心：可收藏 + 未收藏时空心', (tester) async {
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          canLike: true,
          isLiked: false,
          onToggleLike: () {},
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsNothing);
    });

    testWidgets('工具栏红心：不可收藏（未登录/本地歌/歌单未就绪）时隐藏', (tester) async {
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          canLike: false,
          isLiked: false,
          onToggleLike: () {},
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );
      expect(find.byIcon(Icons.favorite_border_rounded), findsNothing);
      expect(find.byIcon(Icons.favorite_rounded), findsNothing);
    });

    testWidgets('工具栏在卡片顶专属带内右下锚定，按钮尺寸扩大为 30x30 且图标尺寸为 20', (tester) async {
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );

      // 工具栏专属带贴卡片顶（窗口底上 88 = 专属带底边），高 36。
      final positionedToolbar = tester.widget<Positioned>(
        find
            .ancestor(
              of: find.byIcon(Icons.settings_rounded),
              matching: find.byType(Positioned),
            )
            .first,
      );
      expect(
        positionedToolbar.bottom,
        WindowsDesktopLyricsBridge.overlayLyricsHeight,
      );
      expect(
        positionedToolbar.height,
        WindowsDesktopLyricsBridge.lyricsTopInset,
      );

      // 工具栏在 IgnorePointer 内直接是 Align，不再有外层 DecoratedBox 半透黑色胶囊背景
      final toolbarRow = find
          .ancestor(
            of: find.byIcon(Icons.settings_rounded),
            matching: find.byType(Row),
          )
          .first;
      final ignorePointer = find
          .ancestor(of: toolbarRow, matching: find.byType(IgnorePointer))
          .first;
      final ignorePointerWidget = tester.widget<IgnorePointer>(ignorePointer);
      expect(ignorePointerWidget.child, isA<Align>());
      expect(
        find.descendant(
          of: ignorePointer,
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).borderRadius ==
                    BorderRadius.circular(10),
          ),
        ),
        findsNothing,
      );

      // 按钮尺寸扩大为 30x30
      final buttonContainers = tester.widgetList<AnimatedContainer>(
        find.descendant(
          of: toolbarRow,
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(buttonContainers.isNotEmpty, isTrue);
      for (final container in buttonContainers) {
        expect(container.constraints?.maxWidth, 30.0);
        expect(container.constraints?.maxHeight, 30.0);
      }

      // 工具栏播控与设置按钮默认图标统一为 20
      final icons = tester.widgetList<Icon>(
        find.descendant(of: toolbarRow, matching: find.byType(Icon)),
      );
      for (final icon in icons) {
        expect(icon.size, 20.0);
      }
    });

    testWidgets('点击设置按钮展开快捷调节菜单，再次点击或点击菜单带空白收起', (tester) async {
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );

      // 初始未展开：菜单常驻菜单带但隐藏（opacity 0）。
      expect(menuOpacity(tester), 0.0);

      // 点击设置按钮展开
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      expect(menuOpacity(tester), 1.0);
      expect(find.text('更多设置'), findsOneWidget);

      // 点击菜单带空白（窗口左上角属于菜单带）收起菜单
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(menuOpacity(tester), 0.0);
    });

    testWidgets('点击 [+] 或 [-] 触发字号调节回调并钳制在 [16, 40]', (tester) async {
      DesktopLyricsSettings? updatedSettings;

      await pumpQuickSettings(
        tester,
        child: StatefulBuilder(
          builder: (context, setState) {
            return DesktopLyricsOverlayContent(
              settings:
                  updatedSettings ??
                  const DesktopLyricsSettings(locked: false, fontSize: 24.0),
              current: '测试歌词',
              next: '',
              isPlaying: true,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
              onUpdateSettings: (s) => setState(() => updatedSettings = s),
            );
          },
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      // 当前字号 24
      expect(find.text('24'), findsOneWidget);

      // 点击 [+] -> 26
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      expect(updatedSettings?.fontSize, 26.0);
      expect(find.text('26'), findsOneWidget);

      // 点击 [-] -> 24
      await tester.tap(find.byIcon(Icons.remove));
      await tester.pumpAndSettle();
      expect(updatedSettings?.fontSize, 24.0);
      expect(find.text('24'), findsOneWidget);
    });

    testWidgets('点击歌词配色方案同步切换歌词色与高亮色', (tester) async {
      DesktopLyricsSettings? updatedSettings;

      await pumpQuickSettings(
        tester,
        child: StatefulBuilder(
          builder: (context, setState) {
            return DesktopLyricsOverlayContent(
              settings:
                  updatedSettings ?? const DesktopLyricsSettings(locked: false),
              current: '测试歌词',
              next: '',
              isPlaying: true,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
              onUpdateSettings: (s) => setState(() => updatedSettings = s),
            );
          },
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      // 默认配色命中「经典」方案（天蓝未播放 + 金黄已播放）。
      expect(
        DesktopLyricsColorScheme.matchFor(
          updatedSettings ?? const DesktopLyricsSettings(),
        )?.name,
        '经典',
      );

      // 点击「鎏金」方案：歌词色与高亮色同步变化（白词 + 金黄高亮）。
      final gilded = DesktopLyricsColorScheme.presets[1];
      expect(gilded.name, '鎏金');
      await tester.tap(find.byKey(ValueKey('scheme_${gilded.name}')));
      await tester.pumpAndSettle();

      expect(updatedSettings?.unplayedTextColor, gilded.unplayedTextColor);
      expect(updatedSettings?.textColor, gilded.unplayedTextColor);
      expect(updatedSettings?.playedTextColor, gilded.playedTextColor);

      // 再点「月白」：蓝灰词 + 纯白高亮。
      final mono = DesktopLyricsColorScheme.presets[5];
      expect(mono.name, '月白');
      await tester.tap(find.byKey(ValueKey('scheme_${mono.name}')));
      await tester.pumpAndSettle();

      expect(updatedSettings?.unplayedTextColor, mono.unplayedTextColor);
      expect(updatedSettings?.playedTextColor, mono.playedTextColor);
    });

    testWidgets('点击切换单/双行触发单双行切换回调', (tester) async {
      DesktopLyricsSettings? updatedSettings;

      await pumpQuickSettings(
        tester,
        child: StatefulBuilder(
          builder: (context, setState) {
            return DesktopLyricsOverlayContent(
              settings:
                  updatedSettings ??
                  const DesktopLyricsSettings(locked: false, singleLine: true),
              current: '测试歌词',
              next: '',
              isPlaying: true,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
              onUpdateSettings: (s) => setState(() => updatedSettings = s),
            );
          },
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      // 单行模式下文案为“切换双行”
      expect(find.text('切换双行'), findsOneWidget);
      await tester.tap(find.text('切换双行'));
      await tester.pumpAndSettle();

      expect(updatedSettings?.singleLine, isFalse);
      expect(find.text('切换单行'), findsOneWidget);

      // 再次点击切回单行
      await tester.tap(find.text('切换单行'));
      await tester.pumpAndSettle();
      expect(updatedSettings?.singleLine, isTrue);
    });

    testWidgets('点击更多设置触发 onOpenDetailedSettings 回调并关闭菜单', (tester) async {
      var openedDetailed = false;

      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
          onOpenDetailedSettings: () => openedDetailed = true,
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      expect(find.text('更多设置'), findsOneWidget);
      await tester.tap(find.text('更多设置'));
      await tester.pumpAndSettle();

      expect(openedDetailed, isTrue);
      // 菜单已淡出收起
      expect(menuOpacity(tester), 0.0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('菜单展开/收起零原生窗口几何调用（常驻高度，纯 Flutter 动画——防 DWM 拉伸闪帧回归）', (
      tester,
    ) async {
      final geometryCalls = <String>[];

      await pumpQuickSettings(
        tester,
        windowManagerHandler: (call) async {
          if (call.method == 'setSize' ||
              call.method == 'setBounds' ||
              call.method == 'setPosition') {
            geometryCalls.add(call.method);
          }
          return null;
        },
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );
      geometryCalls.clear();

      // 1. 展开菜单：不得触碰窗口几何（历史实现 setBounds 124↔296，
      //    DWM 拉伸旧帧即"点设置闪一下"的根因）。
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();
      expect(menuOpacity(tester), 1.0);
      expect(geometryCalls, isEmpty);

      // 2. 收起：同样零几何调用。
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(menuOpacity(tester), 0.0);
      expect(geometryCalls, isEmpty);

      // 3. 再展开后销毁组件：亦无防御性还原调用（窗口几何从未改变）。
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(geometryCalls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('常驻高度布局：卡片贴窗口底、菜单带在卡片上方、锚点与窗口总高无关', (tester) async {
      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      // 根容器恒为常驻窗口高度 408（容纳最大卡片；不读 MediaQuery，杜绝
      // metrics 竞态中间帧；原生窗口不随设置 resize，避免 DWM 撕裂）。
      final rootSizedBox = tester.widget<SizedBox>(
        find.descendant(
          of: find.byType(HoverableOverlay),
          matching: find.byType(SizedBox).first,
        ),
      );
      expect(
        rootSizedBox.height,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      // 歌词卡片贴窗口底（bottom: 0），默认设置下高 124。
      final lyricsCardFinder = find.descendant(
        of: find.byType(HoverableOverlay),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Positioned &&
              w.height ==
                  WindowsDesktopLyricsBridge.overlayHeightFor(
                    const DesktopLyricsSettings(locked: false),
                  ) &&
              w.bottom == 0.0,
        ),
      );
      expect(lyricsCardFinder, findsOneWidget);

      // 菜单带（含卡片伸缩预留死区）恒占窗口顶部（top: 0），底边恰为
      // 卡片顶：恒定窗口高 - 卡片带高。
      final menuBandFinder = find.descendant(
        of: find.byType(HoverableOverlay),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Positioned &&
              w.top == 0.0 &&
              w.height ==
                  WindowsDesktopLyricsBridge.overlayFixedWindowHeight -
                      WindowsDesktopLyricsBridge.overlayHeightFor(
                        const DesktopLyricsSettings(locked: false),
                      ),
        ),
      );
      expect(menuBandFinder, findsOneWidget);
      // 菜单内容在带内（淡入动画容器）。
      expect(find.byType(OverlayQuickSettingsMenu), findsOneWidget);
    });

    testWidgets('菜单展开后本窗失去前台焦点（点击别的软件）自动收起', (tester) async {
      var focused = true;

      await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
          appFocusedProvider: () async => focused,
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();
      expect(menuOpacity(tester), 1.0);

      // 第一轮轮询观察到"本窗是前台窗口"→ 武装失焦判定。
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(menuOpacity(tester), 1.0);

      // 用户点了别的软件：本窗不再是前台窗口 → 菜单自动收起。
      focused = false;
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(menuOpacity(tester), 0.0);
    });

    testWidgets('窗口从未获得前台焦点时不被误关，鼠标离开窗口超时后兜底收起', (tester) async {
      final harness = await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
          // 恒为 false：悬浮窗在不抢焦点的环境下 isFocused 永远不成立。
          appFocusedProvider: () async => false,
        ),
      );

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();

      // 多轮轮询后菜单仍在（没有被误判为"已失焦"而立刻关掉）。
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(menuOpacity(tester), 1.0);

      // 鼠标移出整个窗口：兜底计时器 800ms 后收起。
      harness.moveCursor(const Offset(1500, 300));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      expect(menuOpacity(tester), 0.0);
    });

    testWidgets('未锁定态命中区域轮询：卡片带解除穿透，菜单带平时穿透、展开期间可交互', (tester) async {
      final ignoreCalls = <bool>[];

      final harness = await pumpQuickSettings(
        tester,
        child: DesktopLyricsOverlayContent(
          settings: const DesktopLyricsSettings(locked: false),
          current: '测试歌词',
          next: '',
          isPlaying: true,
          onControlPlayback: (_) {},
          onToggleLock: (_) {},
          onClose: () {},
          ignoreMouseEventsSetter: (ignore) async => ignoreCalls.add(ignore),
        ),
      );
      ignoreCalls.clear();

      // 光标移出窗口 → 恢复穿透（菜单带不挡下层应用点击）。
      harness.moveCursor(const Offset(1500, 300));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ignoreCalls, isNotEmpty);
      expect(ignoreCalls.last, isTrue);

      // 光标回到卡片带 → 解除穿透（hover 卡片/工具栏/拖动）。
      // 卡片带 = 窗口底部 overlayHeightFor 高（默认设置 [284, 408]）。
      harness.moveCursor(const Offset(390, 340));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ignoreCalls.last, isFalse);

      // 光标进入菜单带/死区（菜单收起）→ 仍穿透。
      harness.moveCursor(const Offset(390, 100));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ignoreCalls.last, isTrue);

      // 菜单展开期间，光标在菜单带内也保持可交互（能点到菜单项）。
      // 先回卡片带让 hover 工具栏出现，才能点开菜单。
      harness.moveCursor(const Offset(390, 340));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpAndSettle();
      harness.moveCursor(const Offset(390, 100));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ignoreCalls.last, isFalse);
    });
  });

  group('clampOverlayOriginToVisibleAreas（拔显示器/屏幕外位置钳制，底边语义）', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);
    // 窗口完整矩形由底边反推：底边 - 窗口高（恒 408，非设置的函数）。
    Future<Offset> clamp(
      Offset origin,
      List<Rect> areas, {
      Offset fallback = const Offset(100, 100),
      double windowHeight = WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
    }) async =>
        WindowsDesktopLyricsBridge.clampOverlayOriginToVisibleAreas(
          origin,
          areas,
          fallback: fallback,
          windowHeight: windowHeight,
        );

    test('主屏内可见位置原样返回', () async {
      // 底边 (500, 900)：顶边 = 900 - 408 = 492，整窗在主屏内。
      final origin = await clamp(const Offset(500, 900), [primary]);
      expect(origin, const Offset(500, 900));
    });

    test('位置在已拔掉的副屏（屏幕外）→ 钳回主屏右下可见区', () async {
      final origin = await clamp(const Offset(3840, 2000), [primary]);
      // 右/下至少留 80px 可见（底边语义钳的是底边）。
      expect(origin.dx, primary.right - 80);
      expect(origin.dy, primary.bottom - 80);
    });

    test('与主屏仅数像素交集（DPI 换算贴边残余）→ 钳回可见区', () async {
      // 窗口宽 780：左沿 1915 只剩 5px 可见。
      final origin = await clamp(const Offset(1915, 500), [primary]);
      expect(origin.dx, primary.right - 80);
      expect(origin.dy, 500);
    });

    test('底边在屏内但可见不足 80px → 仍判不可见并钳回（底边语义回归）', () async {
      // 底边 (500, 79)：顶边 = 79 - 408 = -329，屏内只剩 79px < 80px
      // 可见阈值。旧顶边语义下 (500, 79) 会被误判为可见——底边语义的
      // 专属回归位。点钳制取安全带下沿：底边 = 区域顶 + 80。
      final origin = await clamp(const Offset(500, 79), [primary]);
      expect(origin.dx, 500);
      expect(origin.dy, primary.top + 80);
    });

    test('无显示器信息时返回 fallback（无从钳制）', () async {
      final origin = await clamp(
        const Offset(-5000, -5000),
        const <Rect>[],
      );
      expect(origin, const Offset(100, 100));
    });

    test('多显示器：副屏内可见位置不误钳', () async {
      const secondary = Rect.fromLTWH(1920, 0, 1920, 1080);
      final origin = await clamp(
        const Offset(2500, 900),
        [primary, secondary],
      );
      expect(origin, const Offset(2500, 900));
    });
  });

  group('降级路径（screenRetriever 不可用时的固定落点）', () {
    // screenRetriever 抛异常时 _initialFrame 拿不到显示器信息：钳制退化
    // （visibleAreas 为空时 clamp 原样返回 fallback），窗口按本组断言的
    // 固定原点落位，且该原点会经 clamp→loadStoredOverlayOrigin 回写进
    // prefs——必须是底边语义，否则窗口大半出屏、存量位置被回写成坏值。
    test('降级原点是底边语义：换算 frame 后窗口完整落在 (100, 100)', () {
      final frame = WindowsDesktopLyricsBridge.overlayFrameForBottomOrigin(
        WindowsDesktopLyricsBridge.overlayDegradedFallbackOrigin,
        scaleFactor: 1,
      );
      expect(frame.topLeft, const Offset(100, 100));
      expect(
        frame.size,
        const Size(
          WindowsDesktopLyricsBridge.overlayWidth,
          WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        ),
      );
    });

    test('高 DPI 下降级原点按显示器缩放整体放大仍不出屏', () {
      final frame = WindowsDesktopLyricsBridge.overlayFrameForBottomOrigin(
        WindowsDesktopLyricsBridge.overlayDegradedFallbackOrigin,
        scaleFactor: 1.5,
      );
      expect(frame.topLeft, const Offset(150, 150));
      expect(frame.height, 1.5 * WindowsDesktopLyricsBridge.overlayFixedWindowHeight);
    });
  });

  group('存量位置语义迁移（loadStoredOverlayOrigin）', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);
    const fallback = Offset(570, 624);

    Future<SharedPreferences> mockPrefs(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      return SharedPreferences.getInstance();
    }

    bool semanticsKeysAllSet(SharedPreferences prefs) =>
        prefs.getBool(WindowsDesktopLyricsBridge.windowInsetMigratedPrefKey) ==
            true &&
        prefs.getBool(WindowsDesktopLyricsBridge.windowTallMigratedPrefKey) ==
            true &&
        prefs.getBool(
              WindowsDesktopLyricsBridge.windowMenuProgressRowMigratedPrefKey,
            ) ==
            true &&
        prefs.getBool(
              WindowsDesktopLyricsBridge.windowBottomMigratedPrefKey,
            ) ==
            true;

    test('全新安装（无存量坐标）：不写坐标，但四枚语义键置位', () async {
      final prefs = await mockPrefs(<String, Object>{});

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      expect(origin, isNull, reason: '无存量位置时由调用方落主屏默认点');
      // 回归：全新安装的首次坐标由子窗落盘（拖动/关窗），语义键不置位
      // 会让第二次启动把它当迁移前旧值再减 248px。
      expect(semanticsKeysAllSet(prefs), isTrue);
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        isNull,
      );
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        isNull,
      );
    });

    test('迁移前旧语义（各键全 false）→ top 减 36+212 后按迁移（四）加 336 转底边', () async {
      final prefs = await mockPrefs(<String, Object>{
        WindowsDesktopLyricsBridge.windowLeftPrefKey: 400.0,
        WindowsDesktopLyricsBridge.windowTopPrefKey: 900.0,
      });

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      // 顶边链：900 - 36（工具栏带）- 212（常驻菜单带）= 652（固定 336 高
      // 窗口的顶边）；迁移（四）：底边 = 652 + 336 = 988。屏幕位置不变
      // （窗口底边本就是 652 + 336）。
      expect(origin, const Offset(400, 988));
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        400.0,
      );
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        988.0,
      );
      // 旧键冻结停写（保留仅供排查）。
      expect(prefs.getDouble(WindowsDesktopLyricsBridge.windowTopPrefKey), 900);
      expect(semanticsKeysAllSet(prefs), isTrue);
    });

    test('v3.0.7 存量（菜单带 172 已迁移）→ 只补减 212-172 再转底边', () async {
      final prefs = await mockPrefs(<String, Object>{
        WindowsDesktopLyricsBridge.windowLeftPrefKey: 400.0,
        WindowsDesktopLyricsBridge.windowTopPrefKey: 900.0,
        WindowsDesktopLyricsBridge.windowInsetMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowTallMigratedPrefKey: true,
      });

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      // 迁移（三）只补减菜单带增量 212 - 172 = 40 → 顶边 860；
      // 迁移（四）：底边 = 860 + 336 = 1196。
      expect(origin, const Offset(400, 1196));
      expect(semanticsKeysAllSet(prefs), isTrue);
    });

    test('固定高度存量（三键已置位）→ 迁移（四）转底边，幂等不重复迁移', () async {
      final prefs = await mockPrefs(<String, Object>{
        WindowsDesktopLyricsBridge.windowLeftPrefKey: 300.0,
        WindowsDesktopLyricsBridge.windowTopPrefKey: 700.0,
        WindowsDesktopLyricsBridge.windowInsetMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowTallMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowMenuProgressRowMigratedPrefKey: true,
      });

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      // 顶边 700 不再补偿 → 底边 = 700 + 336 = 1036。
      expect(origin, const Offset(300, 1036));
      expect(semanticsKeysAllSet(prefs), isTrue);

      // 第二次启动走底边快速路径：结果一致，不重复迁移。
      final second = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );
      expect(second, const Offset(300, 1036));
    });

    test('底边语义键已存在（新版自身落盘）→ 直接使用，旧键不再参与', () async {
      final prefs = await mockPrefs(<String, Object>{
        // 新键是当前事实；旧键是迁移遗留的陈值，必须被忽略。
        WindowsDesktopLyricsBridge.windowBottomLeftPrefKey: 500.0,
        WindowsDesktopLyricsBridge.windowBottomYPrefKey: 900.0,
        WindowsDesktopLyricsBridge.windowLeftPrefKey: 300.0,
        WindowsDesktopLyricsBridge.windowTopPrefKey: 700.0,
        WindowsDesktopLyricsBridge.windowInsetMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowTallMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowMenuProgressRowMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowBottomMigratedPrefKey: true,
      });

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      expect(origin, const Offset(500, 900));
      expect(prefs.getDouble(WindowsDesktopLyricsBridge.windowTopPrefKey), 700);
    });

    test('存量位置在已拔掉的副屏 → 底边钳回可见区并回写新键', () async {
      final prefs = await mockPrefs(<String, Object>{
        WindowsDesktopLyricsBridge.windowLeftPrefKey: 3840.0,
        WindowsDesktopLyricsBridge.windowTopPrefKey: 2000.0,
        WindowsDesktopLyricsBridge.windowInsetMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowTallMigratedPrefKey: true,
        WindowsDesktopLyricsBridge.windowMenuProgressRowMigratedPrefKey: true,
      });

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );

      expect(origin, Offset(primary.right - 80, primary.bottom - 80));
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        primary.right - 80,
      );
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        primary.bottom - 80,
      );
    });
  });

  group('桌面歌词位置持久化（子窗上报 → 主窗小文件落盘）', () {
    test('位置小文件读写往返；损坏内容按无记录处理（不抛）', () async {
      final dir = await Directory.systemTemp.createTemp('shiyin_overlay_pos_');
      addTearDown(() => dir.delete(recursive: true));
      final store = OverlayPositionStore(directoryProvider: () async => dir);

      expect(await store.read(), isNull, reason: '文件不存在 → 无记录');
      await store.write(const Offset(420, 880));
      expect(await store.read(), const Offset(420, 880));
      final file = File(
        '${dir.path}${Platform.pathSeparator}${OverlayPositionStore.fileName}',
      );
      expect(file.existsSync(), isTrue);
      file.writeAsStringSync('{bad json');
      expect(await store.read(), isNull, reason: '损坏文件按无记录处理');
    });

    test('子窗只上报 overlayPosition（底边语义），不直接写 prefs 或位置文件', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const channel = MethodChannel('window_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getBounds') {
              return <String, dynamic>{
                'x': 123.0,
                'y': 456.0,
                'width': WindowsDesktopLyricsBridge.overlayWidth,
                'height': WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final reports = <Map<String, dynamic>>[];
      _installOverlayPositionSink(
        TestDefaultBinaryMessengerBinding.instance,
        reports: reports,
        persist: false,
      );

      await persistOverlayWindowPosition();

      // 底边语义：bottom = 顶边 456 + 活窗口高度 408 = 864。
      expect(reports, [
        {'left': 123.0, 'bottom': 864.0},
      ]);
      // 子窗不得自己写 prefs / 位置文件：Windows 上主窗/子窗各缓存一份整
      // 文件快照，子窗写盘会被主窗下一次写盘用旧快照覆盖，且主窗缓存永远
      // 读不到。
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        isNull,
        reason: '子窗不得直接写 SharedPreferences',
      );
      expect(_positionStore.value, isNull);
      expect(_positionStore.writes, isEmpty);
    });

    test('主窗落盘子窗上报的活坐标写入独立位置小文件，不触碰大 prefs', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});

      await WindowsDesktopLyricsBridge.persistOverlayPosition(
        left: 123.0,
        bottom: 864.0,
      );

      expect(_positionStore.value, const Offset(123, 864));
      expect(_positionStore.writes, [const Offset(123, 864)]);
      // 不写 prefs：避免整份 prefs（可达 MB 级）同步写盘卡主窗 isolate，
      // 也不再有跨引擎整文件快照覆盖问题。
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        isNull,
      );
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        isNull,
      );
    });

    test('主窗不回包时上报 500ms 超时收尾，不阻塞关窗', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const channel = MethodChannel('window_manager');
      const windowEventChannel = MethodChannel(
        'mixin.one/flutter_multi_window_channel',
      );
      final binding = TestDefaultBinaryMessengerBinding.instance;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'getBounds') {
          return <String, dynamic>{
            'x': 100.0,
            'y': 200.0,
            'width': WindowsDesktopLyricsBridge.overlayWidth,
            'height': WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
          };
        }
        return null;
      });
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowEventChannel,
        (call) async => Completer<void>().future, // 主窗永不回包
      );
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windowEventChannel,
          null,
        );
      });

      final watch = Stopwatch()..start();
      await persistOverlayWindowPosition();
      watch.stop();

      // 超时后吞掉异常正常返回：关窗流程不会被主窗忙碌卡死。
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(350));
      expect(watch.elapsedMilliseconds, lessThan(3000));
    });

    test('全链路回归：首次落盘后第二次启动不再上跳 248px，且同会话重开能读到最新位置', () async {
      // 复现两条历史 bug 的最小链路：
      // (a) 全新安装 → 上报活坐标 → 第二次启动，旧实现会把现行语义坐标再
      //     迁移一遍，歌词整体上跳 36+212=248px；
      // (b) 同会话内拖动 → 关闭 → 再打开：旧实现恢复路径读不到新位置
      //     （总是回到启动时的落点）。
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const primary = Rect.fromLTWH(0, 0, 1920, 1080);
      const defaultOrigin = Offset(570, 624);
      const channel = MethodChannel('window_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getBounds') {
              return <String, dynamic>{
                'x': 400.0,
                'y': 700.0,
                'width': WindowsDesktopLyricsBridge.overlayWidth,
                'height': WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final reports = <Map<String, dynamic>>[];
      _installOverlayPositionSink(
        TestDefaultBinaryMessengerBinding.instance,
        reports: reports,
      );

      // 1) 首次启动：无存量坐标，用默认落点，只置位旧 prefs 语义键。
      final firstStart =
          await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
            visibleAreas: const [primary],
            fallback: defaultOrigin,
            windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
          );
      expect(firstStart, isNull);
      expect(_positionStore.value, isNull);

      // 2) 子窗上报活坐标 (400, 700)：底边 = 700 + 408 = 1108；主窗写入
      //    独立位置小文件（不触碰大 prefs）。
      await persistOverlayWindowPosition();
      expect(reports.single, {'left': 400.0, 'bottom': 1108.0});
      expect(_positionStore.value, const Offset(400, 1108));

      // 3) 同会话内重开（再走一次主窗恢复读取）：读到最新底边坐标。
      final secondStart =
          await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
            visibleAreas: const [primary],
            fallback: defaultOrigin,
            windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
          );
      expect(secondStart, const Offset(400, 1108));
    });
  });

  group('位置恢复：拿不到显示器信息时不得覆盖已存位置', () {
    const fallback = Offset(570, 624);
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);

    test('小文件位置在 visibleAreas 为空时原样返回、不回写 fallback', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      _positionStore.value = const Offset(500, 900);

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const <Rect>[],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        cardBandHeight: WindowsDesktopLyricsBridge.overlayHeight,
      );

      expect(origin, const Offset(500, 900));
      expect(_positionStore.value, const Offset(500, 900));
      expect(_positionStore.writes, isEmpty, reason: '不得用 fallback 覆盖');
    });

    test('旧 prefs 底边位置在 visibleAreas 为空时原样返回、prefs 不被改写', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        WindowsDesktopLyricsBridge.windowBottomLeftPrefKey: 500.0,
        WindowsDesktopLyricsBridge.windowBottomYPrefKey: 900.0,
        WindowsDesktopLyricsBridge.windowBottomMigratedPrefKey: true,
      });
      final prefs = await SharedPreferences.getInstance();

      final origin = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const <Rect>[],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        cardBandHeight: WindowsDesktopLyricsBridge.overlayHeight,
      );

      expect(origin, const Offset(500, 900));
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        500.0,
      );
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        900.0,
      );
      expect(_positionStore.value, isNull, reason: '无可见区时不迁移落盘');
    });

    test('旧 top 键迁移在 visibleAreas 为空时不写盘不置位，下次拿到可见区再正式迁移', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        WindowsDesktopLyricsBridge.windowLeftPrefKey: 400.0,
        WindowsDesktopLyricsBridge.windowTopPrefKey: 900.0,
      });
      final prefs = await SharedPreferences.getInstance();

      final degraded = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const <Rect>[],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        cardBandHeight: WindowsDesktopLyricsBridge.overlayHeight,
      );
      // 顶边 900 - 36 - 212 = 652；底边 = 652 + 336 = 988（仅内存结果）。
      expect(degraded, const Offset(400, 988));
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        isNull,
      );
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        isNull,
      );
      expect(
        prefs.getBool(WindowsDesktopLyricsBridge.windowBottomMigratedPrefKey),
        isNull,
        reason: '迁移未正式完成，语义键不得置位',
      );
      expect(_positionStore.value, isNull);

      // 下次拿到可见区：正式迁移并写入位置小文件。
      final normal = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [primary],
        fallback: fallback,
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        cardBandHeight: WindowsDesktopLyricsBridge.overlayHeight,
      );
      expect(normal, const Offset(400, 988));
      expect(_positionStore.value, const Offset(400, 988));
      expect(
        prefs.getBool(WindowsDesktopLyricsBridge.windowBottomMigratedPrefKey),
        isTrue,
      );
    });
  });

  group('主窗 overlayPosition 消息处理（跨引擎 prefs 修复）', () {
    const multiWindowChannel = MethodChannel('mixin.one/flutter_multi_window');
    const windowEventChannel = MethodChannel(
      'mixin.one/flutter_multi_window_channel',
    );
    const fakeWindowId = 9;

    test('收到子窗 overlayPosition：主窗写独立位置文件，重开恢复到新位置', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final binding = TestDefaultBinaryMessengerBinding.instance;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        multiWindowChannel,
        (call) async => call.method == 'createWindow' ? fakeWindowId : null,
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowEventChannel,
        (call) async => null,
      );
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          multiWindowChannel,
          null,
        );
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windowEventChannel,
          null,
        );
      });

      final bridge = WindowsDesktopLyricsBridge();
      expect(await bridge.show(title: '标题', artist: '歌手'), isTrue);

      const codec = StandardMethodCodec();
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        windowEventChannel.name,
        codec.encodeMethodCall(
          const MethodCall('overlayPosition', <String, dynamic>{
            'fromWindowId': fakeWindowId,
            'arguments': {'left': 420.0, 'bottom': 880.0},
          }),
        ),
        (ByteData? data) {},
      );

      expect(_positionStore.value, const Offset(420, 880));
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomLeftPrefKey),
        isNull,
        reason: '活位置不再写入大 prefs 文件',
      );

      // 同会话重开：主窗 loadStoredOverlayOrigin 从位置文件读到新位置。
      final restored = await WindowsDesktopLyricsBridge.loadStoredOverlayOrigin(
        visibleAreas: const [Rect.fromLTWH(0, 0, 1920, 1080)],
        fallback: const Offset(570, 968),
        windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        cardBandHeight: WindowsDesktopLyricsBridge.overlayHeight,
      );
      expect(restored, const Offset(420, 880));
    });

    test('快速关→开：旧窗迟到的 overlayPosition 仍落盘；旧窗 windowClosed 不算用户关闭且不残留', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      _positionStore.value = const Offset(500, 900);
      final binding = TestDefaultBinaryMessengerBinding.instance;
      final createCalls = <MethodCall>[];
      var nextWindowId = 100;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        multiWindowChannel,
        (call) async {
          if (call.method == 'createWindow') {
            createCalls.add(call);
            return nextWindowId++;
          }
          return null;
        },
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowEventChannel,
        (call) async => null,
      );
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          multiWindowChannel,
          null,
        );
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windowEventChannel,
          null,
        );
      });
      Future<void> simulate(
        int fromWindowId,
        String method, [
        dynamic arguments,
      ]) async {
        const codec = StandardMethodCodec();
        await binding.defaultBinaryMessenger.handlePlatformMessage(
          windowEventChannel.name,
          codec.encodeMethodCall(
            MethodCall(method, <String, dynamic>{
              'fromWindowId': fromWindowId,
              'arguments': arguments,
            }),
          ),
          (ByteData? data) {},
        );
      }

      var userClosedCount = 0;
      final bridge = WindowsDesktopLyricsBridge(
        onVisibilityChanged: ({required bool visible, required bool userClosed}) {
          if (userClosed) userClosedCount++;
        },
      );
      expect(await bridge.show(title: '标题', artist: '歌手'), isTrue);
      await bridge.hide(); // 窗口 100 进入关闭流程，主窗 _window 已清空
      expect(await bridge.show(title: '标题', artist: '歌手'), isTrue); // 新窗 101

      // 记忆位置随 createWindow 初始参数下发（底边左角逻辑坐标）：
      // 子窗据此做逻辑坐标恢复兜底，且不触碰任何 prefs/位置文件。
      final initialArgs =
          jsonDecode(createCalls.last.arguments as String)
              as Map<String, dynamic>;
      expect(initialArgs['restoreOrigin'], [500.0, 900.0]);

      // 旧窗 100 关闭漏斗迟到上报：新窗已就位也要接受（快速关→开不丢最后一笔）。
      await simulate(100, 'overlayPosition', <String, dynamic>{
        'left': 300.0,
        'bottom': 800.0,
      });
      expect(_positionStore.value, const Offset(300, 800));

      // 旧窗 windowClosed：既不算用户手动关闭，也不能清掉新窗状态。
      await simulate(100, 'windowClosed');
      expect(userClosedCount, 0);
      expect(bridge.isVisible, isTrue);

      // 旧窗收尾后已移出 closing 记录：再次迟到上报被忽略。
      await simulate(100, 'overlayPosition', <String, dynamic>{
        'left': 1.0,
        'bottom': 2.0,
      });
      expect(_positionStore.value, const Offset(300, 800));

      // 新窗 101 正常上报：接受。
      await simulate(101, 'overlayPosition', <String, dynamic>{
        'left': 310.0,
        'bottom': 810.0,
      });
      expect(_positionStore.value, const Offset(310, 810));
    });
  });

  group('首帧显示前先挂关闭拦截（防止快速连点开关堆出多个桌面歌词窗）', () {
    test('正常：preventClose 先于 show 完成，返回 true', () async {
      final order = <String>[];
      var closing = false;
      final shown = await showOverlayAfterPreventCloseArmed(
        isClosing: () => closing,
        preventClose: () async => order.add('preventClose'),
        show: () async => order.add('show'),
      );
      expect(shown, isTrue);
      expect(order, ['preventClose', 'show']);
    });

    test('preventClose 等待期间进入关闭流程：不得再 show', () async {
      var closing = false;
      final order = <String>[];
      final shown = await showOverlayAfterPreventCloseArmed(
        isClosing: () => closing,
        preventClose: () async {
          order.add('preventClose');
          // 模拟 setPreventClose 回包前主窗 hide 的 WM_CLOSE 已触发关闭漏斗。
          closing = true;
        },
        show: () async => order.add('show'),
      );
      expect(shown, isFalse);
      expect(order, ['preventClose'], reason: '已进入关闭漏斗后不能再 show');
    });

    test('调用前已处于关闭流程：preventClose 与 show 都不执行', () async {
      final order = <String>[];
      final shown = await showOverlayAfterPreventCloseArmed(
        isClosing: () => true,
        preventClose: () async => order.add('preventClose'),
        show: () async => order.add('show'),
      );
      expect(shown, isFalse);
      expect(order, isEmpty);
    });
  });

  group('锁定态靠近悬浮「🔒 解锁」胶囊与鼠标动态穿透', () {
    /// 卡片带顶边的全局坐标 = 窗口顶边 + (恒定窗口高 - 卡片带高)。
    ///
    /// 光标坐标全部由它推导：卡片带随设置在窗口内伸缩（窗口恒高）时不必
    /// 逐个改硬编码数字，测试也不至于因为窗口长高就假失败。
    double cardBandTop(Offset windowPos) =>
        windowPos.dy +
        (WindowsDesktopLyricsBridge.overlayFixedWindowHeight -
            WindowsDesktopLyricsBridge.overlayHeightFor(
              const DesktopLyricsSettings(locked: true),
            ));

    testWidgets('光标在窗口外时胶囊不可见 (opacity 0.0)', (tester) async {
      Offset? cursorPos = const Offset(0, 0);
      const windowPos = Offset(100, 100);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LockedLyricsBody(
              settings: const DesktopLyricsSettings(locked: true),
              current: '当前歌词',
              next: '下一句歌词',
              onToggleLock: (_) {},
              cursorPositionProvider: () async => cursorPos,
              windowPositionProvider: () async => windowPos,
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      // 80ms 定时轮询
      await tester.pump(const Duration(milliseconds: 80));

      final opacityFinder = find.descendant(
        of: find.byType(LockedLyricsBody),
        matching: find.byType(AnimatedOpacity),
      );
      expect(opacityFinder, findsOneWidget);
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 0.0);
    });

    testWidgets('光标移入窗口内时胶囊淡入可见 (opacity 1.0)', (tester) async {
      Offset? cursorPos = const Offset(0, 0);
      const windowPos = Offset(100, 100);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LockedLyricsBody(
              settings: const DesktopLyricsSettings(locked: true),
              current: '当前歌词',
              next: '下一句歌词',
              onToggleLock: (_) {},
              cursorPositionProvider: () async => cursorPos,
              windowPositionProvider: () async => windowPos,
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pump(const Duration(milliseconds: 80));
      final opacityFinder = find.descendant(
        of: find.byType(LockedLyricsBody),
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 0.0);

      // 光标移入卡片带内（卡片带 = 窗口底部 124 高，非胶囊横向范围 (200, …)）
      cursorPos = Offset(200, cardBandTop(windowPos) + 60);
      await tester.pump(const Duration(milliseconds: 80));
      // 推进 AnimatedOpacity 动画 180ms
      await tester.pump(const Duration(milliseconds: 180));

      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 1.0);
    });

    testWidgets('解锁胶囊锚定卡片顶专属带（bottom: 歌词带高度，高 36）且防遮挡', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LockedLyricsBody(
              settings: const DesktopLyricsSettings(locked: true),
              current: '当前歌词',
              next: '下一句歌词',
              onToggleLock: (_) {},
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      // 胶囊所在 Positioned = 卡片顶专属带：贴卡片顶（bottom = 歌词带高度 88），
      // 带高 lyricsTopInset(36)。
      final pillBandFinder = find.descendant(
        of: find.byType(LockedLyricsBody),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Positioned &&
              w.bottom == WindowsDesktopLyricsBridge.overlayLyricsHeight &&
              w.height == WindowsDesktopLyricsBridge.lyricsTopInset,
        ),
      );
      expect(pillBandFinder, findsOneWidget);

      final containerFinder = find.descendant(
        of: find.byType(LockedLyricsBody),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              (w.decoration as BoxDecoration?)?.borderRadius ==
                  BorderRadius.circular(12.0),
        ),
      );
      expect(containerFinder, findsOneWidget);
      final container = tester.widget<Container>(containerFinder);
      expect(container.constraints?.maxHeight, 24.0);
      expect(container.constraints?.maxWidth, 84.0);
    });

    testWidgets('光标悬浮在胶囊上时触发 setIgnoreMouseEvents(false)', (tester) async {
      const windowPos = Offset(100, 100);
      Offset? cursorPos = Offset(200, cardBandTop(windowPos) + 60);
      final mouseEventsCalls = <bool>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LockedLyricsBody(
              settings: const DesktopLyricsSettings(locked: true),
              current: '当前歌词',
              next: '下一句歌词',
              onToggleLock: (_) {},
              cursorPositionProvider: () async => cursorPos,
              windowPositionProvider: () async => windowPos,
              ignoreMouseEventsSetter: (ignore) async =>
                  mouseEventsCalls.add(ignore),
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pump(const Duration(milliseconds: 80));
      expect(mouseEventsCalls, isEmpty);

      // 胶囊水平居中于卡片带顶：pillLeft = 100 + (780 - 84)/2 = 448，
      // 卡片带顶 = 窗口顶 100 + (408 - 默认卡片 124) = 384，
      // pillTop = 384 + 2 = 386, pillHeight = 24
      // 光标移入胶囊矩形内 (450, 392)
      cursorPos = Offset(450, cardBandTop(windowPos) + 8);
      await tester.pump(const Duration(milliseconds: 80));

      expect(mouseEventsCalls, contains(false));
      expect(mouseEventsCalls.last, isFalse);

      // 光标在胶囊上方但在卡片带内 (450, 384) 恢复穿透
      // （卡片带顶 384 <= 384 < pillTop = 386）
      cursorPos = Offset(450, cardBandTop(windowPos));
      await tester.pump(const Duration(milliseconds: 80));
      expect(mouseEventsCalls.last, isTrue);
    });

    testWidgets('设置外部重推后胶囊悬浮可恢复（穿透死锁回归）', (tester) async {
      const windowPos = Offset(100, 100);
      Offset? cursorPos = Offset(450, cardBandTop(windowPos) + 8);
      final mouseEventsCalls = <bool>[];

      Widget buildWith({required double opacity}) => MaterialApp(
        home: Scaffold(
          body: LockedLyricsBody(
            settings: DesktopLyricsSettings(locked: true, opacity: opacity),
            current: '当前歌词',
            next: '下一句歌词',
            onToggleLock: (_) {},
            cursorPositionProvider: () async => cursorPos,
            windowPositionProvider: () async => windowPos,
            ignoreMouseEventsSetter: (ignore) async =>
                mouseEventsCalls.add(ignore),
          ),
        ),
      );

      await tester.pumpWidget(buildWith(opacity: 1.0));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      // 悬浮胶囊：穿透解除（false）
      await tester.pump(const Duration(milliseconds: 80));
      expect(mouseEventsCalls.last, isFalse);

      // 主窗推送设置更新（如拖动不透明度滑杆）：updateSettings 会无条件
      // 重施 setIgnoreMouseEvents(true)（外部写入，不经过 setter 记录）。
      await tester.pumpWidget(buildWith(opacity: 0.9));
      await tester.pump(const Duration(milliseconds: 80));

      // 光标仍在胶囊上：轮询必须把它当作"新进入胶囊"重新解除穿透，
      // 否则本地 hover 标记仍为 true，穿透永远恢复不了（胶囊死锁）。
      expect(mouseEventsCalls.last, isFalse);
      expect(mouseEventsCalls.where((c) => !c).length, greaterThanOrEqualTo(2));
    });

    testWidgets('点击胶囊触发 onToggleLock(false)', (tester) async {
      const windowPos = Offset(100, 100);
      Offset? cursorPos = Offset(450, cardBandTop(windowPos) + 8);
      bool? toggledLock;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LockedLyricsBody(
              settings: const DesktopLyricsSettings(locked: true),
              current: '当前歌词',
              next: '下一句歌词',
              onToggleLock: (locked) => toggledLock = locked,
              cursorPositionProvider: () async => cursorPos,
              windowPositionProvider: () async => windowPos,
              ignoreMouseEventsSetter: (ignore) async {},
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 180));

      await tester.tap(find.text('解锁'));
      await tester.pump();

      expect(toggledLock, isFalse);
    });

    testWidgets('光标离开窗口时胶囊淡出且恢复 setIgnoreMouseEvents(true)', (tester) async {
      const windowPos = Offset(100, 100);
      Offset? cursorPos = Offset(450, cardBandTop(windowPos) + 8);
      final mouseEventsCalls = <bool>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LockedLyricsBody(
              settings: const DesktopLyricsSettings(locked: true),
              current: '当前歌词',
              next: '下一句歌词',
              onToggleLock: (_) {},
              cursorPositionProvider: () async => cursorPos,
              windowPositionProvider: () async => windowPos,
              ignoreMouseEventsSetter: (ignore) async =>
                  mouseEventsCalls.add(ignore),
            ),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      // 悬浮在胶囊上
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 180));
      expect(mouseEventsCalls.last, isFalse);

      final opacityFinder = find.descendant(
        of: find.byType(LockedLyricsBody),
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 1.0);

      // 光标移出窗口
      cursorPos = const Offset(0, 0);
      await tester.pump(const Duration(milliseconds: 80));

      expect(mouseEventsCalls.last, isTrue);

      await tester.pump(const Duration(milliseconds: 180));
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 0.0);
    });
  });

  // ---------------------------------------------------------------------
  // issue #23：桌面歌词拖不到屏幕顶部（"会弹下来不少、无法固定在屏幕顶部"）
  //
  // 根因：拖动走 window_manager 的原生 SC_MOVE 模态移动循环，Windows 会把
  // 窗口**顶边**钳在显示器顶边；而可见卡片贴窗口底边，上方压着 212px 常驻
  // 菜单带 + 36px 工具栏带，于是卡片最高只能到屏幕顶下方近 300px。
  // 修复：Flutter 侧自定义拖动（窗口顶边可越过屏幕上沿）+ 卡片带完整可见
  // 的落点钳制 + 贴顶后展开快捷菜单的临时让位。
  // ---------------------------------------------------------------------
  group('clampOverlayDragOrigin（拖动落点：卡片带可贴屏幕上沿）', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);
    // 默认设置（双行 24 号）卡片带 = 工具栏 36 + 歌词带 88。
    const cardBandHeight = WindowsDesktopLyricsBridge.overlayHeight;

    Offset clamp(
      Offset origin, {
      List<Rect> areas = const [primary],
      double card = cardBandHeight,
    }) => WindowsDesktopLyricsBridge.clampOverlayDragOrigin(
      origin,
      areas,
      cardBandHeight: card,
    );

    test('屏内正常位置原样返回', () {
      // 底边 (500, 900)：窗口顶边 = 900 - 408 = 492，整窗在屏内。
      expect(clamp(const Offset(500, 900)), const Offset(500, 900));
    });

    test('往上拖可以贴到屏幕顶：窗口顶边为负，卡片带顶边恰在屏幕顶端', () {
      // 卡片带顶边 = 底边 - 卡片高；贴顶时底边 = 区域顶 + 卡片高 = 124，
      // 窗口顶边 = 124 - 408 = -284（原生拖动永远到不了这个位置）。
      const bottomLeft = Offset(500, cardBandHeight);
      final clamped = clamp(bottomLeft);

      expect(clamped, bottomLeft);
      expect(
        clamped.dy - WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        -284,
      );
      // 卡片带顶边（= 歌词可见区域的上沿）正好落在屏幕顶边。
      expect(clamped.dy - cardBandHeight, primary.top);
    });

    test('贴顶后再往上拖会被钳住，卡片带不会被屏幕上沿切掉', () {
      // 底边只剩 80px：卡片带顶边 = -44（会被切掉工具栏带 + 一点歌词）。
      final clamped = clamp(const Offset(500, 80));
      expect(clamped.dy, primary.top + cardBandHeight);
      expect(clamped.dy - cardBandHeight, primary.top);
    });

    test('往下拖不越出工作区：底边最多贴到可见区底边（任务栏上沿）', () {
      final clamped = clamp(Offset(500, primary.bottom + 200));
      expect(clamped.dy, primary.bottom);
    });

    test('水平方向保留 80px 可见：拖出屏幕右侧会被钳回', () {
      final clamped = clamp(const Offset(1900, 500));
      expect(clamped.dx, primary.right - 80);
      expect(clamped.dy, 500);
    });

    test('跨屏拖动不被边界弹住：与任一可见区仍有 80px 重叠即放行', () {
      const secondary = Rect.fromLTWH(1920, 0, 1920, 1080);
      // 左沿 1900：与主屏仅 20px 重叠，但与副屏重叠 760px → 放行。
      final clamped = clamp(
        const Offset(1900, 500),
        areas: const [primary, secondary],
      );
      expect(clamped.dx, 1900);
      expect(clamped.dy, 500);
    });

    test('多屏上下排列：顶屏上沿照样能贴（负坐标可见区）', () {
      const upper = Rect.fromLTWH(0, -1080, 1920, 1080);
      const lower = Rect.fromLTWH(0, 0, 1920, 1080);
      final clamped = clamp(
        const Offset(500, -1080 + cardBandHeight),
        areas: const [lower, upper],
      );
      expect(clamped.dy, upper.top + cardBandHeight);
      expect(clamped.dy - cardBandHeight, upper.top);
    });

    test('多屏上下排列：跨屏拖动连续，交界处不被单屏边界弹住', () {
      const upper = Rect.fromLTWH(0, -1080, 1920, 1080);
      const lower = Rect.fromLTWH(0, 0, 1920, 1080);
      const areas = <Rect>[lower, upper];
      // 恰好跨在两屏交界：卡片带一半在顶屏一半在下屏。按"卡片中心归属单屏"
      // 钳制会把底边从 -60 弹到 -80（往上）或从 60 弹到 124（往下）。
      expect(clamp(const Offset(500, -60), areas: areas), const Offset(500, -60));
      expect(clamp(const Offset(500, 60), areas: areas), const Offset(500, 60));
      // 越过顶屏上沿才钳住；越过底屏下沿才钳住。
      expect(
        clamp(const Offset(500, -1080), areas: areas),
        Offset(500, upper.top + cardBandHeight),
      );
      expect(
        clamp(Offset(500, lower.bottom + 50), areas: areas),
        Offset(500, lower.bottom),
      );
    });

    test('无显示器信息时原样返回（不钳制，由调用方退回原生拖动）', () {
      expect(
        clamp(const Offset(-5000, -5000), areas: const <Rect>[]),
        const Offset(-5000, -5000),
      );
    });
  });

  group('menuNudgeForMenuVisibility（贴顶后展开快捷菜单的临时让位）', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);
    const cardBandHeight = WindowsDesktopLyricsBridge.overlayHeight;
    // 菜单面板高 212、底边距卡片顶 4 → 卡片顶需在区域顶下方 216px。
    const requiredCardTop =
        WindowsDesktopLyricsBridge.overlayMenuPanelHeight +
        WindowsDesktopLyricsBridge.overlayMenuPanelGap;

    double nudge(Offset bottomLeft) =>
        WindowsDesktopLyricsBridge.menuNudgeForMenuVisibility(
          origin: bottomLeft,
          visibleAreas: const [primary],
          cardBandHeight: cardBandHeight,
        );

    test('卡片贴顶：菜单带整条在屏幕外 → 需要下移 216px 才能完整展开', () {
      expect(requiredCardTop, 216);
      expect(nudge(const Offset(500, cardBandHeight)), 216);
    });

    test('卡片顶边已在上沿下方 216px 以内：只补差额', () {
      // 卡片顶边在 100 → 还差 116。
      expect(nudge(const Offset(500, 100 + cardBandHeight)), 116);
    });

    test('空间充足（屏幕中部/底部）：不移动窗口（零几何调用）', () {
      expect(nudge(const Offset(500, 900)), 0);
      expect(nudge(const Offset(500, requiredCardTop + cardBandHeight)), 0);
    });

    test('无显示器信息时不移动', () {
      expect(
        WindowsDesktopLyricsBridge.menuNudgeForMenuVisibility(
          origin: const Offset(500, cardBandHeight),
          visibleAreas: const <Rect>[],
          cardBandHeight: cardBandHeight,
        ),
        0,
      );
    });
  });

  group('可见区载荷编解码（主窗 → 子窗）', () {
    test('encode/decode 往返保持逻辑坐标', () {
      const areas = [
        Rect.fromLTWH(0, 0, 1920, 1040),
        Rect.fromLTWH(1920, -100, 2560, 1440),
      ];
      final encoded = WindowsDesktopLyricsBridge.encodeVisibleAreas(areas);
      expect(encoded, [
        [0.0, 0.0, 1920.0, 1040.0],
        [1920.0, -100.0, 2560.0, 1440.0],
      ]);
      expect(WindowsDesktopLyricsBridge.decodeVisibleAreas(encoded), areas);
    });

    test('畸形载荷跳过而不抛（缺字段 / 非数字 / 非列表 / 宽高非正）', () {
      expect(WindowsDesktopLyricsBridge.decodeVisibleAreas(null), isEmpty);
      expect(WindowsDesktopLyricsBridge.decodeVisibleAreas('nope'), isEmpty);
      expect(
        WindowsDesktopLyricsBridge.decodeVisibleAreas(<Object>[
          [0, 0, 1920, 1040],
          [0, 0, 100], // 字段不足
          ['a', 0, 1, 2], // 非数字
          [0, 0, double.nan, 10],
          [0, 0, 0, 1040], // 零宽
          [0, 0, 1920, -1], // 负高
        ]),
        const [Rect.fromLTWH(0, 0, 1920, 1040)],
      );
    });
  });

  group('clampOverlayOriginToVisibleAreas 卡片带感知（恢复位置）', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);

    test('存量贴顶位置（底边 88）按卡片高 124 回抬，工具栏不再被切在屏外', () {
      // 不传卡片高：沿用历史的"窗口至少 80px 可见"→ 原样保留。
      expect(
        WindowsDesktopLyricsBridge.clampOverlayOriginToVisibleAreas(
          const Offset(500, 88),
          const [primary],
          fallback: const Offset(100, 100),
          windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        ),
        const Offset(500, 88),
      );
      // 传卡片高：卡片带必须完整可见 → 底边抬到 124。
      expect(
        WindowsDesktopLyricsBridge.clampOverlayOriginToVisibleAreas(
          const Offset(500, 88),
          const [primary],
          fallback: const Offset(100, 100),
          windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
          cardBandHeight: WindowsDesktopLyricsBridge.overlayHeight,
        ),
        const Offset(500, WindowsDesktopLyricsBridge.overlayHeight),
      );
    });

    test('已贴顶的活坐标（底边 124）在卡片高不变时零改动', () {
      expect(
        WindowsDesktopLyricsBridge.clampOverlayOriginToVisibleAreas(
          const Offset(500, 124),
          const [primary],
          fallback: const Offset(100, 100),
          windowHeight: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
          cardBandHeight: 124,
        ),
        const Offset(500, 124),
      );
    });
  });

  group('桌面歌词卡片自定义拖动（issue #23）', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1080);
    const windowSize = Size(
      WindowsDesktopLyricsBridge.overlayWidth,
      WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
    );

    /// 组装一个可拖动悬浮窗：窗口位置由 [position] 与 [writes] 模拟，
    /// 光标的屏幕坐标由 [cursor] 决定（须与按下点 + 窗口位置自洽）。
    Future<void> pumpDraggable(
      WidgetTester tester, {
      required Offset startTopLeft,
      required List<Offset> writes,
      required Offset Function() cursor,
      List<bool>? ignoreCalls,
      List<Rect> visibleAreas = const [primary],
      DesktopLyricsSettings settings = const DesktopLyricsSettings(),
    }) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = windowSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => debugSetOverlayMenuNudge(Offset.zero));
      _installOverlayPositionSink(TestDefaultBinaryMessengerBinding.instance);

      var position = startTopLeft;
      // 落盘走真实的 persistOverlayWindowPosition（window_manager.getBounds），
      // 这里让它读到模拟窗口位置。
      const channel = MethodChannel('window_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getBounds' || call.method == 'getPosition') {
              return <String, dynamic>{
                'x': position.dx,
                'y': position.dy,
                'width': WindowsDesktopLyricsBridge.overlayWidth,
                'height': WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: DesktopLyricsOverlayContent(
              settings: settings,
              current: '测试歌词',
              next: '下一句',
              isPlaying: true,
              visibleAreas: visibleAreas,
              onControlPlayback: (_) {},
              onToggleLock: (_) {},
              onClose: () {},
              cursorPositionProvider: () async => cursor(),
              windowPositionProvider: () async => position,
              windowPositionSetter: (next) async {
                position = next;
                writes.add(next);
              },
              ignoreMouseEventsSetter: (ignore) async {
                ignoreCalls?.add(ignore);
              },
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// 起手一小步越过鼠标 pan slop（此时 `_beginDrag` 以当前光标/窗口算
    /// 抓取偏移），返回后可再改光标模拟真实拖动。
    Future<TestGesture> startOverlayDrag(WidgetTester tester) async {
      final gesture = await tester.startGesture(
        const Offset(390, 340),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      return gesture;
    }

    testWidgets('卡片上方未留可见区时退回原生 DragToMoveArea（防拖丢窗口）', (tester) async {
      final writes = <Offset>[];
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, 200),
        writes: writes,
        cursor: () => const Offset(890, 340),
        visibleAreas: const <Rect>[],
      );

      expect(find.byType(DragToMoveArea), findsOneWidget);
    });

    testWidgets('往上拖到屏幕顶：窗口顶边被设成负值（原生拖动做不到）', (tester) async {
      final writes = <Offset>[];
      // 窗口顶边 200；按下点 (390,340) 在卡片带内（窗口 y 284~408），
      // 对应的光标屏幕坐标为 (890,540)。
      var cursor = const Offset(890, 540);
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, 200),
        writes: writes,
        cursor: () => cursor,
      );
      expect(find.byType(DragToMoveArea), findsNothing);

      final gesture = await startOverlayDrag(tester);
      // 真实光标上移到屏幕外的方向：落点会被"卡片带完整可见"钳在屏幕顶。
      cursor = const Offset(890, -469);
      await gesture.moveBy(const Offset(0, -1009));
      await tester.pump();
      await tester.pump();
      await gesture.up();
      await tester.pump();

      // 卡片带顶边 = 窗口顶边 + 408 - 124 恰好落在屏幕顶边。
      expect(
        writes.last.dy + WindowsDesktopLyricsBridge.overlayFixedWindowHeight -
            WindowsDesktopLyricsBridge.overlayHeight,
        primary.top,
      );
      expect(writes.last.dy, lessThan(0));
      expect(writes.last.dx, 500);
    });

    testWidgets('屏内拖动与光标 1:1：不被窗口自身位移与边界干扰', (tester) async {
      final writes = <Offset>[];
      // 按下点 (390,340) + 窗口 (500,500) → 光标屏幕坐标 (890,840)。
      var cursor = const Offset(890, 840);
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, 500),
        writes: writes,
        cursor: () => cursor,
      );

      final gesture = await startOverlayDrag(tester);
      // 光标移动 (-40,-60)：窗口应严格跟随到 (460,440)，与"窗口自己在动"
      // 无关（这正是不能用 DragUpdateDetails.delta 的原因）。
      cursor = const Offset(850, 780);
      await gesture.moveBy(const Offset(-40, -60));
      await tester.pump();
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(writes.last, const Offset(460, 440));
    });

    testWidgets('贴顶展开菜单时单击卡片：菜单收起并还原位置，不改写落盘坐标', (tester) async {
      final writes = <Offset>[];
      // 贴顶：窗口顶边 -284（底边 124），光标在卡片带内（屏幕 y 0~124）。
      var cursor = const Offset(890, 60);
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, -284),
        writes: writes,
        cursor: () => cursor,
      );

      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pump(const Duration(milliseconds: 100));
      expect(writes, [const Offset(500, -68)]);

      // 在歌词卡片上单击（不移动）：菜单收起 → 临时下移还原；单击不算拖动，
      // 不得落盘（否则贴顶坐标会被临时位移覆盖）。
      await tester.tapAt(const Offset(390, 340));
      await tester.pump(const Duration(milliseconds: 100));
      expect(writes, [const Offset(500, -68), const Offset(500, -284)]);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getDouble(WindowsDesktopLyricsBridge.windowBottomYPrefKey),
        isNull,
        reason: '单击不得触发位置落盘',
      );
      expect(_positionStore.value, isNull, reason: '单击不得触发位置落盘');
      expect(_positionStore.writes, isEmpty);
    });

    testWidgets('贴顶展开菜单时拖动卡片：先还原临时位移，落盘为还原后的位置', (tester) async {
      final writes = <Offset>[];
      // 贴顶态：窗口顶边 -284（底边 124），光标在卡片带内（屏幕 y 0~124）。
      var cursor = const Offset(890, 60);
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, -284),
        writes: writes,
        cursor: () => cursor,
      );

      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pump(const Duration(milliseconds: 100));
      expect(writes, [const Offset(500, -68)]);

      // 菜单展开后把光标移到卡片带（屏幕 y 216~340，窗口顶边 -68），
      // 按下并轻微移动：窗口先还原（-284），再以还原后的位置起算。
      cursor = const Offset(890, 272);
      final gesture = await startOverlayDrag(tester);
      cursor = const Offset(890, 271);
      await gesture.moveBy(const Offset(0, -1));
      await tester.pump();
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(writes.take(2), [const Offset(500, -68), const Offset(500, -284)]);
      // 落盘必须是还原后的贴顶坐标（底边 124），不是让位时的 340。
      expect(_positionStore.value, const Offset(500, 124));
    });

    testWidgets('贴顶后展开快捷菜单：窗口临时下移让菜单带完整可见，收起后移回', (tester) async {
      final writes = <Offset>[];
      // 贴顶状态：窗口顶边 -284（底边 124），光标在卡片带内（屏幕 y 0~124）。
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, -284),
        writes: writes,
        cursor: () => const Offset(890, 60),
      );

      // 悬停卡片带 → 工具栏淡入（首个轮询拍 80ms + 淡入 180ms）。
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pump(const Duration(milliseconds: 100));

      // 菜单面板高 212 + 间隙 4：窗口需下移 216 才有完整展示空间。
      expect(writes, [const Offset(500, -68)]);

      // 点菜单带空白收起 → 原路移回。
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(milliseconds: 100));

      expect(writes, [const Offset(500, -68), const Offset(500, -284)]);
    });

    testWidgets('空间充足时展开菜单零窗口几何调用（不打扰现有行为）', (tester) async {
      final writes = <Offset>[];
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, 100),
        writes: writes,
        cursor: () => const Offset(890, 440),
      );

      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pump(const Duration(milliseconds: 100));

      expect(writes, isEmpty);
    });

    testWidgets('贴顶展开菜单时切到锁定：销毁子树前先还原临时位移（位置不被写丢）', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = windowSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => debugSetOverlayMenuNudge(Offset.zero));
      _installOverlayPositionSink(TestDefaultBinaryMessengerBinding.instance);

      final writes = <Offset>[];
      var position = const Offset(500, -284); // 贴顶：底边 124
      Widget build({required bool locked}) => MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: DesktopLyricsOverlayContent(
            settings: DesktopLyricsSettings(locked: locked),
            current: '测试歌词',
            next: '下一句',
            isPlaying: true,
            visibleAreas: const [primary],
            onControlPlayback: (_) {},
            onToggleLock: (_) {},
            onClose: () {},
            cursorPositionProvider: () async => const Offset(890, 60),
            windowPositionProvider: () async => position,
            windowPositionSetter: (next) async {
              position = next;
              writes.add(next);
            },
            ignoreMouseEventsSetter: (ignore) async {},
          ),
        ),
      );

      await tester.pumpWidget(build(locked: false));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pump(const Duration(milliseconds: 100));
      expect(writes, [const Offset(500, -68)]);

      // 锁定：未锁定子树整体销毁 → dispose 里先还原窗口位置。
      await tester.pumpWidget(build(locked: true));
      await tester.pump();
      expect(writes, [const Offset(500, -68), const Offset(500, -284)]);
    });

    testWidgets('按下尚未移动时光标移出卡片带：不得把整窗切成穿透', (tester) async {
      final writes = <Offset>[];
      final ignoreCalls = <bool>[];
      var cursor = const Offset(890, 540);
      await pumpDraggable(
        tester,
        startTopLeft: const Offset(500, 200),
        writes: writes,
        cursor: () => cursor,
        ignoreCalls: ignoreCalls,
      );

      // 首拍轮询：光标在卡片带内 → 窗口进入可交互态（ignore=false）。
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump();
      expect(ignoreCalls, isNotEmpty);
      expect(ignoreCalls.last, isFalse);

      // 按下：单成员手势竞技场立即派发 onPanStart → _dragArmed=true；
      // 还没有任何 pointer move，_dragging 仍为 false。
      final gesture = await tester.startGesture(
        const Offset(390, 340),
        kind: PointerDeviceKind.mouse,
      );
      addTearDown(gesture.cancel);
      await tester.pump();

      // 按下后光标已移出卡片带，但首条 pan update 尚未到达。
      cursor = const Offset(890, 300);
      final ignoreCount = ignoreCalls.length;
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(
        ignoreCalls.length,
        ignoreCount,
        reason: '已按下但尚未拖动：轮询必须被冻结，不能把窗口切回穿透',
      );

      // 首条 pan update 到达后应正常进入拖动并跟随光标。
      cursor = const Offset(890, 510);
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await tester.pump();
      expect(writes, isNotEmpty, reason: '首个 pan update 后应开始拖动');
      expect(writes.last.dy, lessThan(200), reason: '窗口应跟随光标上移');
    });
  });

  group('菜单临时位移不污染落盘位置', () {
    test('关窗时扣掉让位下移量：下次启动歌词位置不矮 216px', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      debugSetOverlayMenuNudge(const Offset(0, 216));
      addTearDown(() => debugSetOverlayMenuNudge(Offset.zero));
      _installOverlayPositionSink(TestDefaultBinaryMessengerBinding.instance);

      const channel = MethodChannel('window_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getBounds') {
              // 让位展开态：底边 340 = 贴顶底边 124 + 216。
              return <String, dynamic>{
                'x': 500.0,
                'y': -68.0,
                'width': WindowsDesktopLyricsBridge.overlayWidth,
                'height': WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await persistOverlayWindowPosition();

      expect(_positionStore.value, const Offset(500, 124));
    });
  });

  // ── 卡片自定义拖动的"丢鼠标捕获"收尾（flutter/flutter#189583）──────────
  // 悬浮窗虽是 WS_EX_NOACTIVATE，但程序化移动窗口仍会触发 WM_NCACTIVATE(FALSE)
  // 的伪 blur，不能靠失焦判丢捕获；改为轮询线程级鼠标捕获，伪 blur 时仍持有
  // 捕获则忽略。
  group('卡片拖动：鼠标捕获丢失后自动收尾', () {
    Future<_DragHarness> pumpAndStartDrag(
      WidgetTester tester, {
      required Future<bool> Function() captured,
      required bool mouse,
    }) async {
      tester.view.physicalSize = const Size(
        WindowsDesktopLyricsBridge.overlayWidth,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      );
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final writes = <Offset>[];
      var cursor = const Offset(200, 900);

      await tester.pumpWidget(
        MaterialApp(
          home: DesktopLyricsOverlayContent(
            settings: const DesktopLyricsSettings(
              locked: false,
              singleLine: false,
            ),
            current: '第一句歌词',
            next: '第二句歌词',
            isPlaying: true,
            onControlPlayback: (_) {},
            onToggleLock: (_) {},
            onClose: () {},
            // 非空才走 Flutter 侧自定义拖动（否则退回原生 DragToMoveArea）。
            visibleAreas: const [Rect.fromLTWH(0, 0, 1920, 1080)],
            cursorPositionProvider: () async => cursor,
            windowPositionProvider: () async => const Offset(0, 700),
            windowPositionSetter: (position) async => writes.add(position),
            ignoreMouseEventsSetter: (_) async {},
            mouseCapturedProvider: captured,
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pump();

      final dragSurface = find.byWidgetPredicate(
        (w) => w is MouseRegion && w.cursor == SystemMouseCursors.move,
      );
      expect(dragSurface, findsOneWidget, reason: '卡片拖动区应已挂载');

      final gesture = await tester.startGesture(
        tester.getCenter(dragSurface),
        kind: mouse ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
      );
      addTearDown(gesture.cancel);

      Future<void> move(Offset delta) async {
        cursor += delta;
        await gesture.moveBy(delta);
        await tester.pump();
        await tester.pump();
      }

      await move(const Offset(0, -20));
      return _DragHarness(writes, move);
    }

    testWidgets('鼠标拖动中丢失捕获：停止跟随光标，看门狗只收尾一次', (tester) async {
      var captured = true;
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => captured,
        mouse: true,
      );
      expect(h.writes, isNotEmpty, reason: '拖动开始后应下发过窗口位置');

      // 捕获被抢走：引擎不再补 pointer up，只能由看门狗收尾。
      captured = false;
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();

      final before = h.writes.length;
      // 收尾后再移动：手势已被丢弃，不得再改写窗口位置。
      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        before,
        reason: '丢失捕获后拖动应立即结束，不再跟随光标',
      );

      // 再等几拍：看门狗必须只收尾一次，不能反复写入。
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();
      expect(h.writes.length, before, reason: '看门狗不得重复收尾/抖动');
    });

    testWidgets('鼠标拖动中仍持有捕获：看门狗不得误结束拖动', (tester) async {
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => true,
        mouse: true,
      );
      expect(h.writes, isNotEmpty);

      // 连过三拍看门狗（每拍都查询到"仍持有捕获"）。
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();

      final before = h.writes.length;
      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        greaterThan(before),
        reason: '仍持有捕获时拖动必须继续跟随光标（不得误收尾）',
      );
    });

    testWidgets('捕获状态恒为不可用：看门狗必须沉默，不得打断正常拖动', (tester) async {
      // 插件未移植 / 线程不符 / 永远取不到"持有"时的失败模式：
      // 若把"未持有"直接当丢失，每一次鼠标拖动都会在 400ms 后被掐断。
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => false,
        mouse: true,
      );
      expect(h.writes, isNotEmpty);

      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();

      final before = h.writes.length;
      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        greaterThan(before),
        reason: '从未观测到"持有"说明该环境查不到，看门狗必须退化为不作用',
      );
    });

    testWidgets('捕获查询抛异常：跳过兜底、不打断拖动', (tester) async {
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => throw Exception('MissingPluginException(模拟)'),
        mouse: true,
      );
      expect(h.writes, isNotEmpty);

      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();

      final before = h.writes.length;
      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        greaterThan(before),
        reason: '查询异常只关闭兜底，不能影响拖动本身',
      );
    });

    testWidgets('移动窗口引发的伪 blur：仍持有捕获时继续拖动', (tester) async {
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => true,
        mouse: true,
      );
      expect(h.writes, isNotEmpty);

      // Windows 上每次 setPosition 移动窗口，window_manager 都会因
      // WM_NCACTIVATE(FALSE) 向 WindowListener 派发 blur；鼠标其实还按着。
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'window_manager',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onEvent', {'eventName': kWindowEventBlur}),
        ),
        (_) {},
      );
      await tester.pump();
      await tester.pump();

      final before = h.writes.length;
      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        greaterThan(before),
        reason: '伪 blur 时鼠标捕获仍在，不得结束拖动（否则窗口只动一帧就停）',
      );
    });

    testWidgets('失焦且捕获已丢失：立即收尾，不再跟随光标', (tester) async {
      var captured = true;
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => captured,
        mouse: true,
      );
      expect(h.writes, isNotEmpty);
      final before = h.writes.length;

      captured = false;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'window_manager',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onEvent', {'eventName': kWindowEventBlur}),
        ),
        (_) {},
      );
      await tester.pump();
      await tester.pump();

      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        before,
        reason: '真失焦且捕获已丢失时必须立即收尾，不能继续拖',
      );
    });

    testWidgets('触摸拖动不装看门狗（触摸不依赖引擎 SetCapture）', (tester) async {
      final h = await pumpAndStartDrag(
        tester,
        captured: () async => false,
        mouse: false,
      );
      expect(h.writes, isNotEmpty, reason: '触摸拖动同样应驱动窗口位置');

      // 触摸场景"未捕获"是常态：过几拍后仍必须能继续拖动。
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();

      final before = h.writes.length;
      await h.move(const Offset(0, -40));
      expect(
        h.writes.length,
        greaterThan(before),
        reason: '触摸拖动不应被鼠标捕获看门狗打断',
      );
    });
  });
}

/// 拖动测试脚手架：窗口位置写入记录 + 继续拖动（同时推进假光标）。
class _DragHarness {
  _DragHarness(this.writes, this.move);

  final List<Offset> writes;
  final Future<void> Function(Offset delta) move;
}
