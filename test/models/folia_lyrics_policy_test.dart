import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/folia_lyrics_policy.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  const supportedArgs = (
    targetPlatform: TargetPlatform.android,
    isDesktopLayout: false,
    carModeEnabled: false,
    isAutomotiveDevice: false,
  );

  group('Folia 样式可用性（issue #50）', () {
    test('仅 Android 非桌面、非车机模式、非车机设备可用', () {
      expect(
        supportsFoliaLyrics(
          targetPlatform: supportedArgs.targetPlatform,
          isDesktopLayout: supportedArgs.isDesktopLayout,
          carModeEnabled: supportedArgs.carModeEnabled,
          isAutomotiveDevice: supportedArgs.isAutomotiveDevice,
        ),
        isTrue,
      );
    });

    test('iOS、macOS、Windows、Linux 均不提供 Folia', () {
      for (final platform in [
        TargetPlatform.iOS,
        TargetPlatform.fuchsia,
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        expect(
          supportsFoliaLyrics(
            targetPlatform: platform,
            isDesktopLayout: false,
            carModeEnabled: false,
            isAutomotiveDevice: false,
          ),
          isFalse,
          reason: '$platform 不在这版 Android 原生舞台范围内',
        );
      }
    });

    test('桌面形态、手动车机模式、原生车机识别任一命中都禁用', () {
      expect(
        supportsFoliaLyrics(
          targetPlatform: TargetPlatform.android,
          isDesktopLayout: true,
          carModeEnabled: false,
          isAutomotiveDevice: false,
        ),
        isFalse,
      );
      expect(
        supportsFoliaLyrics(
          targetPlatform: TargetPlatform.android,
          isDesktopLayout: false,
          carModeEnabled: true,
          isAutomotiveDevice: false,
        ),
        isFalse,
      );
      expect(
        supportsFoliaLyrics(
          targetPlatform: TargetPlatform.android,
          isDesktopLayout: false,
          carModeEnabled: false,
          isAutomotiveDevice: true,
        ),
        isFalse,
      );
    });
  });

  group('展示层 Folia 回退', () {
    LyricMotionStyle resolve({
      required LyricMotionStyle requested,
      TargetPlatform targetPlatform = TargetPlatform.android,
      bool isDesktopLayout = false,
      bool carModeEnabled = false,
      bool isAutomotiveDevice = false,
    }) {
      return resolveLyricMotionStyle(
        requested: requested,
        targetPlatform: targetPlatform,
        isDesktopLayout: isDesktopLayout,
        carModeEnabled: carModeEnabled,
        isAutomotiveDevice: isAutomotiveDevice,
      );
    }

    test('Android 非车机保留 Folia', () {
      expect(
        resolve(requested: LyricMotionStyle.folia),
        LyricMotionStyle.folia,
      );
    });

    test('不可用环境把 Folia 回退为标准，其他样式原样返回', () {
      final disabledVariants = <Map<String, Object>>[
        {'targetPlatform': TargetPlatform.windows},
        {'isDesktopLayout': true},
        {'carModeEnabled': true},
        {'isAutomotiveDevice': true},
      ];
      for (final variant in disabledVariants) {
        expect(
          resolve(
            requested: LyricMotionStyle.folia,
            targetPlatform:
                variant['targetPlatform'] as TargetPlatform? ??
                TargetPlatform.android,
            isDesktopLayout: variant['isDesktopLayout'] as bool? ?? false,
            carModeEnabled: variant['carModeEnabled'] as bool? ?? false,
            isAutomotiveDevice: variant['isAutomotiveDevice'] as bool? ?? false,
          ),
          LyricMotionStyle.standard,
          reason: '禁用条件 $variant 只回退 Folia',
        );
        for (final existing in [
          LyricMotionStyle.standard,
          LyricMotionStyle.lively,
          LyricMotionStyle.depth,
        ]) {
          expect(
            resolve(
              requested: existing,
              targetPlatform:
                  variant['targetPlatform'] as TargetPlatform? ??
                  TargetPlatform.android,
              isDesktopLayout: variant['isDesktopLayout'] as bool? ?? false,
              carModeEnabled: variant['carModeEnabled'] as bool? ?? false,
              isAutomotiveDevice:
                  variant['isAutomotiveDevice'] as bool? ?? false,
            ),
            existing,
          );
        }
      }
    });
  });
}
