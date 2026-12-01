// 语音点歌输入的解析规则（纯逻辑）。
//
// 这些用例锁定的正是参考实现被修掉的缺陷：
// - 「播放稻香」「停格」「开始懂了」必须搜索，不能被指令词吞掉（参考实现用
//   contains 判定，这三句只会暂停/继续）；
// - 播控只认整句，「下一首情歌」是歌名；
// - 英文按整词，「Next to Me」「preview」「playlist」都不是指令。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/player_voice_search_logic.dart';

/// 断言解析成某个播控指令。
void expectControl(String raw, VoiceSearchControl control) {
  final result = resolveVoiceSearchCommand(raw);
  expect(
    result.control,
    control,
    reason: '「$raw」应解析为 ${control.name}，实际 $result',
  );
  expect(result.query, isNull, reason: '播控指令不该带搜索词：$result');
}

/// 断言解析成点歌关键词。
void expectSearch(String raw, String? query) {
  final result = resolveVoiceSearchCommand(raw);
  expect(result.control, isNull, reason: '「$raw」不该被判成播控，实际 $result');
  expect(result.query, query, reason: '「$raw」的关键词应为 $query，实际 $result');
}

void main() {
  group('点歌：以指令词开头/包含指令词的歌名', () {
    test('「播放」是前缀而不是整句时，剩下的是歌名', () {
      expectSearch('播放稻香', '稻香');
      expectSearch('帮我播放晴天', '晴天');
      expectSearch('我想听 青花瓷', '青花瓷');
    });

    test('「停」「播放」「开始」不再吞掉歌名', () {
      // 参考实现里 pauseKeywords 含 '停'，'停格' 直接被暂停吞掉。
      expectSearch('停格', '停格');
      expectSearch('我要听 停格', '停格');
      // playKeywords 含 '开始' / '播放'。
      expectSearch('开始懂了', '开始懂了');
      // 前缀剥离的已知代价：以「播放」开头的歌名会被吃掉前缀（需求明确
      // 要求剥前缀，这里把行为钉住，避免以后误以为是回归）。
      expectSearch('播放器', '器');
    });

    test('整句含有指令词但不是整句相等的，一律当歌名', () {
      expectSearch('下一首情歌', '下一首情歌');
      expectSearch('上一首情歌', '上一首情歌');
    });
  });

  group('播控：整句相等', () {
    test('下一首 / 上一首', () {
      for (final raw in <String>[
        '下一首',
        '下一曲',
        '下首',
        '下一首歌',
        '下一首歌曲',
        '切歌',
        '换一首',
        '换歌',
        '跳过',
        '再来一首',
        '再来一曲',
        '跳一首',
        '往后切',
      ]) {
        expectControl(raw, VoiceSearchControl.next);
      }
      for (final raw in <String>[
        '上一首',
        '上一曲',
        '上首',
        '上一首歌',
        '回上一首',
        '回上一曲',
        '前一首',
        '退一首',
        '往前切',
      ]) {
        expectControl(raw, VoiceSearchControl.previous);
      }
    });

    test('剥掉礼貌前缀后仍是整句播控', () {
      expectControl('播放下一首', VoiceSearchControl.next);
      expectControl('帮我播放下一首', VoiceSearchControl.next);
      expectControl('播放一下上一首', VoiceSearchControl.previous);
    });

    test('暂停 / 播放', () {
      expectControl('暂停', VoiceSearchControl.pause);
      expectControl('暂停一下', VoiceSearchControl.pause);
      expectControl('停止播放', VoiceSearchControl.pause);
      expectControl('别放了', VoiceSearchControl.pause);
      expectControl('继续播放', VoiceSearchControl.play);
      expectControl('开始', VoiceSearchControl.play);
      expectControl('播放', VoiceSearchControl.play);
    });

    test('判定顺序 next → previous → pause → play', () {
      // 「暂停播放」同时含 pause/play 词，按表内整句归 pause（不是 play）。
      expectControl('暂停播放', VoiceSearchControl.pause);
      expectControl('停止', VoiceSearchControl.pause);
      expectControl('继续', VoiceSearchControl.play);
      expectControl('resume', VoiceSearchControl.play);
    });
  });

  group('英文按整词，禁止子串匹配', () {
    test('子串撞词表的歌名不会被误判', () {
      expectSearch('Next to Me', 'Next to Me');
      expectSearch('preview', 'preview');
      expectSearch('playlist', 'playlist');
      expectSearch('play it again', 'play it again');
      expectSearch('stop pretending', 'stop pretending');
    });

    test('大小写不敏感，但搜索词保留原大小写', () {
      expectControl('NEXT', VoiceSearchControl.next);
      expectControl('Next', VoiceSearchControl.next);
      expectControl('Play', VoiceSearchControl.play);
      expectControl('Previous Track', VoiceSearchControl.previous);
      expectSearch('Yesterday Once More', 'Yesterday Once More');
    });
  });

  group('礼貌前缀', () {
    test('长前缀优先：播放一下 / 我要听一下', () {
      expectSearch('播放一下晴天', '晴天');
      expectSearch('我要听一下晴天', '晴天');
      expectSearch('我想听一下晴天', '晴天');
      expectSearch('搜一下晴天', '晴天');
      expectSearch('来一首周杰伦', '周杰伦');
    });

    test('只剥一次，不连剥两层', () {
      // 「播放我想听晴天」只剥「播放」，剩下的是「我想听晴天」这个关键词。
      expectSearch('播放我想听晴天', '我想听晴天');
    });

    test('剥完为空：听/播类前缀按 play 处理', () {
      expectControl('播放', VoiceSearchControl.play);
      expectControl('来一首', VoiceSearchControl.play);
      expectControl('点歌', VoiceSearchControl.play);
      expectControl('我想听', VoiceSearchControl.play);
    });

    test('剥完为空：「只说要找」类前缀不落 play，落空关键词交给调用方提示', () {
      // 「搜索」「帮我找」只表达了动作、没给对象：此时开口播放比什么都不做
      // 更让人困惑，统一返回空关键词，由 voiceSearchPlay 提示「没听清」。
      expectSearch('搜', null);
      expectSearch('搜索', null);
      expectSearch('搜一下', null);
      expectSearch('帮我找', null);
      expectSearch('帮我搜', null);
    });
  });

  group('句尾语气词', () {
    test('可选后缀剥掉再比', () {
      expectControl('暂停一下吧', VoiceSearchControl.pause);
      expectControl('下一首吧', VoiceSearchControl.next);
      expectControl('上一首呢', VoiceSearchControl.previous);
      expectControl('继续播放啊', VoiceSearchControl.play);
      expectControl('切歌嘛', VoiceSearchControl.next);
    });

    test('语气词不能把歌名剥成指令', () {
      // 「下一个」剥掉「一下」+「个」？—— 只剥语气词表里的，不剥「个」。
      expectSearch('下一个天亮', '下一个天亮');
      expectSearch('往后呀', '往后呀');
    });
  });

  group('标点与空白', () {
    test('首尾中英文标点被剪掉', () {
      expectSearch('播放稻香。', '稻香');
      expectSearch('播放稻香，', '稻香');
      expectControl('暂停！', VoiceSearchControl.pause);
      expectControl('下一首？', VoiceSearchControl.next);
      expectControl('Play!', VoiceSearchControl.play);
      expectSearch('晴天～', '晴天');
      expectSearch('晴天,', '晴天');
    });

    test('首尾空白与连续空白归一', () {
      expectSearch('  播放   稻香  ', '稻香');
      expectControl('  下一首  ', VoiceSearchControl.next);
      expectControl('next   song', VoiceSearchControl.next);
    });

    test('空输入返回 search(null)', () {
      expectSearch('', null);
      expectSearch('   ', null);
      expectSearch('。', null);
      expectSearch('！？', null);
      expectSearch('\t\n', null);
    });
  });

  group('发布用例（需求逐条回归）', () {
    test('需求表格', () {
      expectSearch('播放稻香', '稻香');
      expectSearch('我要听 停格', '停格');
      expectSearch('停格', '停格');
      expectControl('下一首', VoiceSearchControl.next);
      expectControl('播放下一首', VoiceSearchControl.next);
      expectSearch('下一首情歌', '下一首情歌');
      expectControl('暂停', VoiceSearchControl.pause);
      expectControl('暂停一下', VoiceSearchControl.pause);
      expectControl('继续播放', VoiceSearchControl.play);
      expectSearch('开始懂了', '开始懂了');
      expectSearch('Next to Me', 'Next to Me');
      expectSearch('preview', 'preview');
      expectSearch('playlist', 'playlist');
      expectSearch('来一首周杰伦', '周杰伦');
      expectSearch('', null);
      expectSearch('   ', null);
      expectSearch('。', null);
    });
  });

  group('前缀与标点/礼貌语的组合', () {
    test('剥前缀后剩下的前导标点必须再剪一次', () {
      // 语音助手常把停顿识别成逗号/冒号：不剪的话搜索词带前导标点必然打偏。
      expectSearch('播放，稻香', '稻香');
      expectSearch('播放: 稻香', '稻香');
      expectControl('播放，下一首', VoiceSearchControl.next);
    });

    test('多一层礼貌语仍能剥到关键词', () {
      expectSearch('请播放稻香', '稻香');
      expectSearch('麻烦播放晴天', '晴天');
      expectSearch('帮我点一首稻香', '稻香');
      expectSearch('给我来一首晴天', '晴天');
    });

    test('播控句式变体', () {
      expectControl('切下一首', VoiceSearchControl.next);
      expectControl('换下一首', VoiceSearchControl.next);
      expectControl('下一支', VoiceSearchControl.next);
      expectControl('回退一首', VoiceSearchControl.previous);
      expectControl('前一首歌', VoiceSearchControl.previous);
      expectControl('暂停这首歌', VoiceSearchControl.pause);
      expectControl('停下来', VoiceSearchControl.pause);
      expectControl('接着放', VoiceSearchControl.play);
    });

    test('口语组合前缀：剥完只剩语气词时回落到 play', () {
      // 「帮我播放一下」若按旧规则会剥成「一下」拿去搜索，搜到一堆垃圾。
      expectControl('帮我播放一下', VoiceSearchControl.play);
      expectControl('给我放一下', VoiceSearchControl.play);
      expectControl('麻烦播放一下', VoiceSearchControl.play);
      expectControl('帮我搜一下', VoiceSearchControl.play);
    });

    test('整句「停」算暂停；歌名里的「停」不受影响', () {
      expectControl('停', VoiceSearchControl.pause);
      expectControl('停一下', VoiceSearchControl.pause);
      // 整句相等才命中：这三个都是歌名，必须走搜索。
      expectSearch('停格', '停格');
      expectSearch('雨停了', '雨停了');
    });
  });
}
