// 数据缓存的大小统计与清理范围一致性回归测试：
// shiyin_cached_playlists_*（歌单缓存旧版双写 key）计入大小统计后，
// 「清理数据缓存」也必须一并清除，否则清理提示成功但大小几乎不变。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/services/cache_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('getCacheSize/getCacheCount 与 clearAllCache 覆盖同一批 key', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'cache_home': '{"savedAt":1,"payload":{}}',
      'cache_playlist_42': '{"savedAt":1,"payload":{}}',
      // 歌单缓存旧版双写 key：计入统计，也必须被清理。
      'shiyin_cached_playlists_42': '[{"id":"a"},{"id":"b"}]',
      // 非数据缓存：登出凭证等不得被「清理数据缓存」动到。
      'shiyin_token': 'secret',
      'shiyin_liked_hashes': '[]',
    });

    final service = CacheService();
    expect(await service.getCacheCount(), 3);
    expect(await service.getCacheSize(), greaterThan(0));

    await service.clearAllCache();

    expect(await service.getCacheCount(), 0);
    expect(await service.getCacheSize(), 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('shiyin_token'), 'secret');
    expect(prefs.getString('shiyin_liked_hashes'), '[]');
    expect(prefs.getKeys(), unorderedEquals(<String>['shiyin_token', 'shiyin_liked_hashes']));
  });

  test('按账号清理只动该账号的用户缓存，保留全站内容缓存与首页缓存', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'cache_home': '{}',
      'cache_user_42': '{}',
      'cache_user_playlists_42': '{}',
      'cache_user_playlists_43': '{}',
      // 全站内容缓存（多账号共用）：任何账号的清理都不得碰。
      'cache_playlist_42': '{}',
      'cache_artist_42': '{}',
      'shiyin_cached_playlists_42': '[]',
    });

    final service = CacheService();
    // 身份不明时什么都不清（避免误删别人的离线数据）。
    await service.clearUserCache(null);
    await service.clearUserCache('');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('cache_user_playlists_42'), '{}');
    expect(prefs.getString('cache_user_playlists_43'), '{}');

    await service.clearUserCache('42');

    expect(prefs.getString('cache_user_42'), isNull);
    expect(prefs.getString('cache_user_playlists_42'), isNull);
    expect(
      prefs.getString('cache_user_playlists_43'),
      '{}',
      reason: '别的账号的用户缓存不得被连带清掉',
    );
    expect(prefs.getString('cache_home'), '{}');
    expect(prefs.getString('cache_playlist_42'), '{}');
    expect(prefs.getString('cache_artist_42'), '{}');
  });
}
