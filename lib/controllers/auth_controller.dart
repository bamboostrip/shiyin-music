import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import '../core/api_client.dart';
import '../models/music_models.dart';
import '../services/app_log_service.dart';
import '../services/cache_service.dart';
import '../services/device_init_service.dart';
import '../services/music_api.dart';
import '../services/network_monitor.dart';
import '../services/prefs_write.dart';
import '../services/vip_background_task.dart';

class AuthController extends ChangeNotifier {
  AuthController(this._api, this._cacheService, {DeviceInitService? deviceInit})
    : _deviceInitOverride = deviceInit {
    _vipBackgroundTask.onClaimSuccess = () => refreshProfile(silent: true);
    // 断网启动时 refreshProfile（含 VIP 状态查询）与每日 VIP 领取都会失败，
    // 且没有其他时机补跑；恢复网络后静默刷新用户数据并补跑领取任务
    // （schedule 自带当日去重，当天已领过则直接跳过）。
    _networkRestoredSub = NetworkMonitor.instance.onConnectivityRestored.listen(
      (_) {
        if (!isLoggedIn) return;
        unawaited(() async {
          await refreshProfile(silent: true);
          _vipBackgroundTask.schedule(session);
        }());
      },
    );
  }

  static const _tokenKey = 'shiyin_token';
  static const _t1Key = 'shiyin_t1';
  static const _sessionIdKey = 'shiyin_session_id';
  static const _userIdKey = 'shiyin_user_id';
  static const _savedAccountsKey = 'shiyin_saved_accounts';
  /// 「正在移除当前账号」的标记（值为 uid）。见 [restore] 的自愈分支。
  static const _pendingRemovalKey = 'shiyin_pending_account_removal';
  static const _playlistCachePrefix = 'shiyin_cached_playlists';
  static const _playlistEmptyCountPrefix = 'shiyin_playlist_empty_count';

  /// 红心集合 / fileId 映射的键前缀：实际键是「前缀_ + userId」。
  ///
  /// 多账号下必须按账号分键——沿用全局单键时，切号后红心要么串号、要么
  /// 离线切号直接为空（本账号的数据存在别人的键里）。
  static const _likedHashesPrefix = 'shiyin_liked_hashes';
  static const _likedFileIdsPrefix = 'shiyin_liked_fileids';

  /// 旧版（单账号时代）的全局红心键：与上面的前缀同名但没有 userId 后缀。
  /// 仅用于「能认定归属时」的一次性迁移与登出兜底清理。
  static const _legacyLikedHashesKey = 'shiyin_liked_hashes';
  static const _legacyLikedFileIdsKey = 'shiyin_liked_fileids';
  final MusicApi _api;
  final CacheService _cacheService;
  final DeviceInitService? _deviceInitOverride;
  late final DeviceInitService _deviceInit =
      _deviceInitOverride ?? DeviceInitService(_api);
  late final VipBackgroundTask _vipBackgroundTask = VipBackgroundTask(_api);

  /// 自动领取 VIP 任务，供设置页绑定开关 / 立即领取 / 状态展示。
  VipBackgroundTask get vipClaim => _vipBackgroundTask;

  bool isRestoring = true;
  bool isLoading = false;
  String? errorMessage;
  LoginSession? session;
  UserProfile? profile;
  UserVipInfo? vipInfo;
  List<PlaylistSummary> playlists = const [];

  /// 本机已保存账号，恒按 [SavedAccount.lastUsedAt] 降序（首个即最近使用）。
  /// 登录/恢复/切号成功后由 [_upsertSavedAccount] 合并写入。
  List<SavedAccount> savedAccounts = const [];

  /// 账号列表是否已从磁盘加载过（未加载时直接写会把已有账号覆盖掉）。
  bool _savedAccountsLoaded = false;

  final Set<String> _likedHashes = {};
  final Map<String, int> _hashToFileId = {};
  StreamSubscription<void>? _networkRestoredSub;

  /// 收藏写操作互斥链：服务端全量同步（清空重建）、单曲点赞增删、
  /// 歌单批量增删对收藏集合的写改统一串行执行，
  /// 避免并发写互相覆盖（刚点下的赞被同步的旧列表清掉）。
  Future<void> _likedMutationLock = Future.value();

  /// 入队一段已持锁的收藏集合变更。链上吞掉错误保证后续任务不被卡死；
  /// 返回原 task 供调用方感知错误（不得在已持有锁的上下文内调用）。
  Future<void> _enqueueLikedMutation(Future<void> Function() body) {
    final task = _likedMutationLock.then((_) => body());
    _likedMutationLock = task.catchError((Object _) {});
    return task;
  }

  /// 账号级操作互斥链（切换 / 移除 / 退出）。
  ///
  /// 与 [_likedMutationLock] 分工不同：那条链保护「收藏集合的写」，这条链
  /// 保护「活动会话的身份切换」。两者若并发，切换过程中排队的收藏写会把
  /// 旧账号的增删打到新账号的会话上，所以切换必须先让旧任务的代次失效
  /// （见 [_accountGeneration]），而不是只等旧链排空。
  Future<void> _authOpLock = Future.value();

  Future<void> _enqueueAuthOp(Future<void> Function() body) {
    final task = _authOpLock.then((_) => body());
    _authOpLock = task.catchError((Object _) {});
    return task;
  }

  /// 身份类操作入口：先进 [_authOpLock] 串行，再走 [_run] 的 loading/错误收口。
  ///
  /// 登录与切号必须互斥：两条路径都会改写「会话 + 四个活动键 + 内存集合」，
  /// 且每一步之间都有 await。并发时能拼出「token 属 A、userId 属 B」的
  /// 半切换状态，而 UI 上只是「登录后数据不对」，极难排查。
  Future<void> _runIdentityOp(
    Future<void> Function() action, {
    bool silent = false,
  }) => _enqueueAuthOp(() => _run(action, silent: silent));

  /// 账号代次：每次身份变化（切号 / 新登录 / 登出）递增。
  ///
  /// 所有「跨 await 的异步任务」都必须在进入时快照代次，await 回来后比对；
  /// 不一致即代表任务属于上一个账号，必须原地放弃（不写内存、不写盘、不
  /// notify）。这是旧账号资料/红心写进新账号缓存与保存条目的根因所在。
  int _accountGeneration = 0;

  /// 在途的资料刷新任务，供 [switchAccount] 排空。
  ///
  /// 用集合而不是单槽：`refreshProfile` 的入口有好几个（网络恢复、歌单导入
  /// 完成、VIP 回调、登录/切号自身），单槽只能记住最后一次，更早发起的那条
  /// 永远不会被切号等待——它虽然被代次守卫拦住了写入，却仍会多发一次通知、
  /// 多占一个 RTT。
  final Set<Future<void>> _inflightProfileRefreshes = <Future<void>>{};

  /// 当前活动账号 id（未登录为 null）。
  String? get currentUserId => session?.userId;

  /// 身份修订号：每次「身份被改写」（切号提交、新登录、登出、切号回滚）
  /// 都会递增。
  ///
  /// UI 侧判「换人了没有」必须用它，而不是只比 [currentUserId]：
  /// 切号失败回滚时 userId 会从 A 变回 A，但**中间有一段窗口**（第 4 步写
  /// session 之后、第 5 步判定成败之前）客户端已经在用新账号的凭证，这期间
  /// 落地过以新身份请求来的数据（首页 SWR、歌词等）。只比 userId 的 UI 永远
  /// 察觉不到这次「脏窗口」，会把新账号的数据继续挂在原账号界面上。
  int get identityRevision => _accountGeneration;

  /// 查本机已保存账号；不存在返回 null。
  SavedAccount? savedAccountFor(String userId) {
    for (final account in savedAccounts) {
      if (account.userId == userId) return account;
    }
    return null;
  }

  bool get isLoggedIn => session?.isValid == true;

  bool isLiked(Song song) => _likedHashes.contains(song.hash);

  int get likedCount {
    final playlist = likedPlaylist;
    if (playlist != null && playlist.songCount != null) {
      return playlist.songCount!;
    }
    return _likedHashes.length;
  }

  /// 点赞切换（乐观更新）：
  ///
  /// 点下瞬间即翻转本地收藏状态并 [notifyListeners]，红心当帧变色；
  /// 服务端确认仍走 [_likedMutationLock] 互斥链串行，失败则回滚本地
  /// 状态并重新通知、原样 rethrow（调用方的 toast 逻辑不变）。
  ///
  /// 乐观翻转与动作快照都在同步段执行（首个 await 之前）：快速连点时
  /// 第二次读到的是已翻转后的状态，方向判定天然正确；链内只执行本次
  /// 点按快照到的动作（增 / 删），不再重新判定方向。
  Future<void> toggleLike(Song song) async {
    final playlist = likedPlaylist;
    if (playlist == null) return;

    final targetListId = playlist.listId?.isNotEmpty == true
        ? playlist.listId!
        : playlist.id;
    // 本次点按的动作快照 + 回滚所需的前态（同步段，无 await）。
    final wasLiked = _likedHashes.contains(song.hash);
    final prevFileId = _hashToFileId[song.hash];
    if (wasLiked) {
      _likedHashes.remove(song.hash);
      _hashToFileId.remove(song.hash);
    } else {
      _likedHashes.add(song.hash);
    }
    notifyListeners();

    // 账号代次快照（同步段，无 await）：切号会把这条写操作顶到新会话上——
    // 闭包真正开跑时若代次已变，直接放弃，不写内存集合、不落盘、不发请求。
    final gen = _accountGeneration;
    final uid = session?.userId;

    // 服务端增删入互斥链，避免被并发的全量同步覆盖。
    final task = _likedMutationLock.then((_) async {
      if (gen != _accountGeneration || session?.userId != uid) return;
      try {
        Map<String, dynamic>? resp;
        if (wasLiked) {
          // fileId 来源优先级（已持有互斥锁，同步直接跑执行体）：
          // 1. 点按前快照 prevFileId（最可信；乐观段已清映射，必须用快照）；
          // 2. 无快照时先全量同步拿服务端真值，再用映射；
          //    绝不能直接信任 song.id——搜索/首页来的 Song 其 id 是
          //    MixSongID 而非 fileid，用它删服务端会静默失败，
          //    本地乐观移除在下次同步时被打回（“取消红心不生效”）。
          // 3. 同步失败才回退试 song.id（歌单页的 Song 其 id 即 fileid）。
          var fileId = prevFileId;
          if (fileId == null) {
            // 必须带上代次快照：不带的话切号期间它会先 clear() 掉**新账号**
            // 的内存集合、再用**旧账号**的服务端列表填满并按旧 uid 落盘。
            final synced = await _syncLikedSongsLocked(gen: gen, uid: uid);
            // 同步是 await 点：期间切号会把内存集合换成新账号的，之后任何
            // 内存写/落盘都等于污染，直接收手（服务端请求也还没发）。
            if (!_sameAccount(gen, uid)) return;
            fileId = _hashToFileId[song.hash];
            if (fileId == null) {
              if (synced) {
                // 同步成功但服务端没有此歌：同步结果即真值（比如另一台
                // 设备已取消、或前一次点赞请求失败），保持乐观移除，
                // 不得回滚加回——否则本地与服务端永久分叉。
                notifyListeners();
                await _persistLikedHashes(uid);
                return;
              }
              fileId = _resolvePlaylistFileId(song);
              if (fileId == null) {
                _likedHashes.add(song.hash);
                if (prevFileId != null) _hashToFileId[song.hash] = prevFileId;
                notifyListeners();
                throw Exception('无法定位歌曲在歌单中的 fileid，请下拉刷新后重试');
              }
            }
          }
          try {
            resp = await _api.removeSongsFromPlaylist(
              targetListId,
              [song],
              fileIds: [fileId],
            );
            if (!_sameAccount(gen, uid)) return;
            // Rust 层业务失败不抛错（只回传 status/error_code 信封），
            // 不校验就会“本地已取消、服务端没删”，重启同步后红心回来。
            _ensurePlaylistMutationSuccess(resp, '取消收藏');
          } catch (error) {
            if (!_sameAccount(gen, uid)) return;
            // 快照 fileId 可能是旧值（另一设备删后重加，fileid 已变）：
            // 同步一次拿新 fileId 重试，仍失败才走外层回滚。
            if (prevFileId != null && fileId == prevFileId) {
              // 同 A1：重同步必须带代次快照，否则会把新账号的集合清掉。
              final synced = await _syncLikedSongsLocked(gen: gen, uid: uid);
              if (!_sameAccount(gen, uid)) return;
              final freshId = _hashToFileId[song.hash];
              if (synced && freshId == null) {
                // 与上方 fileId 缺失的主路径同语义：同步成功且服务端已无
                // 此歌——首次删除实际已生效（或另一设备已取消），同步结果
                // 即真值，保持乐观移除并落盘。此处 rethrow 会让外层回滚把
                // 红心加回，本地与服务端分叉到下次同步才收敛，且用户看到
                // 「取消失败」实为已成功。
                notifyListeners();
                await _persistLikedHashes(uid);
                return;
              }
              if (synced && freshId != null && freshId != prevFileId) {
                resp = await _api.removeSongsFromPlaylist(
                  targetListId,
                  [song],
                  fileIds: [freshId],
                );
                if (!_sameAccount(gen, uid)) return;
                _ensurePlaylistMutationSuccess(resp, '取消收藏');
                _likedHashes.remove(song.hash);
                _hashToFileId.remove(song.hash);
                _updateLikedCountFromResponse(resp);
                notifyListeners();
                await _persistLikedHashes(uid);
                return;
              }
            }
            rethrow;
          }
          if (!_sameAccount(gen, uid)) return;
          // 幂等确认（同步段已做乐观移除；期间若被全量同步重建则清掉）。
          _likedHashes.remove(song.hash);
          _hashToFileId.remove(song.hash);
        } else {
          resp = await _api.addToPlaylist(targetListId, song);
          if (!_sameAccount(gen, uid)) return;
          _ensurePlaylistMutationSuccess(resp, '收藏');
          // 幂等确认（期间若被全量同步清空则补回）。
          _likedHashes.add(song.hash);
          if (resp != null) {
            final info = resp['info'];
            if (info is List && info.isNotEmpty) {
              final fid = info[0]['fileid'];
              if (fid is int) {
                _hashToFileId[song.hash] = fid;
              } else if (fid is String) {
                final parsed = int.tryParse(fid);
                if (parsed != null) _hashToFileId[song.hash] = parsed;
              }
            }
          }
        }
        _updateLikedCountFromResponse(resp);
        // 先通知再落盘：红心不经过磁盘写等待；await 的仍是完整任务。
        notifyListeners();
        await _persistLikedHashes(uid);
      } catch (error) {
        // 服务端失败：回滚到点按前状态并通知，调用方感知原错误。
        // 切号后内存集合已属于新账号，绝不能拿旧账号的「点按前状态」回写。
        // 也**不能 rethrow**：这次点按是被身份切换主动作废的，抛出去会让
        // 调用方（通知栏红心、歌曲行）弹一个「收藏失败」的假失败——用户看到
        // 红心没变，却被告知失败，实际是这次操作按设计被丢弃了。
        if (!_sameAccount(gen, uid)) return;
        if (wasLiked) {
          _likedHashes.add(song.hash);
          if (prevFileId != null) _hashToFileId[song.hash] = prevFileId;
        } else {
          _likedHashes.remove(song.hash);
          _hashToFileId.remove(song.hash);
        }
        notifyListeners();
        rethrow;
      }
    });
    // 链上吞掉错误，保证后续互斥任务不被前置失败卡死；调用方仍感知原错误。
    _likedMutationLock = task.catchError((Object _) {});
    await task;
  }

  PlaylistSummary? get likedPlaylist {
    for (final playlist in playlists) {
      if (playlist.isLikedPlaylist) {
        return playlist;
      }
    }
    return null;
  }

  List<PlaylistSummary> get createdPlaylists {
    return playlists
        .where(
          (playlist) =>
              !playlist.isCollectedAlbum &&
              (playlist.isCreatedPlaylist || playlist.isSystemDefaultCollect),
        )
        .toList();
  }

  List<PlaylistSummary> get collectedPlaylists {
    return playlists
        .where(
          (playlist) =>
              !playlist.isLikedPlaylist &&
              !playlist.isCollectedAlbum &&
              !playlist.isSystemDefaultCollect &&
              !playlist.isCreatedPlaylist,
        )
        .toList();
  }

  List<PlaylistSummary> get collectedAlbums {
    return playlists.where((playlist) => playlist.isCollectedAlbum).toList();
  }

  PlaylistSummary? findUserPlaylist(PlaylistSummary playlist) {
    // 专辑：库内条目的 id 是 listid，页面上是 album id，按 albumId 对齐。
    final albumId = playlist.albumId;
    for (final item in playlists) {
      if (albumId != null &&
          albumId.isNotEmpty &&
          item.isCollectedAlbum &&
          item.albumId == albumId) {
        return item;
      }
      if (item.id == playlist.id ||
          (playlist.listId != null && item.listId == playlist.listId) ||
          (item.sourceGlobalId != null && item.sourceGlobalId == playlist.id) ||
          (playlist.sourceGlobalId != null &&
              item.sourceGlobalId == playlist.sourceGlobalId)) {
        return item;
      }
    }
    return null;
  }

  /// 收藏夹里按专辑 id 找条目（专辑页「已收藏/取消收藏」与收藏后校验共用）。
  PlaylistSummary? findCollectedAlbum(String albumId) {
    final id = albumId.trim();
    if (id.isEmpty) return null;
    for (final playlist in playlists) {
      if (playlist.isCollectedAlbum && playlist.albumId == id) {
        return playlist;
      }
    }
    return null;
  }

  bool isPlaylistInLibrary(PlaylistSummary playlist) {
    return findUserPlaylist(playlist) != null;
  }

  bool canEditPlaylist(PlaylistSummary playlist) {
    if (!isLoggedIn) return false;
    final item = findUserPlaylist(playlist);
    if (item != null) {
      return item.canEditTracks;
    }
    final myUserId = session?.userId;
    if (myUserId != null &&
        myUserId.isNotEmpty &&
        playlist.creatorUserId != null &&
        playlist.creatorUserId!.isNotEmpty &&
        myUserId == playlist.creatorUserId) {
      return playlist.canEditTracks;
    }
    return false;
  }

  Future<void> createPlaylist(String name, {bool private = false}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    await _run(() async {
      await _api.createPlaylist(trimmed, private: private);
      playlists = await _loadUserPlaylistsWithCache();
    });
  }

  Future<void> collectPlaylist(PlaylistSummary playlist) async {
    await _run(() async {
      await _api.collectPlaylist(
        name: playlist.title,
        globalCollectionId: playlist.id,
      );
      playlists = await _loadUserPlaylistsWithCache();
    });
  }

  /// 收藏专辑（issue #47）。上游 add_list 可能返回空负载，因此以
  /// 「重新拉取后库里能查到这张专辑」为成功判据。
  Future<void> collectAlbum({
    required String name,
    required String albumId,
    String? singerId,
  }) async {
    final gen = _accountGeneration;
    final uid = session?.userId;
    await _run(() async {
      final resp = await _api.collectAlbum(
        name: name,
        albumId: albumId,
        singerId: singerId,
      );
      final status = resp['status'];
      final errorCode = resp['error_code'];
      final msg = resp['msg'] ?? resp['message'];
      AppLogService.instance.log(
        '[album] /album/sub 响应: status=$status error_code=$errorCode '
        'msg=$msg singerId=$singerId data=${_briefJson(resp)}',
      );
      final refreshed = await _loadUserPlaylistsWithCache(uid);
      // 切号后这份结果属于旧账号，不能落到新会话上。
      if (!_sameAccount(gen, uid)) return;
      // 空结果说明列表暂时拿不到（接口失败/缓存回退）：保留原列表，
      // 既不误报收藏失败，也不能把用户的歌单库清空。
      if (refreshed.isNotEmpty) playlists = refreshed;
      if (findCollectedAlbum(albumId) == null) {
        _logAlbumCollectFailure(albumId);
        if (refreshed.isEmpty) {
          AppLogService.instance.log(
            '[album] 收藏结果无法确认：/user/playlist 返回空列表',
          );
          return;
        }
        throw ApiException(
          '收藏专辑失败（status=$status, error_code=$errorCode, msg=$msg）',
        );
      }
    });
  }

  String _briefJson(Object? value) {
    final text = jsonEncode(value);
    return text.length <= 300 ? text : '${text.substring(0, 300)}…';
  }

  /// 收藏没生效时把库内最接近的条目落盘（不再额外打上游接口）：
  /// 用来区分「请求被拒」与「条目字段没被识别成专辑」。
  void _logAlbumCollectFailure(String albumId) {
    final candidates = playlists
        .where((p) => p.sourceListId == albumId || p.musiclibId == albumId)
        .map(
          (p) =>
              'name=${p.title} listid=${p.listId} type=${p.type} '
              'source=${p.source} gid=${p.sourceGlobalId} '
              'srcListId=${p.sourceListId} musiclib=${p.musiclibId}',
        )
        .join(' | ');
    AppLogService.instance.log(
      '[album] 收藏未生效: albumId=$albumId 库内=${playlists.length} '
      '候选=${candidates.isEmpty ? '无' : candidates}',
    );
  }

  /// 取消收藏专辑（issue #47）：与取消收藏歌单同一条上游路径，
  /// 库内条目按 listid 删除（收藏专辑的 listid 由 `/user/playlist` 带回）。
  Future<void> deleteOrUncollectPlaylist(PlaylistSummary playlist) async {
    final target = findUserPlaylist(playlist) ?? playlist;
    if (target.isLikedPlaylist || target.isSystemDefaultCollect) {
      throw Exception(
        target.isSystemDefaultCollect
            ? '「默认收藏」为系统歌单，无法删除'
            : '「我喜欢」无法删除',
      );
    }
    final listId = _playlistListId(target);
    if (listId == null) {
      throw Exception('无法删除：缺少歌单 listid');
    }
    await _run(() async {
      await _api.deletePlaylist(listId);
      playlists = await _loadUserPlaylistsWithCache();
      await _syncLikedSongs();
    });
  }

  Future<void> addSongToPlaylist(PlaylistSummary playlist, Song song) async {
    await addSongsToPlaylist(playlist, [song]);
  }

  /// 批量添加（一次 API 请求）。
  Future<void> addSongsToPlaylist(
    PlaylistSummary playlist,
    List<Song> songs,
  ) async {
    if (songs.isEmpty) return;
    final listId = _playlistListId(playlist);
    if (listId == null) return;
    // 代次快照：切号后这条写操作绝不能再落到新账号的内存/磁盘上。
    final gen = _accountGeneration;
    final uid = session?.userId;
    await _run(() async {
      final resp = await _api.addSongsToPlaylist(listId, songs);
      // await 回来先验身份：切号后这份响应属于旧账号，写进 playlists 或
      // 收藏集合都是串号。
      if (!_sameAccount(gen, uid)) return;
      // 拉歌单本身是 await 点：回来时可能已经切号，赋值前要再验一次，
      // 否则旧账号的歌单会被画到新会话上（直到下次刷新）。
      final refreshedPlaylists = await _loadUserPlaylistsWithCache(uid);
      if (!_sameAccount(gen, uid)) return;
      playlists = refreshedPlaylists;
      if (playlist.isLikedPlaylist) {
        // 收藏集合写改入互斥链，避免与并发的全量同步互相覆盖。
        await _enqueueLikedMutation(() async {
          if (!_sameAccount(gen, uid)) return;
          for (final song in songs) {
            if (song.hash.isNotEmpty) {
              _likedHashes.add(song.hash);
            }
          }
          final info = resp?['info'];
          if (info is List) {
            for (var i = 0; i < info.length && i < songs.length; i++) {
              final item = info[i];
              if (item is Map) {
                final fid = item['fileid'];
                final hash = songs[i].hash;
                if (fid is int && hash.isNotEmpty) {
                  _hashToFileId[hash] = fid;
                }
              }
            }
          }
          await _persistLikedHashes(uid);
        });
      }
    });
  }

  Future<void> removeSongFromPlaylist(
    PlaylistSummary playlist,
    Song song,
  ) async {
    await removeSongsFromPlaylist(playlist, [song]);
  }

  /// 批量从歌单删除（一次 API 请求）。
  Future<void> removeSongsFromPlaylist(
    PlaylistSummary playlist,
    List<Song> songs,
  ) async {
    if (songs.isEmpty) return;
    final target = findUserPlaylist(playlist) ?? playlist;
    final listId = _playlistListId(target);
    if (listId == null) return;
    // 代次快照：同 addSongsToPlaylist，切号后不得再写新账号的收藏集合。
    final gen = _accountGeneration;
    final uid = session?.userId;
    await _run(() async {
      if (target.isLikedPlaylist) {
        final missing = songs.any((s) => _resolvePlaylistFileId(s) == null);
        if (missing) {
          await _syncLikedSongs();
          if (!_sameAccount(gen, uid)) return;
        }
      }
      final fileIds = <int>[];
      for (final song in songs) {
        final fid = _resolvePlaylistFileId(song);
        if (fid != null) fileIds.add(fid);
      }
      if (fileIds.isEmpty) {
        throw Exception('无法定位歌曲在歌单中的 fileid');
      }
      await _api.removeSongsFromPlaylist(
        listId,
        songs,
        fileIds: fileIds,
      );
      if (!_sameAccount(gen, uid)) return;
      // 同 addSongs：拉歌单是 await 点，赋值前再验身份。
      final refreshedPlaylists = await _loadUserPlaylistsWithCache(uid);
      if (!_sameAccount(gen, uid)) return;
      playlists = refreshedPlaylists;
      if (target.isLikedPlaylist) {
        // 收藏集合写改入互斥链，避免与并发的全量同步互相覆盖。
        await _enqueueLikedMutation(() async {
          if (!_sameAccount(gen, uid)) return;
          for (final song in songs) {
            _likedHashes.remove(song.hash);
            _hashToFileId.remove(song.hash);
          }
          await _persistLikedHashes(uid);
        });
      }
    });
  }

  int? _resolvePlaylistFileId(Song song) {
    final mapped = _hashToFileId[song.hash];
    if (mapped != null && mapped != 0) {
      return mapped;
    }
    // 歌单曲目 Song.fromPlaylist 的 id 即为 fileid
    final fromId = int.tryParse(song.id);
    if (fromId != null && fromId != 0) {
      return fromId;
    }
    return null;
  }

  Future<void> restore() async {
    // 代次快照：restore 是启动期的一次性长任务（`/login/token` 在慢网下能卡
    // 十几秒），期间用户完全可能从设置页「退出登录」，或在登录页登录别的
    // 账号。那些操作都会递增 [_accountGeneration]；本方法在每个 await 之后
    // 比对，一旦被别人接管就原地收手——否则 restore 会把刚被登出的会话重新
    // 写回四个活动键，表现就是「退出登录被撤销」。
    final gen = _accountGeneration;
    try {
      final prefs = await SharedPreferences.getInstance();
      // 先加载账号列表：旧红心键能否迁移依赖「活动 userId 是否等于会话
      // userId」的判定（见下），且列表要在任何早期 return 前就位。
      await _loadSavedAccounts();
      if (gen != _accountGeneration) return;
      final storedUserId = prefs.getString(_userIdKey);
      final restored = LoginSession(
        userId: storedUserId,
        token: prefs.getString(_tokenKey),
        t1: prefs.getString(_t1Key),
        sessionId: prefs.getString(_sessionIdKey),
      );

      if (!restored.isValid) {
        // 确认没有可恢复的本地会话后再触发匿名设备初始化：不 await、失败
        // 静默；放在首次资料检测前，满足启动时调用一次。
        _triggerDeviceInit(null);
        return;
      }

      // 「移除当前账号」的自愈：那条流程是 写「正在移除」标记 → 落盘删条目 →
      // await 服务端登出 → _clearSession()。中间任何一步之后进程被杀，都会留下
      // 「活动键还在、账号已被用户删掉」的状态。不认标记的话下面的
      // _upsertSavedAccount 会把账号写回列表——用户刚删掉的账号自己复活。
      // 标记是精确信号（而不是「活动 uid 不在列表里就登出」这种猜测）：
      // 后者会把「列表写入曾失败过」的用户无故踢下线。
      final removedUid = prefs.getString(_pendingRemovalKey);
      if (storedUserId != null &&
          storedUserId.isNotEmpty &&
          storedUserId == removedUid &&
          // 必须「列表里也已经没有它」才算移除跑到了最后一步。标记是列表写入
          // **之前**落的，只有列表也删掉了才说明清理被中断；否则可能是「刚写
          // 标记就崩了」，甚至是同一个账号后来又被重新登录（那时它在列表里），
          // 都不该把用户踢下线。
          savedAccountFor(storedUserId) == null) {
        debugPrint('[时音][auth] 账号已移除但活动键残留，补完登出清理');
        // 先把会话摆好再清：_clearSession 靠 session.userId 决定要清哪个
        // 账号的分键数据，直接清会把它的数据留在盘上。
        session = restored;
        _api.setSession(restored);
        await _clearSession();
        await prefs.removeIfExists(_pendingRemovalKey);
        return;
      }

      session = restored;
      _api.setSession(restored);
      // 会话已写入客户端后再触发设备初始化：/register/dev 会用当前会话凭证
      // 注册并把新 dfid/mid/uuid 写回该会话，必须先 setSession，避免 store
      // 与 prefs 不一致时用空/匿名凭证注册并污染错误会话。不 await、失败
      // 静默；按账号去重，放在 refreshProfile（用户资料检测）之前。
      _triggerDeviceInit(restored.userId);

      try {
        final refreshed = await _api.refreshToken();
        // 刷新期间身份被别的操作接管（退出登录 / 登录别的账号）：绝不能再把
        // 旧会话写回活动键。
        if (gen != _accountGeneration) return;
        if (storedUserId != null &&
            storedUserId.isNotEmpty &&
            refreshed.userId != null &&
            storedUserId != refreshed.userId) {
          // 该条目的凭证已被服务端判给另一个账号：本地活动键作废，同时把
          // 这条脏数据从保存列表里摘掉——否则它留在快速登录/切换面板里，
          // 用户点一次失败一次。
          await _clearSession();
          savedAccounts = savedAccounts
              .where((account) => account.userId != storedUserId)
              .toList();
          await _persistSavedAccounts();
          return;
        }
        session = refreshed;
        _api.setSession(refreshed);
        await prefs.setStringIfChanged(_tokenKey, refreshed.token ?? '');
        await prefs.setStringIfChanged(_t1Key, refreshed.t1 ?? '');
        await _writeUserIdKey(prefs, refreshed.userId);
      } on SessionExpiredException catch (error) {
        // 服务端明确判定登录态失效：清掉本地会话转未登录，别把空凭证写进
        // prefs 后还留着半登录态（旧实现不校验响应，业务失败信封会走成
        // “空 LoginSession → setSession 清空 Rust → prefs 写空”的静默登出）。
        if (gen != _accountGeneration) return;
        debugPrint('[时音][auth] 启动校验登录态已失效，清理本地会话: ${error.message}');
        await _clearSession();
        return;
      } catch (_) {
        // 网络异常/超时等临时失败：继续用本地保存的 token，等恢复后再刷新。
      }
      if (gen != _accountGeneration) return;

      playlists = await _loadCachedPlaylists();
      // 旧版本的红心存在全局键（无 user 后缀），只能认定「活动键里的
      // userId 就是当前会话账号」这一种归属：只有此时才能确定那份数据
      // 属于它。userId 键缺失/与刷新结果不符时无法认定归属，宁可让该
      // 账号等联网后全量同步重建，也不能把别人的红心塞给它。
      final sessionUserId = session?.userId;
      final allowLegacyLikedMigration =
          sessionUserId != null && sessionUserId == storedUserId;
      await _loadLikedHashes(allowLegacyMigration: allowLegacyLikedMigration);
      // 先读缓存的用户信息，静默刷新由 refreshProfile 完成
      final cachedProfile = await _cacheService.read<UserProfile>(
        _userCacheKey,
        decode: UserProfile.fromCache,
        ttl: AppConfig.userProfileTtl,
      );
      if (cachedProfile != null) {
        profile = cachedProfile.data;
      }
      // 存量单账号用户升级即入列（离线也入列，昵称头像待联网后由
      // refreshProfile 补全）。userId 为空的会话不会产生空条目。
      final restoredSession = session;
      if (restoredSession != null) {
        // 落列表也是写：期间若已被登出/登录接管，不能再把旧会话写进列表。
        if (gen != _accountGeneration) return;
        await _upsertSavedAccount(restoredSession);
      }
      // 缓存数据已就绪，立即通知 UI 显示，API 刷新在后台进行
      isRestoring = false;
      notifyListeners();
      await refreshProfile(silent: true);
      _vipBackgroundTask.schedule(session);
    } catch (error) {
      errorMessage = error.toString();
    } finally {
      isRestoring = false;
      notifyListeners();
    }
  }

  /// 删除/增删歌曲必须用数字 listid，不能用 global_collection_id。
  String? _playlistListId(PlaylistSummary playlist) {
    final raw = playlist.listId?.trim();
    if (raw != null && raw.isNotEmpty && int.tryParse(raw) != null) {
      return raw;
    }
    // 自建歌单 list_create_listid 通常等于 listid。
    // 收藏专辑的 sourceListId 是**专辑 id**，绝不能当 listid 用来删除歌单。
    final source = playlist.sourceListId?.trim();
    if (!playlist.isCollectedAlbum &&
        source != null &&
        source.isNotEmpty &&
        int.tryParse(source) != null) {
      return source;
    }
    // collection_3_{userid}_{listid}_0
    final id = playlist.id;
    final m = RegExp(r'collection_\d+_\d+_(\d+)_\d+').firstMatch(id);
    if (m != null) {
      return m.group(1);
    }
    return null;
  }

  Future<void> sendCode(String mobile) async {
    await _run(() => _api.sendLoginCode(mobile));
  }

  Future<void> loginWithSession(LoginSession session) async {
    // 身份类操作统一进 [_authOpLock] 串行：登录/切号/登出若并发，四个活动键
    // 各跨 await 写入，能拼出「token 属 A、userId 属 B」的中间态。
    await _runIdentityOp(() async {
      // 换人登录（「添加账号」）时先丢掉旧全局红心键：它只能证明「属于本机
      // 上一个登录过的账号」，留着会在下次冷启动被 restore 迁移给新账号。
      if (this.session?.userId != null &&
          this.session!.userId != session.userId) {
        await _retireLegacyLikedKeys();
      }
      this.session = session;
      _api.setSession(session);
      _triggerDeviceInit(session.userId);
      // 新身份接管：先作废旧账号的在途任务（代次 +1）并清空随账号变化
      // 的内存态。否则「添加账号」时上一账号的昵称/歌单/红心会一直显示到
      // 新账号刷新完成，且旧账号在途的刷新会写进新账号的缓存。
      _accountGeneration++;
      _resetAccountMemory();
      // 单槽首页缓存属于上一个账号，立刻作废（理由见 _dropHomeCache）。
      await _dropHomeCache();
      await _clearPendingRemoval();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringIfChanged(_tokenKey, session.token ?? '');
      await prefs.setStringIfChanged(_t1Key, session.t1 ?? '');
      // session.sessionId 可能为 null（扫码登录），但 ApiClient 内部
      // 已从登录响应 header 保存了后端的 session key，这里也持久化一份。
      await prefs.setStringIfChanged(_sessionIdKey, _api.clientSessionId ?? '');
      await _writeUserIdKey(prefs, session.userId);

      // 扫码登录返回的 QrLoginStatusResponse 只有 token，缺少 t1。
      // 后续 /user/detail 等接口需要 t1 header 鉴权，否则会失败导致
      // profile/歌单拉取不到。这里先调 /login/token 刷新拿到 t1。
      if (session.t1 == null || session.t1!.isEmpty) {
        try {
          final refreshed = await _api.refreshToken();
          if (refreshed.token != null && refreshed.token!.isNotEmpty) {
            // 合并：保留扫码返回的 nickname/avatar，用刷新结果的 token/t1
            session = LoginSession(
              userId: refreshed.userId ?? session.userId,
              token: refreshed.token,
              t1: refreshed.t1,
              sessionId: _api.clientSessionId,
              nickname: session.nickname,
              avatarUrl: session.avatarUrl,
            );
            this.session = session;
            _api.setSession(session);
            await prefs.setStringIfChanged(_tokenKey, session.token ?? '');
            await prefs.setStringIfChanged(_t1Key, session.t1 ?? '');
            await prefs.setStringIfChanged(
              _sessionIdKey,
              _api.clientSessionId ?? '',
            );
            await _writeUserIdKey(prefs, session.userId);
          }
        } catch (_) {
          // 刷新失败，继续用原 token
        }
      }

      // 用 session 数据构造临时 profile，UI 立即展示用户信息；
      // refreshProfile 成功后会覆盖为完整数据。
      if (session.nickname != null && session.nickname!.isNotEmpty) {
        profile = UserProfile(
          nickname: session.nickname!,
          avatarUrl: session.avatarUrl,
        );
      }

      // 登录成功即入列（本机多账号清单）；昵称头像随后由 refreshProfile
      // 用真实资料补全。
      await _upsertSavedAccount(this.session!);

      await refreshProfile(silent: true);
      _vipBackgroundTask.schedule(session);
    });
  }

  Future<PhoneLoginResult?> login(
    String mobile,
    String code, {
    String? userId,
  }) async {
    PhoneLoginResult? result;
    // 同 loginWithSession：登录是身份类操作，必须与切号/登出串行。
    await _runIdentityOp(() async {
      // 「添加账号」场景（已有活动会话）不得清空客户端会话：短信登录失败 /
      // 要求选账号时，当前账号必须原样可用。但上一账号的 session key 必须
      // 丢掉——loginWithPhone 用 `_client.sessionId` 构造新会话，留着会把 A 的
      // sessionId 带进 B（B 的保存条目、活动键都会写成 A 的会话，B 之后所有
      // 请求都会带上一个不属于它的 session）。
      // 不能改用 setSession(null)：那会连 token/t1 一起清掉并通知 Rust 层作废
      // 会话，当前账号直接被废——添加账号失败就等于被登出了。
      if (session == null) {
        _api.setSession(null);
      } else {
        _api.clearClientSessionId();
      }
      result = await _api.loginWithPhone(
        mobile: mobile,
        code: code,
        userId: userId,
      );
      if (result?.requiresUserSelection == true) {
        return;
      }
      final nextSession = result!.session!;
      if (session?.userId != null && session!.userId != nextSession.userId) {
        await _retireLegacyLikedKeys();
      }
      session = nextSession;
      _api.setSession(nextSession);
      _triggerDeviceInit(nextSession.userId);
      // 仅在新会话确实拿到后才作废旧任务/清内存：失败或要求选账号的
      // 路径不能动当前账号的状态（否则界面瞬间空白）。
      _accountGeneration++;
      _resetAccountMemory();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringIfChanged(_tokenKey, nextSession.token ?? '');
      await prefs.setStringIfChanged(_t1Key, nextSession.t1 ?? '');
      // nextSession.sessionId 可能为 null，用 ApiClient 实际持有的 session key
      await prefs.setStringIfChanged(_sessionIdKey, _api.clientSessionId ?? '');
      await _writeUserIdKey(prefs, nextSession.userId);
      // 单槽首页缓存属于上一个账号，立刻作废（理由见 _dropHomeCache）。
      await _dropHomeCache();
      await _clearPendingRemoval();

      await _upsertSavedAccount(nextSession);
      await refreshProfile(silent: true);
      _vipBackgroundTask.schedule(session);
    });
    return result;
  }

  /// 写「当前账号 id」活动键：**空值一律删键，绝不写空串**。
  ///
  /// 四个活动键（token/t1/sessionId/userId）的既有不变式是「要么有值、要么键
  /// 不存在」（见 [_rollbackSwitch] 的 writeOrRemove）。写空串会造出第三种状态：
  /// [restore] 用 `storedUserId != null` 判断「本机是否存有身份」，空串会被当成
  /// 有值，与刷新回来的真实 userId 不等 → 被判成「凭证换人」→ 冷启动直接登出，
  /// 并把该账号从保存列表里删掉。扫码登录（会话 userId 可能为空）正好踩中。
  Future<void> _writeUserIdKey(SharedPreferences prefs, String? userId) async {
    if (userId == null || userId.isEmpty) {
      await prefs.removeIfExists(_userIdKey);
    } else {
      await prefs.setStringIfChanged(_userIdKey, userId);
    }
  }

  /// 刷新当前账号资料（含歌单与红心）。
  ///
  /// 代次守卫：切号/新登录都会递增 [_accountGeneration]。本方法在**每个
  /// await 回来之后**重新校验「代次未变 + 会话仍是同一 userId」，不一致
  /// 立即 return 且不落地任何结果——这正是「切号与并发 refreshProfile
  /// 互相覆盖、旧账号资料写进新账号缓存与保存条目」的修复点。
  ///
  /// 另一条铁律：所有缓存键都用**进入时捕获的 uid** 拼，绝不用当前的
  /// `session?.userId`——切号后 getter 已指向新账号，用它拼键就等于把旧
  /// 账号的数据写进新账号的缓存槽。
  Future<void> refreshProfile({bool silent = false}) {
    final gen = _accountGeneration;
    final uid = session?.userId;
    if (uid == null || uid.isEmpty) {
      // 未登录/匿名会话没有「用户资料」可刷：发请求既会失败，落盘还会写进
      // 共享的 `_default` 桶（登出后在途的 VIP 回调就踩过这条）。
      return Future<void>.value();
    }
    final task = _run(() async {
      if (!_sameAccount(gen, uid)) return;

      final fetchedProfile = await _api.userDetail();
      if (!_sameAccount(gen, uid)) return;
      profile = fetchedProfile;
      // 缓存写失败（磁盘满/平台异常）不应把成功的接口结果变成登录
      // 错误：吞掉即可，下次刷新重写。
      try {
        await _cacheService.write(
          _userCacheKeyFor(uid),
          fetchedProfile.toCache(),
        );
      } catch (_) {}
      if (!_sameAccount(gen, uid)) return;

      UserVipInfo? fetchedVip;
      try {
        fetchedVip = await _api.userVipDetail();
      } catch (_) {
        fetchedVip = null;
      }
      if (!_sameAccount(gen, uid)) return;
      vipInfo = fetchedVip;

      final fetchedPlaylists = await _loadUserPlaylistsWithCache(uid);
      if (!_sameAccount(gen, uid)) return;
      playlists = fetchedPlaylists;

      await _syncLikedSongs();
      if (!_sameAccount(gen, uid)) return;

      final current = session;
      if (current == null) return;
      // 已登录时顺手用真实资料补全保存列表条目（昵称/头像/最近使用时间）。
      await _upsertSavedAccount(current, profile: profile);
    }, silent: silent);
    // 暴露在途任务：切换账号必须先把它排空，否则它的响应会在切号后落地。
    //
    // 集合里放的是**带超时**的派生 future：真正的请求若永不完成（平台/网络
    // 挂死），原 future 会永久留在集合里，之后每次切号都白等满 3s 超时。
    // 派生 future 超时即完成 → whenComplete 把它摘掉，集合不会累积。
    final tracked = task.timeout(
      const Duration(seconds: 15),
      onTimeout: () {},
    );
    _inflightProfileRefreshes.add(tracked);
    tracked.whenComplete(() {
      _inflightProfileRefreshes.remove(tracked);
    }).ignore();
    return task;
  }

  /// 代次 + 会话身份双校验：代次拦「切号/新登录」，uid 拦「同代次内会话
  /// 被清空」（登出后旧响应同样不得落地）。
  bool _sameAccount(int gen, String? uid) =>
      gen == _accountGeneration && session?.userId == uid;

  /// 触发一次设备初始化（GET /register/dev）。
  ///
  /// 不 await、不阻塞登录/启动；[DeviceInitService] 内部按账号去重并吞掉所有
  /// 异常（失败只记日志），这里再兜一层同步异常，保证绝不影响登录/恢复流程。
  void _triggerDeviceInit(String? userId) {
    try {
      unawaited(_deviceInit.ensureInitialized(userId));
    } catch (error) {
      debugPrint('[时音][auth] 触发设备初始化失败（忽略）: $error');
    }
  }

  /// 清空所有「随账号变化」的内存态。切号/新登录时必须在加载新账号数据
  /// 之前调用：否则上一账号的昵称/头像/VIP/歌单/红心会残留在界面上
  /// （缺陷：切号不清 profile）。
  void _resetAccountMemory() {
    profile = null;
    vipInfo = null;
    playlists = const [];
    _likedHashes.clear();
    _hashToFileId.clear();
  }

  /// 切换到本机已保存的其他账号（无需重新输入验证码）。
  ///
  /// 整个流程在 [_authOpLock] 上串行（切换/移除/退出不会交错）。返回 true
  /// 表示活动会话**确实**已切到目标账号并完成本地数据装载；返回 false 时
  /// 会话与四个活动键都已回滚到切换前的状态（调用方依据 [errorMessage]
  /// 提示用户，例如目标账号登录态失效需要重新登录）。
  Future<bool> switchAccount(String userId) async {
    var switched = false;
    try {
      await _enqueueAuthOp(() async {
        switched = await _switchAccountLocked(userId);
      });
    } catch (error) {
      // 兜底：切换内部已把已知失败转成 false，这里只拦「回滚自身也失败」
      // 这类逃逸异常（prefs 写盘异常）。绝不能让它冒到 UI——面板的
      // `await switchAccount()` 没有 try/catch，一冒就变成「点了没反应」，
      // 连失败 toast 都不会弹。
      debugPrint('[时音][auth] 切号异常（已按失败处理）: $error');
      if (errorMessage == null || errorMessage!.isEmpty) {
        errorMessage = _errorText(error);
      }
      return false;
    }
    return switched;
  }

  Future<bool> _switchAccountLocked(String targetUserId) async {
    // 目标账号找不到 / 正在忙（登录、恢复或在途操作）/ 已经是当前账号：
    // 三者都不算切换，直接返回 false（不产生 toast，UI 无需提示）。
    // 顺手清掉上一次失败留下的文案：面板用 `errorMessage ?? '切换失败'` 提示，
    // 留着旧错误会把「静默拒绝」显示成一次失败。
    errorMessage = null;
    if (isRestoring) {
      // 恢复登录态期间不接受切号（此时 session/列表都可能只读了一半）。
      // 必须给一句可读提示：面板对 false 不再弹通用「切换失败」，否则用户
      // 点了账号什么反馈都没有（冷启动慢网时这个窗口能持续几秒）。
      errorMessage = '正在恢复登录状态，请稍候';
      return false;
    }
    if (isLoading) return false;
    if (session?.userId == targetUserId) return false;
    final target = savedAccountFor(targetUserId);
    if (target == null) return false;

    // 回滚快照：会话 + 四个活动键的原值（会话对象本身不含 prefs 写回值，
    // 例如 sessionId 可能是从 ApiClient 借来的，必须按快照逐键还原）。
    // 内存集合也要快照：切号一开始就清空界面（避免「session 已是 B、界面还是
    // A 的昵称歌单」的中间态），回滚时必须原样还回去——否则会停在
    // 「session=A、内存=B」这种最危险的状态，下一次点赞就把 B 的集合写进 A 的键。
    final prevSession = session;
    final prevProfile = profile;
    final prevVipInfo = vipInfo;
    final prevPlaylists = playlists;
    final prevLiked = Set<String>.of(_likedHashes);
    final prevFileIds = Map<String, int>.of(_hashToFileId);
    // 保存列表也要快照：第 7 步 `_upsertSavedAccount(adopted)` 会把目标账号
    // 置顶并把 lastUsedAt 单调抬高再落盘。那之后若失败回滚，会话回到了原账号，
    // 列表却把「切换失败的目标账号」标成最近使用——面板顺序、快速登录顺序
    // 全跟着错。
    final prevSavedAccounts = List<SavedAccount>.of(savedAccounts);
    final prefs = await SharedPreferences.getInstance();
    final prevToken = prefs.getString(_tokenKey);
    final prevT1 = prefs.getString(_t1Key);
    final prevSessionId = prefs.getString(_sessionIdKey);
    final prevUserId = prefs.getString(_userIdKey);

    isLoading = true;
    notifyListeners();

    // 回滚闭包：会话、四个活动键、内存集合一次性还原（内存集合必须一起还原，
    // 详见快照处的注释）。
    Future<void> rollback() => _rollbackSwitch(
      prevSession: prevSession,
      token: prevToken,
      t1: prevT1,
      sessionId: prevSessionId,
      userId: prevUserId,
      profile: prevProfile,
      vipInfo: prevVipInfo,
      playlists: prevPlaylists,
      liked: prevLiked,
      fileIds: prevFileIds,
      accounts: prevSavedAccounts,
    );

    // 1) 占领代次：让所有在途的旧账号异步任务（refreshProfile、收藏写）
    //    在下一个 await 边界自行退出，不再写内存/磁盘。放在 try 之外，
    //    失败/异常分支也要能拿它判断「代次是否已被别的身份操作抢走」。
    final myGen = ++_accountGeneration;

    try {
      // 2) 排空在途的资料刷新。它持有旧账号的响应，若与下面的新账号装载
      //    并发，两者会互相覆盖（旧资料写进新账号缓存/保存条目）。
      //
      //    必须带超时：刷新链路是 /user/detail → /user/vip/detail → 歌单 →
      //    红心四次串行请求，弱网下任意一环卡住都会让这里无限期等下去，而
      //    切号全程 isLoading=true（面板 PopScope 拦住返回、关闭按钮禁用），
      //    用户只能杀进程。超时后照样往下走——被放弃的那条有代次守卫，
      //    不会写入任何东西。
      final inflight = List<Future<void>>.of(_inflightProfileRefreshes);
      if (inflight.isNotEmpty) {
        try {
          await Future.wait<void>(
            inflight.map((task) => task.catchError((Object _) {})),
          ).timeout(
            const Duration(seconds: 3),
            onTimeout: () => const <void>[],
          );
        } catch (_) {}
      }
      // 期间若有别的身份操作（登录/登出）抢走了代次，放弃切换且**不回滚**：
      // 回滚会把对方刚写好的会话改回旧账号。让最后完成的那个操作说了算。
      if (myGen != _accountGeneration) return false;

      // 2.5) 等在途的每日 VIP 领取结束，再改写会话。它打的是**旧账号**的会话：
      //      抢在前面切号，请求会落到新账号，而去重 key 却被记在旧账号身上，
      //      新账号当天的领取还会被当成「今天已经领过」吞掉。
      //      超时（12s）不阻塞切号——领取可能卡在网络里，把用户锁在旧账号更糟；
      //      超时时顺手作废它的身份快照，让那次领取的剩余结果一律丢弃。
      await _vipBackgroundTask.idle.timeout(
        const Duration(seconds: 12),
        onTimeout: _vipBackgroundTask.invalidateInflightClaim,
      );
      if (myGen != _accountGeneration) return false;

      // 3) 先清空内存态，再写会话：清空这一步之前已经 notify 过一次，
      //    之后任何一次重建都不能把 A 的昵称/歌单画到 B 上。
      _resetAccountMemory();

      // 4) 把目标账号会话写进客户端与活动键：/login/token 用的是目标
      //    账号自己的 token，而不是当前账号的。
      final nextSession = target.toLoginSession();
      if (nextSession.sessionId == null || nextSession.sessionId!.isEmpty) {
        // 条目里没有 sessionId（扫码登录后又被清过）：先清掉客户端上属于
        // 上一账号的 session key，否则 refreshToken 会把它当成目标账号的
        // 会话 id 回传并落盘。
        _api.setSession(null);
      }
      session = nextSession;
      _api.setSession(nextSession);
      await prefs.setStringIfChanged(_tokenKey, nextSession.token ?? '');
      await prefs.setStringIfChanged(_t1Key, nextSession.t1 ?? '');
      await prefs.setStringIfChanged(
        _sessionIdKey,
        nextSession.sessionId ?? _api.clientSessionId ?? '',
      );
      await prefs.setStringIfChanged(_userIdKey, targetUserId);
      // 写盘同样是 await 点：期间若登录/登出抢走了代次，立刻收手（不回滚，
      // 也不继续校验，避免把对方的会话改回去）。
      if (myGen != _accountGeneration) return false;

      // 5) 校验目标账号的登录态。三种「确定失效」的证据才回滚：
      //    - 接口正常返回但没给 token（status:0 / 空 token）；
      //    - 返回的 userId 非空且不是目标账号（票据属于第三个账号）；
      //    - 接口用 4xx 明确拒绝（401/403 鉴权失败、400 票据格式非法）。
      //    网络异常/超时**不算**失效：离线切号必须能用本机缓存（见 catch）。
      LoginSession? refreshed;
      try {
        refreshed = await _api.refreshToken();
      } catch (error) {
        if (error is ApiException &&
            (error.statusCode == 400 ||
                error.statusCode == 401 ||
                error.statusCode == 403)) {
          // 服务端明确说「这票据不行」：不能按离线放行，否则用户会切到一个
          // 只会返回空歌单的会话里，还以为成功了。
          await rollback();
          errorMessage = '该账号登录态已失效，请重新登录';
          return false;
        }
        debugPrint('[时音][auth] 切号时刷新 token 失败，按离线处理: $error');
        refreshed = null;
      }
      if (myGen != _accountGeneration) return false;
      if (refreshed != null) {
        final newToken = refreshed.token;
        final newUserId = refreshed.userId;
        final tokenMissing = newToken == null || newToken.isEmpty;
        final identityMismatch =
            newUserId != null &&
            newUserId.isNotEmpty &&
            newUserId != targetUserId;
        if (tokenMissing || identityMismatch) {
          await rollback();
          errorMessage = '该账号登录态已失效，请重新登录';
          return false;
        }
      }

      // 5) 采纳新会话：昵称/头像以保存条目为准（刷新接口通常不带），
      //    token/t1 以刷新结果为准；最后再 setSession 一次，覆盖刷新期间
      //    可能被其他请求写回客户端状态的旧身份。
      final adopted = LoginSession(
        userId: targetUserId,
        token: refreshed?.token ?? target.token,
        t1: refreshed?.t1 ?? target.t1,
        sessionId:
            refreshed?.sessionId ?? _api.clientSessionId ?? target.sessionId,
        nickname: target.nickname,
        avatarUrl: target.avatarUrl,
      );
      session = adopted;
      _api.setSession(adopted);
      _triggerDeviceInit(targetUserId);
      // 换人：旧全局红心键属于上一个账号，丢弃（理由见 _retireLegacyLikedKeys）。
      await _retireLegacyLikedKeys();
      await prefs.setStringIfChanged(_tokenKey, adopted.token ?? '');
      await prefs.setStringIfChanged(_t1Key, adopted.t1 ?? '');
      await prefs.setStringIfChanged(_sessionIdKey, adopted.sessionId ?? '');
      await prefs.setStringIfChanged(_userIdKey, targetUserId);
      // 身份已确定切到目标账号：立刻作废单槽首页缓存（个性化内容，不按 uid
      // 分键）。必须在下面第一次 notify（第 7 步）**之前**完成，否则首页可能
      // 先把上一个账号的缓存读出来上屏；也不能只交给 HomePage 的监听——桌面
      // 骨架里首页可能已被 LRU 淘汰，监听根本不在。
      await _dropHomeCache();
      await _clearPendingRemoval();
      if (myGen != _accountGeneration) return false;

      // 离线且条目里连 token 都没有：这个会话发不出任何请求，等于没切。
      // 不能用 LoginSession.isValid 判——它只要求 token 或 sessionId 之一
      // 非空，token 为空的条目会被当成有效会话，之后每个请求都失败。
      if (adopted.token == null || adopted.token!.isEmpty) {
        await rollback();
        errorMessage = '该账号登录态已失效，请重新登录';
        return false;
      }

      // 6) 装载**目标账号自己的**分键缓存：离线切号也能马上看到它的歌单与
      //    红心，而不是空列表。键一律显式传 uid，不靠 session getter。
      playlists = await _loadCachedPlaylists(targetUserId);
      await _loadLikedHashes(uid: targetUserId);
      if (myGen != _accountGeneration) return false;

      // 7) 入列（最近使用置顶）并通知 UI：此时界面已是目标账号的缓存数据。
      await _upsertSavedAccount(adopted);
      notifyListeners();

      // 8) 补全真实资料（refreshProfile 自带代次守卫），再排一次 VIP
      //    领取（切号后新账号当天可能还没领）。
      await refreshProfile(silent: true);
      final adoptedForClaim = session;
      // 上一次领取还卡在 12s 超时之后的在途状态时，这次 schedule 会被
      // 「已在领取」挡掉——不补排，新账号当天的领取就漏了。等它真正结束再排
      // 一次：此刻会话已经落地，身份快照与客户端一致，请求不会打到别的账号
      // 上（schedule 自带当日去重，重复触发无副作用）。
      final claimWasRunning = _vipBackgroundTask.isClaiming;
      _vipBackgroundTask.schedule(adoptedForClaim);
      if (claimWasRunning) {
        unawaited(
          _vipBackgroundTask.idle.then((_) {
            // 期间若又切去了别的账号，这次补排就作废（身份已经不是目标账号）。
            if (session?.userId == targetUserId) {
              _vipBackgroundTask.schedule(adoptedForClaim);
            }
          }),
        );
      }
      notifyListeners();
      return true;
    } catch (error) {
      // 任何未预期异常都回滚：宁可让用户留在原账号，也不能停在「token 是
      // A、界面是 B」的半切换状态。但若代次已被别的身份操作抢走，就不能
      // 回滚——那会把对方刚写好的会话改回旧账号。
      if (myGen != _accountGeneration) return false;
      // 回滚自身也可能失败（prefs 写盘异常）：那时必须保住「失败」这个结论，
      // 不能让异常把原始错误顶掉、更不能不设 errorMessage（UI 会显示无信息
      // 量的「切换失败」，也失去「登录态失效」这类可操作提示）。
      try {
        await rollback();
      } catch (rollbackError) {
        debugPrint('[时音][auth] 切号回滚失败（保留失败结论）: $rollbackError');
      }
      errorMessage = _errorText(error);
      return false;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  /// 把活动会话、四个活动键与内存集合还原成切号前的快照。
  ///
  /// 注意活动键必须按**快照值**逐键写回（而不是从 [prevSession] 重新取）：
  /// sessionId 等字段可能来自 ApiClient 而非会话对象，用会话对象还原会
  /// 丢掉这些值。
  ///
  /// 内存集合（资料/VIP/歌单/红心/fileId）同样必须还原：切号一开始就清过
  /// 内存，若只还原会话，界面会停在「session=A、内存=B」——下一次点赞就会
  /// 把 B 的集合写进 A 的键。不能用「playlists 为空才重读缓存」这种条件判断，
  /// 它在「已装载 B 的数据后才失败」的路径上不成立。
  Future<void> _rollbackSwitch({
    required LoginSession? prevSession,
    required String? token,
    required String? t1,
    required String? sessionId,
    required String? userId,
    UserProfile? profile,
    UserVipInfo? vipInfo,
    List<PlaylistSummary> playlists = const [],
    Set<String>? liked,
    Map<String, int>? fileIds,
    List<SavedAccount>? accounts,
  }) async {
    final restoredSession = (sessionId != null && sessionId.isNotEmpty)
        ? LoginSession(
            userId: userId,
            token: token,
            t1: t1,
            sessionId: sessionId,
            nickname: prevSession?.nickname,
            avatarUrl: prevSession?.avatarUrl,
          )
        : prevSession;
    session = restoredSession;
    _api.setSession(restoredSession);
    this.profile = profile;
    this.vipInfo = vipInfo;
    this.playlists = playlists;
    if (liked != null) {
      _likedHashes
        ..clear()
        ..addAll(liked);
    }
    if (fileIds != null) {
      _hashToFileId
        ..clear()
        ..addAll(fileIds);
    }
    // 保存列表还原：第 7 步的 upsert 已经把「切换失败的目标账号」置顶并抬高
    // lastUsedAt（还落了盘）。不还原的话面板/快速登录会把失败的那次当成
    // 「最近使用」，用户下次点它大概率还是失败。
    if (accounts != null) {
      savedAccounts = List<SavedAccount>.of(accounts);
    }
    final prefs = await SharedPreferences.getInstance();
    // 空值一律「删除键」而不是写空串：登出后四键不存在是本仓库的既有不变式
    // （`restore()` 与用例都依赖它），写 '' 会让「四键仍在但都为空」成为
    // 第三种状态，之后任何读取都要额外判空。
    Future<void> writeOrRemove(String key, String? value) async {
      if (value == null || value.isEmpty) {
        await prefs.removeIfExists(key);
      } else {
        await prefs.setStringIfChanged(key, value);
      }
    }

    await writeOrRemove(_tokenKey, token);
    await writeOrRemove(_t1Key, t1);
    await writeOrRemove(_sessionIdKey, sessionId);
    await writeOrRemove(_userIdKey, userId);
    // 还原后的列表同样要落盘：不写的话内存与磁盘分叉（磁盘里仍是 upsert 后
    // 的顺序/凭据），下次冷启动又把失败的那次当「最近使用」。
    if (accounts != null) {
      await _persistSavedAccounts();
    }
    // 代次再 +1：把「回滚」本身当成一次身份改写。
    //
    // 一是让第 4 步到第 5 步那段窗口里发起的、以**新账号凭证**拿到的响应
    // （首页 SWR、歌词等）在落地时被判为过期；二是让 UI 的
    // [identityRevision] 变化，从而重新同步到原账号——否则界面会停在
    // 「数据属于新账号、身份已退回原账号」的混合态（见 identityRevision 注释）。
    _accountGeneration++;
    // 那段窗口里可能已有以新账号身份拉到的首页数据落进单槽缓存，回滚后
    // 必须作废，否则原账号下次冷启动读到的是新账号的个性化推荐。
    await _dropHomeCache();
    // 自动领取的调度也必须还给原账号：切号步骤 2.5 在 12s 超时路径上调过
    // invalidateInflightClaim()（把身份快照清成 null），不补一次 schedule，
    // 原账号当天的自动领取就静默漏了（要等下次网络恢复/重启才补）。
    // schedule 自带当日去重与「已在领取」早退，重复调用无副作用。
    _vipBackgroundTask.schedule(restoredSession);
  }

  /// 从本机移除已保存账号（串行）。
  ///
  /// - 非当前账号：只删条目 + 清该账号的分键数据（歌单/红心/资料缓存），
  ///   当前账号完全不受影响；
  /// - 当前账号：尽力服务端登出（失败不影响本地）→ 清该账号分键数据 →
  ///   清活动会话。**不自动切到其他账号**：移除/退出即回登录页，切号请走
  ///   [switchAccount]（两件事语义不同，混在一起会让用户不知道自己在哪个号）。
  Future<void> removeAccount(String userId) async {
    await _enqueueAuthOp(() async {
      await _run(() async {
        final uid = userId.trim();
        if (uid.isEmpty) return;
        // 早期并发（恢复还没读完列表）时先补读，否则过滤后会把整份列表写成空。
        if (!_savedAccountsLoaded) await _loadSavedAccounts();
        final isCurrent = session?.userId == uid;
        if (isCurrent) {
          // 先落「正在移除」标记、再改列表：这两步之间被杀掉也不会让账号
          // 复活（[restore] 认这个标记并补完清理）。顺序反了就会留下
          // 「条目没了、活动键还在」的窗口，而那时没有任何信号能区分
          // 「用户删的」和「列表写失败」。
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringIfChanged(_pendingRemovalKey, uid);
        }
        savedAccounts = savedAccounts
            .where((account) => account.userId != uid)
            .toList();
        await _persistSavedAccounts();
        if (!isCurrent) {
          // 非当前账号：数据按 uid 构键清除，绝不依赖「当前 session」。
          await _clearUserData(uid);
          notifyListeners();
          return;
        }
        try {
          await _api.logout();
        } catch (error) {
          debugPrint('[时音][auth] 移除当前账号时服务端登出失败: $error');
        }
        await _clearSession();
        // 清理完成才摘标记：中途失败/被杀时标记仍在，下次 restore 会补完。
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.removeIfExists(_pendingRemovalKey);
        } catch (_) {}
      });
    });
  }

  /// 退出登录（「退出即移除」本机凭证）。
  ///
  /// 语义与旧版一致：**无论如何都做本地清理**——服务端登出失败只记日志，
  /// 绝不抛未捕获异常、也不把用户卡在「token 还在但会话已废」的半登出
  /// 状态（缺陷：服务端登出失败导致半登出且 UI 无提示）。追加：把当前
  /// 账号从本机账号列表移除并持久化。
  Future<void> logout() async {
    await _enqueueAuthOp(() async {
      await _run(() async {
        if (!_savedAccountsLoaded) await _loadSavedAccounts();
        try {
          await _api.logout();
        } catch (error) {
          debugPrint('[时音][auth] 服务端登出失败（本地照常清理）: $error');
        }
        final uid = session?.userId;
        if (uid != null && uid.isNotEmpty) {
          // 与 removeAccount 同源：先落标记再改列表，避免「列表已删、活动键
          // 还在」的窗口里进程被杀 → 下次 restore 把账号写回来。
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringIfChanged(_pendingRemovalKey, uid);
          savedAccounts = savedAccounts
              .where((account) => account.userId != uid)
              .toList();
          await _persistSavedAccounts();
        }
        await _clearSession();
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.removeIfExists(_pendingRemovalKey);
        } catch (_) {}
      });
    });
  }

  void _updateLikedCountFromResponse(Map<String, dynamic>? resp) {
    if (resp == null) return;
    final count = resp['count'];
    if (count is! int) return;
    final index = playlists.indexWhere((p) => p.isLikedPlaylist);
    if (index < 0) return;
    playlists[index] = playlists[index].copyWith(songCount: count);
  }

  /// Rust 传输层业务失败不抛错（见 transport.rs：失败只 warn 并回传
  /// 原始 status/error_code 信封），Dart 必须显式校验，否则会出现
  /// “本地已翻转、服务端没写，重启同步后打回原形”的假成功。
  void _ensurePlaylistMutationSuccess(
    Map<String, dynamic>? resp,
    String action,
  ) {
    if (resp == null) return;
    final status = resp['status'];
    final errorCode = resp['error_code'] ?? resp['errcode'];
    final okStatus = status == null || status == 1 || status == 200;
    final okCode = errorCode == null || errorCode == 0;
    if (okStatus && okCode) return;
    final msg = resp['error'] ?? resp['err'] ?? resp['msg'] ?? resp['message'];
    final detail = msg is String && msg.trim().isNotEmpty
        ? '：$msg'
        : errorCode != null
        ? '（错误码 $errorCode）'
        : '';
    throw ApiException('$action失败$detail');
  }

  /// 全量同步入队入口（外部调用走互斥链）。
  Future<void> _syncLikedSongs() {
    // 代次快照：同步请求在切号后才返回时，服务端给的是旧账号的列表，
    // 写进内存就会污染新账号的红心（缺陷：旧账号资料写进新账号缓存）。
    final gen = _accountGeneration;
    final uid = session?.userId;
    return _enqueueLikedMutation(() async {
      if (!_sameAccount(gen, uid)) return;
      await _syncLikedSongsLocked(gen: gen, uid: uid);
    });
  }

  /// 全量同步执行体：只在已持有 [_likedMutationLock] 时调用
  /// （toggleLike 任务体内与 [_syncLikedSongs] 入队后各一处）。
  ///
  /// 返回是否成功应用了服务端真值：失败时内部回退到本地持久化集合并
  /// 返回 false，调用方（toggleLike 的取消收藏分支）据此区分"服务端确无
  /// 此歌"与"同步失败无法定真值"两种 fileId 缺失场景。
  ///
  /// [gen]/[uid] 为调用方的账号快照：请求返回后若代次已变（已切号），
  /// 既不写内存集合也不落盘，直接按「未成功」返回。
  Future<bool> _syncLikedSongsLocked({int? gen, String? uid}) async {
    try {
      final playlist = likedPlaylist;
      if (playlist == null) return false;
      final songs = await _api.playlistSongs(playlist.id, fetchAll: true);
      if (gen != null && !_sameAccount(gen, uid)) return false;
      _likedHashes.clear();
      _hashToFileId.clear();
      for (final song in songs) {
        _likedHashes.add(song.hash);
        final fid = int.tryParse(song.id);
        if (fid != null) _hashToFileId[song.hash] = fid;
      }
      await _persistLikedHashes(uid);
      return true;
    } catch (_) {
      try {
        if (gen == null || _sameAccount(gen, uid)) {
          await _loadLikedHashes(uid: uid);
        }
      } catch (_) {}
      return false;
    }
  }

  /// 落盘当前内存里的红心集合与 fileId 映射。
  ///
  /// [userId] 显式传入时按该账号的键写（异步任务里必须用它：切号后
  /// `session` 已指向新账号，再用 getter 拼键就把旧账号数据写进新账号槽）。
  Future<void> _persistLikedHashes([String? userId]) async {
    // 键与集合快照必须在**任何 await 之前**取：await 期间可能切号并
    // _resetAccountMemory()，那时再取 suffix 会把新账号的集合写进旧账号键
    // （或反之）——串号就是这么进盘子的。
    final owner = userId ?? session?.userId;
    if (owner == null || owner.isEmpty) {
      // 身份不明（未登录 / 空 userId 的匿名会话）：不落盘。否则会写进
      // `_default` 这个所有无主数据共享的桶，登出后还能被 restore 迁移走。
      return;
    }
    final suffix = _uidSuffix(owner);
    final hashes = jsonEncode(_likedHashes.toList());
    final fileIds = jsonEncode(_hashToFileId.map((k, v) => MapEntry(k, v)));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringIfChanged('${_likedHashesPrefix}_$suffix', hashes);
    // fileId 映射同样落盘：否则重启后 _hashToFileId 为空，取消收藏时
    // 回退用 song.id（MixSongID，非 fileid）删服务端会静默失败，
    // 本地乐观移除在下次同步时被打回——“取消红心不生效”。
    try {
      await prefs.setStringIfChanged(
        '${_likedFileIdsPrefix}_$suffix',
        fileIds,
      );
    } catch (_) {}
  }

  /// 加载某个账号的红心集合（默认当前账号，按键前缀 + userId 分键）。
  ///
  /// [allowLegacyMigration]：旧版本红心存在全局键（无 userId 后缀）。只有
  /// 调用方能认定「旧数据确实属于该账号」时才允许迁移（仅 [restore] 的
  /// 直系恢复路径，见那里的判定）：读取全局键 → 按用户键回写 → 删除全局
  /// 键。其余路径（登录/切号/移除）红心恒由服务端全量同步重建，绝不读全局
  /// 键，避免把别的账号的红心串给它。
  Future<void> _loadLikedHashes({
    String? uid,
    bool allowLegacyMigration = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final suffix = _uidSuffix(uid ?? session?.userId);
    final raw = prefs.getString('${_likedHashesPrefix}_$suffix');
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw);
        if (list is List) {
          _likedHashes.addAll(list.whereType<String>());
        }
      } catch (_) {}
    }
    // 兼容老版本：没有 fileId 映射时保持空，toggleLike 会按需全量同步补齐。
    final rawIds = prefs.getString('${_likedFileIdsPrefix}_$suffix');
    if (rawIds != null && rawIds.isNotEmpty) {
      _readFileIdMap(rawIds);
    }

    if (!allowLegacyMigration) return;
    final legacyRaw = prefs.getString(_legacyLikedHashesKey);
    final legacyIds = prefs.getString(_legacyLikedFileIdsKey);
    if (legacyRaw == null && legacyIds == null) return;
    // 分键已有数据则以分键为准（只补缺），避免覆盖更新的服务端同步结果。
    if (raw == null || raw.isEmpty) {
      try {
        final list = jsonDecode(legacyRaw ?? '[]');
        if (list is List) {
          _likedHashes.addAll(list.whereType<String>());
        }
      } catch (_) {}
    }
    if ((rawIds == null || rawIds.isEmpty) && legacyIds != null) {
      _readFileIdMap(legacyIds);
    }
    await _persistLikedHashes(uid ?? session?.userId);
    await prefs.removeIfExists(_legacyLikedHashesKey);
    await prefs.removeIfExists(_legacyLikedFileIdsKey);
  }

  /// 解析 fileId 映射 JSON 并合入内存（数字/字符串两种历史格式都认）。
  void _readFileIdMap(String rawIds) {
    try {
      final map = jsonDecode(rawIds);
      if (map is Map) {
        map.forEach((key, value) {
          if (key is! String || key.isEmpty) return;
          if (value is int && value != 0) {
            _hashToFileId[key] = value;
          } else if (value is String) {
            final parsed = int.tryParse(value);
            if (parsed != null && parsed != 0) _hashToFileId[key] = parsed;
          }
        });
      }
    } catch (_) {}
  }

  Future<List<PlaylistSummary>> _loadUserPlaylistsWithCache([String? uid]) async {
    final owner = uid ?? session?.userId;
    // 歌单可能超过单页上限：必须翻页拉全，否则自建/收藏较多的账号只会同步
    // 到第一页（issue #56 / 上游 #209）。
    final fetched = await _api.userPlaylistsAll();

    // 身份不明（未登录 / 空 userId 的匿名会话）不碰任何分键缓存：键会退化成
    // `_default` 共享桶，而 [_clearUserData] 又拒绝清理空 uid → 脏桶永久留在
    // 盘上（与 [_persistLikedHashes] 的空 uid 守卫同一策略）。
    if (owner == null || owner.isEmpty) {
      return fetched;
    }
    final prefs = await SharedPreferences.getInstance();

    if (fetched.isNotEmpty) {
      await prefs.setIntIfChanged(_playlistEmptyCountKeyFor(uid), 0);
      await _saveCachedPlaylists(fetched, uid);
      return fetched;
    }

    final emptyCount = (prefs.getInt(_playlistEmptyCountKeyFor(uid)) ?? 0) + 1;
    await prefs.setIntIfChanged(_playlistEmptyCountKeyFor(uid), emptyCount);

    final cached = await _loadCachedPlaylists(uid);
    if (cached.isNotEmpty && emptyCount < 2) {
      return cached;
    }

    // 清理旧 key 与 CacheService 索引
    await prefs.removeIfExists(_playlistCacheKeyFor(uid));
    await _cacheService.remove(_playlistCacheKeyV2For(uid));
    return const [];
  }

  Future<List<PlaylistSummary>> _loadCachedPlaylists([String? uid]) async {
    // 身份不明时不读分键缓存：键会退化成 `_default` 共享桶，里面的数据不
    // 属于任何能认定的账号（见 [_loadUserPlaylistsWithCache] 的同款守卫）。
    final owner = uid ?? session?.userId;
    if (owner == null || owner.isEmpty) {
      return const [];
    }
    // 优先读 CacheService（统一管理），回退旧 key（兼容旧版本）
    final cached = await _cacheService.read<List<PlaylistSummary>>(
      _playlistCacheKeyV2For(uid),
      decode: (json) => (json['playlists'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlaylistSummary.fromCache)
          .where((playlist) => playlist.id.isNotEmpty)
          .toList(),
      ttl: AppConfig.userProfileTtl,
    );
    if (cached != null) {
      return cached.data;
    }
    // 回退旧 key
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_playlistCacheKeyFor(uid));
    if (raw == null || raw.isEmpty) {
      return const [];
    }
    try {
      final json = jsonDecode(raw);
      if (json is! List) {
        return const [];
      }
      return json
          .whereType<Map>()
          .map((item) => PlaylistSummary.fromCache(asMap(item)))
          .where((playlist) => playlist.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveCachedPlaylists(
    List<PlaylistSummary> playlists, [
    String? uid,
  ]) async {
    // 身份不明时不写：见 [_loadCachedPlaylists] 的同款守卫（`_default` 桶
    // 写进去就再也清不掉——_clearUserData 拒清空 uid）。
    final owner = uid ?? session?.userId;
    if (owner == null || owner.isEmpty) {
      return;
    }
    // 双写：CacheService（统一管理）+ 旧 key（兼容）
    await _cacheService.write(_playlistCacheKeyV2For(uid), {
      'playlists': playlists.map((p) => p.toCache()).toList(),
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringIfChanged(
      _playlistCacheKeyFor(uid),
      jsonEncode(playlists.map((playlist) => playlist.toCache()).toList()),
    );
  }

  /// 键统一由 uid 决定：异步任务用捕获的 uid，普通调用用当前会话。
  /// 未知身份退 'default'（与旧版单账号键名兼容）。
  static String _uidSuffix(String? userId) =>
      (userId == null || userId.isEmpty) ? 'default' : userId;

  /// 解析缓存键用的 uid：显式传入优先，否则取当前会话。
  ///
  /// 异步任务必须显式传「进入时捕获的 uid」——切号后 `session` 已指向新
  /// 账号，靠 getter 会把旧账号的数据写进新账号的缓存槽。
  String? _keyUid(String? userId) => userId ?? session?.userId;

  String _playlistCacheKeyFor(String? userId) =>
      '${_playlistCachePrefix}_${_uidSuffix(_keyUid(userId))}';

  String _playlistEmptyCountKeyFor(String? userId) =>
      '${_playlistEmptyCountPrefix}_${_uidSuffix(_keyUid(userId))}';

  String _likedHashesKeyFor(String? userId) =>
      '${_likedHashesPrefix}_${_uidSuffix(_keyUid(userId))}';

  String _likedFileIdsKeyFor(String? userId) =>
      '${_likedFileIdsPrefix}_${_uidSuffix(_keyUid(userId))}';

  String get _playlistCacheKey => _playlistCacheKeyFor(session?.userId);

  String get _playlistEmptyCountKey =>
      _playlistEmptyCountKeyFor(session?.userId);

  String get _likedHashesKey => _likedHashesKeyFor(session?.userId);

  String get _likedFileIdsKey => _likedFileIdsKeyFor(session?.userId);

  String get _userCacheKey => _userCacheKeyFor(session?.userId);

  String _userCacheKeyFor(String? userId) =>
      'cache_user_${_uidSuffix(_keyUid(userId))}';

  String _playlistCacheKeyV2For(String? userId) =>
      'cache_user_playlists_${_uidSuffix(_keyUid(userId))}';
  // ===== 多账号：本机账号列表的读写与维护 =====

  /// 读取本机保存账号列表：丢弃无效条目、按 userId 去重（保留较新者）、
  /// 按 [SavedAccount.lastUsedAt] 降序（首个即最近使用）。
  Future<void> _loadSavedAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    _savedAccountsLoaded = true;
    final raw = prefs.getString(_savedAccountsKey);
    if (raw == null || raw.isEmpty) {
      savedAccounts = const [];
      return;
    }
    // 损坏的两条出口（非法 JSON / 顶层不是 List）必须走同一段备份逻辑：
    // 只在 catch 里备份会漏掉「能解析但不是数组」的历史格式。
    Future<void> quarantine(Object error) async {
      // 列表损坏按空处理，不阻断启动。但**必须先把原文备份到旁路键**：
      // `_savedAccountsLoaded` 在上面已经置 true，之后任何一次
      // [_upsertSavedAccount]（登录/切号/恢复都会调）都会把「只剩当前账号」
      // 写回主键——用户本机的其它账号就此永久消失，且没有任何现场可查。
      // 备份后至少还能人工/后续版本恢复，并留一条日志说明发生过什么。
      savedAccounts = const [];
      debugPrint('[时音][auth] 保存账号列表损坏，已按空处理并备份: $error');
      try {
        await prefs.setString('${_savedAccountsKey}_corrupt', raw);
      } catch (_) {}
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        await quarantine(FormatException('顶层不是数组：${decoded.runtimeType}'));
        return;
      }
      final byUid = <String, SavedAccount>{};
      for (final item in decoded.whereType<Map>()) {
        final account = SavedAccount.fromJson(asMap(item));
        if (!account.isValid) continue;
        final existing = byUid[account.userId];
        if (existing == null || account.lastUsedAt >= existing.lastUsedAt) {
          byUid[account.userId] = account;
        }
      }
      savedAccounts = byUid.values.toList()
        ..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    } catch (error) {
      await quarantine(error);
    }
  }

  Future<void> _persistSavedAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringIfChanged(
      _savedAccountsKey,
      jsonEncode(savedAccounts.map((account) => account.toJson()).toList()),
    );
  }

  /// 登录 / 恢复 / 切号成功后合并写入保存列表（按 userId 去重）。
  ///
  /// - 凭据（token/t1/sessionId）恒取新会话，缺失时保留条目旧值；
  /// - 昵称/头像优先用 [profile]（真实资料），其次会话自带的，最后保留
  ///   旧值——切号时刷新接口通常不带昵称，不能因此把名字清空；
  /// - `lastUsedAt` 单调递增：同一毫秒内连续登录/切号时，后发生的那次也
  ///   必须排在最前，否则排序键相同导致列表顺序不确定。
  Future<void> _upsertSavedAccount(
    LoginSession session, {
    UserProfile? profile,
  }) async {
    final uid = session.userId?.trim() ?? '';
    if (uid.isEmpty) return;
    // 冷启动路径都先跑了 restore()（内部已加载列表），但为避免任何调用顺序
    // 下把「本机已有账号」覆盖成只剩当前账号，首次写入前补一次加载。
    if (!_savedAccountsLoaded) {
      await _loadSavedAccounts();
    }
    var newest = 0;
    for (final account in savedAccounts) {
      if (account.lastUsedAt > newest) newest = account.lastUsedAt;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final lastUsedAt = now > newest ? now : newest + 1;
    final old = savedAccountFor(uid);
    final nickname = (profile?.nickname ?? session.nickname)?.trim();
    final avatarUrl = profile?.avatarUrl ?? session.avatarUrl;
    final merged = SavedAccount(
      userId: uid,
      nickname: (nickname != null && nickname.isNotEmpty)
          ? nickname
          : old?.nickname,
      avatarUrl: (avatarUrl != null && avatarUrl.isNotEmpty)
          ? avatarUrl
          : old?.avatarUrl,
      token: session.token ?? old?.token,
      t1: session.t1 ?? old?.t1,
      sessionId: session.sessionId ?? old?.sessionId,
      lastUsedAt: lastUsedAt,
    );
    savedAccounts = [merged, ...savedAccounts.where((a) => a.userId != uid)]
      ..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    await _persistSavedAccounts();
  }

  /// 丢弃旧版全局红心键（无 userId 后缀）。
  ///
  /// 它只能证明「属于本机上一个登录过的账号」，无法证明属于谁。一旦换人
  /// （登录其它账号 / 切号 / 登出）就必须丢掉：否则下次冷启动时 restore 的
  /// 归属判定（活动键 userId 与刷新结果一致）会把它迁移给**新账号**，
  /// 表现为 A 的红心整份搬到 B、A 归零。
  Future<void> _retireLegacyLikedKeys() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.removeIfExists(_legacyLikedHashesKey);
    await prefs.removeIfExists(_legacyLikedFileIdsKey);
  }

  /// 清理单个账号的用户级数据（按**参数 uid** 构键，不依赖当前 session——
  /// 被移除的可能不是当前账号）。
  ///
  /// 只清该账号自己的键：歌单缓存、空计数、红心集合/fileId 映射、用户资料
  /// 与歌单列表缓存。共享内容缓存（cache_playlist_{id} 等）与**其他账号**
  /// 的离线数据都不动——否则「移除 A」会顺手把 B 的离线歌单清空。
  Future<void> _clearUserData(String? userId) async {
    if (userId == null || userId.trim().isEmpty) {
      // 空 uid 不能落到 `_default` 桶上：那会替「所有无主数据」做清理，
      // 把别人的缓存一起删掉（登出时 uid 已捕获，正常路径不会为空）。
      return;
    }
    final suffix = _uidSuffix(userId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.removeIfExists('${_playlistCachePrefix}_$suffix');
    await prefs.removeIfExists('${_playlistEmptyCountPrefix}_$suffix');
    await prefs.removeIfExists('${_likedHashesPrefix}_$suffix');
    await prefs.removeIfExists('${_likedFileIdsPrefix}_$suffix');
    await _cacheService.remove('cache_user_$suffix');
    await _cacheService.remove('cache_user_playlists_$suffix');
  }

  /// 删掉单槽的首页缓存（`CacheService.homeCacheKey`）。
  ///
  /// 首页四个板块里三个是个性化内容，而这份缓存**不按 uid 分键**（理由见
  /// [CacheService.homeCacheKey]）。因此「身份一变就先删」是唯一不变式，且必须
  /// 在**控制器**这里做，不能只靠 HomePage 的 auth 监听：
  /// - 桌面骨架把首页放在 LazyIndexedStack 里（最多保 3 个分区），用户从设置页
  ///   切号时首页可能已被淘汰、监听已摘除——只靠监听就没人删这份缓存，下次进
  ///   首页会把上一个账号的推荐当成新账号的数据读上屏；
  /// - 切号回滚时客户端已经用新账号凭证跑过请求，落盘的那份可能属于新账号。
  ///
  /// HomePage 那边的删除保留作兜底（两处都删是幂等的）。
  Future<void> _dropHomeCache() async {
    try {
      await _cacheService.remove(CacheService.homeCacheKey);
    } catch (error) {
      debugPrint('[时音][auth] 清理首页缓存失败: $error');
    }
  }

  /// 清掉「正在移除账号」标记（登录/切号成功后调用）。
  ///
  /// 标记本身有「列表里必须已无该 uid」这道条件兜底，残留不会误踢人；但留着
  /// 会让每次冷启动都多做一次判断，且在「列表被损坏清理成空」的极端组合下
  /// 可能把活动会话当成「已移除」。成功用上这个账号就说明它没被移除。
  Future<void> _clearPendingRemoval() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.removeIfExists(_pendingRemovalKey);
    } catch (error) {
      debugPrint('[时音][auth] 清理移除标记失败: $error');
    }
  }

  Future<void> _clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    // 先捕获 uid 与按用户键：session 置空后 getter 全部退到 'default'，
    // 之前那样写会清错键，把真正账号的缓存留在盘上（多账号下就是脏缓存）。
    final uid = session?.userId;
    // 登出会清空 Rust 会话里的设备指纹（dfid 重置为 "-"）：释放该账号的去重
    // 占位，保证同一账号重新登录后能重新完成设备注册；登出前的重复通知/刷新
    // 不会重复触发。
    if (uid != null && uid.isNotEmpty) _deviceInit.forget(uid);
    // 登出/移除后，在途的每日领取仍可能完成并回调 onClaimSuccess →
    // refreshProfile。把身份快照置空让它丢弃结果，并停掉自动领取：
    // 否则资料/领取状态会写进未登录态（'default' 桶）。
    _vipBackgroundTask.schedule(null);
    _vipBackgroundTask.invalidateInflightClaim();
    final playlistCacheKey = _playlistCacheKey;
    final playlistEmptyCountKey = _playlistEmptyCountKey;
    final likedHashesKey = _likedHashesKey;
    final likedFileIdsKey = _likedFileIdsKey;
    // 代次 +1：让所有在途任务作废，不要在登出/移除后继续写内存或磁盘。
    _accountGeneration++;
    session = null;
    profile = null;
    vipInfo = null;
    playlists = const [];
    _likedHashes.clear();
    _hashToFileId.clear();
    _api.setSession(null);
    await prefs.removeIfExists(_tokenKey);
    await prefs.removeIfExists(_t1Key);
    await prefs.removeIfExists(_sessionIdKey);
    await prefs.removeIfExists(_userIdKey);
    await prefs.removeIfExists(playlistCacheKey);
    await prefs.removeIfExists(playlistEmptyCountKey);
    await prefs.removeIfExists(likedHashesKey);
    await prefs.removeIfExists(likedFileIdsKey);
    // 登出/移除即「本机身份清空」，旧全局红心键不能再留着被下次 restore 迁移。
    await prefs.removeIfExists(_legacyLikedHashesKey);
    await prefs.removeIfExists(_legacyLikedFileIdsKey);
    // 本账号的 CacheService 用户级缓存与分键数据（其他已保存账号的离线
    // 数据必须留着，否则切回去只剩空列表）。
    await _clearUserData(uid);
    // 首页缓存是单槽且属于**当前活动账号**：登出/移除当前账号时一并清掉。
    // 放在这里（而不是 _clearUserData）是因为 _clearUserData 也会被
    // 「移除别的账号」调用，那时代码清掉的是当前账号的缓存——白丢一次
    // 离线首页。
    await _dropHomeCache();
    notifyListeners();
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool silent = false,
  }) async {
    if (!silent) {
      isLoading = true;
      errorMessage = null;
      notifyListeners();
    }

    try {
      await action();
      // silent 操作不碰 errorMessage：后台静默刷新（网络恢复/VIP 回调）失败
      // 会把网络错误写进登录表单的 errorText 并被当成登录失败；成功又会
      // 清掉别的操作刚设下的错误文案。
      if (!silent) errorMessage = null;
    } catch (error) {
      if (!silent) {
        errorMessage = _errorText(error);
      } else {
        debugPrint('[时音][auth] 静默操作失败（不写入 UI 错误）: $error');
      }
    } finally {
      // 只有「本次真的置了 loading」才允许清：silent 操作（网络恢复自动刷新、
      // VIP 领取成功回调）如果顺手把另一个正在进行的操作（切号/登录）的
      // loading 清掉，spinner 会提前熄灭，入口的 `isLoading` 忙判定也跟着失效。
      if (!silent) isLoading = false;
      notifyListeners();
    }
  }

  String _errorText(Object error) {
    if (error is ApiException) {
      return error.message;
    }
    return error.toString();
  }

  /// 已 dispose：拦掉所有迟到的通知。
  ///
  /// 本控制器的异步任务会跨多个 await（切号、静默刷新、VIP 领取回调），
  /// 而 [dispose] 不会等它们收尾。ChangeNotifier.notifyListeners 在 dispose
  /// 之后调用会命中 Flutter 的 `debugAssertNotDisposed` 断言（debug/profile
  /// 直接抛 FlutterError，还会把 finally 里原本要抛的错误顶掉）。热重启、
  /// 未来多窗口/测试里最容易踩到。
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _networkRestoredSub?.cancel();
    // 摘除 VIP 后台任务的成功回调：VipBackgroundTask 由 PlayerController
    // 长期持有，不摘除的话本控制器销毁后领取成功仍会调 refreshProfile →
    // notifyListeners（对已 dispose 的 ChangeNotifier）。
    _vipBackgroundTask.onClaimSuccess = null;
    super.dispose();
  }
}
