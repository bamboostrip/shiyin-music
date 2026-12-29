// 「我的」页歌单分组折叠状态记忆（issue #43）：
//   1. 无持久化时保持原有默认（创建/收藏/云盘展开，专辑收起）；
//   2. 折叠后落盘，新实例 load 能恢复（模拟重启）；
//   3. 损坏/缺字段的存储值逐字段回退默认；
//   4. load 未完成即 dispose 时，迟到的结果不再应用；
//   5. 同值 set 幂等：不通知、不写盘；
//   6. 启动预读（issue #43 的伸缩回归）：prime 之后 load **同步**命中，
//      页面首帧即为持久化状态，不再「先展开再收起」。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/ui/pages/library_section_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 缓存是进程级的：每个用例都从「新进程还没预读」开始，避免互相看见
    // 上一个用例的落盘结果。
    LibrarySectionController.resetCacheForTest();
  });

  test('无持久化时保持原有默认：创建/收藏/云盘展开，专辑收起', () async {
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.createdExpanded, isTrue);
    expect(controller.collectedExpanded, isTrue);
    expect(controller.albumsExpanded, isFalse);
    expect(controller.cloudExpanded, isTrue);
    expect(controller.timeMachineExpanded, isTrue);
  });

  test('听歌时光机折叠状态落盘后，新实例 load 能恢复', () async {
    final first = LibrarySectionController();
    await first.setTimeMachineExpanded(false);
    first.dispose();

    LibrarySectionController.resetCacheForTest();
    final second = LibrarySectionController();
    addTearDown(second.dispose);
    await second.load();

    expect(second.timeMachineExpanded, isFalse);
  });

  test('旧版持久化 JSON 没有 timeMachine 字段：缺省展开', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: jsonEncode(<String, Object>{
        'created': false,
        'cloud': false,
      }),
    });
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.timeMachineExpanded, isTrue);
  });

  test('折叠状态落盘后，新实例 load 能恢复（模拟重启）', () async {
    final first = LibrarySectionController();
    await first.setCreatedExpanded(false);
    await first.setCollectedExpanded(false);
    await first.setAlbumsExpanded(true);
    await first.setCloudExpanded(false);
    await first.setTimeMachineExpanded(false);
    first.dispose();

    // 进程重启：缓存没了，只能读盘。
    LibrarySectionController.resetCacheForTest();
    final second = LibrarySectionController();
    addTearDown(second.dispose);
    await second.load();

    expect(second.createdExpanded, isFalse);
    expect(second.collectedExpanded, isFalse);
    expect(second.albumsExpanded, isTrue);
    expect(second.cloudExpanded, isFalse);
    expect(second.timeMachineExpanded, isFalse);
  });

  test('启动预读后 load 同步命中：不 await 就已就位（首帧即持久化状态）', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: jsonEncode(<String, Object>{
        'created': false,
        'collected': false,
        'albums': false,
        'cloud': false,
      }),
    });
    await LibrarySectionController.prime();

    final controller = LibrarySectionController();
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);

    final loading = controller.load();
    // 关键断言：load() 还没被 await，状态已经是持久化值。页面的 initState
    // 就是这么调的——同步就位才不会在首帧画出默认的「全部展开」。
    expect(controller.createdExpanded, isFalse);
    expect(controller.collectedExpanded, isFalse);
    expect(controller.cloudExpanded, isFalse);
    await loading;

    // 同步套用发生在页面建出来之前，不该通知监听者（否则 initState 里
    // setState）。
    expect(notifications, 0);
  });

  test('落盘后缓存同步刷新：页面重建不再读盘也能拿到最新值', () async {
    final first = LibrarySectionController();
    await first.setCreatedExpanded(false);
    first.dispose();

    // 不 resetCache：模拟桌面分区被 LRU 淘汰后重建（同进程、无读盘）。
    final rebuilt = LibrarySectionController();
    addTearDown(rebuilt.dispose);
    await rebuilt.load();

    expect(rebuilt.createdExpanded, isFalse);
  });

  test('没有持久化值时 prime 留空缓存，load 保持默认', () async {
    await LibrarySectionController.prime();

    final controller = LibrarySectionController();
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.createdExpanded, isTrue);
    expect(controller.collectedExpanded, isTrue);
    expect(controller.albumsExpanded, isFalse);
    expect(controller.cloudExpanded, isTrue);
  });

  test('预读到损坏 JSON：缓存留空，load 回默认且不抛错', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: '{not valid json',
    });
    await LibrarySectionController.prime();

    final controller = LibrarySectionController();
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.createdExpanded, isTrue);
    expect(controller.cloudExpanded, isTrue);
  });

  test('损坏 JSON 回默认，不抛错', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: '{not valid json',
    });
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.createdExpanded, isTrue);
    expect(controller.collectedExpanded, isTrue);
    expect(controller.albumsExpanded, isFalse);
    expect(controller.cloudExpanded, isTrue);
  });

  test('缺字段时逐字段回默认', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: jsonEncode(<String, Object>{
        'created': false,
        'cloud': false,
      }),
    });
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.createdExpanded, isFalse);
    expect(controller.cloudExpanded, isFalse);
    // 未存储的字段保持默认，而不是被整份丢弃或读成 null。
    expect(controller.collectedExpanded, isTrue);
    expect(controller.albumsExpanded, isFalse);
  });

  test('load 未完成即 dispose：迟到的结果不再应用，也不通知', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: jsonEncode(<String, Object>{
        'created': false,
      }),
    });
    final controller = LibrarySectionController();
    var notifications = 0;
    controller.addListener(() => notifications++);

    final loading = controller.load();
    controller.dispose();
    await loading;

    expect(controller.createdExpanded, isTrue);
    expect(notifications, 0);
  });

  test('同值 set 幂等：不通知，也不写盘', () async {
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);

    // 默认已是展开：同值调用应直接返回。
    await controller.setCreatedExpanded(true);

    expect(notifications, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kLibrarySectionExpandedPrefKey), isNull);
  });

  test('异值 set 通知监听者并落盘', () async {
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);

    await controller.setCreatedExpanded(false);

    expect(controller.createdExpanded, isFalse);
    expect(notifications, 1);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kLibrarySectionExpandedPrefKey);
    expect(raw, isNotNull);
    expect(jsonDecode(raw!)['created'], isFalse);
  });
}
