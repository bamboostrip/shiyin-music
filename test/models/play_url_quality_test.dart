// 音质策略 P0（上游 83ee73a8 / 283d9141 / b434da98）：
// PlayUrl 解析服务端实际码率/格式、直链后缀推断、只在低于请求档位时提示降级。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  group('PlayUrl 实际码率/格式解析', () {
    test('解析 br/ext 字段并映射档位', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.flac'],
        'hash': 'ABC123',
        'br': 999,
        'ext': 'flac',
      });
      expect(url.actualBr, 999);
      expect(url.actualFormat, 'flac');
      expect(url.actualQualityLabel, 'FLAC');
    });

    test('br=320 / 128 映射为 320K / 128K', () {
      expect(
        PlayUrl.fromJson({
          'url': ['https://example.com/a.mp3'],
          'br': 320,
        }).actualQualityLabel,
        '320K',
      );
      expect(
        PlayUrl.fromJson({
          'url': ['https://example.com/a.mp3'],
          'br': 128,
        }).actualQualityLabel,
        '128K',
      );
    });

    test('bps 单位归一：320000 → 320K，999000 → FLAC', () {
      expect(
        PlayUrl.fromJson({
          'url': ['https://example.com/a.mp3'],
          'br': 320000,
        }).actualQualityLabel,
        '320K',
      );
      expect(
        PlayUrl.fromJson({
          'url': ['https://example.com/a.flac'],
          'br': 999000,
        }).actualQualityLabel,
        'FLAC',
      );
    });

    test('无 br 且直链无扩展名时不误报', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song'],
        'hash': 'ABC',
      });
      expect(url.actualBr, isNull);
      expect(url.actualFormat, isNull);
      expect(url.actualQualityLabel, '');
    });

    test('br 为 0 或负数视为未提供，退化到容器格式判断而不是显示 0K', () {
      final zero = PlayUrl.fromJson({
        'url': ['https://example.com/song.mp3'],
        'hash': 'H',
        'br': 0,
      });
      expect(zero.actualBr, isNull);
      expect(zero.actualQualityLabel, '');
      expect(zero.labelFor(AudioQuality.lossless), 'MP3');
      expect(
        PlayUrl.qualityLabelFor(
          br: -1,
          format: 'flac',
          requested: AudioQuality.lossless,
        ),
        '',
      );
    });
  });

  group('酷狗直链后缀推断格式（服务端不回码率）', () {
    test('无 ext 字段时从直链后缀推断容器格式（忽略查询参数）', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/path/song.flac?sign=abc&t=1'],
        'hash': 'H',
      });
      expect(url.actualBr, isNull);
      expect(url.actualFormat, 'flac');
    });

    test('请求无损却拿到 mp3 时提示降级 MP3', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.mp3'],
        'hash': 'H',
      });
      expect(url.labelFor(AudioQuality.lossless), 'MP3');
    });

    test('请求无损确实拿到 flac 时不提示', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.flac'],
        'hash': 'H',
      });
      expect(url.labelFor(AudioQuality.lossless), '');
    });

    test('请求 320K 拿到 mp3 不产生无意义提示', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.mp3'],
        'hash': 'H',
      });
      expect(url.labelFor(AudioQuality.high), '');
    });

    test('请求 320K 却拿到 flac 属升级，不提示', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.flac'],
        'hash': 'H',
      });
      expect(url.labelFor(AudioQuality.high), '');
    });

    test('码率优先于格式推断', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.mp3'],
        'hash': 'H',
        'br': 320,
      });
      expect(url.labelFor(AudioQuality.lossless), '320K');
    });

    test('请求 320K 实际只有 128K 时提示降级', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.mp3'],
        'hash': 'H',
        'br': 128,
      });
      expect(url.labelFor(AudioQuality.high), '128K');
    });

    test('请求无损实际 flac（br 已升格）不提示', () {
      final url = PlayUrl.fromJson({
        'url': ['https://example.com/song.flac'],
        'hash': 'H',
        'br': 999,
      });
      expect(url.labelFor(AudioQuality.lossless), '');
    });
  });

  group('qualityLabelFor 直接调用', () {
    test('未知格式返回空串，m4a 在请求无损时提示 M4A', () {
      expect(PlayUrl.qualityLabelFor(format: null, requested: AudioQuality.lossless), '');
      expect(PlayUrl.qualityLabelFor(format: '', requested: AudioQuality.lossless), '');
      expect(
        PlayUrl.qualityLabelFor(format: 'm4a', requested: AudioQuality.lossless),
        'M4A',
      );
    });

    test('formatFromUrl 识别常见容器', () {
      expect(PlayUrl.formatFromUrl('https://x/a/b.FLAC?x=1'), 'flac');
      expect(PlayUrl.formatFromUrl('https://x/a/b.mp3'), 'mp3');
      expect(PlayUrl.formatFromUrl('https://x/a/b.m4a'), 'm4a');
      expect(PlayUrl.formatFromUrl('https://x/a/b.wav'), 'wav');
      expect(PlayUrl.formatFromUrl('https://x/a/b.ape'), 'ape');
      expect(PlayUrl.formatFromUrl('https://x/a/b'), isNull);
      expect(PlayUrl.formatFromUrl(''), isNull);
    });
  });
}
