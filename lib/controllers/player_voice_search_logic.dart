// player_voice_search_logic.dart —— 语音点歌的输入解析（无状态纯逻辑）。
//
// 系统语音助手 / 车机语音送进来的是一整句自然语言（「播放稻香」「下一首」
// 「帮我找 停格」），解析结果只有两种：播控指令，或者一个搜索关键词。
//
// 与参考实现（_review_ecells）的核心差异，也是本文件存在的理由：参考实现把
// 「停 / 播放 / 开始 / 继续」塞进关键词表并用 `contains` 判定，于是
// 「播放稻香」「停格」「开始懂了」这类**以指令词开头或包含指令词**的歌名
// 永远搜不到，只会被当成暂停/继续；英文用 `contains` 还会让 preview /
// playlist / next to me 被 play / next 误吞。这里把判定拆成两层：
//   1. 先剥「礼貌前缀」（播放 / 我想听 / 来一首 / 搜一下…），剥掉后剩下的
//      才是用户真正想听的内容；
//   2. 播控只认**整句相等**（中文整串、英文按词），绝不做子串匹配。
// 于是「播放下一首」是 next（剥前缀后整句命中），「下一首情歌」是搜索
// （整句不等于任何指令）。
//
// 行为由 test/controllers/player_voice_search_logic_test.dart 锁定。

/// 语音点歌能执行的播控动作。
enum VoiceSearchControl { next, previous, pause, play }

/// 一句语音输入的解析结果：[control] 与 [query] 互斥。
class VoiceSearchCommand {
  const VoiceSearchCommand.control(this.control) : query = null;

  const VoiceSearchCommand.search(this.query) : control = null;

  /// 非空表示这是播控指令（[query] 必为 null）。
  final VoiceSearchControl? control;

  /// 非空表示这是点歌关键词（[control] 必为 null）。
  final String? query;

  @override
  String toString() => control != null
      ? 'VoiceSearchCommand.control(${control!.name})'
      : 'VoiceSearchCommand.search(${query == null ? 'null' : '"$query"'})';
}

/// 首尾要剪掉的标点：语音助手常把「播放稻香。」「暂停？」整句连标点送进来，
/// 不剪的话整句相等判定永远不命中。只剪首尾——歌名中间的标点属于内容
/// （「晴天 - Live」）。括号/引号/书名号也在内：念歌名时助手常把它包起来
/// （「《稻香》」），不剪就搜不到。
const String _edgeChars = '。！？，、,.!?~～：:；;…—《》「」『』【】（）()“”"‘’\'';

/// 礼貌前缀表。语义是「把话说完整」而不是「要搜这个词」，所以剥掉后剩下的
/// 才是关键词；整句只有一个前缀时（例如就说「播放」）当成 play。
const List<String> _politePrefixes = <String>[
  '请帮我播放一下',
  '请帮我播放',
  '帮我播放一下',
  '给我播放一下',
  '帮我放一下',
  '给我放一下',
  '帮我搜一下',
  '麻烦播放一下',
  '麻烦播放',
  '麻烦放',
  '请播放',
  '请放',
  '帮我播放',
  '帮我放',
  '帮我搜',
  '帮我找',
  '给我播放',
  '给我放',
  '帮我点一首',
  '给我来一首',
  '给我点一首',
  '播放一下',
  '播放',
  '放一首',
  '放一下',
  '来一首',
  '来首',
  '点一首',
  '点首歌',
  '点歌',
  '我要听一下',
  '我要听',
  '我想听一下',
  '我想听',
  '搜一下',
  '搜索',
  '搜',
  '听一下',
  '唱一首',
  '唱首',
];

/// 「剥完前缀只剩语气词」的整句集合。
///
/// 「帮我播放一下」这类口语剥掉前缀后只剩「一下」：不回落的话会拿
/// 「一下」当关键词去搜（搜到一堆垃圾），用户的本意显然是「接着放」。
const Set<String> _fillerOnlyPhrases = <String>{
  '一下',
  '吧',
  '啊',
  '呀',
  '嘛',
  '呢',
  '歌曲',
  '歌',
  '一首',
  '首歌',
  '一首歌',
};

/// 按长度降序的前缀表：长前缀优先，否则「播放一下」会被「播放」先吃掉两字，
/// 剩下「一下」既不是歌名也不是指令。
final List<String> _politePrefixesLongestFirst = List<String>.of(
  _politePrefixes,
)..sort((a, b) => b.length.compareTo(a.length));

/// 句尾可选语气词（长词在前）。剥掉再比，于是「暂停一下吧」「下一首呢」
/// 依然是指令，而「下一个天亮」不会被剥（结尾不命中任何语气词）。
const List<String> _trailingParticles = <String>['一下', '吧', '啊', '呀', '嘛', '呢'];

/// 「只表示要找、但没说找什么」的前缀。
///
/// 整句只剩下这类前缀时不能当成 play：用户说「搜索」「帮我找」却突然开口
/// 播放，比什么都不做更让人困惑。这类整句落 [VoiceSearchCommand.search]
/// 的空关键词，由调用方提示「没听清要听什么歌」。其余前缀（播放 / 来一首 /
/// 点歌 / 我想听…）本身就有「放一首」的意思，仍按 play 处理。
const Set<String> _searchOnlyPrefixes = <String>{
  '帮我搜',
  '帮我找',
  '搜一下',
  '搜索',
  '搜',
};

/// 播控整句表。判定顺序 next → previous → pause → play（同句命中多表取先者）。
const Set<String> _nextPhrases = <String>{
  '下一首',
  '下一曲',
  '下首',
  '下首歌',
  '下一首歌',
  '下一首歌曲',
  '下一支',
  '切歌',
  '切下一首',
  '换一首',
  '换下一首',
  '换歌',
  '跳一首',
  '跳下一首',
  '跳过',
  '再来一首',
  '再来一曲',
  '往后切',
  'next',
  'next song',
  'next track',
  'next one',
  'skip',
  'skip track',
};

const Set<String> _previousPhrases = <String>{
  '上一首',
  '上一曲',
  '上首',
  '上首歌',
  '上一首歌',
  '上一支',
  '上一曲目',
  '回上一首',
  '回上一曲',
  '回退一首',
  '切上一首',
  '前一首',
  '前一首歌',
  '退一首',
  '退一曲',
  '倒一首',
  '往前切',
  'previous',
  'prev track',
  'prev',
  'previous track',
  'previous one',
};

const Set<String> _pausePhrases = <String>{
  '暂停',
  '暂停播放',
  '暂停一下',
  '暂停这首歌',
  '停止',
  '停止播放',
  '停止这首歌',
  '停下来',
  '停下',
  '停一下',
  '停一停',
  '停',
  '停了',
  '别放了',
  '别唱了',
  '别唱',
  '不要放了',
  '不要唱了',
  'pause',
  'pause music',
  'stop',
  'stop music',
};

const Set<String> _playPhrases = <String>{
  '继续',
  '继续播放',
  '接着放',
  '接着播',
  '开始播放',
  '开始',
  '播放',
  'play',
  'play music',
  'resume',
  'resume music',
};

/// 解析一句语音输入。
///
/// 返回 control 时按 [VoiceSearchControl] 执行播控；返回 search 时
/// [VoiceSearchCommand.query] 可能为 null（空串、只有标点、或剥完前缀没剩下
/// 任何内容），调用方不应发起搜索。
VoiceSearchCommand resolveVoiceSearchCommand(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const VoiceSearchCommand.search(null);
  }
  final normalized = _normalize(trimmed);
  if (normalized.isEmpty) {
    // 整句只有标点（「。」「？！」）：语音助手有时把空识别结果连标点送来。
    return const VoiceSearchCommand.search(null);
  }
  // 前缀后面的标点必须再剪一次：_normalize 只处理整句两端，剥掉「播放」后
  // 「播放，稻香」会剩下「，稻香」（搜索词带前导逗号必然打偏），
  // 「播放，下一首」更是整句播控判不中。
  final stripped = _normalize(_stripPolitePrefix(normalized));
  if (stripped.isEmpty || _fillerOnlyPhrases.contains(stripped.toLowerCase())) {
    // 整句就是一个礼貌前缀（「播放」「来一首」）：用户要的是「接着放」，
    // 不是搜索一个叫「播放」的歌名。剥完只剩语气词（「帮我播放一下」→
    // 「一下」）同理——拿「一下」去搜只会搜到垃圾。
    if (_searchOnlyPrefixes.contains(normalized.toLowerCase())) {
      // 「搜索」「帮我找」只表达了动作、没给对象：交给调用方提示没听清。
      return const VoiceSearchCommand.search(null);
    }
    return const VoiceSearchCommand.control(VoiceSearchControl.play);
  }
  final control = _matchControl(stripped);
  if (control != null) {
    return VoiceSearchCommand.control(control);
  }
  // 注意这里用归一化后的文本（保原始大小写、已去首尾标点、已压缩空白）：
  // 拿它去搜索，既不丢「Next to Me」这类英文标题的大小写，也不会把标点当
  // 关键词带上。「剥完为空」已在上面按 play 收口，不会再落到这里。
  return VoiceSearchCommand.search(stripped);
}

/// 归一化：剪掉首尾空白与标点、压缩连续空白。返回值保留原始大小写，
/// 只有匹配时才转小写（搜索词要能按用户说的原样去查）。
String _normalize(String input) {
  var start = 0;
  var end = input.length;
  bool isEdge(String unit) => unit.trim().isEmpty || _edgeChars.contains(unit);
  while (start < end && isEdge(input[start])) {
    start++;
  }
  while (end > start && isEdge(input[end - 1])) {
    end--;
  }
  // 语音识别结果里双空格/全角空格很常见；压缩成单空格后英文才谈得上
  // 「按词比较」。
  return input.substring(start, end).replaceAll(RegExp(r'\s+'), ' ');
}

/// 剥一次礼貌前缀（长前缀优先），返回去掉前缀后 trim 过的剩余文本。
String _stripPolitePrefix(String text) {
  final lower = text.toLowerCase();
  for (final prefix in _politePrefixesLongestFirst) {
    if (!lower.startsWith(prefix)) {
      continue;
    }
    // 前缀表全是中文（大小写无关），按前缀长度从**原文**切片即可保住歌名的
    // 大小写；只剥一次，避免「播放我想听晴天」被连剥两层。
    return text.substring(prefix.length).trim();
  }
  return text;
}

/// 整句命中哪条播控；不命中返回 null。
VoiceSearchControl? _matchControl(String text) {
  final candidate = _stripTrailingParticles(text.toLowerCase());
  if (_matchesPhraseTable(_nextPhrases, candidate)) {
    return VoiceSearchControl.next;
  }
  if (_matchesPhraseTable(_previousPhrases, candidate)) {
    return VoiceSearchControl.previous;
  }
  if (_matchesPhraseTable(_pausePhrases, candidate)) {
    return VoiceSearchControl.pause;
  }
  if (_matchesPhraseTable(_playPhrases, candidate)) {
    return VoiceSearchControl.play;
  }
  return null;
}

/// 整句是否等于表里的某一条。
///
/// 中文没有词边界，整串相等即命中；英文（含空格短语）按空格切词后逐词相等
/// 才算命中——等价于用词边界锚定整句。这条「不是 contains」的规则就是
/// preview / playlist / next to me 不被 play / next 吞掉的原因。
bool _matchesPhraseTable(Set<String> table, String sentence) {
  if (table.contains(sentence)) {
    return true;
  }
  final words = sentence.split(' ');
  if (words.length < 2) {
    return false;
  }
  for (final phrase in table) {
    final phraseWords = phrase.split(' ');
    if (phraseWords.length != words.length) {
      continue;
    }
    var same = true;
    for (var i = 0; i < words.length; i++) {
      if (words[i] != phraseWords[i]) {
        same = false;
        break;
      }
    }
    if (same) {
      return true;
    }
  }
  return false;
}

/// 反复剥句尾语气词（「暂停一下吧」→「暂停」）。
///
/// 加「字符数必须多于语气词」这道闸，是因为剥空之后既不是指令也不是关键词，
/// 只会让调用方多一次无谓的搜索。
String _stripTrailingParticles(String text) {
  var result = text;
  var stripped = true;
  while (stripped) {
    stripped = false;
    for (final particle in _trailingParticles) {
      if (result.length <= particle.length || !result.endsWith(particle)) {
        continue;
      }
      result = result
          .substring(0, result.length - particle.length)
          .trim();
      stripped = true;
      break;
    }
  }
  return result;
}
