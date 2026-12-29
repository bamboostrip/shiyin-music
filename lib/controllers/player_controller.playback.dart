// player_controller.playback.dart —— PlayerController 的职责分片：播放主流程（加载/播放/seek/完成回调/高潮试听/音量与倍速）。成员声明与字段见 player_controller.dart。
part of 'player_controller.dart';

/// 本地音源的**确定性**失败类型（issue #32）。
///
/// 只用于提示文案与自愈动作：计数上它们都并入「无音源」的快跳过预算
/// （重试不会变好），但用户需要知道到底是文件没了还是格式不认。
enum LocalPlaybackIssue {
  /// 文件被移动/删除、外接盘未挂载、媒体库条目过期。
  missing,

  /// 当前播放内核没有该格式的解析器（见 `services/local_audio_formats.dart`）。
  unsupportedFormat,
}

mixin _PlayerPlayback on _PlayerControllerBase {
  /// 当前用户音量（0.0–1.0）。桌面播放栏音量滑杆使用。
  /// 注意：返回用户值而非引擎值——引擎值含响度系数，直接读它滑块会跳。
  double get volume => userVolume;

  /// 设置用户音量（0.0–1.0），越界值自动夹取。
  /// 经响度系数合成后 instant 应用（打断在途 ramp 跟手），不破坏响度比。
  /// 音量会被快捷键等非 UI 入口修改，通知监听者以同步播放栏滑块。
  /// 拖动滑杆/滚轮调节会高频调用：引擎音量即时应用保持跟手，SharedPreferences
  /// 落盘防抖合并（此前每 tick 一次磁盘写，且写完才应用音量，拖动发涩）。
  Future<void> setVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    userVolume = clamped;
    _volumePersistDebounce?.cancel();
    _volumePersistDebounce = Timer(const Duration(milliseconds: 500), () {
      _volumePersistDebounce = null;
      unawaited(_persistUserVolume(clamped));
    });
    await _applyLoudnessGain(instant: true);
    notifyListeners();
  }

  Future<void> _persistUserVolume(double clamped) async {
    _persistedUserVolume = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_userVolumeSettingKey, clamped);
  }

  /// 尽快落盘未写入的用户音量（dispose 时防抖窗口内还有最后一次调节）。
  void _flushPendingVolumePersist() {
    final pending = _volumePersistDebounce?.isActive ?? false;
    _volumePersistDebounce?.cancel();
    _volumePersistDebounce = null;
    if (pending && userVolume != _persistedUserVolume) {
      unawaited(_persistUserVolume(userVolume));
    }
  }

  // ==== 切歌代际静音（对齐上游 PR #156 / 2050a8e）====
  //
  // 旧实现切歌时无条件 `_audioHandler.pause()`：audio_service 会广播
  // playing=false → Android 释放 WakeLock/撤销 AudioFocus；黑屏后台切歌
  // （尤其自然播完自动下一首）后下一曲起播可能拿不回焦点，表现为
  // 「下一曲暂停不播、必须点亮屏幕才恢复」。修复思路：不再暂停，只把引擎
  // 音量压到 0（播放状态保持 playing，焦点/WakeLock 不中断），新音源加载
  // 完成后再按 fork 的「用户音量 × 响度增益」还原。
  //
  // 代际号用于快速连切：迟到的旧流程不得解除新流程的静音。
  bool _engineMutedForSwitch = false;
  int _switchMuteGeneration = 0;

  /// 切歌时静音旧音频（不 pause）。返回本次静音代际，供按代际解除。
  int _muteEngineForSourceSwitch({required Song from, required Song to}) {
    final generation = ++_switchMuteGeneration;
    _engineMutedForSwitch = true;
    // 只压引擎音量，绝不调 _audioHandler.pause()：保持 audio_service 的
    // playing 状态，AudioFocus/WakeLock 才不会在后台切歌时被系统收回。
    unawaited(audioPlayer.setVolume(0.0));
    debugPrint(
      '[时音][player] 切歌静音旧音频(代际=$generation): '
      '${from.title} → ${to.title}（不 pause，保持焦点/WakeLock）',
    );
    return generation;
  }

  /// 按代际解除切歌静音；仅当代际仍是当前且确在静音态时执行。
  ///
  /// 还原必须走 [_applyLoudnessGain]（userVolume × 响度增益），不能盲
  /// `setVolume(1.0)`——否则会冲掉用户音量与响度均衡设置。
  Future<void> _unmuteEngineForSourceSwitch(
    int? generation, {
    required String reason,
  }) async {
    if (generation == null ||
        generation != _switchMuteGeneration ||
        !_engineMutedForSwitch) {
      return;
    }
    _engineMutedForSwitch = false;
    debugPrint('[时音][player] 解除切歌静音(代际=$generation, 原因=$reason)');
    await _applyLoudnessGain(instant: true);
  }

  String get playbackSpeedLabel {
    if (playbackSpeed == playbackSpeed.roundToDouble()) {
      return '${playbackSpeed.round()}x';
    }
    return '${playbackSpeed}x';
  }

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
  }) =>
      _playSongWithOrigin(
        song,
        origin: userInitiated ? PlayOrigin.userTap : PlayOrigin.automatic,
        queue: queue,
        isRetry: isRetry,
        initialPosition: initialPosition,
        preserveClimax: preserveClimax,
        preservePersonalFmSession: preservePersonalFmSession,
        userInitiated: userInitiated,
        expectedIntent: expectedIntent,
      );

  @override
  Future<void> playSongWithOrigin(
    PlayOrigin origin,
    Song song, {
    List<Song>? queue,
    bool userInitiated = true,
  }) =>
      _playSongWithOrigin(
        song,
        origin: origin,
        queue: queue,
        userInitiated: userInitiated,
      );

  @override
  Future<void> _playSongWithOrigin(
    Song song, {
    required PlayOrigin origin,
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
    int? expectedIntent,
  }) async {
    // 非重试的 playSong 是一轮新的起播（换歌 / 重新点播 / 自动下一首）：
    // 清空云端历史上传门控，本轮起播成功时可再记一次；重试与自动续播传
    // isRetry=true，沿用同一轮门控，避免对同一次收听重复记账。
    if (!isRetry) _playbackReport.beginPlaybackOccurrence();
    // 待播段迁移基准：必须在任何 currentSong/queue 改写之前采样。
    final pendingPreviousIndex = currentIndex;
    final pendingPreviousCount = _pendingCount;
    // 播放意图在**任何网络/音源加载之前**登记（上游 3.3.0 `9426621`）：
    // 用户在这次加载期间暂停/切歌/断开蓝牙，都会推进企图代次，加载完成时
    // _requestPlayback 比对不上就不会出声。内部调用方（自动下一首、曲末
    // 推进、私人 FM 续批）传 userInitiated=false，避免把流程动作记成用户意图。
    //
    // [expectedIntent]：有些入口在进入本方法**之前**还有一段网络等待（私人
    // FM 拉首批列表），代次应该在更早的用户点按时就登记。这类调用方把当时
    // 的代次传进来（与 userInitiated:false 搭配）；否则这里只能取「等待结束
    // 后的当前代次」，等待期间用户的暂停/断连就会被吞掉。不传时行为与旧实现
    // 完全一致。
    if (userInitiated) {
      // 只有 App 内用户点击（userTap）能解除断连挂起；
      // 深链/系统媒体等外部来源仅作废在途自动恢复，仍要过闸门。
      if (origin == PlayOrigin.userTap) {
        _handleManualPlay();
      } else {
        _cancelExternalResumeIntent();
      }
    }
    // 记下本次起播的来源：播放中断路径（_handleMidPlaybackError）拿不到参数，
    // 只能靠它判断失败该不该计入用户可见的 streak（见字段注释）。
    // 用「进门前登记」而不是给 playSong 加参数：`implements PlayerController`
    // 的测试替身有十几份显式签名，加可选参数会全部编译失败。
    _currentPlaybackIsAutomatic = _nextPlaybackIsAutomatic;
    _nextPlaybackIsAutomatic = false;
    final intentSerial = expectedIntent ?? _playbackIntentSerial;
    _pendingPlaybackIntent = intentSerial;
    // 任何实际起播都会消费掉「待恢复进度」：它只属于恢复出来的那一首，
    // 留着会被下一次 playSong 误用（[resumePlayback] 已先把值取到局部变量）。
    _resumePosition = null;
    // 私人 FM 会话的保持判定：只有「在本次播放使用的队列里点歌」才算仍在
    // FM 会话内（同队列上一首/下一首、播放页点当前队列的其他歌、同曲重播）。
    // 从已下载/本地/历史等入口点单曲时 queue 参数为 null 且歌曲不在当前队列，
    // 必须退出 FM 会话——否则 currentIndex=-1，播完不续批、下一首也没反应。
    final targetQueue = queue != null && queue.isNotEmpty ? queue : this.queue;
    final replacesQueue = queue != null &&
        queue.isNotEmpty &&
        !identical(queue, this.queue) &&
        !_isSameQueue(queue, this.queue);
    final songInTargetQueue = targetQueue.any(
      (item) => song.hash.isNotEmpty
          ? item.hash == song.hash
          : identical(item, song) || item.id == song.id,
    );
    final isPlayingWithinCurrentQueue =
        _isPersonalFmActive && !replacesQueue && songInTargetQueue;
    if (!preservePersonalFmSession && !isPlayingWithinCurrentQueue) {
      _isPersonalFmActive = false;
      // 队列**来源**标记（决定音源解析是否 hash-only）比会话标记活得更久：
      // 切号会退出会话但保留这批 FM 队列（见 resetPersonalFmForAccountSwitch），
      // 那些歌仍然只有 hash，必须继续 hash-only 解析。只有当「队列被换掉」或
      // 「这次播的歌不在队列里」时，才不再是 FM 歌。
      if (replacesQueue || !songInTargetQueue) {
        _isPersonalFmQueue = false;
      }
      _isLoadingPersonalFm = false;
      _personalFmRequestSerial++;
    }
    // 同一首歌判定统一走身份：非空 hash 仍按 hash（行为与旧实现等价），
    // 空 hash（云盘/边缘接口）退回音频 id/歌曲 id，避免两首不同的歌被
    // 当成同一首而跳过「清歌词/清高亮/重装载」。
    final isSameSong = _isSameSongIdentity(currentSong, song);
    if (!preserveClimax) {
      _climaxEndTime = null;
      climax = null;
    }
    _completionFallbackTimer?.cancel();
    _nearEndStallRecheck?.cancel();
    _fallbackTimerBuiltAtPosition = null;
    _nearEndStallChecks = 0;
    _completedSongHash = null;
    // 切歌/重播：取消未到点的播放缓存调度与在途音频缓存传输。快速切歌时
    // 旧歌缓存立刻下载会白白消耗流量（移动端尤其明显），稳定播放后由
    // [_schedulePlayCache] 重新排程本次音频的缓存。
    _playCacheTimer?.cancel();
    unawaited(downloadController?.cancelActivePlayCache());
    // 新一轮播放：曲尾诊断日志重新允许记录（同曲重播也要能看到）。
    _endOfSongLoggedForHash = null;
    _precachedForSongHash = null;
    _pendingIdlePosition = null;

    if (initialPosition != null && initialPosition > Duration.zero) {
      _pendingInitialPosition = initialPosition;
      _setPositionBase(initialPosition, playing: false);
      _lastSmoothPosition = initialPosition;
      _emitPosition();
    } else {
      _pendingInitialPosition = null;
      _setPositionBase(Duration.zero, playing: false);
      _lastSmoothPosition = Duration.zero;
      _emitPosition();
    }

    // 检查是否有本地音频缓存（已下载/播放缓存）或本地音频文件
    var local = downloadController?.localPathFor(song, audioQuality);
    // 离线/跨音质降级检索：若当前音质无缓存，查找是否有任意可用本地音质文件
    local ??= downloadController?.localPathForAnyQuality(
      song,
      preferredQuality: audioQuality,
    );
    final hasLocalAudio = local != null || song.source == SongSource.local;

    // 切歌前旧音频是否真的在播：只有「真实在播」才需要压静音旧音频。
    // completed（自然播完自动切歌）/ 已暂停 / 冷启动都不做任何 pause，
    // 避免 audio_service 广播 playing=false 丢 AudioFocus/WakeLock。
    // `_isHandlingCompletion` 期间引擎已经/即将进入 completed，按未在播处理。
    final wasPlaying = isPlaying &&
        audioPlayer.processingState != ProcessingState.completed &&
        !_isHandlingCompletion;
    // 本次切歌的静音代际；null = 本次没有静音，无需解除。
    int? switchMuteGeneration;

    // 切新歌必须清空歌词并重置歌词行；同一首歌重播/从冷启动恢复播放时保留已有歌词防闪烁
    if (!isSameSong) {
      if (wasPlaying) {
        // 旧歌仍在出声：改为「只静音不暂停」。加载/解析期间旧音频被压到 0
        // 既不外放，又不让系统释放焦点/WakeLock（后台切歌可继续起播）。
        switchMuteGeneration = _muteEngineForSourceSwitch(
          from: currentSong ?? song,
          to: song,
        );
      } else {
        // 旧实现在这里无条件 pause()；completed/已暂停时那次 pause 反而会让
        // audio_service 释放 WakeLock（黑屏后台自动切歌失败的主因），必须跳过。
        debugPrint(
          '[时音][player] 切歌不静音不暂停: isPlaying=$isPlaying '
          'state=${audioPlayer.processingState.name} '
          'handlingCompletion=$_isHandlingCompletion',
        );
      }
      duration = song.duration ?? Duration.zero;
      lyrics = const [];
      _lastDesktopLyricIndex = -1;
      // 切歌必须连同蓝牙歌词的行缓存一起清零：否则上一首末行索引会
      // 让新歌首句的 lineChanged 判定失效（index 0 == 旧缓存 0），
      // 车机端永远收不到新歌第一句广播（与上游 playSong 的重置对齐）。
      _lastBluetoothLyricIndex = -1;
      _lastBluetoothPlaying = true;
      _lastBluetoothBroadcastAt = null;
      // 同步清空桌面歌词缓存：此刻到新歌词加载完成之间如果回桌面，
      // 原生自愈重建不能拿上一首的句子把窗口画出来（前台隐藏期走
      // cacheLyrics('') 清原生缓存，后台改发上屏推送显示"暂无歌词"）。
      _syncDesktopLyrics();
    }

    // 切新歌或无本地缓存需走网络解析时标记 isPreparing；
    // 同一首歌且有本地缓存时毫秒级即播，无需展示加载态，实现无感体验。
    isPreparing = !isSameSong || !hasLocalAudio;
    _changingSourceDepth++;
    errorMessage = null;
    // 每轮起播重置：上一轮的友好失败提示不得成为本轮页面去重的依据。
    lastPlaybackFailureToast = null;
    _tailSkipExhausted = false;
    currentSong = song;
    // 装载这首歌自己的歌词进度偏移（歌词列表/桌面歌词都按它定位）。
    _loadLyricOffsetForSong(song);
    final queueChanged = queue != null && !listEquals(this.queue, queue);
    if (queue != null && queue.isNotEmpty) {
      this.queue = queue;
    } else if (this.queue.isEmpty) {
      this.queue = [song];
    }
    // 待播段边界随新布局迁移：进入待播段则消费经过的待播项；同曲保持；
    // 换队列/跳到待播段之外归零。
    final pendingTransition = _applyPendingTransition(
      previousIndex: pendingPreviousIndex,
      previousPending: pendingPreviousCount,
      newIndex: currentIndex,
      queueChanged: queueChanged,
    );
    if (playbackMode == PlaybackMode.shuffle) {
      // 随机起点统一走 currentIndex 的身份兜底：旧实现按 hash 内联查找，
      // 无 hash 歌会命中队列第一首空 hash 歌（或 -1 → 落到 0），起点错位。
      final songIndex = currentIndex;
      if (queueChanged || _shuffleQueue.length != this.queue.length) {
        _shuffleSkippedIndices.clear();
        _shuffleQueue.reset(
          this.queue.length,
          currentIndex: songIndex >= 0 ? songIndex : 0,
        );
      } else if (songIndex >= 0) {
        if (pendingTransition.movedIntoPending) {
          // 待播项刚成为当前曲：记入本轮跳过集合，防止洗牌随后再次抽到；
          // 顺序消费（offset == 1）保持游标不动，避免跳过本轮尚未播的歌。
          _shuffleSkippedIndices.add(songIndex);
          if (pendingTransition.offset > 1) {
            _shuffleQueue.syncCurrentIndex(this.queue.length, songIndex);
          }
        } else {
          // 普通随机前进/外部点播：跳过集合保留到本轮结束（洗牌重建或
          // generation 递增时清），避免已由待播段播过的歌同轮再被抽中。
          _shuffleQueue.syncCurrentIndex(this.queue.length, songIndex);
        }
      }
    } else {
      _shuffleSkippedIndices.clear();
    }
    notifyListeners();
    // 诊断：放在 currentSong/queue 落定之后，快照里的 song= 才是本次请求的歌。
    _nextLog(
      'playSong 请求: ${song.title} isSameSong=$isSameSong isRetry=$isRetry '
      'initialPosition=${initialPosition?.inMilliseconds}ms | ${_nextSnapshot()}',
    );
    // 预缓存封面图，避免打开播放页时出现纯色背景闪烁
    _precacheCover(song);
    unawaited(_syncDesktopLyricsVisibility());
    // 切歌:取消上一首可能在途的响度分析,避免旧分析空跑占 CPU。
    // 序号守卫也会丢弃旧结果,但取消能立即停掉原生解码线程。
    unawaited(_loudness.cancelAnalysis());
    // 异步预取高潮片段时间，用于进度条标记（失败静默）。
    unawaited(_loadClimax(song));

    try {
      String url;
      String? networkUrl;
      // 音质策略 P2：实际取到的档位（自适应降档/智能降级后可能低于设置档位），
      // 供预取下一首与写播放缓存复用，避免缓存键与实际音频档位错位。
      var networkQuality = audioQuality;
      // 音质策略 P0：记录服务端实际返回的码率/格式供 UI 显示「假无损」；
      // 本地音源没有服务端码率，先清空避免沿用上一首的降级提示。
      _setActualQuality();
      if (local != null) {
        url = local;
      } else if (song.source == SongSource.local) {
        url = song.id;
      } else {
        final resolved = await _resolvePlayUrlWithQuality(song);
        final playUrl = resolved.playUrl;
        networkQuality = resolved.quality;
        // URL 解析可挂起数秒（弱网/智能音质降级重试链），期间用户可能
        // 已切到另一首（currentSong 已被后者覆盖）：旧歌不得再把引擎与
        // mediaItem 抢回去，歌词/高潮等已有 hash 序号守卫，唯独主播放
        // 路径此前没有。
        if (currentSong?.hash != song.hash) {
          debugPrint('[时音][player] 地址解析期间已切歌，丢弃旧结果: ${song.title}');
          _nextLog('playSong 放弃(解析期间已切歌): ${song.title}');
          return;
        }
        if (playUrl.url.isEmpty) {
          // 确定性无音源：解析请求本身成功、只是没有地址（下架/需购买专辑）。
          // 用专门类型标记，失败处理据此走「一次即判跳过」，不再当网络故障
          // 攒连续失败次数（issue #25）。
          throw NoPlayableSourceException(
            song.isCloudDrive
                ? '云盘歌曲暂时没有可播放地址'
                : '这首歌暂时没有可播放地址',
          );
        }
        url = playUrl.url;
        networkUrl = playUrl.url;
        _setActualQuality(br: playUrl.actualBr, format: playUrl.actualFormat);
      }
      // 本地音源（自带库文件 / 已下载 / 播放缓存）在交给引擎前先做两项
      // 确定性检查：格式认不认、文件还在不在；裸路径读不到时回退媒体库的
      // content:// 地址（issue #32）。
      //
      // 不预检的代价是三重的：① 引擎只会回一句 `Failed to open
      // http://127.0.0.1:xxxx/play/1.ape`，最终被失败处理糊成「暂无可播放
      // 音源」，用户以为是版权问题；② 白等一轮 2s 网络重试 + 引擎超时；
      // ③ 这条失败还会被计入「连续网络失败」，把后面真正因弱网失败的歌
      // 提前推过阈值。
      if (!_isRemoteAudioUrl(url)) {
        url = await _resolveLocalSourceUrl(song, url);
        // 存在性探测（NAS 失联可挂数秒）与上面的网络解析同为挂起点：
        // 期间用户可能已切歌，旧歌不得继续 loadSong 抢回引擎与媒体会话。
        if (currentSong?.hash != song.hash) {
          debugPrint('[时音][player] 预检期间已切歌，丢弃旧结果: ${song.title}');
          _nextLog('playSong 放弃(预检期间已切歌): ${song.title}');
          return;
        }
      }
      // 响度均衡:先查缓存,命中则首播前即应用正确增益(instant,无跳变);
      // 未命中则播放中分析,完成后渐变(ramp)应用。
      _currentLoudnessUrl = url;
      final pre = _loudness.gainFromCache(song.hash);
      if (pre.fromCache) {
        _pendingGainDb = pre.gainDb;
        // 切歌静音期间先不应用：任何 setVolume 都会提前解除本次静音，
        // 让加载/解析期间的旧歌重新外放（等于白静音）。加载完成统一还原。
        if (!_engineMutedForSwitch) {
          unawaited(_applyLoudnessGain(instant: true));
        }
      } else if (_engineMutedForSwitch) {
        // 静音期间同样不应用旧歌增益：等价 _resetStaleLoudnessGain 的清空，
        // 但跳过其中的 setVolume（否则会提前解除静音）。
        _pendingGainDb = null;
      } else {
        // 未命中:新歌增益未知,上一首的增益先中性化(渐变回用户音量),
        // 杜绝新歌开头带着旧增益播放(分析完成后会再渐变到真实值)。
        _resetStaleLoudnessGain();
      }
      // 静音期间连渐进响度分析也要推迟：原生分析每 500ms 推一次进度，
      // 回调里的 _applyLoudnessGain 会在加载期把引擎音量拉回、解除静音。
      final deferLoudnessAnalysis = _engineMutedForSwitch;
      if (!deferLoudnessAnalysis) {
        unawaited(_analyzeAndApplyLoudness(song: song, url: url));
      }
      await _audioHandler.loadSong(
        song: song,
        url: url,
        queueSongs: this.queue,
        queueIndex: currentIndex,
      );
      // loadSong（setUrl 等待后端就绪）期间同样可能被更新的切歌抢先：
      // 旧歌的 seek/play/缓存后置动作全部作废，避免新歌被旧歌的
      // 播放指令打回。
      if (currentSong?.hash != song.hash) {
        debugPrint('[时音][player] 加载期间已切歌，中止旧歌后续动作: ${song.title}');
        _nextLog('playSong 放弃(加载期间已切歌): ${song.title}');
        return;
      }
      // 音源确实换成这首歌了：从此刻起 audioPlayer.position 才归属它。
      // 进度保存以这个标记为准（见 _saveCurrentPosition）；周期任务则等
      // 起播确认后才启动——只加载不出声时没必要每 5 秒唤醒一次。
      _positionOwnerHash = song.hash;
      // 新一轮音源已就位：上一轮失败链（若还挂着断网恢复 watchdog）到此
      // 结束。**只收手、不清次数**：隧道里的典型形态是「起播成功 → 播几秒
      // 再断」，若在这里把次数与墙钟一起归零，两道闸永远撞不到上限，就会
      // 变成每 5s 续播一次、每轮弹一次失败提示的死循环。次数归零放到
      // 「稳定播放 15s」的独立计时里（见 _noteStablePlaybackStarted）。
      _cancelNetworkRecovery();
      _noteStablePlaybackStarted(song);
      if (initialPosition != null && initialPosition > Duration.zero) {
        await seek(initialPosition);
      }
      // 新音源已加载（且定位完成）→ 起播前按代际解除静音，还原
      // userVolume × 响度增益。必须在 _requestPlayback() 之前：起播瞬间
      // 引擎音量已就位，不会出现「先响一下再变音量」。
      await _unmuteEngineForSourceSwitch(
        switchMuteGeneration,
        reason: 'loadSong-ready',
      );
      if (deferLoudnessAnalysis) {
        // 静音期间推迟的渐进响度分析，解除静音后补启动。
        unawaited(_analyzeAndApplyLoudness(song: song, url: url));
      }
      _pendingInitialPosition = null;
      isPreparing = false;
      notifyListeners();
      unawaited(loadLyrics(song));
      // 起播请求不能无界 await：Android 端平台确认会拖到曲末，把本方法的
      // finally（→ _changingSourceDepth）钉在 1 一整首歌，completed 分支与
      // 中途错误处理都会被整条挡掉。理由详见 [_kPlayConfirmTimeout]。
      final confirm = await _requestPlayback(
        expectedIntent: intentSerial,
        origin: origin,
      );
      if (confirm == PlayConfirm.blocked) {
        // 加载期间用户已暂停/切歌/断开蓝牙（或仍在打断中）：不出声、不记账。
        // 不计失败是刻意的——这不是播放失败，是「本来就不该播」。
        // 音源已经归属且定位完成，把此刻位置落一次盘；否则「选歌后立即
        // 暂停」时磁盘还留着这首歌上一次的旧进度，重启会跳回旧位置。
        unawaited(_saveCurrentPosition());
        _nextLog('playSong 起播被状态机拒绝: ${song.title}');
        return;
      }
      if (confirm == PlayConfirm.timeoutSilent) {
        // 超时且引擎静默：load 成功但引擎没接住（会话被抢/未 ready 又不抛错）。
        // 不清失败计数（否则自动跳过失效）、不记历史不做缓存；不抛异常，
        // 后续真实错误由中途错误处理/下一次失败计数接管。finally 照常收尾。
        _nextLog('playSong 起播未确认(引擎静默): ${song.title} | ${_nextSnapshot()}');
        return;
      }
      // 确认返回前用户已切到别的歌：旧歌的起播确认不得再记账/上报。
      // 平台回执时机不受控（Android play(Result) 可挂到曲末）；不拦的话迟到的
      // 旧确认会把新歌的 CSCC 会话结束掉，并把旧歌当成一次新起播补传。
      if (!_isSameSongIdentity(currentSong, song)) {
        _nextLog('playSong 确认期间已切歌，放弃旧歌收尾: ${song.title}');
        return;
      }
      // 起播成功（含超时但引擎已在播）：连续失败 streak 整体归零（含已自动跳过的计数）。
      _consecutivePlayFailures = 0;
      _autoSkippedInStreak = 0;
      _autoSkipStreakSince = null;
      // 本地重扫闸门同步放开：下一轮若又出现文件缺失，仍要能触发重扫。
      _localRescanRequested = false;
      // 无音源跳过与网络失败跳过分开记账，成功起播同样整体归零。
      _autoSkippedNoSourceInStreak = 0;
      _noSourceSkipStreakSince = null;
      // 曲末跳过的墙钟预算同步重新起算。它此前只在「自然播完」时清零，而
      // 曲末失败那条路（本预算存在的理由）恰恰不会再走自然播完：一首几分钟
      // 的歌播完后，下一次曲末失败必然被 60s 预算判成「超预算」，于是曲末
      // 自动切歌在本次会话里永久失效（停在曲尾不再前进）。防「整目录坏尾」
      // 的正解是次数上限 min(队列长度, _kMaxAutoSkipsPerStreak)，墙钟只该
      // 约束同一首歌内的重试风暴，故这里重新起算而保留计数。
      _nearEndSkipStreakSince = null;
      _nextLog('playSong 起播成功: ${song.title} | ${_nextSnapshot()}');
      // 记录播放历史与本地播放统计（后台执行，不阻塞播放）
      unawaited(_historyService.record(song));
      unawaited(_statsService.recordPlay(song));
      unawaited(_playbackReport.onPlaybackStarted(song));
      // 起播确认后再预取下一首：此刻队列与 currentIndex 才是最终状态，
      // 在解析阶段预取会因队列尚未定稿而预热错曲目（音质策略 P2）。
      _scheduleNextPrefetch(networkQuality);
      // 稳定播放 15s 后再后台缓存（仅当本次用的是网络 URL，且当前网络允许）。
      // 蜂窝网络默认跳过音频下载（只播不存），避免移动流量翻倍；
      // 用户在设置中放行后才缓存；快速切歌时旧调度会被下一次 playSong 取消。
      if (networkUrl != null && isAudioPrecacheAllowed) {
        _schedulePlayCache(song, networkQuality, networkUrl);
      } else if (networkUrl != null) {
        debugPrint('[时音][player] 蜂窝网络跳过播后缓存: ${song.title}');
      }
    } catch (error) {
      if (_disposed) return;
      // 本地音源的确定性失败：文件不在了 / 内核不支持该格式。两者重试都
      // 不会变好，与「无音源」同处一条快跳过通道，但提示文案各自点名原因
      // （issue #32：此前一律显示「暂无可播放音源」，用户完全无从判断）。
      final localIssue = error is LocalAudioMissingException
          ? LocalPlaybackIssue.missing
          : error is LocalAudioFormatException
          ? LocalPlaybackIssue.unsupportedFormat
          : null;
      var noSource = error is NoPlayableSourceException || localIssue != null;
      // VIP 过期：自动领取后重试一次（转发定位/队列上下文，避免冷启动
      // 定位与高潮试听从 0 秒重播）。isRetry 内不再领取：重试后仍报 VIP
      // 说明领取无效/服务端持续拒绝，不设限会形成"领取→重试→再领取"无限循环。
      //
      // 领取失败（未登录/配额/网络）仍按普通失败计数；领取成功却仍拿不到
      // 地址则是确定性不可播，并入无音源一类走立即跳过（issue #25）。
      if (!isRetry && error is VipRequiredException && vipClaim != null) {
        final outcome = await _tryClaimVipAndRetry(
          song,
          queue: queue,
          initialPosition: initialPosition,
          preserveClimax: preserveClimax,
          // 本次起播的入口代次继续生效：领取期间用户若已暂停/断连，
          // 重试不得起播（这里必须用本次 playSong 的 intentSerial，不能用
          // 参数 expectedIntent——普通入口不传它，内层会重新捕获新代次）。
          expectedIntent: intentSerial,
        );
        if (outcome == VipRetryOutcome.resumed) return;
        if (outcome == VipRetryOutcome.noSource) noSource = true;
      }
      // 网络类失败（非 VIP、非首次重试）：短暂等待后自动重试一次。
      // 车机弱网/网络切换瞬间首次请求常失败，重试后即可恢复；
      // 确定性错误（如"没有可播放地址"）重试成本低，统一兜底一次。
      //
      // 例外：已进入"连续失败自动跳过"状态（_autoSkippedInStreak > 0）时
      // 不再逐首重试——此时基本是网络/服务端级故障，每首再等 2 秒会把
      // 跳过扫描拖成数分钟的跳歌风暴，直接计入失败并继续跳。
      //
      // 另一个例外：确定性无音源不重试。服务端已经明确回答「这首没有地址」，
      // 再等 2 秒重发一次同样只是拿回空地址；对收藏里成片下架的歌，那 2 秒
      // 会变成逐首累加的卡顿（issue #25）。
      if (!isRetry &&
          error is! VipRequiredException &&
          !noSource &&
          _autoSkippedInStreak == 0) {
        // 失败可能来自过期/卡死的预热直链：重试前丢弃本曲所有档位的预热地址，
        // 让下一轮必须重新调接口拿新签名/新节点，而不是复用刚失败的地址。
        _warmCache.discardSong(_songCacheKey(song));
        // 等待期间用户可能已切歌：旧歌的自动重试不得抢回播放权。
        if (currentSong?.hash != song.hash) {
          debugPrint('[时音][player] 重试前歌曲已切换，放弃重试: ${song.title}');
          return;
        }
        errorMessage = '播放失败，正在重试...';
        notifyListeners();
        await Future<void>.delayed(const Duration(seconds: 2));
        if (_disposed) return;
        if (currentSong?.hash != song.hash) {
          debugPrint('[时音][player] 重试等待期间歌曲已切换，放弃重试: ${song.title}');
          return;
        }
        debugPrint('[时音][player] 播放失败，自动重试: ${song.title} ($error)');
        await playSong(
          song,
          queue: queue,
          isRetry: true,
          initialPosition: initialPosition,
          preserveClimax: preserveClimax,
          // 自动重试不是新的用户意图：期间用户若已暂停/断连，重试必须失效，
          // 不能借这次重试解除断连保护。
          userInitiated: false,
          // 沿用本次起播的入口代次：等待重试的 2s 里用户暂停/断连，
          // 重试同样不得起播（普通入口不传 expectedIntent，必须用
          // 本次 playSong 的 intentSerial，否则内层会重新捕获新代次）。
          expectedIntent: intentSerial,
        );
        return;
      }
      // 确定性失败落错误态前同样确认仍是当前歌：切歌后的旧错误不得
      // 覆盖新歌的加载/播放状态。
      if (currentSong?.hash != song.hash) {
        debugPrint('[时音][player] 失败落错误态前歌曲已切换，跳过: ${song.title}');
        return;
      }
      unawaited(_enginePause(userInitiated: false));
      // 失败收尾：本次切歌可能已把旧音频静音，按代际解除，避免引擎停留在
      // 静音态（先 pause 再还原音量，用户不会再听到旧歌外放）。
      await _unmuteEngineForSourceSwitch(
        switchMuteGeneration,
        reason: 'play-failed',
      );
      duration = song.duration ?? Duration.zero;
      _pendingInitialPosition = null;
      // 断点必须在复位之前采样：下面几行会把展示位置抹成 0，之后就再也
      // 取不到「断在哪」了（出隧道续播要靠它，见 network_recovery 分片）。
      final resumeAt = position;
      _setPositionBase(Duration.zero, playing: false);
      _lastSmoothPosition = Duration.zero;
      _emitPosition();
      // 落错误态文案：本地失败给可读原因（播放页/迷你播放器都直接显示
      // 这条），其余保持原样（引擎/接口的异常原文，便于定位）。
      errorMessage = switch (error) {
        LocalAudioMissingException() => '本地文件已不存在，可能已被移动或删除',
        final LocalAudioFormatException e => e.message,
        _ => error.toString(),
      };
      isPreparing = false;
      notifyListeners();
      _nextLog('playSong 落错误态: ${song.title} → $error');
      // 武装「出隧道自动续播」：链路在隧道里往往仍报有网，connectivity 的
      // 「断→通」跃迁等不到，只能失败停住后自己周期探测外网。
      // - 无音源（下架/需购买）是**确定性**失败，探测必然成功 → 重播必然
      //   再失败，白折腾 4 次还弹 4 次 Toast，不武装；
      // - 本地文件失败与网络无关，_armNetworkRecovery 内部自己挡。
      if (!noSource) _armNetworkRecovery(song, resumeAt);
      // 已走完 VIP 领取与（网络类失败的）自动重试仍失败：计入失败，按失败
      // 类型决定是否立即前进（无音源一次即跳，网络类攒够阈值再跳）。
      // [automaticRecovery] 的失败**不计入**：watchdog/网络恢复钩子每 5s 就会
      // 重试一次，计入的话 10s 内就打满 3 次阈值，把队列静默推走 3~5 首。
      _registerPlaybackFailure(
        song,
        noSource: noSource,
        localIssue: localIssue,
        automatic: _currentPlaybackIsAutomatic,
      );
    } finally {
      // 兜底：任何提前 return/异常路径都不得让引擎停在本次静音态（否则整首
      // 歌永久无声）。代际不匹配说明已有更新的切歌流程接管，由它负责解除，
      // 旧流程不得抢着还原。
      if (!_disposed) {
        unawaited(
          _unmuteEngineForSourceSwitch(
            switchMuteGeneration,
            reason: 'playSong-finally',
          ),
        );
      }
      var depth = _changingSourceDepth;
      if (depth > 0) {
        depth = --_changingSourceDepth;
      }
      if (!_disposed) {
        // 守卫归属：_pendingInitialPosition / isPreparing 属于"最新的在途
        // 加载流程"。本流程被更新流程抢先而中止时（hash 检查 return），
        // finally 不得清掉新流程刚设置的守卫——否则加载期间引擎的 0 秒
        // 位置事件会把进度/歌词闪回开头、加载态提前消失。仅在深度归零
        // （没有任何在途流程）时才允许清。
        if (depth == 0) {
          _pendingInitialPosition = null;
          if (isPreparing) {
            isPreparing = false;
            notifyListeners();
          }
        }
        _nextLog(
          'playSong 收尾: ${song.title} chgDepth=$_changingSourceDepth '
          'preparing=$isPreparing',
        );
        _scheduleSavePlaybackState();
      }
      if (_pendingPlaybackIntent == intentSerial) _pendingPlaybackIntent = null;
    }
  }

  /// 播放中的中途错误处理（接入点见构造器 `_errorSub`）。
  ///
  /// 断流/解码失败发生时 load 早已成功、[playSong] 已返回，错误不经其
  /// catch 分支；底层 `playing` 不变（mpv 只是停止出数据），没有这里的
  /// 话 isPlaying 恒为 true、smoothPosition 持续外推，界面"假播放"到
  /// 曲尾。与 playSong 失败路径做相同收尾（暂停引擎、复位位置展示），
  /// 并计入连续失败 streak 复用 3 次阈值自动跳过；同时写入 errorMessage
  /// ——网络恢复钩子（onConnectivityRestored）会据此自动重播一次。
  void _handleMidPlaybackError(PlayerException error) {
    if (_disposed) return;
    final song = currentSong;
    if (song == null) return;
    // 加载/换源期的错误由 playSong 的失败路径统一处理，避免双重计数。
    if (isPreparing || _isChangingSource) {
      _nextLog(
        '引擎错误忽略(加载/换源在途): $error | preparing=$isPreparing '
        'chgDepth=$_changingSourceDepth',
      );
      return;
    }
    // 用户已暂停时迟到的错误不处理（无"假播放"问题，保留现场等用户操作）。
    if (!isPlaying) {
      _nextLog('引擎错误忽略(已不在播): $error | ${_nextSnapshot()}');
      return;
    }
    // 曲目刚播完（completed）时的迟到错误不算「播放中出错」：此时应走
    // 自动下一首，而不是对已播完的歌弹"没有音源"。PC media_kit 在 EOF 后
    // 可能先吐错误日志再进入 completed，两个流到上层的顺序不保证。
    if (audioPlayer.processingState == ProcessingState.completed) {
      _nextLog('引擎错误忽略(已 completed，属迟到错误): $error | ${_nextSnapshot()}');
      return;
    }

    // 曲末解码失败：先采样进度再复位。remaining <= 阈值（含引擎时长
    // 略短于元数据导致的负 remaining）一律按播完处理，走自动下一首。
    final errorPosition = audioPlayer.position > position
        ? audioPlayer.position
        : position;
    final songDuration = duration > Duration.zero
        ? duration
        : (song.duration ?? Duration.zero);
    if (songDuration > Duration.zero &&
        songDuration - errorPosition <= _kNearEndDecodeErrorThreshold) {
      unawaited(_enginePause(userInitiated: false));
      isPlaying = false;
      notifyListeners();
      // 本次「完成」若会被 _handleCompleted 去重掉（同曲已完成过/正在处理），
      // 它不会推进任何东西：先判掉，别做无意义的推进尝试，也别让下面的
      // 预算清零被一次不会推进的事件消费掉。
      if (!_willHandleCompletion(song)) {
        _nextLog(
          '曲末错误按播完处理，但完成会被去重吞掉 → 不推进: ${song.title} '
          'completedHash=$_completedSongHash handling=$_isHandlingCompletion '
          'handlingHash=$_handlingCompletedHash',
        );
        return;
      }
      // 引擎已到真实 EOF：libmpv（Windows/Linux 的 media_kit 后端）与部分
      // CDN 会在最后一帧之后报 `(1) Error decoding audio.`，而用户其实已
      // 完整听完——这是正常播完，不是「坏尾」，因此**不扣**曲末跳过预算，
      // 反而要把计数清零。否则每首都会命中本分支、每首扣一次额度，5 首之后
      // 自动切歌在本次会话内永久失效（3.0.8 实机日志：1/5 → 5/5 → 停住，
      // 进度停在曲尾，手动续播也救不回，只能重启 App——因为计数器只在自然
      // completed 归零，而本路径永远不会走到那里）。
      // 不计入 _consecutivePlayFailures，避免误弹「暂无可播放音源」。
      // 真正的「坏尾」（CDN 尾部断供、引擎位置冻结、completed 永不到达）
      // 不经本分支，走 [_checkTailStall]，预算在那条路上继续承重。
      _consecutiveNearEndSkips = 0;
      _nearEndSkipStreakSince = null;
      debugPrint(
        '[时音][player] 曲末解码失败，按播完自动切歌: ${song.title} '
        '(${errorPosition.inMilliseconds}/${songDuration.inMilliseconds}ms, $error)',
      );
      _nextLog(
        '曲末错误 → 按播完自动切歌: ${song.title} '
        'errorPos=${errorPosition.inMilliseconds}ms '
        'songDur=${songDuration.inMilliseconds}ms err=$error',
      );
      unawaited(_handleCompleted());
      return;
    }

    debugPrint('[时音][player] 播放中出错: ${song.title} ($error)');
    _nextLog(
      '引擎错误 → 非曲末，落"播放中断"失败路径: ${song.title} '
      'errorPos=${errorPosition.inMilliseconds}ms '
      'songDur=${songDuration.inMilliseconds}ms err=$error',
    );
    unawaited(_enginePause(userInitiated: false));
    // 同步收敛播放态：pause 是引擎异步确认，不先置 false 的话 UI 会
    // 在错误提示出现后仍短暂显示「播放中」。
    isPlaying = false;
    duration = song.duration ?? duration;
    _setPositionBase(Duration.zero, playing: false);
    _lastSmoothPosition = Duration.zero;
    _emitPosition();
    errorMessage = '播放中断，请稍后重试';
    notifyListeners();
    // 播放中断流（隧道里最典型：链路还在、数据不通）→ 武装出隧道续播。
    // 断点用复位前采样好的 errorPosition（引擎位置比 UI 基准更接近真实断点）。
    // 本地音源由 _armNetworkRecovery 内部挡掉。
    _armNetworkRecovery(song, errorPosition);
    _registerPlaybackFailure(
      song,
      automatic: _currentPlaybackIsAutomatic,
    );
  }

  /// 曲末自动切歌预算：用独立计数 [_consecutiveNearEndSkips]，避免
  /// 系统性坏尾（CDN 尾部断供/整目录坏帧）在长队列里无限静默跳歌。
  ///
  /// 唯一调用点是曲末停滞 watchdog（[_checkTailStall]）——那才是真的没播完
  /// （位置冻结、completed 永不到达）。曲末解码错误那条路是引擎已到真实 EOF
  /// 的正常播完，不扣额度并清零本计数（见 [_handleMidPlaybackError]）；
  /// 把它也算进预算，就是 3.0.8 实机「播到曲末不再跳转」的成因。
  ///
  /// 不计入 [_consecutivePlayFailures]（避免误弹「没有音源」）；
  /// 也不随 playSong 成功清零——那会让每首起播成功就重置预算。
  /// 计数在自然 completed（player_controller.dart 的 processingState 监听）
  /// 与真实 EOF 的曲末解码错误处清零；墙钟起点则在每次起播成功时重新起算
  /// （见 playSong：停滞这条路不会走自然播完，若只在 completed 清，
  /// 预算必然跨曲累积、一首歌之后就永久判超预算）。返回 false 表示应停住并提示。
  bool _tryConsumeNearEndSkipBudget(Song song) {
    if (_disposed) return false;
    // 单曲队列也会走到 completed 的 seek(0)：单曲循环下会无限重播坏尾，
    // 因此同样用跳过预算限流（limit 至少 1，允许一次自动重播）。
    final queueLength = queue.length;
    final skipLimit = queueLength < _kMaxAutoSkipsPerStreak
        ? queueLength
        : _kMaxAutoSkipsPerStreak;
    final effectiveLimit = skipLimit < 1 ? 1 : skipLimit;
    // 墙钟起点用本路自己的字段：_autoSkipStreakSince 会被 playSong 起播成功
    // 清空，而曲末跳过后必然跟一次成功的 playSong，共用字段会让这里永远是
    // 「刚起算」，墙钟预算形同虚设。本字段同样在每次起播成功时重新起算
    // （否则几百秒后的一次曲末失败必然「超预算」，曲末切歌永久失效）。
    final since = _nearEndSkipStreakSince ??= DateTime.now();
    final overBudget =
        DateTime.now().difference(since) >= _kAutoSkipWallClockBudget;
    if (_consecutiveNearEndSkips >= effectiveLimit || overBudget) {
      debugPrint(
        '[时音][player] 曲末跳过已达上限 '
        '($_consecutiveNearEndSkips/$effectiveLimit'
        '${overBudget ? '，已超墙钟预算' : ''})，停止自动切歌: ${song.title}',
      );
      _nextLog(
        '曲末跳过预算耗尽 → 停住不切歌: ${song.title} '
        'skips=$_consecutiveNearEndSkips/$effectiveLimit overBudget=$overBudget '
        'since=$_nearEndSkipStreakSince',
      );
      const toastMessage = '连续多次在曲末播放失败，已停止自动切歌';
      lastPlaybackFailureToast = toastMessage;
      Toast.error(toastMessage);
      return false;
    }
    _consecutiveNearEndSkips++;
    _nextLog(
      '曲末跳过计入预算 ($_consecutiveNearEndSkips/$effectiveLimit): ${song.title}',
    );
    debugPrint(
      '[时音][player] 曲末失败计入跳过预算 '
      '($_consecutiveNearEndSkips/$effectiveLimit): ${song.title}',
    );
    return true;
  }

  /// 单曲失败的提示文案：本地确定性失败点名原因，其余沿用旧文案。
  ///
  /// 「暂无可播放音源」原本是所有失败的统一说法，对本地文件却是误导——
  /// 用户会去查版权，而真正原因是文件没了或格式不认（issue #32）。
  static String _localFailureToast(Song song, LocalPlaybackIssue? issue) {
    return switch (issue) {
      LocalPlaybackIssue.missing => '《${song.title}》本地文件已不存在',
      LocalPlaybackIssue.unsupportedFormat => '《${song.title}》格式不受支持',
      null => '《${song.title}》暂无可播放音源',
    };
  }

  /// 记录一次最终播放失败（已走完 VIP 领取与自动重试）。
  ///
  /// 分两类，计数与预算都各自独立：
  ///
  /// - **确定性无音源**（`noSource`，见 [NoPlayableSourceException]）：服务端
  ///   已明确回答没有地址或当前请求不放行，**一次即判跳过**。旧实现沿用
  ///   「连续失败 3 次」阈值，
  ///   而任何一首成功起播都会把 streak 清零——收藏列表里零散的无音源歌夹在
  ///   能播的歌之间，永远等不到第 3 次，只能用户手动点下一首（issue #25）。
  /// - **网络/解码类失败**：仍是连续 [_kAutoSkipFailureThreshold] 次才跳，
  ///   避免弱网抖动把整单抽干。
  ///
  /// **无音源不计入 [_consecutivePlayFailures]**：它不能作为「网络好不好」的
  /// 证据，混进来会让一串跳过给后面的网络失败白送计数——实测两首无音源跳过
  /// 后，第三首网络异常只失败一次就被当成「第 3 次」跳掉（而它再重试一次
  /// 可能就播了）。
  ///
  /// 两类共用的限流：
  /// - 单曲队列不跳（无处可去，保持错误态提示）；
  /// - 本轮 streak 跳过次数上限不超过队列长度（整单都坏时停住，不无限循环）；
  /// - 墙钟预算 [_kAutoSkipWallClockBudget]：弱网下每首跳过仍要 15-20s 的
  ///   地址解析，只按次数限制最坏要几分钟才停，超时即停；
  /// - 任一首成功起播即整体归零（见 playSong 起播后的清零）。
  ///
  /// [localIssue] 只影响**提示文案**与自愈动作，不改变计数与预算归属：
  /// 本地文件不存在/格式不支持同样是确定性失败，走 `noSource` 的快跳过。
  void _registerPlaybackFailure(
    Song song, {
    bool noSource = false,
    LocalPlaybackIssue? localIssue,
    bool automatic = false,
  }) {
    if (_disposed) return;
    if (automatic) {
      // 自动恢复（watchdog 周期续播 / 网络恢复钩子）的失败不计入用户可见的
      // 失败 streak：那些路径每 5s 就重试一次，10s 内就会打满 3 次阈值，
      // 触发自动跳过并连环跳（隧道/坏 CDN 下把队列静默推走 3~5 首）。
      // 只留日志：错误态由起播失败路径自己写，watchdog 的次数上限负责收敛。
      debugPrint('[时音][player] 自动续播失败（不计入失败阈值）: ${song.title}');
      return;
    }
    if (localIssue == LocalPlaybackIssue.missing) {
      // 文件不在了通常意味着整个目录被挪走：先让本地库重扫收敛列表，
      // 用户不会在一条条死条目里继续点。
      _scheduleLocalRescanAfterMissing();
    }
    if (!noSource) {
      _consecutivePlayFailures++;
      if (_consecutivePlayFailures < _kAutoSkipFailureThreshold) {
        final toastMessage = _localFailureToast(song, localIssue);
        lastPlaybackFailureToast = toastMessage;
        Toast.error(toastMessage);
        return;
      }
    }

    final queueLength = queue.length;
    if (queueLength <= 1) {
      final toastMessage = _localFailureToast(song, localIssue);
      lastPlaybackFailureToast = toastMessage;
      Toast.error(toastMessage);
      return;
    }
    final cap = noSource ? _kMaxNoSourceSkipsPerStreak : _kMaxAutoSkipsPerStreak;
    final skipLimit = queueLength < cap ? queueLength : cap;
    final skipped = noSource
        ? _autoSkippedNoSourceInStreak
        : _autoSkippedInStreak;
    final since = noSource
        ? (_noSourceSkipStreakSince ??= DateTime.now())
        : (_autoSkipStreakSince ??= DateTime.now());
    final overBudget =
        DateTime.now().difference(since) >= _kAutoSkipWallClockBudget;
    if (skipped >= skipLimit || overBudget) {
      debugPrint(
        '[时音][player] ${noSource ? '无音源' : '连续失败 $_consecutivePlayFailures 次'}'
        '，本轮已自动跳过 $skipped 首（上限 $skipLimit'
        '${overBudget ? '，已超墙钟预算 $_kAutoSkipWallClockBudget' : ''}），停止跳转',
      );
      final toastMessage = noSource
          ? (localIssue == null
                ? '连续多首歌曲无音源，已停止自动跳过'
                : '连续多首本地文件无法播放，已停止自动跳过')
          : '连续多首歌曲播放失败，已停止播放';
      lastPlaybackFailureToast = toastMessage;
      Toast.error(toastMessage);
      // 连跳预算用尽 = 这一轮「自动前进」结束。网络类失败同样要停掉断网
      // 恢复 watchdog：否则出隧道后它会把这首又拉起来，与「已停止播放」
      // 的提示互相矛盾（下次手动/新的起播会在 playSong 开头清掉该标记）。
      _tailSkipExhausted = true;
      _cancelNetworkRecovery();
      return;
    }
    if (noSource) {
      _autoSkippedNoSourceInStreak++;
    } else {
      _autoSkippedInStreak++;
    }
    debugPrint(
      '[时音][player] ${noSource ? '无音源' : '连续失败 $_consecutivePlayFailures 次'}'
      '，自动跳过: ${song.title}',
    );
    final toastMessage = noSource
        ? (localIssue == null
              ? '《${song.title}》暂无音源，已跳过'
              : '${_localFailureToast(song, localIssue)}，已跳过')
        : '《${song.title}》播放失败，已跳过';
    lastPlaybackFailureToast = toastMessage;
    // 无音源是快跳过（无重试等待），成片下架时逐首弹会把提示刷成一片闪动：
    // 只在本轮首次跳过时提示，连跳过程静默，用户仍能从歌曲切换看出发生了跳过。
    if (!noSource || _autoSkippedNoSourceInStreak == 1) {
      Toast.show(toastMessage);
    }
    // 脱离当前调用栈：本流程的 finally 尚未执行，直接 await 会形成
    // 逐曲嵌套的 await 链；延后一拍让本次收尾先完成（finally 的深度计数
    // 随后归零，不会误清新流程的守卫）。
    //
    // 走 _advanceToNext 而不是 next()：自动跳过是流程动作，不是用户显式
    // 切歌，不能借机解除断连/打断保护（next() 会 _handleManualPlay）。
    Future<void>.delayed(Duration.zero, () {
      if (_disposed) return;
      // 失败到真正跳过之间可能已有别人接管：冷启动恢复链（resumePlayback）
      // 靠同一个 errorMessage 自行推进、用户手动点了别的歌、或另一条失败
      // 流程已经切走。此刻 currentSong 不再是失败的那首就放弃，否则会连跳
      // 两首——把本来可播的下一首也丢掉。
      if (!_isSameSongIdentity(currentSong, song)) {
        debugPrint('[时音][player] 自动跳过放弃(已切歌): ${song.title}');
        return;
      }
      unawaited(_advanceToNext(PlayOrigin.automatic));
    });
  }

  /// 预缓存歌曲封面到 Flutter ImageCache，打开播放页时可立即显示。
  void _precacheCover(Song song) {
    final coverUrl = song.coverUrl;
    if (coverUrl == null || coverUrl.isEmpty) return;
    // 本地封面（content:// 与 localart://）不是网络图：预缓存对它们没有
    // 意义（localart 由 Artwork 按需向原生/Rust 取字节并自带缓存）。
    if (coverUrl.startsWith('content://') ||
        LocalArtworkService.isArtworkUrl(coverUrl)) {
      return;
    }
    final provider = ResizeImage(
      NetworkImage(coverUrl),
      width: 150,
      height: 150,
    );
    // listener 必须在拿到图/出错后自摘（与 precacheImage 内部同款）：
    // 常驻监听会让 ImageStreamCompleter 永远判定为 live，解码后的封面
    // 脱离 ImageCache 的 LRU 淘汰，长会话播放数百首后内存持续累积。
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (_, _) => stream.removeListener(listener),
      onError: (_, _) => stream.removeListener(listener),
    );
    stream.addListener(listener);
  }

  /// 结合网络与输出路由算出本次实际请求的档位（音质策略 P1）。
  ///
  /// 自适应关闭、或用户本来就没选无损时直接返回原档位，不读网络/路由；
  /// 移动网络或蓝牙输出（且未允许蓝牙无损）时把无损封顶到 320K，只降不升。
  QualityDecision _decideQuality(AudioQuality requested) {
    if (!adaptiveQualityEnabled || requested != AudioQuality.lossless) {
      return QualityDecision(requested: requested, effective: requested);
    }
    final monitor = NetworkMonitor.instance;
    final network = monitor.isCellular
        ? QualityNetworkKind.mobile
        : (monitor.isUnmetered
              ? QualityNetworkKind.wifi
              : QualityNetworkKind.unknown);
    final decision = decideQuality(
      requested: requested,
      network: network,
      bluetoothOutput: _currentRouteSnapshot().hasBluetoothOutput,
      adaptiveEnabled: adaptiveQualityEnabled,
      allowLosslessOnBluetooth: allowLosslessOnBluetooth,
    );
    if (decision.downgraded) {
      // 本地埋点：只累加计数，不上传（音质策略 P2）。
      unawaited(_statsService.recordQualityOutcome(adaptiveDowngrades: 1));
    }
    return decision;
  }

  /// 歌曲身份 key（hash 优先，空 hash 退回 id）：按曲记忆与预取共用。
  String _songCacheKey(Song song) => song.hash.isNotEmpty ? song.hash : song.id;

  /// 取用并移除一条预热地址；命中即记一次本地埋点。
  PlayUrl? _takeWarmUrl(Song song, String songKey, AudioQuality quality) {
    final warm = _warmCache.take(songKey, quality);
    if (warm == null) return null;
    debugPrint('[时音][prefetch] hit ${song.title} (${quality.badge})');
    unawaited(_statsService.recordQualityOutcome(prefetchHits: 1));
    return warm;
  }

  /// 解析播放地址并返回实际取到的档位（音质策略 P2）。
  ///
  /// - 云盘歌曲走 [MusicApi.cloudSongUrl]
  /// - 历史缓存里已下线的外部歌曲直接判无音源（一次即跳，不打无效 API）
  /// - 下一首预取命中时直接复用预热地址（一次性，省一次解析往返）
  /// - 其它歌曲走 [MusicApi.songUrl]，开启智能音质时在网络请求失败
  ///   或返回空地址时自动降级重试（lossless -> high -> standard）；
  ///   并按曲记忆本会话内上次降级成功的档位，同曲重播不再重复试探降级链。
  @override
  Future<({PlayUrl playUrl, AudioQuality quality})> _resolvePlayUrlWithQuality(
    Song song,
  ) async {
    if (song.source == SongSource.removed) {
      throw const NoPlayableSourceException('这首歌的来源已下线');
    }
    if (song.source == SongSource.local) {
      return (
        playUrl: PlayUrl(url: song.id, hash: song.hash),
        quality: audioQuality,
      );
    }

    // 自适应降档（P1）：移动网络/蓝牙输出下把无损降到 320K，只降不升。
    final planned = _decideQuality(audioQuality).effective;
    if (song.isCloudDrive) {
      return (playUrl: await _api.cloudSongUrl(song), quality: planned);
    }

    // 按曲记忆：上次试探降级成功的档位低于当前计划档位时直接使用。
    final songKey = _songCacheKey(song);
    final remembered = _effectiveQuality[songKey];
    final requestQuality =
        smartQualityEnabled && remembered != null && remembered.index < planned.index
        ? remembered
        : planned;

    // 预取命中：直接复用预热地址，省掉一次解析往返。
    final warmPlanned = _takeWarmUrl(song, songKey, planned);
    if (warmPlanned != null) {
      return (playUrl: warmPlanned, quality: planned);
    }
    if (requestQuality != planned) {
      final warmRemembered = _takeWarmUrl(song, songKey, requestQuality);
      if (warmRemembered != null) {
        return (playUrl: warmRemembered, quality: requestQuality);
      }
    }

    // 智能音质沿完整降级链逐档尝试；空地址、确定性无源、VIP 或临时
    // 网络错误都不能只试一档就停（无损 → 320K → 标准）。
    final candidates = <AudioQuality>[requestQuality];
    if (smartQualityEnabled) {
      var lower = PlayerQualityLogic.nextLowerQuality(requestQuality);
      while (lower != null) {
        candidates.add(lower);
        lower = PlayerQualityLogic.nextLowerQuality(lower);
      }
    }
    Object? transientError;
    StackTrace? transientErrorStack;
    Object? vipError;
    StackTrace? vipErrorStack;
    for (var i = 0; i < candidates.length; i++) {
      final quality = candidates[i];
      final isLast = i == candidates.length - 1;
      try {
        final playUrl = await _api.songUrl(
          song,
          quality: quality,
          hashOnly: _isPersonalFmQueue,
        );
        if (playUrl.url.isNotEmpty) {
          if (quality != requestQuality) {
            _effectiveQuality[songKey] = quality;
            debugPrint(
              '[时音][smart-quality] ${requestQuality.badge} 无可用地址，'
              '已降级为 ${quality.badge}（记入本曲有效档位）',
            );
          }
          return (playUrl: playUrl, quality: quality);
        }
        if (isLast) {
          if (vipError != null || transientError != null) {
            break;
          }
          return (playUrl: playUrl, quality: quality);
        }
      } catch (error, stackTrace) {
        if (error is VipRequiredException) {
          // VIP 可经领取/重试恢复，优先级高于普通超时与确定性无源；
          // 任一档位明确要求 VIP，都应让上层进入领取流程。
          vipError ??= error;
          vipErrorStack ??= stackTrace;
        } else if (transientError == null) {
          transientError = error;
          transientErrorStack = stackTrace;
        } else if (transientError is NoPlayableSourceException &&
            error is! NoPlayableSourceException) {
          // 高档位只是「该档不放行」，低档位却可能是可恢复的 VIP/超时：
          // 以后者为准，避免弱网或待领取 VIP 被误判成整首无源直接跳过。
          transientError = error;
          transientErrorStack = stackTrace;
        }
        if (isLast) {
          break;
        }
      }
    }
    final selectedError = vipError ?? transientError;
    if (selectedError != null) {
      Error.throwWithStackTrace(
        selectedError,
        vipError != null ? vipErrorStack! : transientErrorStack!,
      );
    }
    throw StateError('音质降级链为空');
  }

  /// 预取下一首的播放地址（音质策略 P2）。
  ///
  /// 只做地址解析，不下载音频、不改任何播放状态：解析结果放进
  /// [_warmCache]，下一次切到该曲时直接命中，省一次网络往返。
  /// 失败静默忽略——预取永远不能影响主播放流程。
  void _scheduleNextPrefetch(AudioQuality quality) {
    final next = _nextSongForPrefetch();
    if (next == null) return;
    if (next.source == SongSource.removed ||
        next.source == SongSource.local ||
        next.isCloudDrive) {
      return;
    }
    final key = _songCacheKey(next);
    if (key.isEmpty || !_prefetching.add(key)) return;
    final serial = _prefetchSerial;
    unawaited(_statsService.recordQualityOutcome(prefetchAttempts: 1));
    unawaited(() async {
      try {
        // 下一首本地已有下载/缓存时不需要预热地址。
        final local = downloadController?.localPathFor(next, quality);
        if (local != null) return;
        final url = await _api.songUrl(
          next,
          quality: quality,
          hashOnly: _isPersonalFmQueue,
        );
        // 切号后旧账号在途预取的响应带旧签名，不得写进新会话缓存。
        if (serial != _prefetchSerial) return;
        if (url.url.isEmpty) return;
        _warmCache.store(key, quality, url);
        debugPrint('[时音][prefetch] warm ${next.title} (${quality.badge})');
      } catch (error) {
        debugPrint('[时音][prefetch] skip ${next.title}: $error');
      } finally {
        _prefetching.remove(key);
      }
    }());
  }

  /// 取队列里的下一首（仅用于预取）。
  ///
  /// 只有列表循环能确定「下一首就是队列里的下一项」：随机播放由
  /// [ShuffleCycle] 抽取（抽取会推进状态，不能预取），单曲循环的下一首
  /// 是原地重播、私人 FM 要等当前批次播完再拉，都不适合预取。
  Song? _nextSongForPrefetch() {
    if (playbackMode != PlaybackMode.playlistLoop) return null;
    if (_isPersonalFmActive) return null;
    final list = queue;
    if (list.length < 2) return null;
    final index = currentIndex;
    if (index < 0) return null;
    final next = index < list.length - 1 ? list[index + 1] : list.first;
    if (_isSameSongIdentity(currentSong, next)) return null;
    return next;
  }

  /// VIP 过期时自动领取并重试播放。
  /// 转发调用方的队列/定位/高潮上下文，避免重试丢定位。
  /// 结果见 [VipRetryOutcome]：`resumed` 已重新起播、`noSource` 领了仍无地址
  /// （确定性不可播）、`failed` 领取本身没成功（按普通失败计数）。
  @override
  Future<VipRetryOutcome> _tryClaimVipAndRetry(
    Song song, {
    List<Song>? queue,
    Duration? initialPosition,
    bool preserveClimax = false,
    int? expectedIntent,
  }) async {
    try {
      final result = await vipClaim!.claimNow(null);
      final claimed =
          result.status == VipClaimStatus.success ||
          result.status == VipClaimStatus.alreadyClaimed;
      if (!claimed) return VipRetryOutcome.failed;
      debugPrint('[时音][player] VIP 已领取，重试播放: ${song.title}');
      final PlayUrl playUrl;
      try {
        // 与主播放路径共用解析：自适应降档、按曲记忆与智能音质降级都要
        // 生效，否则移动网络/蓝牙下选了无损时领取校验仍按无损请求。
        playUrl = (await _resolvePlayUrlWithQuality(song)).playUrl;
      } on VipRequiredException {
        // 刚领到（今天第一次）可能还没生效：交给连续失败阈值与重试兜住；
        // 今天早已领过、接口仍说需要 VIP，说明这个账号今天就是播不了这首
        // （领取档位不覆盖/需购买专辑），等价无音源。
        if (result.status == VipClaimStatus.alreadyClaimed) {
          debugPrint('[时音][player] 今日已领 VIP 仍被拒，按无音源处理: ${song.title}');
          return VipRetryOutcome.noSource;
        }
        rethrow;
      } on NoPlayableSourceException {
        // 领取成功后重试才得到「确定不可播」（如 status=3）：与空地址
        // 同一语义，按确定性无源返回，避免继续累计普通失败并武装断网恢复。
        debugPrint('[时音][player] VIP 已领取但仍无可播地址，按无音源处理: ${song.title}');
        return VipRetryOutcome.noSource;
      }
      if (playUrl.url.isEmpty) {
        // 领取成功（或今日已领）却仍然没有地址：这不是「等 VIP 恢复」能解决的，
        // 对播放器来说等价于无音源。旧实现统一返回 false → 落到连续失败阈值
        // → 同样卡住不跳（issue #25）。
        debugPrint('[时音][player] VIP 已领取但仍无地址，按无音源处理: ${song.title}');
        return VipRetryOutcome.noSource;
      }
      errorMessage = null;
      // 重新走完整播放流程（保留定位与高潮武装）；
      // isRetry 防止服务端反复在"下发 URL"与 VIP 异常之间抖动时形成无限领取/重试递归。
      unawaited(
        playSong(
          song,
          queue: queue,
          initialPosition: initialPosition,
          preserveClimax: preserveClimax,
          isRetry: true,
          // 领取成功后的重试是流程续跑，不是新的用户意图：等待领取期间
          // 若已断连/进入打断，这次重试不能把它们解除。
          userInitiated: false,
          // 入口代次继续生效：等待领取期间用户若已暂停/切歌，重试不得起播。
          expectedIntent: expectedIntent,
        ),
      );
      return VipRetryOutcome.resumed;
    } catch (e) {
      debugPrint('[时音][player] VIP 领取/重试失败: $e');
      return VipRetryOutcome.failed;
    }
  }

  /// 稳定播放 15s 后再后台缓存本次音频：快速切歌/跳过不会为每首歌都下载
  /// 一份缓存（移动端流量翻倍的主因）。定时器在 playSong 切歌与 dispose 时
  /// 取消；到点时若已切歌或已暂停则放弃缓存。
  @override
  void _schedulePlayCache(Song song, AudioQuality quality, String networkUrl) {
    _playCacheTimer?.cancel();
    _playCacheTimer = Timer(const Duration(seconds: 15), () {
      if (_disposed || currentSong?.hash != song.hash || !isPlaying) {
        return;
      }
      unawaited(
        downloadController?.cacheForPlayback(song, quality, networkUrl),
      );
    });
  }

  Future<void> setPlaybackSpeed(double speed) async {
    final clamped = speed.clamp(0.5, 3.0);
    if ((playbackSpeed - clamped).abs() < 0.001) {
      return;
    }
    playbackSpeed = clamped;
    await audioPlayer.setSpeed(clamped);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_playbackSpeedSettingKey, clamped);
    notifyListeners();
  }

  @override
  Future<void> togglePlay() => _togglePlay();

  @override
  Future<void> togglePlayWithOrigin(PlayOrigin origin) =>
      _togglePlay(origin: origin);

  Future<void> _togglePlay({PlayOrigin origin = PlayOrigin.userTap}) async {
    // 以 controller 的 isPlaying 为 UI 真相源：completed 后它已收敛为
    // false（见 playerStateStream 监听），而 just_audio.playing 在这种状态下
    // 可能仍是 true（PC 端适配层已在 EOF 回写真话，移动端原生实现仍会陈旧）。
    // 若继续读 audioPlayer.playing，曲终点「播放」会走进 pause 分支
    // （图标与行为相反）。
    if (isPlaying) {
      // 暂停（含系统媒体键/车机方控）：作废排队中的自动恢复与在途起播，
      // 并记录用户暂停归因（5 秒窗口内允许真实断连覆盖）。
      _handleExternalPause();
      await _enginePause(userInitiated: false);
      // 暂停瞬间落盘一次进度：用户经常暂停后直接退出，周期任务可能还没轮到。
      // 这里不 await —— prefs 写盘不该挡住 UI 的播放/暂停图标切换；退出路径
      // 另有 flushPlaybackState() 会 await 同一份进度。
      unawaited(_saveCurrentPosition());
      return;
    }
    // 音源仍在加载：本次点按的“播放”意图由在途 playSong 在加载完成后
    // 统一经 _requestPlayback 确认。这里直接发 play() 会让 just_audio
    // 立刻置 playing=true（processing=loading），界面假显示在播，2s 后还会
    // 被超时复核误判成已起播；等加载结果即可。
    if (audioPlayer.processingState == ProcessingState.loading) {
      return;
    }
    // 只有 App 内用户点击（userTap）能解除断连保护；系统媒体键/深链等
    // 外部来源只作废自动恢复，仍由 _requestPlayback 的 _guard 裁决。
    if (origin == PlayOrigin.userTap) {
      _handleManualPlay();
    } else {
      _cancelExternalResumeIntent();
    }
    final intentSerial = _playbackIntentSerial;
    _pendingPlaybackIntent = intentSerial;
    try {
      // 冷启动恢复播放状态后，音频引擎只恢复了队列/当前歌曲状态，
      // 尚未加载任何音频源（idle）。此时直接 play() 只是空转
      // （UI 显示播放中但不出声），必须走完整播放流程加载当前歌曲。
      if (audioPlayer.processingState == ProcessingState.idle) {
        final song = currentSong;
        if (song != null) {
          // 恢复进度优先于内存里的 position：冷启动后 position 可能已被
          // 引擎的空载回调抹成 0（见 [_shouldAdoptEnginePosition]），而
          // [_resumePosition] 是恢复时单独留存的真相。手机没有开机自播，
          // 用户就是靠这一条从上次听到的位置续上。
          final initPos =
              _pendingIdlePosition ??
              _resumePosition ??
              (position > Duration.zero ? position : null);
          _pendingIdlePosition = null;
          await _playSongWithOrigin(
            song,
            origin: origin,
            queue: queue,
            initialPosition: initPos,
            userInitiated: false,
          );
          return;
        }
      }
      if (audioPlayer.processingState == ProcessingState.completed) {
        final replaySong = currentSong;
        // just_audio.play() 首行 `if (playing) return`，而 completed 不会把
        // just_audio.playing 置回 false。必须先 pause 再 seek+play，否则
        // 进度回零了却永远不出声。
        // 这一轮是同一首歌的全新一遍：先清完成去重/曲末耗尽残留，否则本遍
        // 播完时 completed 会被上一轮的标记去重吞掉，队列不再前进。
        _playbackReport.beginPlaybackOccurrence();
        _resetCompletionLatchForReplay();
        await _enginePause(userInitiated: false);
        await _audioHandler.seek(Duration.zero);
        final confirm = await _requestPlayback(
          expectedIntent: intentSerial,
          origin: origin,
        );
        // 引擎状态回调只维护 CSCC 会话；云端历史在确认起播成功后显式上报。
        if (replaySong != null &&
            confirm != PlayConfirm.blocked &&
            confirm != PlayConfirm.timeoutSilent &&
            _isSameSongIdentity(currentSong, replaySong)) {
          unawaited(_playbackReport.onPlaybackStarted(replaySong));
        }
        return;
      }
      await _requestPlayback(expectedIntent: intentSerial, origin: origin);
    } finally {
      if (_pendingPlaybackIntent == intentSerial) _pendingPlaybackIntent = null;
    }
  }

  void previewSeek(Duration position) {
    _isScrubbing = true;
    _isSeeking = true;
    _setPositionBase(position, playing: false);
    _emitPosition();
  }

  @override
  Future<void> seek(Duration position) async {
    final serial = ++_seekSerial;
    final target = _clampPosition(position);
    _lastSmoothPosition = Duration.zero;
    // 用户手动 seek 后取消高潮武装，避免拖动进度条到高潮结束点后意外自动暂停。
    _climaxEndTime = null;
    _isScrubbing = false;
    _isSeeking = true;
    _setPositionBase(target, playing: isPlaying);
    _emitPosition();

    // 当底层音频引擎处于 idle 状态（如冷启动恢复歌曲但尚未起播）时，
    // 底层尚未加载音频源。此时暂存目标位置，等后续起播时作为 initialPosition 传入，杜绝弹回 0 秒。
    if (audioPlayer.processingState == ProcessingState.idle) {
      _pendingIdlePosition = target;
    }

    try {
      await _audioHandler.seek(target);
      if (serial != _seekSerial) {
        return;
      }
      _setPositionBase(target, playing: isPlaying);
      _emitPosition();
    } catch (_) {
      // 仅 idle 吞错：无音频源时靠 _pendingIdlePosition 兜底。
      // 非 idle 下的引擎错误（蓝牙断开/后端抖动）必须抛给调用方，
      // 否则 UI 已显示目标进度、引擎仍在旧位，声画脱节且无错误。
      if (audioPlayer.processingState != ProcessingState.idle) {
        rethrow;
      }
    } finally {
      if (serial == _seekSerial) {
        _isSeeking = false;
        _isScrubbing = false;
      }
    }
  }

  /// 跳转到指定位置并起播（常用于歌词点击、准星跳转等场景）。
  /// 兼容冷启动/未播放 (idle) 状态，确保直接从指定位置加载并播放，绝不弹回 0 秒。
  Future<void> seekToAndPlay(Duration position) async {
    final song = currentSong;
    if (song == null) return;
    final target = _clampPosition(position);

    if (audioPlayer.processingState == ProcessingState.idle) {
      _pendingIdlePosition = null;
      await playSong(song, queue: queue, initialPosition: target);
    } else {
      try {
        await seek(target);
      } catch (error) {
        // UI 调用方（歌词行点击等）丢弃本 Future：seek 在非 idle 引擎错误
        // （蓝牙断开/后端抖动）下会故意 rethrow（见 seek 注释），这里不接住
        // 就成了未捕获异步异常。与 queue.dart 的 _seekToStartSafe 同理。
        debugPrint('[时音][player] seekToAndPlay 失败: $error');
        return;
      }
      // 调用方（歌词点击等）常丢弃本 Future，起播失败必须就地接住，
      // 否则成为未取消认领的异步异常（与上方 seek 的处理同理）。
      try {
        await _ensurePlaying();
      } catch (error) {
        debugPrint('[时音][player] seekToAndPlay 起播失败: $error');
      }
    }
  }

  /// 在当前（已被 seek 到的）位置确保真的起播。
  ///
  /// 不能读 `audioPlayer.playing` 判「还在不在播」：曲目播完（completed）后
  /// just_audio 的 playing 不会被置回 false（只有 play()/pause()/stop() 会改它），
  /// 直接 `play()` 会被其首行的 `if (playing) return;` 短路——PC media_kit
  /// 适配层已在 EOF 时回写这段真话，移动端仍可能是陈旧的 true。
  /// 也不能复用 [togglePlay]：它会把 completed 理解成「从头再来」而 seek 回零，
  /// 覆盖调用方刚定位到的目标位置。这里只收敛播放标志，不动位置。
  Future<void> _ensurePlaying() async {
    if (isPlaying) return;
    // 调用方只有 [seekToAndPlay] / 高潮试听这类用户动作：先解除自动恢复与
    // 断连保护，再按当前企图代次起播（来电打断中会被状态机拒绝）。
    _handleManualPlay();
    final intentSerial = _playbackIntentSerial;
    final replaySong = currentSong;
    final isCompletedReplay =
        audioPlayer.processingState == ProcessingState.completed;
    if (isCompletedReplay) {
      _playbackReport.beginPlaybackOccurrence();
      _resetCompletionLatchForReplay();
    }
    await _enginePause(userInitiated: false);
    final confirm = await _requestPlayback(
      expectedIntent: intentSerial,
      origin: PlayOrigin.userTap,
    );
    if (isCompletedReplay &&
        replaySong != null &&
        confirm != PlayConfirm.blocked &&
        confirm != PlayConfirm.timeoutSilent &&
        _isSameSongIdentity(currentSong, replaySong)) {
      unawaited(_playbackReport.onPlaybackStarted(replaySong));
    }
  }

  /// 当前歌曲「原地重新起播」（曲末点播放 / 曲末点歌词定位）时清掉上一轮的
  /// 完成去重与失败残留。
  ///
  /// [_completedSongHash] 只在 [playSong] 里清；而 3.0.3 起 [togglePlay] 在
  /// completed 下会走 pause→seek(0)→play、[seekToAndPlay] 走 [_ensurePlaying]，
  /// 两条都不经 `playSong`。于是「同一首歌重播」会把去重标记留到下一轮：
  /// 这首歌唱完第二次时 completed 被 [_willHandleCompletion] 去重吞掉，
  /// 队列不再前进，而曲末兜底也会因同一条去重而拒绝接管——表现为
  /// 「停在当前这首不动、进度停在曲尾」（移动端回归）。用户手动起播是一次
  /// 全新尝试，同时清掉曲末跳过耗尽态与持久错误，否则会被上一轮预算拒绝。
  void _resetCompletionLatchForReplay() {
    _completedSongHash = null;
    _completionFallbackTimer?.cancel();
    _nearEndStallRecheck?.cancel();
    _tailSkipExhausted = false;
    errorMessage = null;
  }

  /// 本次「本曲完成」是否会真的被 [_handleCompleted] 处理（去重判定的唯一出处）。
  ///
  /// - 同曲已处理过（[_completedSongHash]）：重复事件，丢弃；
  /// - 同曲的完成流程仍在途（弱网解析下一首可能挂起数秒）：丢弃。
  ///
  /// 曲末跳过预算要先问这里再扣额度，否则可能在「不会推进」的事件上白扣一次。
  bool _willHandleCompletion(Song song) {
    if (_completedSongHash == song.hash) return false;
    if (_isHandlingCompletion && _handlingCompletedHash == song.hash) {
      return false;
    }
    return true;
  }

  Future<void> _handleCompleted() async {
    final song = currentSong;
    if (song == null) {
      _nextLog('完成处理放弃: currentSong=null');
      return;
    }
    if (!_willHandleCompletion(song)) {
      _nextLog(
        '完成处理放弃(去重): ${song.title} completedHash=$_completedSongHash '
        'handling=$_isHandlingCompletion handlingHash=$_handlingCompletedHash',
      );
      return;
    }
    if (_isHandlingCompletion) {
      // 不同歌说明用户已切走且新歌又播完，放行新歌，旧流程自弃
      debugPrint('[时音][player] 上一首完成处理中，新歌又完成，直接处理新歌');
    }
    _isHandlingCompletion = true;
    _handlingCompletedHash = song.hash;
    _completionFallbackTimer?.cancel();
    _nearEndStallRecheck?.cancel();
    _completedSongHash = song.hash;
    _nextLog(
      '完成处理开始: ${song.title} mode=${playbackMode.name} '
      'index=$currentIndex queueLen=${queue.length} '
      'sleepFinish=$_sleepFinishCurrentSong | ${_nextSnapshot()}',
    );

    try {
      // 曲末推进同样登记企图：单曲循环重播要经过延时/定位，期间用户若
      // 暂停或断开蓝牙，这次重播必须失效（否则「挂断后自己开始播」会在
      // 曲末再演一遍）。
      final intentSerial = _playbackIntentSerial;
      if (_sleepFinishCurrentSong) {
        _sleepFinishCurrentSong = false;
        _sleepFinishCurrentSongOption = false;
        sleepTimerRemaining = null;
        notifyListeners();
        unawaited(_enginePause(userInitiated: false));
        _nextLog('完成处理分支: 睡眠定时"播完这首再停" → 暂停，不切歌');
        return;
      }

      // 私人 FM：队列播到末尾时续拉下一批（不循环、不进单曲循环）。
      if (_isPersonalFmActive && _isAtQueueEnd) {
        _nextLog('完成处理分支: 私人 FM 队列末尾 → 续拉下一批');
        await _loadNextPersonalFmBatch(isOverplay: true);
        return;
      }

      if (!_isPersonalFmActive && playbackMode == PlaybackMode.singleLoop) {
        // 重启完成后再清去重 hash：重启在途中重复 completed 事件仍去重，
        // 避免 self-loop 打转；下一轮正常播完可再次触发。
        // completed 后 just_audio.playing 仍为 true，play() 会被
        // `if (playing) return` 短路——必须先 pause 归零再起播。
        _nextLog('完成处理分支: 单曲循环 → 重播本曲');
        _playbackReport.beginPlaybackOccurrence();
        await _enginePause(userInitiated: false);
        await seek(Duration.zero);
        if (currentSong?.hash != song.hash) return;
        // 同样有界等待：无界 await 会让完成锁一直留到曲末，下一轮重播的
        // completed 被 _willHandleCompletion 去重吞掉（单曲循环只循环一次）。
        final confirm = await _requestPlayback(expectedIntent: intentSerial);
        // 引擎状态回调只维护 CSCC 会话；云端历史在确认起播成功后显式上报。
        if (confirm != PlayConfirm.blocked &&
            confirm != PlayConfirm.timeoutSilent &&
            _isSameSongIdentity(currentSong, song)) {
          unawaited(_playbackReport.onPlaybackStarted(song));
        }
        _completedSongHash = null;
        return;
      }

      final nextSong = _nextSong();
      if (nextSong == null) {
        _nextLog('完成处理分支: 无下一首 → 回零停住');
        await seek(Duration.zero);
        return;
      }
      _nextLog(
        '完成处理分支: 自动切下一首 → ${nextSong.title} '
        '(hash=${nextSong.hash} isSameSong=${nextSong.hash == song.hash})',
      );
      // 自动切下一首不是用户意图：用户已暂停/断连时它照样要出声（曲末推进
      // 本身是「继续播」的语义），但不得解除断连保护，故传 false。
      await playSong(nextSong, queue: queue, userInitiated: false);
    } catch (error) {
      // playSong 内部不抛；这里只可能是 seek/play 引擎异常，记日志
      // 落错误态，避免 unawaited 调用方的未处理异常
      debugPrint('[时音][player] 完成处理失败: $error');
      _nextLog('完成处理异常: ${song.title} → $error');
      if (currentSong?.hash == song.hash) {
        errorMessage = error.toString();
        notifyListeners();
      }
    } finally {
      // 只复位自己绑定的锁：并发的新歌流程不受旧 finally 影响
      if (_handlingCompletedHash == song.hash) {
        _isHandlingCompletion = false;
        _handlingCompletedHash = null;
      }
      // 注意级别由 AppLogService 按关键词推断：正常结束不能再出现 "error"
      // 字样，否则每次自然播完都会被记成 ERROR（errorMessage=- 也一样）。
      final failure = errorMessage;
      _nextLog(
        '完成处理结束: ${song.title} → now=${currentSong?.title ?? '-'} '
        '${failure == null ? 'result=ok' : 'errorMessage=$failure'}',
      );
    }
  }

  void _maybeCompleteFromPosition(Duration value) {
    // 诊断：每首歌只记一次「接近曲尾」判定，含被哪道守卫挡住 —— 实机排查
    // "播完不跳"时，这一行直接说明兜底 timer 到底有没有机会建立。
    // remaining 只取"合理范围"：切歌瞬间上一首的迟到位置事件（远大于新歌
    // duration）会算出 -45s 这类值，记下来只是噪声；而引擎时长略短于元数据
    // 的合法小负值（几十~几百 ms）仍要保留。
    if (duration > Duration.zero) {
      final remaining = duration - value;
      final songHash = currentSong?.hash;
      if (remaining.inMilliseconds <= 750 &&
          remaining.inMilliseconds >= -3000 &&
          songHash != null &&
          _endOfSongLoggedForHash != songHash) {
        _endOfSongLoggedForHash = songHash;
        final blocker = _isSeeking
            ? 'seeking'
            : _isScrubbing
            ? 'scrubbing'
            : !isPlaying
            ? 'ctrlPlaying=false'
            : audioPlayer.processingState == ProcessingState.completed
            ? 'alreadyCompleted'
            : (_completionFallbackTimer?.isActive == true
                  ? 'timerActive'
                  : 'none(将建立兜底 timer)');
        _nextLog(
          '接近曲尾: remaining=${remaining.inMilliseconds}ms '
          'blockedBy=$blocker | ${_nextSnapshot()}',
        );
      }
    }
    if (_isSeeking || _isScrubbing || !isPlaying || duration <= Duration.zero) {
      return;
    }
    if (audioPlayer.processingState == ProcessingState.completed) {
      return;
    }

    final remaining = duration - value;
    if (remaining.inMilliseconds <= 750 &&
        (_completionFallbackTimer?.isActive != true)) {
      final delay =
          (remaining > Duration.zero ? remaining : Duration.zero) +
          const Duration(milliseconds: 180);
      // 建 timer 时绑定歌曲：触发时已切歌则丢弃，避免旧 timer 推新歌连跳
      final songHash = currentSong?.hash;
      // watchdog 基准：以此判定引擎位置是否自此刻起原地冻结（见 _checkTailStall）。
      _fallbackTimerBuiltAtPosition = value;
      _nearEndStallChecks = 0;
      _nextLog(
        '建立曲末兜底 timer: delay=${delay.inMilliseconds}ms '
        'remaining=${remaining.inMilliseconds}ms song=${currentSong?.title}',
      );
      _completionFallbackTimer = Timer(delay, () {
        if (_disposed || _isSeeking || _isScrubbing) {
          _nextLog(
            '曲末兜底 timer 放弃: disposed=$_disposed seeking=$_isSeeking '
            'scrubbing=$_isScrubbing',
          );
          return;
        }
        if (currentSong?.hash != songHash) {
          _nextLog(
            '曲末兜底 timer 放弃(已切歌): timerSong=$songHash '
            'now=${currentSong?.hash}',
          );
          return;
        }
        // 存活判据不能只看 isPlaying：3.0.3 起曲末 isPlaying 已在 completed
        // 收敛为 false（见 playerStateStream 监听），而本兜底恰恰是为
        // 「引擎已到曲尾、主推进却被守卫吞掉」准备的——例如同曲音质重载
        // 在途（_reloadCurrentSongForQuality 不取消本 timer）会把 completed
        // 分支的 `!_isChangingSource` 整条挡掉。此时若要求 isPlaying 为真，
        // 兜底会在需要它的那一刻失效，队列永久停在曲尾（移动端 3.0.3 回归）。
        // 因此：引擎已宣告 completed 时无条件补推；其余情况仍要求确实在播，
        // 避免用户停在曲尾（暂停）被误判为播完而自动切歌。
        final engineCompleted =
            audioPlayer.processingState == ProcessingState.completed;
        if (!engineCompleted && !isPlaying) {
          _nextLog(
            '曲末兜底 timer 放弃(未在播且引擎未宣告 completed): '
            'ctrlPlaying=$isPlaying | ${_nextSnapshot()}',
          );
          return;
        }
        final currentPosition = audioPlayer.position;
        final nearEnd =
            duration > Duration.zero &&
            duration - currentPosition <= const Duration(milliseconds: 220);
        if (engineCompleted || nearEnd) {
          _nextLog(
            '曲末兜底 timer → 补推完成处理: engineCompleted=$engineCompleted '
            'nearEnd=$nearEnd | ${_nextSnapshot()}',
          );
          unawaited(_handleCompleted());
        } else {
          _nextLog(
            '曲末兜底 timer 未到曲尾: engineCompleted=false '
            'enginePos=${currentPosition.inMilliseconds}ms '
            'dur=${duration.inMilliseconds}ms',
          );
          _checkTailStall(songHash);
        }
      });
    }
  }

  /// 曲末兜底 timer 到点、引擎既未 completed 也不在 220ms 判距内时的
  /// 停滞复检（watchdog）。
  ///
  /// 覆盖的实机形态：CDN 尾部断供（代理上游卡死）时引擎位置冻结在曲尾前
  /// 1~2 秒、playerState 停在 ready/buffering——completed 永远不来，位置
  /// 不再前进也不会再触发新的兜底窗口（remaining > 750ms），队列永久停在
  /// 曲尾、重启才能恢复。这里在「控制器仍在播、位置自兜底 timer 建立起
  /// 纹丝不动」时按 [_kTailStallRecheckInterval] 复检，连续
  /// [_kTailStallMaxChecks] 次仍停滞即强制按播完推进；位置恢复前进或用户
  /// 暂停则立即放弃判定（与主 timer 相同的「暂停不误判为播完」约束）。
  void _checkTailStall(String? songHash) {
    final builtAt = _fallbackTimerBuiltAtPosition;
    final stalled =
        builtAt != null &&
        PlayerPlaybackLogic.isTailStalled(
          ctrlPlaying: isPlaying,
          builtAt: builtAt,
          now: audioPlayer.position,
        );
    if (!stalled) {
      _nearEndStallChecks = 0;
      _nextLog(
        '曲末停滞 watchdog 放弃(位置已前进或已暂停): ctrlPlaying=$isPlaying '
        'builtAt=${builtAt?.inMilliseconds}ms '
        'now=${audioPlayer.position.inMilliseconds}ms | ${_nextSnapshot()}',
      );
      return;
    }
    if (_nearEndStallChecks >= _kTailStallMaxChecks) {
      _nearEndStallChecks = 0;
      final song = currentSong;
      if (song == null || song.hash != songHash) return;
      // 本次强制推进若会被 _handleCompleted 去重掉（同曲已完成过/正在处理），
      // 它不会推进任何东西：先判掉，别白扣预算（与曲末错误路径同理）。
      if (!_willHandleCompletion(song)) {
        _nextLog(
          '曲末停滞 watchdog 强制推进，但完成会被去重吞掉 → 不推进: ${song.title} '
          'completedHash=$_completedSongHash handling=$_isHandlingCompletion '
          'handlingHash=$_handlingCompletedHash',
        );
        return;
      }
      // 计入曲末跳过预算：系统性坏尾（CDN 尾部断供）下每首都会停滞，
      // 不扣预算的话长队列会被无提示地静默抽干、单曲循环会无限重播
      // （与曲末解码错误路径共用同一预算，见 _tryConsumeNearEndSkipBudget）。
      if (!_tryConsumeNearEndSkipBudget(song)) {
        // 预算耗尽：停住并给持久提示（Toast 瞬态，errorMessage 持久）。
        // 不 seek(0)：留在冻结处可 fail-fast，用户点播只需验证尾部，
        // 不必重听整首；若用户手动播完触发自然 completed，预算会正常重置。
        unawaited(_enginePause(userInitiated: false));
        isPlaying = false;
        errorMessage = '连续多次在曲末播放失败，已停止自动切歌';
        _tailSkipExhausted = true;
        _setPositionBase(audioPlayer.position, playing: false);
        _lastSmoothPosition = audioPlayer.position;
        _emitPosition();
        notifyListeners();
        return;
      }
      _nextLog(
        '曲末停滞 watchdog → 强制按播完推进: '
        'pos=${audioPlayer.position.inMilliseconds}ms '
        'dur=${duration.inMilliseconds}ms | ${_nextSnapshot()}',
      );
      unawaited(_handleCompleted());
      return;
    }
    _nearEndStallChecks++;
    _nextLog(
      '曲末停滞 watchdog 复检($_nearEndStallChecks/$_kTailStallMaxChecks): '
      'pos=${audioPlayer.position.inMilliseconds}ms | ${_nextSnapshot()}',
    );
    _nearEndStallRecheck?.cancel();
    _nearEndStallRecheck = Timer(_kTailStallRecheckInterval, () {
      if (_disposed || _isSeeking || _isScrubbing) return;
      if (currentSong?.hash != songHash) return;
      // 复检窗口里引擎自行走到 completed（或兜底已推进）：一切交给既有
      // 完成链，watchdog 不再介入。
      if (audioPlayer.processingState == ProcessingState.completed) return;
      _checkTailStall(songHash);
    });
  }

  /// 试听当前歌曲的高潮片段：定位到高潮开始并播放，到高潮结束自动暂停。
  /// 返回是否成功（无高潮片段或失败时返回 false）。
  Future<bool> playClimaxPreview() async {
    final song = currentSong;
    if (song == null) return false;
    try {
      final climax = await _api.songClimax(song.hash);
      if (climax == null) return false;
      // 等待网络期间可能已切歌，避免把旧歌的高潮定位到新歌上。
      if (currentSong?.hash != song.hash) return false;
      this.climax = climax;
      if (audioPlayer.processingState == ProcessingState.idle) {
        await playSong(
          song,
          queue: queue,
          initialPosition: climax.startTime,
          preserveClimax: true,
        );
      } else {
        await seek(climax.startTime);
        // 与 seekToAndPlay 同理：不能读 audioPlayer.playing 判在不在播，
        // 也不能走 togglePlay（completed 下它会 seek 回零，冲掉高潮起点）。
        await _ensurePlaying();
      }
      if (currentSong?.hash != song.hash) return false;
      _climaxEndTime = climax.endTime;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 高潮试听播放到结束时间时自动暂停。
  void _maybeStopClimaxPreview(Duration value) {
    final end = _climaxEndTime;
    if (end == null || value < end) return;
    _climaxEndTime = null;
    // 以 isPlaying 为准：读 audioPlayer.playing 时，completed/暂停 后的陈旧
    // true 会让 togglePlay 走进起播分支，把已经停下的播放又拉起来。
    if (isPlaying) {
      unawaited(togglePlay());
    }
  }

  /// 异步获取当前歌曲高潮时间，用于进度条标记（失败静默）。
  @override
  Future<void> _loadClimax(Song song) async {
    // 已下线的外部歌曲（ne_ 假 hash）打酷狗 /song/climax 只会拿到无效
    // 数据；歌词链路早有同款 ne_ 前缀保护，这里对齐（包括恢复播放路径）。
    if (song.source == SongSource.removed) {
      if (currentSong?.hash == song.hash) {
        climax = null;
      }
      return;
    }
    try {
      final result = await _api.songClimax(song.hash);
      if (currentSong?.hash != song.hash) return;
      climax = result;
      notifyListeners();
    } catch (_) {
      if (currentSong?.hash == song.hash) {
        climax = null;
      }
    }
  }

  /// 尝试播放已恢复的当前歌曲。
  ///
  /// 播放失败时按播放模式处理：
  /// - [PlaybackMode.singleLoop]：不切歌，保留错误信息
  /// - [PlaybackMode.playlistLoop] / [PlaybackMode.shuffle]：自动切下一首重试
  ///
  /// 返回 true 表示成功开始播放（或用户在恢复期间手动接管了播放）。
  /// [userInitiated]：首页「开机自启播放」等流程调用时传 false，
  /// 否则启动自播会被当成用户意图、解除断连保护（上游 3.3.0 `c7ba1e6`：
  /// 蓝牙没连上时开机自播会把声音放到手机扬声器）。
  Future<bool> resumePlayback({bool userInitiated = true}) async {
    if (currentSong == null || queue.isEmpty) return false;

    final maxAttempts = queue.length;
    var songToPlay = currentSong!;
    // 恢复出来的进度只作用于第一首；失败换下一首时它是另一首歌的位置，
    // 带上只会把新歌拉到几分钟处。取值后立刻清空，避免二次生效。
    final resumePosition = _resumePosition;
    _resumePosition = null;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      errorMessage = null;
      await playSong(
        songToPlay,
        queue: queue,
        initialPosition: attempt == 0 ? resumePosition : null,
        // 只有第一次是「恢复」，后续是失败后换下一首，一律不再当用户意图。
        userInitiated: userInitiated && attempt == 0,
      );
      // 恢复链可能耗时数秒（地址解析+重试），期间用户可能已手动点了别的歌：
      // currentSong 已换人时立即收手，绝不再用 _nextSong() 抢占用户的选择。
      if (currentSong?.hash != songToPlay.hash) return true;
      if (errorMessage == null) return true;

      if (playbackMode == PlaybackMode.singleLoop) {
        return false;
      }

      final nextSong = _nextSong();
      if (nextSong == null) return false;
      songToPlay = nextSong;
    }

    return false;
  }
}
