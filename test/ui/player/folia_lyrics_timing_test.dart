import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_lyrics_timing.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_stage_artwork.dart';

LyricLine _line(
  int seconds,
  String text, {
  Duration? duration,
  String? translation,
  String? romanization,
  List<LyricWord> words = const [],
}) {
  return LyricLine(
    time: Duration(seconds: seconds),
    text: text,
    duration: duration,
    translation: translation,
    romanization: romanization,
    words: words,
  );
}

void main() {
  group('Folia 歌词时间轴', () {
    final lines = [_line(0, '第一句'), _line(4, '第二句'), _line(8, '第三句')];

    test('行索引用二分定位；首句前 -1，边界时刻切到新句，末句保持', () {
      expect(FoliaLyricsTiming.activeIndex(const [], Duration.zero), -1);
      expect(
        FoliaLyricsTiming.activeIndex(lines, const Duration(seconds: -1)),
        -1,
      );
      expect(FoliaLyricsTiming.activeIndex(lines, Duration.zero), 0);
      expect(
        FoliaLyricsTiming.activeIndex(
          lines,
          const Duration(milliseconds: 3999),
        ),
        0,
      );
      expect(
        FoliaLyricsTiming.activeIndex(lines, const Duration(seconds: 4)),
        1,
      );
      expect(
        FoliaLyricsTiming.activeIndex(lines, const Duration(seconds: 8)),
        2,
      );
      expect(
        FoliaLyricsTiming.activeIndex(lines, const Duration(minutes: 10)),
        2,
      );
    });

    test('重复时间戳取最后一个，避免新句开始还被旧句占焦点', () {
      final duplicate = [_line(0, '旧句'), _line(0, '新句'), _line(1, '后句')];
      expect(FoliaLyricsTiming.activeIndex(duplicate, Duration.zero), 1);
    });

    test('点亮时长优先逐词真实终点，再 line.duration、下一句间隔、兜底', () {
      final timed = _line(
        1,
        '一二',
        duration: const Duration(seconds: 9),
        words: const [
          LyricWord(
            time: Duration(seconds: 1),
            duration: Duration(milliseconds: 400),
            text: '一',
          ),
          LyricWord(
            time: Duration(milliseconds: 1700),
            duration: Duration(milliseconds: 800),
            text: '二',
          ),
        ],
      );
      expect(
        FoliaLyricsTiming.sweepDurationMs([
          timed,
          const LyricLine(time: Duration(seconds: 20), text: '后'),
        ], 0),
        1500,
      );
      expect(
        FoliaLyricsTiming.sweepDurationMs([
          _line(1, '显式', duration: const Duration(milliseconds: 3200)),
          _line(9, '后'),
        ], 0),
        3200,
      );
      expect(
        FoliaLyricsTiming.sweepDurationMs([_line(1, '甲'), _line(5, '乙')], 0),
        4000,
      );
      expect(FoliaLyricsTiming.sweepDurationMs([_line(1, '末句')], 0), 5000);
      expect(FoliaLyricsTiming.sweepDurationMs(lines, -1), 5000);
      expect(FoliaLyricsTiming.sweepDurationMs(lines, 99), 5000);
    });

    test('脏时长做夹取，避免一帧完成或分钟级扫光', () {
      expect(
        FoliaLyricsTiming.sweepDurationMs([
          _line(0, '太快', duration: const Duration(milliseconds: 20)),
          _line(1, '后'),
        ], 0),
        FoliaLyricsTiming.minimumSweepMs,
      );
      expect(
        FoliaLyricsTiming.sweepDurationMs([
          _line(0, '太长', duration: const Duration(hours: 2)),
        ], 0),
        FoliaLyricsTiming.maximumSweepMs,
      );
      expect(
        FoliaLyricsTiming.sweepDurationMs([
          _line(0, '负时长', duration: const Duration(seconds: -8)),
          _line(2, '后'),
        ], 0),
        2000,
      );
    });

    test('windowAt 按真实 elapsed 计算 progress/entry/pulse 并夹在区间内', () {
      final timed = [
        _line(
          1,
          '唱',
          words: const [
            LyricWord(
              time: Duration(seconds: 1),
              duration: Duration(seconds: 1),
              text: '唱',
            ),
          ],
        ),
        _line(5, '后来'),
      ];
      final before = FoliaLyricsTiming.windowAt(
        timed,
        const Duration(milliseconds: 200),
        0,
      );
      expect(before.elapsedMs, 0);
      expect(before.progress, 0);
      expect(before.entry, 0);

      final middle = FoliaLyricsTiming.windowAt(
        timed,
        const Duration(milliseconds: 1250),
        0,
      );
      expect(middle.startMs, 1000);
      expect(middle.sweepMs, 1000);
      expect(middle.elapsedMs, 250);
      expect(middle.progress, closeTo(0.25, 0.0001));
      expect(middle.entry, closeTo(250 / 420, 0.0001));
      expect(middle.pulse, inInclusiveRange(0.18, 1.0));

      final after = FoliaLyricsTiming.windowAt(
        timed,
        const Duration(milliseconds: 2500),
        0,
      );
      expect(after.elapsedMs, 1000);
      expect(after.progress, 1);
      expect(after.entry, 1);
      expect(after.pulse, closeTo(0.18, 0.0001));

      final none = FoliaLyricsTiming.windowAt(timed, Duration.zero, -1);
      expect(none.progress, 0);
      expect(none.pulse, lessThan(0.3));
    });

    test('入场缓出单调且阻尼到 1', () {
      expect(FoliaLyricsTiming.easeOutCubic(0), 0);
      expect(FoliaLyricsTiming.easeOutCubic(1), 1);
      var previous = -1.0;
      for (var i = 0; i <= 10; i++) {
        final value = FoliaLyricsTiming.easeOutCubic(i / 10);
        expect(value, greaterThanOrEqualTo(previous));
        expect(value, inInclusiveRange(0, 1));
        previous = value;
      }
    });
  });

  group('Folia 逐字时间计划', () {
    test('逐词时间映射到实际文本 rune，空白不占可见字形', () {
      final line = _line(
        10,
        'Hi 世界!',
        words: const [
          LyricWord(
            time: Duration(seconds: 10),
            duration: Duration(milliseconds: 400),
            text: 'Hi',
          ),
          LyricWord(
            time: Duration(milliseconds: 10400),
            duration: Duration(milliseconds: 250),
            text: '世',
          ),
          LyricWord(
            time: Duration(milliseconds: 10650),
            duration: Duration(milliseconds: 350),
            text: '界',
          ),
          LyricWord(
            time: Duration(seconds: 11),
            duration: Duration(milliseconds: 200),
            text: '!',
          ),
        ],
      );
      final runes = FoliaRevealSchedule.build(line, sweepMs: 1200);
      expect(runes.length, 6);
      expect(runes.map((r) => r.visible).toList(), [
        true,
        true,
        false,
        true,
        true,
        true,
      ]);
      expect(runes.map((r) => r.startOffset).toList(), [0, 1, 2, 3, 4, 5]);
      expect(runes[0].startMs, 0);
      expect(runes[0].endMs, 200);
      expect(runes[1].startMs, 200);
      expect(runes[1].endMs, 400);
      expect(runes[3].startMs, 400);
      expect(runes[3].endMs, 650);
      expect(runes[4].startMs, 650);
      expect(runes[4].endMs, 1000);
      expect(runes[5].startMs, 1000);
      expect(runes[5].endMs, 1200);

      expect(foliaRuneReveal(runes[0], 150), closeTo(0.75, 0.0001));
      expect(foliaRuneReveal(runes[2], 500), 0);
      expect(foliaRuneReveal(runes[3], 500), closeTo(0.4, 0.0001));
      expect(foliaRuneReveal(runes[5], 999), 0);
      expect(foliaRuneReveal(runes[5], 1100), closeTo(0.5, 0.0001));
      expect(foliaRuneReveal(runes[5], 5000), 1);
    });

    test('词表与显示文本对不上时安全回退整行均匀点亮', () {
      final line = _line(
        0,
        'Hello world',
        words: const [
          LyricWord(
            time: Duration.zero,
            duration: Duration(milliseconds: 400),
            text: 'Goodbye',
          ),
        ],
      );
      final runes = FoliaRevealSchedule.build(line, sweepMs: 1000);
      final visible = runes.where((r) => r.visible).toList();
      expect(visible.length, 10);
      expect(visible.first.startMs, 0);
      expect(visible.first.endMs, 100);
      expect(visible.last.startMs, 900);
      expect(visible.last.endMs, 1000);
    });

    test('UTF-16 代理对保留两码元偏移，空文本返回空计划', () {
      final emoji = FoliaRevealSchedule.build(_line(0, 'A😀B'), sweepMs: 900);
      expect(emoji.length, 3);
      expect(emoji[0].endOffset, 1);
      expect(emoji[1].startOffset, 1);
      expect(emoji[1].endOffset, 3);
      expect(emoji[2].startOffset, 3);
      expect(emoji[2].endOffset, 4);
      expect(FoliaRevealSchedule.build(_line(0, ''), sweepMs: 900), isEmpty);
    });
  });

  group('Folia 舞台美术种子', () {
    test('同曲稳定同色同星尘，不同曲能覆盖多套配色', () {
      final first = FoliaArtwork.forSeed('song-alpha');
      final second = FoliaArtwork.forSeed('song-alpha');
      expect(first.seedHash, second.seedHash);
      expect(first.palette, second.palette);
      expect(first.motes.length, FoliaArtwork.moteCount);
      expect(second.motes.length, first.motes.length);
      for (var i = 0; i < first.motes.length; i++) {
        final a = first.motes[i];
        final b = second.motes[i];
        expect(a.x, b.x);
        expect(a.y, b.y);
        expect(a.radius, b.radius);
        expect(a.phase, b.phase);
        expect(a.sparkle, b.sparkle);
      }
      final palettes = {
        for (var i = 0; i < 30; i++)
          FoliaArtwork.forSeed('track-$i').palette.name,
      };
      expect(palettes.length, FoliaPalette.presets.length);
      expect(foliaStableHash('same-input'), foliaStableHash('same-input'));
    });

    test('部分星尘带十字星芒，数量固定不随时钟分配', () {
      final artwork = FoliaArtwork.forSeed('stars');
      expect(artwork.motes.where((mote) => mote.sparkle).length, 6);
      for (final mote in artwork.motes) {
        expect(mote.x, inInclusiveRange(0, 1));
        expect(mote.y, inInclusiveRange(0, 1));
        expect(mote.radius, greaterThan(0.5));
        expect(mote.alpha, inInclusiveRange(0, 1));
      }
    });
  });
}
