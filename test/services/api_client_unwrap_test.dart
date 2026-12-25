// unwrapData 回归：失败信封不得被展平，成功信封保持原有解包行为。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart' show isFailureEnvelope, unwrapData;

void main() {
  group('unwrapData 失败信封保护', () {
    test('失败信封带 data:{} 时保持完整信封', () {
      final envelope = {
        'status': 0,
        'errcode': 20028,
        'errmsg': '触发风控',
        'data': <String, dynamic>{},
      };
      expect(isFailureEnvelope(envelope), isTrue);
      expect(unwrapData(envelope), same(envelope));
    });

    test('失败信封带 data:[...] 时保持完整信封', () {
      final envelope = {
        'status': 0,
        'error_code': 40001,
        'data': [1, 2, 3],
      };
      expect(unwrapData(envelope), same(envelope));
    });

    test('status 成功但错误码非 0 视为失败并保留信封', () {
      final envelope = {
        'status': 1,
        'err_code': 20010,
        'data': {'info': []},
      };
      expect(unwrapData(envelope), same(envelope));
    });

    test('成功信封正常解包 data', () {
      final mapData = {'info': [1]};
      expect(unwrapData({'status': 1, 'error_code': 0, 'data': mapData}), same(mapData));
      final listData = [1, 2];
      expect(unwrapData({'status': 200, 'err_code': 0, 'data': listData}), same(listData));
    });

    test('无 status 的 data 包装保持原有解包行为', () {
      final data = {'lists': [1]};
      expect(unwrapData({'data': data}), same(data));
    });
  });
}
