// 语音点歌原生通道的握手与去重（VoiceSearchService）。
//
// 覆盖的正是参考实现翻车的地方：
// - 拉取式 takePending（原生取走即清空）取一次只执行一次；
// - 平台推送的同一句在去重窗口内不重复执行（冷启动 intent 会被
//   「推送 + 回前台补拉」两条路各送一次）；
// - 窗口过后同一句可以再次执行（用户真的连说了两次）；
// - dispose 之后不再回调，避免控制器销毁后拿到 query。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/voice_search_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('shiyin_music/voice_search');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// 原生侧待处理的 query（模拟 MainActivity 的 pending 槽）。
  String? pending;

  setUp(() {
    pending = null;
    VoiceSearchService.instance.dispose();
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'takePending':
          final value = pending;
          pending = null; // 原生取走即清空
          return value;
        case 'showToast':
          return null;
      }
      return null;
    });
  });

  tearDown(() {
    VoiceSearchService.instance.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  /// 模拟原生侧推送（MainActivity 的 invokeMethod("onVoiceSearch")）。
  Future<void> pushFromPlatform(String query) async {
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        MethodCall('onVoiceSearch', <String, dynamic>{'query': query}),
      ),
      (_) {},
    );
  }

  test('冷启动：takePending 取到就回调，且取走后不再重复', () async {
    final handled = <String>[];
    VoiceSearchService.instance.init(onQuery: handled.add);
    pending = '播放稻香';

    await VoiceSearchService.instance.takePending();
    expect(handled, ['播放稻香'], reason: 'init 已拉过一次，这里应吃到同一句');
    expect(pending, isNull, reason: '原生侧取走即清空');

    await VoiceSearchService.instance.takePending();
    expect(handled.length, 1, reason: 'pending 已空，不应再次回调');
  });

  test('推送 + 补拉同一句：去重窗口内只执行一次', () async {
    var now = DateTime(2026, 11, 28, 12, 0, 0);
    final service = VoiceSearchService.instance..clock = () => now;
    final handled = <String>[];
    service.init(onQuery: handled.add);

    pending = '下一首';
    await pushFromPlatform('下一首');
    await service.takePending(); // 回前台补拉，原生侧可能仍留着同一句
    expect(handled, ['下一首'], reason: '同一句在 1.2s 窗口内只处理一次');

    // 窗口内重复推送同样被吃掉。
    await pushFromPlatform('下一首');
    expect(handled.length, 1);

    // 过了窗口，用户真的又说了一次：必须正常执行。
    now = now.add(const Duration(seconds: 2));
    await pushFromPlatform('下一首');
    expect(handled.length, 2, reason: '窗口过后同一句应重新生效');
  });

  test('不同内容不受去重窗口影响', () async {
    final handled = <String>[];
    VoiceSearchService.instance.init(onQuery: handled.add);

    await pushFromPlatform('播放稻香');
    await pushFromPlatform('播放晴天');
    expect(handled, ['播放稻香', '播放晴天']);
  });

  test('dispose 之后不再回调', () async {
    final handled = <String>[];
    VoiceSearchService.instance.init(onQuery: handled.add);
    VoiceSearchService.instance.dispose();

    pending = '播放稻香';
    await pushFromPlatform('播放稻香');
    await VoiceSearchService.instance.takePending();
    expect(handled, isEmpty);
  });

  test('空格 / 空串 query 不进业务层', () async {
    final handled = <String>[];
    VoiceSearchService.instance.init(onQuery: handled.add);

    await pushFromPlatform('   ');
    expect(handled, isEmpty);
  });
}
