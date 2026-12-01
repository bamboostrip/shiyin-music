// 已下线来源（历史网易云缓存 → SongSource.removed）的下载短路用例。
//
// 本轮移除网易云外链播放后，旧缓存里 source='netease' 的歌曲被标记为
// removed，其 ne_ hash 是假 hash。下载链路曾漏掉短路，会拿它去打酷狗
// /song/url 并写失败条目；这里锁住「不打 API + 落 failed 条目」的行为。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/download_service.dart';
import 'package:shiyin_music/services/music_api.dart';

class _FakeDownloadService extends Fake implements DownloadService {
  @override
  String cacheKeyFor(Song song, AudioQuality quality) =>
      '${song.hash}_${quality.apiValue}';

  @override
  Set<String> inFlightKeysFor(DownloadTaskKind kind) => const {};
}

class _RecordingApi extends Fake implements MusicApi {
  final songUrlCalls = <String>[];

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    songUrlCalls.add(song.hash);
    return PlayUrl(url: 'https://example.com/${song.hash}.mp3', hash: song.hash);
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('removed 歌曲下载不打酷狗 API，落 failed 条目并点名来源已下线', () async {
    final api = _RecordingApi();
    final controller = DownloadController(_FakeDownloadService(), api);

    const song = Song(
      id: '123456',
      title: '晴天',
      artist: '周杰伦',
      hash: 'ne_123456',
      source: SongSource.removed,
    );

    await controller.download(song, AudioQuality.standard);

    expect(
      api.songUrlCalls,
      isEmpty,
      reason: 'removed 歌的 ne_ 假 hash 绝不能拿去打酷狗 /song/url',
    );
    final entry = controller.entryFor(song);
    expect(entry, isNotNull);
    expect(entry!.status, DownloadStatus.failed);
    expect(entry.error, contains('来源已下线'));

    controller.dispose();
  });
}
