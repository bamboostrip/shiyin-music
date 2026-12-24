// 音质策略 P1（上游 7da43256）：decideQuality 纯函数。
// 只降不升：移动网络/蓝牙输出时把无损封顶到 320K；关闭自适应、非无损、
// 蓝牙已放行时完全按用户设置请求。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/quality_policy.dart';

QualityDecision _decide({
  AudioQuality requested = AudioQuality.lossless,
  QualityNetworkKind network = QualityNetworkKind.wifi,
  bool bluetooth = false,
  bool adaptive = true,
  bool allowLosslessOnBluetooth = false,
}) => decideQuality(
  requested: requested,
  network: network,
  bluetoothOutput: bluetooth,
  adaptiveEnabled: adaptive,
  allowLosslessOnBluetooth: allowLosslessOnBluetooth,
);

void main() {
  group('decideQuality 自适应降档', () {
    test('Wi-Fi + 扬声器 + 无损：按设置请求无损，不降档', () {
      final d = _decide();
      expect(d.effective, AudioQuality.lossless);
      expect(d.downgraded, isFalse);
      expect(d.note, isNull);
    });

    test('移动网络 + 无损：降为 320K 并给出 cellular 原因', () {
      final d = _decide(network: QualityNetworkKind.mobile);
      expect(d.requested, AudioQuality.lossless);
      expect(d.effective, AudioQuality.high);
      expect(d.downgraded, isTrue);
      expect(d.reason, QualityDowngradeReason.cellular);
      expect(d.note, contains('移动网络'));
    });

    test('蓝牙输出 + 无损：默认降为 320K，原因 bluetooth 优先于网络', () {
      final d = _decide(
        network: QualityNetworkKind.mobile,
        bluetooth: true,
      );
      expect(d.effective, AudioQuality.high);
      expect(d.reason, QualityDowngradeReason.bluetooth);
      expect(d.note, contains('蓝牙'));
    });

    test('蓝牙已放行无损：Wi-Fi 下按无损请求，移动网络仍会被降档', () {
      final wifi = _decide(
        bluetooth: true,
        allowLosslessOnBluetooth: true,
      );
      expect(wifi.effective, AudioQuality.lossless);
      expect(wifi.downgraded, isFalse);

      final cellular = _decide(
        network: QualityNetworkKind.mobile,
        bluetooth: true,
        allowLosslessOnBluetooth: true,
      );
      expect(cellular.effective, AudioQuality.high);
      expect(cellular.reason, QualityDowngradeReason.cellular);
    });

    test('关闭自适应：移动网络 + 蓝牙也按设置请求', () {
      final d = _decide(
        network: QualityNetworkKind.mobile,
        bluetooth: true,
        adaptive: false,
      );
      expect(d.effective, AudioQuality.lossless);
      expect(d.downgraded, isFalse);
    });

    test('只降不升：320K/128K 请求在移动网络下不变', () {
      expect(
        _decide(requested: AudioQuality.high, network: QualityNetworkKind.mobile)
            .effective,
        AudioQuality.high,
      );
      expect(
        _decide(
          requested: AudioQuality.standard,
          network: QualityNetworkKind.mobile,
          bluetooth: true,
        ).effective,
        AudioQuality.standard,
      );
    });

    test('网络/路由未知时保守按用户设置请求，不误降', () {
      for (final kind in [
        QualityNetworkKind.unknown,
        QualityNetworkKind.none,
      ]) {
        final d = _decide(network: kind);
        expect(d.effective, AudioQuality.lossless);
        expect(d.downgraded, isFalse);
      }
    });
  });
}
