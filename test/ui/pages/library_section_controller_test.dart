// 「我的」页歌单分组折叠状态记忆（issue #43）：
//   1. 无持久化时保持原有默认（创建/收藏/云盘展开，专辑收起）；
//   2. 折叠后落盘，新实例 load 能恢复（模拟重启）；
//   3. 损坏/缺字段的存储值逐字段回退默认；
//   4. load 未完成即 dispose 时，迟到的结果不再应用；
//   5. 同值 set 幂等：不通知、不写盘。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/ui/pages/library_section_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('无持久化时保持原有默认：创建/收藏/云盘展开，专辑收起', () async {
    final controller = LibrarySectionController();
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.createdExpanded, isTrue);
    expect(controller.collectedExpanded, isTrue);
    expect(controller.albumsExpanded, isFalse);
    expect(controller.cloudExpanded, isTrue);
  });

  test('折叠状态落盘后，新实例 load 能恢复（模拟重启）', () async {
    final first = LibrarySectionController();
    await first.setCreatedExpanded(false);
    await first.setCollectedExpanded(false);
    await first.setAlbumsExpanded(true);
    await first.setCloudExpanded(false);
    first.dispose();

    final second = LibrarySectionController();
    addTearDown(second.dispose);
    await second.load();

    expect(second.createdExpanded, isFalse);
    expect(second.collectedExpanded, isFalse);
    expect(second.albumsExpanded, isTrue);
    expect(second.cloudExpanded, isFalse);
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
