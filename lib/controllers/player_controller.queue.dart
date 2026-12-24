// player_controller.queue.dart —— PlayerController 的职责分片：播放队列与切歌导航（模式切换/加入队列/上下曲/预缓存/播放状态持久化）。成员声明与字段见 player_controller.dart。
part of 'player_controller.dart';

mixin _PlayerQueue on _PlayerControllerBase {
  String get playbackModeLabel {
    return switch (playbackMode) {
      PlaybackMode.playlistLoop => '歌单循环',
      PlaybackMode.shuffle => '随机播放',
      PlaybackMode.singleLoop => '单曲循环',
    };
  }

  PlaybackMode cyclePlaybackMode() {
    playbackMode = switch (playbackMode) {
      PlaybackMode.playlistLoop => PlaybackMode.shuffle,
      PlaybackMode.shuffle => PlaybackMode.singleLoop,
      PlaybackMode.singleLoop => PlaybackMode.playlistLoop,
    };
    // 模式切换后洗牌游标/本轮跳过集合都不再适用；待播段与模式无关仍保留。
    _shuffleSkippedIndices.clear();
    if (playbackMode == PlaybackMode.shuffle) {
      _shuffleQueue.reset(queue.length, currentIndex: currentIndex);
    }
    _scheduleSavePlaybackState();
    notifyListeners();
    return playbackMode;
  }

  Future<bool> addToQueue(Song song) async {
    final added = await addSongsToQueue([song]);
    return added > 0;
  }

  /// 将歌曲插入到「下一首」位置播放
  Future<bool> insertNext(Song song) => addToQueue(song);

  /// 播放单曲但保留当前播放队列（搜索 / 听歌识曲点单曲的默认语义）。
  ///
  /// 与 [playSong] 传 `queue` 的区别：不整体替换播放队列，只把该曲插到
  /// 当前曲之后并立即起播；与 [insertNext] 的区别：会立刻切歌（后者只是
  /// 排队，「下一首播放」语义）。
  ///
  /// - 当前队列为空（冷启动/从未播放过）时退化为一次普通播放：有
  ///   [fallbackQueue] 用它当新队列（搜索/识曲结果列表，保留“连着试听”
  ///   的体验），否则只播这一首。
  /// - 点的就是当前在播歌曲：不重新载入（不打断进度），暂停中则恢复。
  /// - 歌曲已在队列中：直接按队列原位置起播，不重排。
  /// - 否则插到 `currentIndex + 1`（而不是末尾再跳转）：播完后「下一首」
  ///   回到原队列的下一首，顺序不断裂；末尾跳转会因曲末回绕跑到队列开头。
  Future<void> playSongKeepingQueue(
    Song song, {
    List<Song>? fallbackQueue,
    Duration? initialPosition,
  }) async {
    // 队列定位/去重统一走歌曲身份：hash 非空按 hash（与旧 keyOf 等价），
    // 空 hash 退回专辑音频 id/歌曲 id。旧 keyOf 在空 hash 且无 id 时让两首
    // 不同的歌互相误判为同一首（点歌不重播 / 已在队列的判定失效）。
    if (queue.isEmpty) {
      final nextQueue = fallbackQueue != null && fallbackQueue.isNotEmpty
          ? List<Song>.of(fallbackQueue)
          : <Song>[song];
      await playSong(song, queue: nextQueue, initialPosition: initialPosition);
      return;
    }

    final current = currentSong;
    if (current != null && _isSameSongIdentity(current, song)) {
      if (!isPlaying) {
        await togglePlay();
      }
      return;
    }

    final existingIndex = queue.indexWhere(
      (item) => _isSameSongIdentity(item, song),
    );
    if (existingIndex >= 0) {
      await playSong(song, queue: queue, initialPosition: initialPosition);
      return;
    }

    final insertAt = (currentIndex >= 0 ? currentIndex + 1 : 0).clamp(
      0,
      queue.length,
    );
    final nextQueue = List<Song>.of(queue)..insert(insertAt, song);
    await playSong(song, queue: nextQueue, initialPosition: initialPosition);
  }

  /// 批量插入到「下一首」位置，只更新一次队列与系统媒体会话。
  /// 用新列表替换播放队列（不切歌），用于歌单分页后台补全。
  Future<void> replaceQueue(List<Song> songs) async {
    if (songs.isEmpty) return;
    // 整队替换后不可能还是 FM 批次（FM 只经 _loadNextPersonalFmBatch 追加）：
    // 来源标记必须一起清，否则新队列里的普通歌会继续按 hash-only 解析音源
    // （丢掉 album id，音质/VIP 判定走偏）。见 _isPersonalFmQueue。
    _isPersonalFmQueue = false;
    queue = List<Song>.of(songs);
    // 整队替换（队列编辑/歌单切换/换歌单）后原待播段位置失效：归零。
    _pendingCount = 0;
    await _syncQueueAfterEdit();
  }

  /// 按队列下标删除单项（不打断当前曲播放），保留「下一首播放」待播段优先级。
  ///
  /// 与 [replaceQueue] 不同：删除一首与当前播放无关的歌时，原待播段内的歌曲
  /// 仍应按 FIFO 紧接当前曲播放，不能因队列面板删歌而一次性清零。按被删位置
  /// 同步修正 [_pendingCount] 后，洗牌重建 / 媒体会话 / 状态持久化等收尾与
  /// [replaceQueue] 共用 [_syncQueueAfterEdit]。
  ///
  /// 当前曲（[currentIndex]）不归本方法管：把在播曲从队列里摘掉会让
  /// `currentSong` 脱离队列、系统 `queueIndex` 与媒体项错位；删当前曲须走
  /// [playSong]/[removeFromQueue] 的切歌路径。
  Future<void> removeAtQueueIndex(int index) async {
    if (index < 0 || index >= queue.length) return;
    final currentPos = currentIndex;
    if (index == currentPos) return;

    final pending = currentPos >= 0 ? _pendingCount : 0;
    queue = List<Song>.of(queue)..removeAt(index);

    if (currentPos < 0) {
      _pendingCount = 0;
    } else if (index < currentPos) {
      // 当前曲之后待播段内的歌曲未受影响，仅随当前曲一起前移一格。
      _pendingCount = pending;
    } else if (index <= currentPos + pending) {
      // 落在待播段内：段内少一首。
      _pendingCount = pending - 1;
    } else {
      // 落在待播段之后，待播段长度不变。
      _pendingCount = pending;
    }
    final maxPending = queue.length - 1 - currentIndex;
    if (maxPending <= 0 || _pendingCount <= 0) {
      _pendingCount = 0;
    } else if (_pendingCount > maxPending) {
      _pendingCount = maxPending;
    }

    await _syncQueueAfterEdit();
  }

  /// 队列布局编辑后的统一收尾：洗牌序列重建、系统媒体会话同步与状态持久化。
  Future<void> _syncQueueAfterEdit() async {
    _shuffleSkippedIndices.clear();
    if (playbackMode == PlaybackMode.shuffle) {
      _shuffleQueue.reset(queue.length, currentIndex: currentIndex);
    }
    await _audioHandler.setSongQueue(
      queueSongs: queue,
      queueIndex: currentIndex,
      currentSong: currentSong,
    );
    _scheduleSavePlaybackState();
    notifyListeners();
  }

  Future<int> addSongsToQueue(List<Song> songs) async {
    if (songs.isEmpty) return 0;

    final currentSongKey = currentSong == null
        ? ''
        : (currentSong!.hash.isNotEmpty ? currentSong!.hash : currentSong!.id);
    final nextQueue = List<Song>.of(queue);
    final seen = <String>{};
    final toInsert = <Song>[];

    // 去重会在 nextQueue 中移除已在队列里的同曲（移动位置）。移除点位于
    // 当前曲之前/当前曲本身会移动当前下标；位于待播段内会缩短待播段——
    // 都在本循环内同步修正，保证插入点仍紧接「当前曲 + 旧待播段」。
    var pending = currentIndex < 0 ? 0 : _pendingCount;
    var currentPos = currentIndex;
    if (currentPos >= 0) {
      final maxPending = nextQueue.length - 1 - currentPos;
      pending = pending.clamp(0, maxPending < 0 ? 0 : maxPending);
    } else {
      pending = 0;
    }

    for (final song in songs) {
      final songKey = song.hash.isNotEmpty ? song.hash : song.id;
      if (songKey.isEmpty || songKey == currentSongKey) continue;
      if (!seen.add(songKey)) continue;

      final existingIndex = nextQueue.indexWhere((item) {
        final itemKey = item.hash.isNotEmpty ? item.hash : item.id;
        return itemKey.isNotEmpty && itemKey == songKey;
      });
      // 当前在播项永不移出队列（currentIndex 兜底匹配时可能撞上同 key 项；
      // 移走它会让待播段边界失去锚点）：已在当前槽位则不重复插入。
      if (existingIndex == currentPos) continue;
      if (existingIndex >= 0) {
        if (currentPos >= 0) {
          if (existingIndex < currentPos) {
            currentPos--;
          } else if (existingIndex <= currentPos + pending) {
            pending--;
          }
        }
        nextQueue.removeAt(existingIndex);
      }
      toInsert.add(song);
    }

    if (toInsert.isEmpty) return 0;

    if (nextQueue.isEmpty) {
      nextQueue.addAll(toInsert);
      pending = 0;
      currentPos = -1;
    } else if (currentPos < 0) {
      nextQueue.insertAll(0, toInsert);
      pending = 0;
    } else {
      final insertIndex = (currentPos + 1 + pending).clamp(
        0,
        nextQueue.length,
      );
      nextQueue.insertAll(insertIndex, toInsert);
      pending += toInsert.length;
    }

    queue = nextQueue;
    final resolvedIndex = currentIndex;
    if (resolvedIndex < 0) {
      _pendingCount = 0;
    } else {
      final maxPending = queue.length - 1 - resolvedIndex;
      _pendingCount = pending.clamp(0, maxPending < 0 ? 0 : maxPending);
    }
    if (playbackMode == PlaybackMode.shuffle) {
      // 队列内容/长度已变，洗牌序列重建；待播项消费时再逐个记入跳过集合。
      _shuffleSkippedIndices.clear();
      _shuffleQueue.reset(queue.length, currentIndex: currentIndex);
    }
    await _audioHandler.setSongQueue(
      queueSongs: queue,
      queueIndex: currentIndex,
      currentSong: currentSong,
    );
    _scheduleSavePlaybackState();
    notifyListeners();
    return toInsert.length;
  }

  @override
  Future<void> next() => nextWithOrigin(PlayOrigin.userTap);

  @override
  Future<void> nextWithOrigin(PlayOrigin origin) async {
    // App 内用户切歌可解除断连保护；系统媒体键/车机方控仅作废自动恢复。
    if (origin == PlayOrigin.userTap) {
      _handleManualPlay();
    } else {
      _cancelExternalResumeIntent();
    }
    await _advanceToNext(origin);
  }

  @override
  Future<void> _advanceToNext(PlayOrigin origin) async {
    // 私人 FM：队列末尾的「下一首」= 续拉下一批推荐（不循环回第一首）。
    if (_isPersonalFmActive && _isAtQueueEnd) {
      await _loadNextPersonalFmBatch(isOverplay: false);
      return;
    }
    final nextSong = _nextSong();
    if (nextSong == null) return;
    await _playSongWithOrigin(
      nextSong,
      origin: origin,
      queue: queue,
      preservePersonalFmSession: _isPersonalFmActive,
      userInitiated: false,
    );
  }

  /// 边界回零（空队列/单曲/首曲 previous）：引擎异常时落错误态而非上抛，
  /// 调用方（按钮直引/快捷键 unawaited）都不接错，上抛即未处理异常。
  Future<void> _seekToStartSafe() async {
    try {
      await seek(Duration.zero);
    } catch (error) {
      debugPrint('[时音][player] 回零失败: $error');
      errorMessage = '定位失败，请重试';
      notifyListeners();
    }
  }

  @override
  Future<void> previous() => previousWithOrigin(PlayOrigin.userTap);

  @override
  Future<void> previousWithOrigin(PlayOrigin origin) async {
    if (origin == PlayOrigin.userTap) {
      _handleManualPlay();
    } else {
      _cancelExternalResumeIntent();
    }
    if (queue.isEmpty) {
      await _seekToStartSafe();
      return;
    }

    // 私人 FM：严格线性回退（不受随机播放模式影响）；已在会话第一首就回零。
    if (_isPersonalFmActive) {
      final fmIndex = currentIndex;
      if (fmIndex > 0) {
        await _playSongWithOrigin(
          queue[fmIndex - 1],
          origin: origin,
          queue: queue,
          preservePersonalFmSession: true,
          userInitiated: false,
        );
      } else {
        await _seekToStartSafe();
      }
      return;
    }

    if (playbackMode == PlaybackMode.shuffle) {
      if (queue.length == 1) {
        await _seekToStartSafe();
        return;
      }
      final prevIndex = _shuffleQueue.previous(queue.length);
      if (prevIndex >= 0 && prevIndex < queue.length) {
        await _playSongWithOrigin(
          queue[prevIndex],
          origin: origin,
          queue: queue,
          userInitiated: false,
        );
        return;
      }
    }

    final index = currentIndex;
    if (index > 0) {
      await _playSongWithOrigin(
        queue[index - 1],
        origin: origin,
        queue: queue,
        userInitiated: false,
      );
    } else {
      await _seekToStartSafe();
    }
  }

  void _maybePrecacheNext(Duration position) {
    final song = currentSong;
    if (song == null || duration <= Duration.zero) return;
    if (_precachedForSongHash == song.hash || _isPrecaching) return;

    final totalMs = duration.inMilliseconds;
    final currentMs = position.inMilliseconds;
    // 至少播放 15 秒（防快切）
    if (currentMs < 15000) return;
    final progress = totalMs > 0 ? currentMs / totalMs : 0.0;
    final remainMs = totalMs - currentMs;

    if (progress >= 0.70 || remainMs <= 25000) {
      _precachedForSongHash = song.hash;
      final next = _nextSong(peek: true);
      if (next != null && next.hash != song.hash) {
        // 蜂窝网络且用户未放行时：只预取歌词（几 KB），不下载音频，
        // 避免移动流量翻倍。_precacheTrack 内部同样有门控，这里
        // 提前标记 hash 避免每 tick 重复触发歌词请求。
        unawaited(_precacheTrack(next));
      }
    }
  }

  Future<void> _precacheTrack(Song song) async {
    _isPrecaching = true;
    try {
      // 1. 预拉取歌词并缓存（流量可忽略，蜂窝网络也执行）
      unawaited(loadLyrics(song));

      // 2. 蜂窝门控：未放行时不下载音频，只预取歌词
      if (!isAudioPrecacheAllowed) {
        debugPrint('[时音][player] 蜂窝网络跳过音频预缓存: ${song.title}');
        return;
      }

      // 3. 检查音频是否已有本地文件（已下载或播放缓存）
      final local = downloadController?.localPathFor(song, audioQuality);
      if (local != null || song.source == SongSource.local) {
        return;
      }

      // 4. 异步解析音频 URL 并后台下载落盘到 PlayCache
      final resolved = await _resolvePlayUrlWithQuality(song);
      if (resolved.playUrl.url.isNotEmpty) {
        await downloadController?.cacheForPlayback(
          song,
          resolved.quality,
          resolved.playUrl.url,
        );
      }
    } catch (e) {
      debugPrint('[时音][player] 预缓存失败静默忽略: ${song.title} ($e)');
    } finally {
      _isPrecaching = false;
    }
  }

  @visibleForTesting
  String? get precachedForSongHash => _precachedForSongHash;

  @visibleForTesting
  bool get isPrecaching => _isPrecaching;

  @visibleForTesting
  void maybePrecacheNext(Duration position) => _maybePrecacheNext(position);

  @visibleForTesting
  Future<void> precacheTrack(Song song) => _precacheTrack(song);

  @visibleForTesting
  Song? nextSong({bool peek = false}) => _nextSong(peek: peek);
}
