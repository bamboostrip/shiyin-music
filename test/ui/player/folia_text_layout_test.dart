import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_stage_artwork.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_text_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final artwork = FoliaArtwork.forSeed('layout-test');
  const lines = [
    LyricLine(
      time: Duration(seconds: 0),
      text: '第一句歌词',
      translation: 'First line',
      romanization: 'di yi ju ge ci',
    ),
    LyricLine(
      time: Duration(seconds: 4),
      text: 'Second line of the song',
      translation: '第二行',
      romanization: 'second romanization',
    ),
    LyricLine(time: Duration(seconds: 8), text: '最后一句'),
  ];

  FoliaTypographySpec spec({
    double width = 360,
    double height = 520,
    double lyricScale = 1,
    bool showTranslation = true,
    bool showRomanization = true,
  }) {
    return FoliaTypographySpec(
      width: width,
      height: height,
      lyricScale: lyricScale,
      showTranslation: showTranslation,
      showRomanization: showRomanization,
      palette: artwork.palette,
      textDirection: TextDirection.ltr,
    );
  }

  group('Folia 排版规格', () {
    test('字号随视口与用户缩放变化，并限制在可读范围', () {
      final normal = spec();
      expect(normal.heroFontSize, closeTo(33.84, 0.001));
      expect(normal.auxiliaryFontSize, greaterThanOrEqualTo(14));
      expect(normal.maxTextWidth, 308);
      expect(
        spec(lyricScale: 1.5).heroFontSize,
        greaterThan(normal.heroFontSize),
      );
      expect(spec(lyricScale: 0.7).heroFontSize, lessThan(normal.heroFontSize));
      expect(spec(width: 900).heroFontSize, 40, reason: '宽屏主字号封顶');
      expect(spec(width: 200).heroFontSize, 31, reason: '窄屏主字号保底');
    });

    test('译文开且本行有译文时优先；缺失时允许音译回退', () {
      final normal = spec();
      expect(normal.auxiliaryTextFor(lines[0]), 'First line');
      expect(normal.showsTranslationFor(lines[0]), isTrue);
      expect(normal.showsTranslationFor(lines[2]), isFalse);

      final noTranslation = spec(showTranslation: false);
      expect(noTranslation.auxiliaryTextFor(lines[0]), 'di yi ju ge ci');
      expect(noTranslation.auxiliaryTextFor(lines[1]), 'second romanization');
      final onlyLyrics = spec(showTranslation: false, showRomanization: false);
      expect(onlyLyrics.auxiliaryTextFor(lines[0]), isNull);
    });
  });

  group('Folia TextPainter 缓存', () {
    test('主歌词三层共享排版，字形盒按可见 rune 生成', () {
      final cache = FoliaTextLayoutCache()..configure(spec());
      addTearDown(cache.dispose);
      final hero = cache.artworkFor(
        index: 0,
        role: FoliaTextRole.hero,
        line: lines[0],
        lyrics: lines,
      );
      expect(hero.base.height, closeTo(hero.bright!.height, 0.001));
      expect(hero.base.height, closeTo(hero.glow!.height, 0.001));
      expect(hero.glyphs.length, 5, reason: '第一句歌词五个可见汉字');
      expect(hero.glyphs.every((g) => g.rects.isNotEmpty), isTrue);
      expect(hero.auxiliary, isNotNull);
      expect(hero.sweepMs, 4000, reason: '无逐词数据时用下一行时间差');
      expect(cache.length, 1);
    });

    test('超长句/大字号只收主歌词，高度不越舞台上限', () {
      final small = spec(width: 320, height: 300, lyricScale: 1.5);
      final cache = FoliaTextLayoutCache()..configure(small);
      addTearDown(cache.dispose);
      final long = LyricLine(
        time: Duration.zero,
        text: '这是一个很长很长的歌词句子用来检查舞台自动收缩不会把手机屏幕撑坏',
        translation:
            'A deliberately long translation to keep the hero line readable',
      );
      final hero = cache.artworkFor(
        index: 0,
        role: FoliaTextRole.hero,
        line: long,
        lyrics: [long],
      );
      expect(hero.fontSize, lessThan(small.heroFontSize));
      expect(hero.fontSize, greaterThanOrEqualTo(22));
      expect(hero.height, lessThanOrEqualTo(small.heroMaxHeight + 0.01));
      expect(hero.glyphs.length, long.text.length);
    });

    test('邻句最多两行并省略，复用同一邻行缓存', () {
      final cache = FoliaTextLayoutCache()..configure(spec());
      addTearDown(cache.dispose);
      final next = cache.artworkFor(
        index: 1,
        role: FoliaTextRole.neighbor,
        line: lines[1],
        lyrics: lines,
      );
      expect(next.base.maxLines, 2);
      expect(next.auxiliary, isNull);
      expect(next.glow, isNull);
      expect(next.bright, isNull);
      final again = cache.artworkFor(
        index: 1,
        role: FoliaTextRole.neighbor,
        line: lines[1],
        lyrics: lines,
      );
      expect(identical(next, again), isTrue);
      expect(cache.length, 1);
    });

    test('保留窗口始终只有焦点主句 + 上/下邻句，切焦点淘汰旧布局', () {
      final cache = FoliaTextLayoutCache()..configure(spec());
      addTearDown(cache.dispose);
      for (var i = 0; i < lines.length; i++) {
        cache.artworkFor(
          index: i,
          role: FoliaTextRole.hero,
          line: lines[i],
          lyrics: lines,
        );
      }
      expect(cache.length, 3);
      cache.retainAround(1);
      expect(cache.length, 1, reason: '仅 hero 角色命中时保留当前焦点主句');
      cache.artworkFor(
        index: 0,
        role: FoliaTextRole.neighbor,
        line: lines[0],
        lyrics: lines,
      );
      cache.artworkFor(
        index: 2,
        role: FoliaTextRole.neighbor,
        line: lines[2],
        lyrics: lines,
      );
      expect(cache.length, 3);
      cache.retainAround(2);
      expect(cache.length, 0, reason: '焦点 1→2 后旧主句与旧邻角色都不再复用');
      cache.artworkFor(
        index: 2,
        role: FoliaTextRole.hero,
        line: lines[2],
        lyrics: lines,
      );
      cache.artworkFor(
        index: 1,
        role: FoliaTextRole.neighbor,
        line: lines[1],
        lyrics: lines,
      );
      expect(cache.length, 2);

      cache.configure(spec(showTranslation: false));
      expect(cache.length, 0, reason: '显示设置变化立即清空旧颜色/断行布局');
    });
  });
}
