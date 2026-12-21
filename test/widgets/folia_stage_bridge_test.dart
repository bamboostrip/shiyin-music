import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/folia_stage_style.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_stage_artwork.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_stage_bridge.dart';

const _scriptPrefix = 'window.FoliaEmbed&&window.FoliaEmbed.receive(';

Map<String, dynamic> _decodeScript(String script) {
  expect(script.startsWith(_scriptPrefix), isTrue);
  expect(script.endsWith(');'), isTrue);
  final body = script.substring(_scriptPrefix.length, script.length - 2);
  return jsonDecode(body) as Map<String, dynamic>;
}

String _hex(int argb) {
  final rgb = argb & 0xFFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0')}';
}

List<LyricLine> _sampleLines() {
  return <LyricLine>[
    LyricLine(
      time: const Duration(seconds: 1),
      duration: const Duration(seconds: 2),
      text: 'Hello world',
      translation: '你好，世界',
      romanization: 'ni hao',
      words: const <LyricWord>[
        LyricWord(
          time: Duration(milliseconds: 1200),
          duration: Duration(milliseconds: 600),
          text: 'Hello',
        ),
        LyricWord(
          time: Duration(milliseconds: 1800),
          duration: Duration(milliseconds: 700),
          text: ' world',
        ),
      ],
    ),
    const LyricLine(
      time: Duration(seconds: 4),
      text: '   ',
      translation: '   ',
    ),
    LyricLine(
      time: const Duration(seconds: 12),
      duration: const Duration(seconds: 1),
      text: '第三句',
      words: const <LyricWord>[
        LyricWord(
          time: Duration(seconds: 12),
          duration: Duration(milliseconds: 1700),
          text: '第三句',
        ),
      ],
    ),
  ];
}

FoliaStageDocument _document({
  FoliaStageStyle mode = FoliaStageStyle.lumiere,
  List<LyricLine>? lines,
  bool showTranslation = true,
  bool showRomanization = false,
}) {
  return FoliaStageDocument(
    mode: mode,
    lines: lines ?? _sampleLines(),
    paletteSeed: 'seed-1',
    showTranslation: showTranslation,
    showRomanization: showRomanization,
    lyricScale: 1.2,
    songTitle: '夜航',
    songArtist: '测试歌手',
    songAlbum: '测试专辑',
    coverUrl: 'https://example.com/cover.jpg',
    duration: const Duration(seconds: 60),
  );
}

void main() {
  group('FoliaStageStyle 样式清单', () {
    test('覆盖开源 Folia 的 19 种 visualizer，id 唯一', () {
      expect(FoliaStageStyle.values, hasLength(19));
      expect(
        FoliaStageStyle.values.map((style) => style.id).toSet(),
        <String>{
          'cadenza',
          'cappella',
          'claddagh',
          'classic',
          'diorama',
          'fume',
          'hanabi',
          'lumiere',
          'machi',
          'metaphor',
          'monet',
          'nebbia',
          'partita',
          'pendolo',
          'sonnet',
          'still',
          'tempera',
          'tilt',
          'tune',
        },
      );
      for (final style in FoliaStageStyle.values) {
        expect(style.label, isNotEmpty);
        expect(style.description, isNotEmpty);
      }
    });

    test('未知/空 id 回退默认绘光', () {
      expect(FoliaStageStyle.fromId('hanabi'), FoliaStageStyle.hanabi);
      expect(FoliaStageStyle.fromId(null), FoliaStageStyle.lumiere);
      expect(FoliaStageStyle.fromId(''), FoliaStageStyle.lumiere);
      expect(FoliaStageStyle.fromId('mod:x:y'), FoliaStageStyle.lumiere);
    });
  });

  group('歌词行桥接', () {
    test('毫秒转秒、保留 fullText / 译文 / 音译 / 逐词时间', () {
      final lines = buildFoliaBridgeLines(_sampleLines());
      expect(lines, hasLength(3));

      final first = lines[0];
      expect(first['id'], 'line-0');
      expect(first['startTime'], 1.0);
      expect(first['endTime'], 3.0);
      expect(first['fullText'], 'Hello world');
      expect(first['translation'], '你好，世界');
      expect(first['romanization'], 'ni hao');
      final words = first['words'] as List<dynamic>;
      expect(words, hasLength(2));
      expect(words[0], <String, dynamic>{
        'text': 'Hello',
        'startTime': 1.2,
        'endTime': 1.8,
      });
      expect(words[1], <String, dynamic>{
        'text': ' world',
        'startTime': 1.8,
        'endTime': 2.5,
      });
    });

    test('行结束时间：无行时长时用下一行起点，空白译文/音译不下发', () {
      final lines = buildFoliaBridgeLines(_sampleLines());
      expect(lines[1]['startTime'], 4.0);
      expect(lines[1]['endTime'], 12.0);
      expect(lines[1]['fullText'], '   ');
      expect(lines[1].containsKey('translation'), isFalse);
      expect(lines[1].containsKey('romanization'), isFalse);
      expect(lines[1]['words'], isEmpty);
    });

    test('行结束时间：逐词末点长于声明的行时长时取逐词末点', () {
      final lines = buildFoliaBridgeLines(_sampleLines());
      expect(lines[2]['startTime'], 12.0);
      expect(lines[2]['endTime'], 13.7);
    });

    test('末行无时长、无逐词、无下一行时兜底 5 秒；逐词零时长抬到 1ms', () {
      final lines = buildFoliaBridgeLines(<LyricLine>[
        const LyricLine(
          time: Duration(seconds: 2),
          text: '最后一句',
          words: <LyricWord>[
            LyricWord(
              time: Duration(seconds: 2),
              duration: Duration.zero,
              text: '最',
            ),
          ],
        ),
      ]);
      expect(lines.single['endTime'], 7.0);
      final words = lines.single['words'] as List<dynamic>;
      expect(words.single['startTime'], 2.0);
      expect(words.single['endTime'], 2.001);
    });
  });

  group('整包文档载荷', () {
    test('样式、时钟、主题、歌曲元数据与开关全部映射到上游字段', () {
      final doc = _document(
        mode: FoliaStageStyle.hanabi,
        showRomanization: true,
      );
      final payload = buildFoliaBridgePayload(
        doc,
        position: const Duration(milliseconds: 2500),
        playing: true,
      );

      expect(payload['mode'], 'hanabi');
      expect(payload['positionSec'], 2.5);
      expect(payload['playing'], isTrue);
      expect(payload['durationSec'], 60.0);
      expect(payload['seed'], 'seed-1');
      expect(payload['lyricsFontScale'], 1.2);
      expect(payload['showTranslation'], isTrue);
      expect(payload['showRomanization'], isTrue);
      expect(payload['songTitle'], '夜航');
      expect(payload['songArtist'], '测试歌手');
      expect(payload['songAlbum'], '测试专辑');
      expect(payload['coverUrl'], 'https://example.com/cover.jpg');

      final palette = FoliaPalette.fromSeed('seed-1');
      expect(payload['theme'], <String, dynamic>{
        'name': 'Folia ${palette.name}',
        'backgroundColor': _hex(palette.backgroundBottom.toARGB32()),
        'primaryColor': _hex(palette.glowText.toARGB32()),
        'accentColor': _hex(palette.accent.toARGB32()),
        'secondaryColor': _hex(palette.beam.toARGB32()),
        'fontStyle': 'sans',
        'animationIntensity': 'normal',
      });
    });

    test('未知总时长回退到末行结束点；字号越界夹到 0.7–1.5；本地路径封面不下发', () {
      final doc = FoliaStageDocument(
        mode: FoliaStageStyle.classic,
        lines: _sampleLines(),
        paletteSeed: 'seed-2',
        showTranslation: false,
        showRomanization: false,
        lyricScale: 99,
        coverUrl: 'content://media/external/audio/1',
      );
      final payload = buildFoliaBridgePayload(
        doc,
        position: const Duration(milliseconds: -100),
        playing: false,
      );
      expect(payload['durationSec'], 13.7);
      expect(payload['lyricsFontScale'], 1.5);
      expect(payload['coverUrl'], isNull);
      expect(payload['positionSec'], 0.0);
    });
  });

  group('FoliaStageBridge 推送节流', () {
    test('未就绪不推时钟；文档首次整包，相同文档不重发', () {
      final bridge = FoliaStageBridge();
      final now = DateTime(2026, 1, 1, 12);
      final doc = _document();

      expect(
        bridge.clockScript(
          position: const Duration(seconds: 1),
          playing: true,
          now: now,
        ),
        isNull,
      );

      final first = bridge.documentScript(
        doc,
        position: const Duration(seconds: 2),
        playing: true,
        now: now,
      );
      expect(first, isNotNull);
      final payload = _decodeScript(first!);
      expect(payload['mode'], 'lumiere');
      expect(payload['positionSec'], 2.0);
      expect(payload['playing'], isTrue);

      expect(
        bridge.documentScript(
          doc,
          position: const Duration(seconds: 3),
          playing: true,
          now: now.add(const Duration(seconds: 1)),
        ),
        isNull,
      );
    });

    test('样式/开关/歌词引用变化才重发整包', () {
      final bridge = FoliaStageBridge();
      final now = DateTime(2026, 1, 1, 12);
      final lines = _sampleLines();
      final doc = _document(lines: lines);
      bridge.documentScript(
        doc,
        position: Duration.zero,
        playing: true,
        now: now,
      );

      final sameContentNewList = _document(lines: _sampleLines());
      expect(
        bridge.documentScript(
          sameContentNewList,
          position: Duration.zero,
          playing: true,
          now: now,
        ),
        isNotNull,
        reason: '列表引用变了（可能换了歌），必须重发避免沿用旧歌词缓存',
      );

      final another = _document(lines: lines, mode: FoliaStageStyle.hanabi);
      final script = bridge.documentScript(
        another,
        position: Duration.zero,
        playing: true,
        now: now,
      );
      expect(_decodeScript(script!)['mode'], 'hanabi');

      final translationOff = _document(
        lines: lines,
        mode: FoliaStageStyle.hanabi,
        showTranslation: false,
      );
      final script2 = bridge.documentScript(
        translationOff,
        position: Duration.zero,
        playing: true,
        now: now,
      );
      expect(_decodeScript(script2!)['showTranslation'], isFalse);
    });

    test('播放中容差内不发时钟；漂移超限发紧凑载荷并重设锚点', () {
      final bridge = FoliaStageBridge(
        driftTolerance: const Duration(milliseconds: 300),
      );
      final t0 = DateTime(2026, 1, 1, 12);
      final doc = _document();
      bridge.documentScript(
        doc,
        position: const Duration(seconds: 2),
        playing: true,
        now: t0,
      );

      expect(
        bridge.clockScript(
          position: const Duration(seconds: 2, milliseconds: 250),
          playing: true,
          now: t0.add(const Duration(milliseconds: 250)),
        ),
        isNull,
        reason: '每 200ms 的进度回调不应逐条跨桥',
      );

      final drifted = bridge.clockScript(
        position: const Duration(seconds: 2),
        playing: true,
        now: t0.add(const Duration(milliseconds: 400)),
      );
      expect(drifted, isNotNull);
      expect(_decodeScript(drifted!), <String, dynamic>{
        'positionSec': 2.0,
        'playing': true,
      });

      // 新锚点 t0+400ms、位置 2.0s：再过 300ms 位置 2.3s 恰好等于估算值。
      expect(
        bridge.clockScript(
          position: const Duration(milliseconds: 2300),
          playing: true,
          now: t0.add(const Duration(milliseconds: 700)),
        ),
        isNull,
      );
    });

    test('暂停、恢复、seek 立即同步；暂停期间估算位置不漂移', () {
      final bridge = FoliaStageBridge();
      final t0 = DateTime(2026, 1, 1, 12);
      final doc = _document();
      bridge.documentScript(
        doc,
        position: const Duration(seconds: 5),
        playing: true,
        now: t0,
      );

      final paused = bridge.clockScript(
        position: const Duration(seconds: 5),
        playing: false,
        now: t0.add(const Duration(milliseconds: 50)),
      );
      expect(_decodeScript(paused!), <String, dynamic>{
        'positionSec': 5.0,
        'playing': false,
      });

      expect(
        bridge.clockScript(
          position: const Duration(seconds: 5),
          playing: false,
          now: t0.add(const Duration(seconds: 30)),
        ),
        isNull,
      );

      final seeked = bridge.clockScript(
        position: const Duration(seconds: 8),
        playing: false,
        now: t0.add(const Duration(seconds: 31)),
      );
      expect(_decodeScript(seeked!)['positionSec'], 8.0);

      final resumed = bridge.clockScript(
        position: const Duration(seconds: 8),
        playing: true,
        now: t0.add(const Duration(seconds: 32)),
      );
      expect(_decodeScript(resumed!), <String, dynamic>{
        'positionSec': 8.0,
        'playing': true,
      });
    });

    test('reset 后必须重新整包，不再发旧的时钟锚点', () {
      final bridge = FoliaStageBridge();
      final now = DateTime(2026, 1, 1, 12);
      final doc = _document();
      bridge.documentScript(
        doc,
        position: Duration.zero,
        playing: true,
        now: now,
      );
      bridge.reset();

      expect(
        bridge.clockScript(
          position: const Duration(seconds: 9),
          playing: true,
          now: now.add(const Duration(seconds: 9)),
        ),
        isNull,
      );
      final script = bridge.documentScript(
        doc,
        position: const Duration(seconds: 9),
        playing: true,
        now: now,
      );
      expect(_decodeScript(script!)['positionSec'], 9.0);
    });
  });

  group('渲染器回传消息', () {
    test('合法 seek 解析为 Duration，非法/其他类型忽略', () {
      expect(
        decodeFoliaSeekMessage('{"type":"seek","timeSec":12.345}'),
        const Duration(microseconds: 12345000),
      );
      expect(
        decodeFoliaSeekMessage('{"type":"seek","timeSec":0}'),
        Duration.zero,
      );
      expect(decodeFoliaSeekMessage('{"type":"seek","timeSec":-1}'), isNull);
      expect(
        decodeFoliaSeekMessage('{"type":"seek","timeSec":"12"}'),
        isNull,
      );
      expect(decodeFoliaSeekMessage('{"type":"ready"}'), isNull);
      expect(decodeFoliaSeekMessage('not-json'), isNull);
      expect(decodeFoliaSeekMessage('[]'), isNull);
    });
  });
}
