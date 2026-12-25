import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/album_detail_page.dart';

class _FakeMusicApi implements MusicApi {
  final List<String> infoAlbumIds = [];
  final List<String> songsAlbumIds = [];
  final List<String> detailAlbumIds = [];
  Future<dynamic> Function()? onAlbumInfo;
  Future<SongPage> Function()? onAlbumSongs;
  ArtistAlbum? albumDetailResult;

  @override
  Future<Map<String, dynamic>> albumInfo(
    String albumId, {
    String? fields,
  }) async {
    infoAlbumIds.add(albumId);
    final handler = onAlbumInfo;
    if (handler != null) return asMap(await handler());
    return <String, dynamic>{};
  }

  @override
  Future<SongPage> albumSongsPageAll(
    String id, {
    int startPage = 1,
    int pageSize = 50,
  }) async {
    songsAlbumIds.add(id);
    final handler = onAlbumSongs;
    if (handler != null) return handler();
    return const SongPage(songs: [], rawItemCount: 0);
  }

  @override
  Future<ArtistAlbum?> albumDetail(String albumId) async {
    detailAlbumIds.add(albumId);
    return albumDetailResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = false;

  @override
  String? errorMessage;

  @override
  bool isLiked(Song song) => false;

  PlaylistSummary? collectedAlbum;
  bool failCollect = false;
  Completer<void>? collectCompleter;
  final List<Map<String, String?>> collectCalls = [];
  final List<PlaylistSummary> uncollectCalls = [];

  @override
  PlaylistSummary? findCollectedAlbum(String albumId) {
    final current = collectedAlbum;
    if (current == null) return null;
    return current.albumId == albumId ? current : null;
  }

  @override
  Future<void> collectAlbum({
    required String name,
    required String albumId,
    String? singerId,
  }) async {
    collectCalls.add({
      'name': name,
      'albumId': albumId,
      'singerId': singerId,
    });
    final pending = collectCompleter;
    if (pending != null) await pending.future;
    if (failCollect) {
      errorMessage = '收藏专辑失败（模拟）';
      notifyListeners();
      return;
    }
    errorMessage = null;
    collectedAlbum = PlaylistSummary(
      id: 'collection_3_1_100_0',
      title: name,
      musiclibId: albumId,
      sourceListId: albumId,
      type: 2,
      isDefault: 0,
    );
    notifyListeners();
  }

  @override
  Future<void> deleteOrUncollectPlaylist(PlaylistSummary playlist) async {
    uncollectCalls.add(playlist);
    errorMessage = null;
    collectedAlbum = null;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = Duration.zero;

  @override
  String? errorMessage;

  @override
  List<Song> queue = [];

  @override
  bool showUnavailableSongs = false;

  @override
  DownloadController? downloadController;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  Song? lastPlayedSong;
  List<Song>? lastQueue;

  @override
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
    int? expectedIntent,
  }) async {
    lastPlayedSong = song;
    lastQueue = queue;
    this.queue = queue ?? [song];
    currentSong = song;
    isPlaying = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Song _song(String id, String title) => Song(
  id: id,
  title: title,
  artist: '周杰伦',
  albumName: '范特西',
  duration: const Duration(seconds: 240),
  hash: 'hash_$id',
);

Song _unavailableSong(String id, String title) => Song(
  id: id,
  title: title,
  artist: '周杰伦',
  albumName: '范特西',
  hash: '',
);

/// 真实通道下 MusicApi.albumInfo 返回的是解包后的裸 Map（data 为 Map 时
/// unwrapData 直接返回 data；为 List 时 _asRawMap 包成 {'data': [...]}）。
Map<String, dynamic> _fullAlbumMap() => {
  'album_id': '123456',
  'album_name': '范特西',
  'author_name': '周杰伦',
  'author_id': '3520',
  'sizable_cover': 'https://x/fantasy_{size}.jpg',
  'publish_date': '2001-09-14',
  'language': '国语',
  'company': '阿尔发音乐',
  'intro': '一张跨时代的专辑。',
  'song_count': '2',
};

void main() {
  late _FakeMusicApi api;
  late _FakeAuthController auth;
  late _FakePlayerController player;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    debugDesktopFormFactorOverride = false;
    api = _FakeMusicApi();
    auth = _FakeAuthController();
    player = _FakePlayerController();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Widget buildSubject({
    String albumId = '123456',
    String? initialTitle,
    String? initialCoverUrl,
    String? initialArtistName,
    TextScaler? textScaler,
  }) {
    Widget page = AlbumDetailPage(
      api: api,
      auth: auth,
      player: player,
      albumId: albumId,
      initialTitle: initialTitle,
      initialCoverUrl: initialCoverUrl,
      initialArtistName: initialArtistName,
    );
    if (textScaler != null) {
      page = MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 800),
          textScaler: textScaler,
        ),
        child: page,
      );
    }
    return MaterialApp(home: page);
  }

  testWidgets('完整展示专辑信息，曲目走 albumSongsPageAll 补全，点击歌曲与播放全部正确入队', (
    tester,
  ) async {
    api.onAlbumInfo = () async => _fullAlbumMap();
    api.onAlbumSongs = () async => SongPage(
      songs: [_song('1', '可爱女人'), _song('2', '简单爱')],
      rawItemCount: 2,
      allSongs: [_song('1', '可爱女人'), _song('2', '简单爱')],
    );

    await tester.pumpWidget(
      buildSubject(
        initialTitle: '入口标题',
        initialCoverUrl: 'https://x/init.jpg',
        initialArtistName: '入口歌手',
      ),
    );
    await tester.pumpAndSettle();

    expect(api.infoAlbumIds, ['123456']);
    expect(api.songsAlbumIds, ['123456']);
    expect(find.text('范特西'), findsWidgets);
    expect(find.text('周杰伦'), findsWidgets);
    expect(find.text('2001-09-14'), findsOneWidget);
    expect(find.text('国语'), findsOneWidget);
    expect(find.text('阿尔发音乐'), findsOneWidget);
    expect(find.text('专辑简介'), findsOneWidget);
    expect(find.text('一张跨时代的专辑。'), findsOneWidget);
    expect(find.text('歌曲 2'), findsOneWidget);
    expect(find.text('可爱女人'), findsOneWidget);
    expect(find.text('简单爱'), findsOneWidget);

    await tester.tap(find.text('简单爱'));
    await tester.pump();
    expect(player.lastPlayedSong?.hash, 'hash_2');
    expect(player.lastQueue?.map((s) => s.hash).toList(), [
      'hash_1',
      'hash_2',
    ]);

    await tester.tap(find.byKey(const ValueKey('album_play_all')));
    await tester.pump();
    expect(player.lastPlayedSong?.hash, 'hash_1');
    expect(player.lastQueue?.length, 2);
  });

  testWidgets('albumInfo 自带 songs 时不再请求 albumSongsPageAll，缺 song_count 回退曲目数', (tester) async {
    api.onAlbumInfo = () async => {
      'album_name': '内嵌曲目专辑',
      'songs': [
        {
          'hash': 'hash_inline',
          'audio_name': '内嵌歌曲',
          'author_name': '歌手甲',
          'album_audio_id': '55',
          'timelength': 180000,
        },
      ],
    };
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(api.songsAlbumIds, isEmpty);
    expect(find.text('内嵌歌曲'), findsOneWidget);
    expect(find.text('歌曲 1'), findsOneWidget);

    await tester.tap(find.text('内嵌歌曲'));
    await tester.pump();
    expect(player.lastPlayedSong?.hash, 'hash_inline');
    expect(player.lastPlayedSong?.albumAudioId, '55');
    expect(player.lastQueue?.length, 1);
  });

  testWidgets('albumInfo 以 data 列表包裹（MusicApi 列表包裹形态）时取首条解析', (tester) async {
    api.onAlbumInfo = () async => {
      'data': [
        {
          'album_id': '123456',
          'album_name': '列表包裹专辑',
          'author_name': '周杰伦',
          'songs': [
            {'hash': 'hash_w', 'audio_name': '包裹曲目', 'author_name': '周杰伦'},
          ],
        },
      ],
    };
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(api.songsAlbumIds, isEmpty);
    expect(find.text('列表包裹专辑'), findsWidgets);
    expect(find.text('包裹曲目'), findsOneWidget);
  });

  testWidgets('部分字段缺失时隐藏空行并显示歌曲空态，不抛异常', (tester) async {
    api.onAlbumInfo = () async => {'album_name': '只有名字'};
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('只有名字'), findsWidgets);
    expect(find.text('发行时间'), findsNothing);
    expect(find.text('语言'), findsNothing);
    expect(find.text('唱片公司'), findsNothing);
    expect(find.text('歌曲数量'), findsNothing);
    expect(find.text('专辑简介'), findsNothing);
    expect(find.text('歌曲'), findsOneWidget);
    expect(find.text('暂无歌曲'), findsOneWidget);
    expect(find.byKey(const ValueKey('album_play_all')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('albumInfo 成功但无字段时用入口信息兜底并展示曲目', (tester) async {
    api.onAlbumInfo = () async => <String, dynamic>{};
    api.onAlbumSongs = () async => SongPage(
      songs: [_song('1', '可爱女人')],
      rawItemCount: 1,
      allSongs: [_song('1', '可爱女人')],
    );
    await tester.pumpWidget(
      buildSubject(
        initialTitle: '入口标题',
        initialCoverUrl: 'https://x/init.jpg',
        initialArtistName: '入口歌手',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('入口标题'), findsWidgets);
    expect(find.text('入口歌手'), findsOneWidget);
    expect(find.text('可爱女人'), findsOneWidget);
    expect(find.text('暂无专辑信息'), findsNothing);
  });

  testWidgets('albumInfo 抛异常展示错误态与重试，重试成功后展示内容', (tester) async {
    var attempts = 0;
    api.onAlbumInfo = () async {
      attempts++;
      if (attempts == 1) throw Exception('boom');
      return _fullAlbumMap();
    };
    api.onAlbumSongs = () async => SongPage(
      songs: [_song('1', '可爱女人')],
      rawItemCount: 1,
      allSongs: [_song('1', '可爱女人')],
    );

    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('专辑加载失败'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(api.infoAlbumIds.length, 1);
    expect(api.songsAlbumIds, isEmpty);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('专辑加载失败'), findsNothing);
    expect(find.text('范特西'), findsWidgets);
    expect(find.text('可爱女人'), findsOneWidget);
  });

  testWidgets('albumInfo 返回失败信封展示错误态，重试后恢复', (tester) async {
    var attempts = 0;
    api.onAlbumInfo = () async {
      attempts++;
      if (attempts == 1) {
        // 父提交后 unwrapData 不再展平失败信封，MusicApi 原样返回该 Map。
        return {
          'status': 0,
          'err_code': 40001,
          'error': '专辑不存在',
        };
      }
      return {'album_name': '恢复专辑'};
    };
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('专辑加载失败'), findsOneWidget);
    expect(find.text('专辑不存在'), findsNothing, reason: '错误详情应转换为友好文案');
    expect(api.songsAlbumIds, isEmpty);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('专辑加载失败'), findsNothing);
    expect(find.text('恢复专辑'), findsWidgets);
    expect(find.text('暂无歌曲'), findsOneWidget);
    expect(api.songsAlbumIds, ['123456']);
  });

  testWidgets('专辑信息成功但曲目加载失败：信息保留，歌曲区可单独重试', (tester) async {
    var songAttempts = 0;
    api.onAlbumInfo = () async => _fullAlbumMap();
    api.onAlbumSongs = () async {
      songAttempts++;
      if (songAttempts == 1) throw Exception('songs down');
      return SongPage(
        songs: [_song('1', '可爱女人')],
        rawItemCount: 1,
        allSongs: [_song('1', '可爱女人')],
      );
    };

    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('范特西'), findsWidgets);
    expect(find.text('一张跨时代的专辑。'), findsOneWidget);
    expect(find.text('歌曲加载失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('album_songs_retry')), findsOneWidget);
    expect(find.text('可爱女人'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('album_songs_retry')));
    await tester.pumpAndSettle();

    expect(songAttempts, 2);
    expect(api.infoAlbumIds.length, 1, reason: '重试曲目不应重复请求专辑信息');
    expect(find.text('歌曲加载失败'), findsNothing);
    expect(find.text('可爱女人'), findsOneWidget);
  });

  testWidgets('成功但无信息且无曲目时展示空态，可刷新', (tester) async {
    api.onAlbumInfo = () async => <String, dynamic>{};
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('暂无专辑信息'), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);

    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(api.infoAlbumIds.length, 2);
  });

  testWidgets('刷新后旧请求迟到响应被丢弃，不覆盖新专辑数据', (tester) async {
    final first = Completer<Map<String, dynamic>>();
    var calls = 0;
    api.onAlbumInfo = () async {
      calls++;
      if (calls == 1) return first.future;
      return {
        'album_name': '新专辑',
        'songs': [
          {'hash': 'hash_new', 'audio_name': '新专辑歌曲', 'author_name': '歌手'},
        ],
      };
    };

    await tester.pumpWidget(buildSubject());
    await tester.pump();
    expect(api.infoAlbumIds.length, 1);

    await tester.tap(find.byKey(const ValueKey('album_detail_refresh')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(api.infoAlbumIds.length, 2);
    expect(find.text('新专辑'), findsWidgets);
    expect(find.text('新专辑歌曲'), findsOneWidget);

    first.complete({'album_name': '旧专辑', 'songs': []});
    await tester.pumpAndSettle();

    expect(find.text('新专辑'), findsWidgets);
    expect(find.text('旧专辑'), findsNothing);
    expect(find.text('新专辑歌曲'), findsOneWidget);
  });

  testWidgets('已登录收藏/取消收藏专辑：调用 auth.collectAlbum / deleteOrUncollectPlaylist 并更新按钮', (
    tester,
  ) async {
    auth.isLoggedIn = true;
    api.onAlbumInfo = () async => _fullAlbumMap();
    api.onAlbumSongs = () async => SongPage(
      songs: [_song('1', '可爱女人'), _song('2', '简单爱')],
      rawItemCount: 2,
      allSongs: [_song('1', '可爱女人'), _song('2', '简单爱')],
    );
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('收藏专辑'), findsOneWidget);
    expect(find.text('取消收藏专辑'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('album_collect_button')));
    await tester.pumpAndSettle();

    expect(auth.collectCalls.length, 1);
    expect(auth.collectCalls.single['name'], '范特西');
    expect(auth.collectCalls.single['albumId'], '123456');
    expect(auth.collectCalls.single['singerId'], '3520');
    expect(find.text('已收藏专辑'), findsOneWidget);
    expect(find.text('取消收藏专辑'), findsOneWidget);
    expect(find.text('收藏专辑'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('album_collect_button')));
    await tester.pumpAndSettle();

    expect(auth.uncollectCalls.length, 1);
    expect(auth.uncollectCalls.single.albumId, '123456');
    expect(find.text('已取消收藏专辑'), findsOneWidget);
    expect(find.text('收藏专辑'), findsOneWidget);
    expect(find.text('取消收藏专辑'), findsNothing);
  });

  testWidgets('未登录点击收藏只提示登录，不调用收藏接口', (tester) async {
    auth.isLoggedIn = false;
    api.onAlbumInfo = () async => _fullAlbumMap();
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('album_collect_button')));
    await tester.pumpAndSettle();

    expect(auth.collectCalls, isEmpty);
    expect(find.text('请先登录后再收藏专辑'), findsOneWidget);
    expect(find.text('收藏专辑'), findsOneWidget);
  });

  testWidgets('收藏失败提示错误并保持未收藏；歌手 id 缺失时从曲目歌手回退', (tester) async {
    auth
      ..isLoggedIn = true
      ..failCollect = true;
    api.onAlbumInfo = () async => {
      'album_id': '123456',
      'album_name': '范特西',
      'author_name': '周杰伦',
    };
    final songWithAuthor = Song(
      id: '1',
      title: '可爱女人',
      artist: '周杰伦',
      hash: 'hash_1',
      artists: const [ArtistRef(id: '7788', name: '周杰伦')],
    );
    api.onAlbumSongs = () async => SongPage(
      songs: [songWithAuthor],
      rawItemCount: 1,
      allSongs: [songWithAuthor],
    );
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('album_collect_button')));
    await tester.pumpAndSettle();

    expect(auth.collectCalls.length, 1);
    expect(auth.collectCalls.single['singerId'], '7788');
    expect(find.text('操作失败：收藏专辑失败（模拟）'), findsOneWidget);
    expect(find.text('收藏专辑'), findsOneWidget);
    expect(find.text('取消收藏专辑'), findsNothing);
  });

  testWidgets('歌手 id 在专辑与曲目中都缺失时回退 albumDetail 补全', (tester) async {
    auth.isLoggedIn = true;
    api.onAlbumInfo = () async => {
      'album_id': '123456',
      'album_name': '范特西',
      'author_name': '周杰伦',
    };
    api.albumDetailResult = const ArtistAlbum(
      id: '123456',
      name: '范特西',
      authorId: '9900',
    );
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('album_collect_button')));
    await tester.pumpAndSettle();

    expect(api.detailAlbumIds, ['123456']);
    expect(auth.collectCalls.single['singerId'], '9900');
  });

  testWidgets('无 hash 下架曲按设置置灰展示、不可播放，播放队列仅含可播曲目', (tester) async {
    api.onAlbumInfo = () async => {
      'album_id': '123456',
      'album_name': '范特西',
      'author_name': '周杰伦',
    };
    final playable1 = _song('1', '可爱女人');
    final playable2 = _song('2', '简单爱');
    final unavailable = _unavailableSong('u1', '已下架歌曲');
    api.onAlbumSongs = () async => SongPage(
      songs: [playable1, playable2],
      rawItemCount: 3,
      allSongs: [playable1, unavailable, playable2],
    );
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    // 默认设置关闭：只展示可播放曲目，提示有下架曲未显示。
    expect(find.text('可爱女人'), findsOneWidget);
    expect(find.text('简单爱'), findsOneWidget);
    expect(find.text('已下架歌曲'), findsNothing);
    expect(find.text('歌曲 2'), findsOneWidget);
    expect(find.text('1 首歌曲已下架或暂无版权，未在列表中显示'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('album_play_all')));
    await tester.pump();
    expect(player.lastQueue?.map((s) => s.hash).toList(), ['hash_1', 'hash_2']);

    // 打开「显示已下架歌曲」：按原始顺序展示 3 行，下架曲置灰不可播。
    player.showUnavailableSongs = true;
    player.notifyListeners();
    await tester.pump();

    expect(find.text('已下架歌曲'), findsOneWidget);
    expect(find.text('歌曲 3'), findsOneWidget);
    expect(find.text('1 首歌曲已下架或暂无版权，已置灰显示'), findsOneWidget);
    final playedBefore = player.lastPlayedSong?.hash;
    await tester.tap(find.text('已下架歌曲'));
    // 当前处于播放态（悬浮唱片动画不停），用固定 pump 等待 SnackBar 入场。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(player.lastPlayedSong?.hash, playedBefore, reason: '下架曲点击不应切歌');
    expect(
      find.text('该歌曲已下架或暂无版权，可在搜索中寻找其他版本'),
      findsOneWidget,
    );

    // 播放全部仍只包含可播放曲目。
    await tester.tap(find.byKey(const ValueKey('album_play_all')));
    await tester.pump();
    expect(player.lastQueue?.map((s) => s.hash).toList(), ['hash_1', 'hash_2']);

    // 关闭设置后下架曲重新隐藏。
    player.showUnavailableSongs = false;
    player.notifyListeners();
    await tester.pump();
    expect(find.text('已下架歌曲'), findsNothing);
    expect(find.text('歌曲 2'), findsOneWidget);
  });

  testWidgets('albumInfo 内联 songs 中的无 hash 下架曲也保留并按设置展示', (tester) async {
    player.showUnavailableSongs = true;
    api.onAlbumInfo = () async => {
      'album_name': '内联含下架曲',
      'songs': [
        {'hash': 'hash_ok', 'audio_name': '可播曲', 'author_name': '周杰伦'},
        {'hash': '', 'audio_name': '内联下架曲', 'author_name': '周杰伦'},
      ],
    };
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(api.songsAlbumIds, isEmpty);
    expect(find.text('可播曲'), findsOneWidget);
    expect(find.text('内联下架曲'), findsOneWidget);
    expect(find.text('歌曲 2'), findsOneWidget);

    await tester.tap(find.text('内联下架曲'));
    await tester.pumpAndSettle();
    expect(player.lastPlayedSong, isNull);
    expect(
      find.text('该歌曲已下架或暂无版权，可在搜索中寻找其他版本'),
      findsOneWidget,
    );
  });

  testWidgets('窄屏大字体下头部（含收藏按钮）与歌曲列表不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.onAlbumInfo = () async => {
      'album_name': '一张名字特别特别长的专辑用来验证大字体换行不会溢出',
      'author_name': '周杰伦 / 方文山 / 其他合作歌手',
      'publish_date': '2001-09-14',
      'language': '国语',
      'company': '一个名字非常非常长的唱片公司有限责任公司',
      'intro': '很长的简介内容，用于验证在大字体模式下文本能够正常换行展示而不会出现溢出异常。',
      'songs': [
        {
          'hash': 'hash_long',
          'audio_name': '一首名字非常非常长的歌曲用来验证列表行在大字体下不会溢出',
          'author_name': '周杰伦',
        },
      ],
    };
    await tester.pumpWidget(
      buildSubject(textScaler: const TextScaler.linear(1.4)),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('一张名字特别特别长的专辑'), findsWidgets);
    expect(find.text('收藏专辑'), findsOneWidget);
  });
}
