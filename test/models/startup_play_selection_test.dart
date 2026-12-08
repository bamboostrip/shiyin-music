// 启动播放来源选择（issue #43）的模型契约：
//   1. 默认保持旧行为 = 上次播放；
//   2. JSON 往返保留来源与目标（歌单/榜单）；
//   3. 未知来源、需要目标却缺目标 → 回退「上次播放」，不信任半截数据；
//   4. summary 给设置页副标题用。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  test('默认是上次播放，保持旧行为', () {
    const selection = StartupPlaySelection();

    expect(selection.source, StartupPlaySource.lastSession);
    expect(selection.needsTarget, isFalse);
    expect(selection.summary, '上次播放的歌曲');
  });

  test('JSON 往返保留歌单目标', () {
    const selection = StartupPlaySelection(
      source: StartupPlaySource.playlist,
      targetId: 'pl_123',
      targetName: '夜间歌单',
    );

    final restored = StartupPlaySelection.fromJson(selection.toJson());

    expect(restored, selection);
    expect(restored.source, StartupPlaySource.playlist);
    expect(restored.targetId, 'pl_123');
    expect(restored.targetName, '夜间歌单');
    expect(restored.summary, '歌单 · 夜间歌单');
  });

  test('未知来源回退上次播放', () {
    final restored = StartupPlaySelection.fromJson(<String, dynamic>{
      'source': 'not_a_source',
      'targetId': 'x',
    });

    expect(restored.source, StartupPlaySource.lastSession);
    expect(restored.targetId, isNull);
  });

  test('来源不是字符串时也回退上次播放，不抛类型错误', () {
    final restored = StartupPlaySelection.fromJson(<String, dynamic>{
      'source': 42,
    });

    expect(restored.source, StartupPlaySource.lastSession);
  });

  test('需要目标却缺目标时回退上次播放', () {
    final restored = StartupPlaySelection.fromJson(<String, dynamic>{
      'source': 'rank',
    });

    expect(restored.source, StartupPlaySource.lastSession);
  });

  test('排行榜目标往返', () {
    const selection = StartupPlaySelection(
      source: StartupPlaySource.rank,
      targetId: '6666',
      targetName: '飙升榜',
    );

    final restored = StartupPlaySelection.fromJson(selection.toJson());

    expect(restored, selection);
    expect(restored.summary, '排行榜 · 飙升榜');
  });

  test('非目标来源忽略残留目标字段', () {
    const selection = StartupPlaySelection(
      source: StartupPlaySource.dailyRecommend,
      targetId: 'stale',
      targetName: '旧目标',
    );

    final restored = StartupPlaySelection.fromJson(selection.toJson());

    expect(restored.source, StartupPlaySource.dailyRecommend);
    expect(restored.summary, '每日推荐');
  });

  test('相等性按全部字段比较', () {
    const a = StartupPlaySelection(source: StartupPlaySource.liked);
    const b = StartupPlaySelection(source: StartupPlaySource.liked);
    const c = StartupPlaySelection(source: StartupPlaySource.personalFm);

    expect(a, b);
    expect(a, isNot(c));
  });
}
