import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/rust_api_client.dart';

void main() {
  group('RustApiClient.timeoutForPath', () {
    test('/audio/match 使用放宽后的超时（90s，且不低于 60s）', () {
      final timeout = RustApiClient.timeoutForPath('/audio/match');
      expect(timeout, RustApiClient.audioMatchTimeout);
      expect(timeout, const Duration(seconds: 90));
      expect(timeout, greaterThanOrEqualTo(const Duration(seconds: 60)));
    });

    test('其他路径保持默认 20s 超时', () {
      expect(RustApiClient.defaultRequestTimeout, const Duration(seconds: 20));
      expect(
        RustApiClient.timeoutForPath('/song/url'),
        const Duration(seconds: 20),
      );
      expect(
        RustApiClient.timeoutForPath('/user/detail'),
        RustApiClient.defaultRequestTimeout,
      );
      expect(
        RustApiClient.timeoutForPath('/audio/match/list'),
        const Duration(seconds: 20),
      );
    });
  });
}
