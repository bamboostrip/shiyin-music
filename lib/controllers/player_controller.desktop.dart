// player_controller.desktop.dart —— PlayerController 的职责分片：桌面歌词与系统集成（悬浮窗歌词/卡拉OK进度/AudioSession 打断策略/设备接入自动播放）。成员声明与字段见 player_controller.dart。
part of 'player_controller.dart';

mixin _PlayerDesktop on _PlayerControllerBase {
  /// 系统音频打断与设备断连策略（**本 fork 独占**，just_audio 的
  /// `handleInterruptions` 已关闭，见 `MusicAudioHandler.audioPlayer`）。
  ///
  /// 移植上游 3.3.0 `56d0c9f` + `9426621` + `c7ba1e6`，按本 fork 的架构改了三处：
  ///
  /// - **不做手动 duck 音量**。上游在这里用 `_volumeBeforeDuck/_duckedVolume`
  ///   把引擎音量对半压，但本 fork 的引擎音量由 [LoudnessService] 独占
  ///   （正向增益走 Android LoudnessEnhancer，衰减走 `setVolume` + 渐变 ramp），
  ///   任何一处裸 `setVolume` 都会被下一次 `applyGain` 覆盖，还会和用户音量
  ///   互相打。duck（导航播报/通知提示音）保持现状：不暂停也不改音量。
  /// - **起播收口是 [_requestPlayback]**（带平台确认超时），不是上游的
  ///   `_startPlayback`，所以企图代次与 [_guard] 裁决都加在那里。
  /// - **自动恢复统一走 [_scheduleAutomaticResume]**：定时器代次
  ///   （[_autoResumeSerial]）负责让排队中的旧回调失效，并新增 `enabled`
  ///   到点复查用户设置。
  /// - **路由事件唯一消费入口是 [_handleRouteChange]**：becomingNoisy 快通道
  ///   与设备增删兜底通道由 [AudioRouteMonitor] 汇成 abandoned/ready/snapshot。
  Future<void> _setupAudioSessionListeners() async {
    _routeChangeSub = _routeMonitor.changes.listen(_handleRouteChange);
    try {
      final session = await _audioSessionProvider();
      await session.configure(_audioSessionConfiguration);
      _interruptionSub = session.interruptionEventStream.listen(
        _handleInterruptionEvent,
      );
      // 会话配置完成后立刻接入 becomingNoisy 快通道，不等待设备枚举；
      // 枚举失败/不支持的平台保持 unknown 路由，闸门不做路由拦截。
      _routeMonitor.listenForDisconnect(session);
      unawaited(_routeMonitor.start());
    } catch (_) {
      // AudioSession not available on this platform
    }
  }

  /// 系统音频打断事件（来电、语音助手、其他 App 抢焦点）。
  ///
  /// 公开给测试直接驱动：`AudioSession` 是私有构造的单例，单测无法伪造，
  /// 而这里的决策逻辑（要不要暂停、要不要恢复）才是容易错的部分。
  @visibleForTesting
  void handleInterruptionEvent(AudioInterruptionEvent event) =>
      _handleInterruptionEvent(event);

  void _handleInterruptionEvent(AudioInterruptionEvent event) {
    if (event.begin) {
      // 打断开始只取消排队恢复与推进自动恢复代次，**不推进企图代次**：
      // 在途的切音质重载会走完加载，但起播会被 focus 闸门拦下并照常落盘进度。
      _autoResumeTimer?.cancel();
      _autoResumeSerial++;
      final wasPlaying =
          audioPlayer.playing ||
          _pendingPlaybackIntent == _playbackIntentSerial;
      final route = _currentRouteSnapshot();
      if (event.type == AudioInterruptionType.duck) {
        // 见类注释：音量归 LoudnessService，duck 不暂停也不改音量。
        if (audioInterruptionEnabled) {
          _guard.recordInterruptionBegin(
            InterruptionPhase.ducked,
            wasPlaying: wasPlaying,
            currentRoute: route,
          );
        }
        return;
      }
      if (audioInterruptionEnabled) {
        // pause → transient（来电等临时焦点丢失）；unknown → permanent。
        _guard.recordInterruptionBegin(
          event.type == AudioInterruptionType.pause
              ? InterruptionPhase.transient
              : InterruptionPhase.permanent,
          wasPlaying: wasPlaying,
          currentRoute: route,
        );
        // 关闭了 just_audio 的自动打断，暂停必须由我们自己发；
        // userInitiated=false：这是流程动作，不能当成用户放弃播放。
        unawaited(_enginePause(userInitiated: false));
      } else if (wasPlaying) {
        // 「阻止打断」模式：主动对抗系统的暂停。
        _scheduleAutomaticResume(
          const Duration(milliseconds: 300),
          enabled: () => !audioInterruptionEnabled,
          allowDuringInterruption: true,
        );
      }
      return;
    }

    final wasPlayingAtBegin = _guard.resumeAfterInterruption;
    _guard.recordInterruptionEnd(
      permanentLossResolved: event.type == AudioInterruptionType.unknown,
    );
    if (event.type != AudioInterruptionType.duck &&
        audioInterruptionEnabled &&
        (!autoResumeAfterInterruption ||
            event.type != AudioInterruptionType.pause)) {
      // 本轮不恢复：连在途的起播请求一起作废。它可能正卡在地址解析里，
      // 不作废就会在几百毫秒后自己出声（「挂断后自己开始播」的另一半）。
      _cancelAutomaticResume();
    }
    if (event.type == AudioInterruptionType.pause &&
        wasPlayingAtBegin &&
        (autoResumeAfterInterruption || (!audioInterruptionEnabled)) &&
        currentSong != null) {
      _scheduleAutomaticResume(
        const Duration(milliseconds: 500),
        enabled: () => autoResumeAfterInterruption || !audioInterruptionEnabled,
      );
    }
  }

  /// 路由事件唯一消费入口（[AudioRouteMonitor.changes] 订阅）。
  @visibleForTesting
  void handleRouteChange(AudioRouteChange change) =>
      _handleRouteChange(change);

  void _handleRouteChange(AudioRouteChange change) {
    switch (change.reason) {
      case AudioRouteChangeReason.abandoned:
        _handleRouteAbandoned(change.snapshot);
      case AudioRouteChangeReason.ready:
        _handleRouteReady(change.snapshot);
      case AudioRouteChangeReason.snapshot:
        // 普通快照刷新无需动作：decide 每次起播实时读取当前路由。
        break;
    }
  }

  /// 外部媒体输出丢失（becomingNoisy 快通道 / 设备移除兜底共用，幂等）。
  void _handleRouteAbandoned(AudioRouteSnapshot snapshot) {
    debugPrint('[时音][gate] route abandoned -> ${snapshot.short}');
    final wasPlaying =
        audioPlayer.playing ||
        _pendingPlaybackIntent == _playbackIntentSerial;
    _cancelAutomaticResume();
    // 无论「断开停止播放」是否开启，都必须立刻暂停（防外放是底线）。
    unawaited(_enginePause(userInitiated: false));
    if (autoPauseOnDeviceDisconnect) {
      // 断开即暂停并记录断连挂起：只在路由回连或用户显式播放后解除，
      // 绝不从扬声器自动续播（I1/B2/B6）。
      _guard.recordPause(PauseCause.disconnect, snapshot);
      // 真实用户暂停（> 5 秒）不被断连覆盖时，不要落盘断连标记：
      // 否则重启后的自启闸门会把用户的主动暂停误判成断连挂起。
      if (_guard.lastPause == PauseCause.disconnect) {
        _persistDisconnectPause(true);
      }
      return;
    }
    // 上游 B7：用户显式关闭「断开停止播放」后，仍暂停但按打断语义
    // 归因，允许按 autoResumeAfterInterruption 自行恢复（而非建立断连挂起
    // 把自动恢复永远 defer 在扬声器上）。
    if (wasPlaying) {
      _guard.recordPause(PauseCause.interruption, snapshot);
      if (autoResumeAfterInterruption && currentSong != null) {
        _scheduleAutomaticResume(
          const Duration(milliseconds: 500),
          enabled: () => !autoPauseOnDeviceDisconnect && autoResumeAfterInterruption,
        );
      }
    }
  }

  /// 外部输出确认可用（重连/插入，经防抖确认）。
  void _handleRouteReady(AudioRouteSnapshot snapshot) {
    debugPrint('[时音][gate] route ready -> ${snapshot.short}');
    final disconnectResolved = _guard.recordRouteReady(snapshot);
    // 断连恢复与新设备自动播放是两个独立开关，到点后仍复查一次。
    bool enabled() =>
        (disconnectResolved && autoResumeAfterInterruption) ||
        (autoPlayOnDeviceConnected &&
            _guard.focus == InterruptionPhase.none);
    if (enabled() && currentSong != null && !audioPlayer.playing) {
      _scheduleAutomaticResume(
        const Duration(milliseconds: 300),
        enabled: enabled,
      );
    }
  }

  /// 根据打断设置生成 AudioSessionConfiguration。
  ///
  /// 阻止打断时使用 [AndroidAudioFocusGainType.gain] 并禁用 androidWillPauseWhenDucked，
  /// 向系统声明不希望被其他 App 打断。同时配合 interruptionEventStream 中的
  /// 主动恢复播放作为双保险。
  AudioSessionConfiguration get _audioSessionConfiguration {
    if (audioInterruptionEnabled) {
      return const AudioSessionConfiguration.music();
    }
    // 阻止打断模式：声明需要独占音频焦点，不因降音暂停
    return const AudioSessionConfiguration(
      androidAudioAttributes: AndroidAudioAttributes(
        contentType: AndroidAudioContentType.music,
        usage: AndroidAudioUsage.media,
      ),
      androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
      // 不因其他 App 降音而暂停
      androidWillPauseWhenDucked: false,
    );
  }

  Future<void> setAudioInterruptionEnabled(bool enabled) async {
    if (audioInterruptionEnabled == enabled) return;
    audioInterruptionEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_audioInterruptionEnabledSettingKey, enabled);
    // 设置变更后立即重新配置 AudioSession，使新策略生效
    unawaited(_reconfigureAudioSession());
    notifyListeners();
  }

  /// 重新配置 AudioSession 以应用最新的打断策略。
  Future<void> _reconfigureAudioSession() async {
    try {
      final session = await _audioSessionProvider();
      await session.configure(_audioSessionConfiguration);
    } catch (_) {
      // AudioSession not available on this platform
    }
  }

  Future<void> setAutoResumeAfterInterruption(bool enabled) async {
    if (autoResumeAfterInterruption == enabled) return;
    autoResumeAfterInterruption = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoResumeAfterInterruptionSettingKey, enabled);
    notifyListeners();
  }

  /// 开关「蓝牙断开停止播放」（默认开，上游 3.3.0 `56d0c9f`）。
  ///
  /// 关闭后回到旧行为：断开时仍会暂停（防外放是底线），但允许按
  /// [autoResumeAfterInterruption] 自行恢复。
  Future<void> setAutoPauseOnDeviceDisconnect(bool enabled) async {
    if (autoPauseOnDeviceDisconnect == enabled) return;
    autoPauseOnDeviceDisconnect = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoPauseOnDeviceDisconnectSettingKey, enabled);
    notifyListeners();
  }

  Future<void> setDesktopLyricsEnabled(bool enabled) async {
    if (desktopLyricsEnabled == enabled) return;
    desktopLyricsEnabled = enabled;
    // 显式开启/关闭都结束“临时隐藏”，避免开关打开了却仍因旧标记不显示。
    _desktopLyricsUserDismissed = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_desktopLyricsEnabledSettingKey, enabled);
    notifyListeners();

    if (enabled) {
      final hasPermission = await _desktopLyrics.checkPermission();
      if (!hasPermission) {
        debugPrint('[时音][桌面歌词] 开启失败：checkPermission=false');
        desktopLyricsEnabled = false;
        await prefs.setBool(_desktopLyricsEnabledSettingKey, false);
        notifyListeners();
        await _desktopLyrics.requestPermission();
        return;
      }
      final song = currentSong;
      if (song != null) {
        await _syncDesktopLyricsVisibility();
      }
    } else {
      await _desktopLyrics.hide();
    }
  }

  /// 通知卡片「桌面歌词」按钮的开关入口：与设置页开关同一状态源。区别在
  /// 无悬浮窗权限时的处理——不跳系统设置页（媒体卡片回调属于后台
  /// startActivity，会被后台启动限制拦截，用户也正盯着通知栏），改弹
  /// 原生 Toast 引导用户先在应用内开启一次；授权后此按钮即可长期使用。
  Future<void> toggleDesktopLyricsFromNotification() async {
    debugPrint('[SYNOTIF] 通知卡片词按钮触发：当前 desktopLyricsEnabled='
        '$desktopLyricsEnabled dismissed=$_desktopLyricsUserDismissed');
    // 临时隐藏期间点「词」按钮 = 恢复显示，而不是把功能真关掉。
    if (_desktopLyricsUserDismissed) {
      _desktopLyricsUserDismissed = false;
      await _syncDesktopLyricsVisibility();
      return;
    }
    if (desktopLyricsEnabled) {
      await setDesktopLyricsEnabled(false);
      return;
    }
    final granted = await _desktopLyrics.checkPermission();
    debugPrint('[SYNOTIF] 悬浮窗权限检查结果: $granted');
    if (!granted) {
      await _desktopLyrics.showToast('开启桌面歌词需要悬浮窗权限，请先在应用内开启一次桌面歌词');
      return;
    }
    await setDesktopLyricsEnabled(true);
  }

  bool get _shouldShowDesktopLyrics {
    if (!desktopLyricsEnabled || currentSong == null) return false;
    // 设置页预览优先：预览时无论暂停还是前台遮挡都必须可见，
    // 否则用户调外观时看不到效果。
    if (_desktopLyricsPreviewVisible) return true;
    // 暂停自动隐藏（issue #45，可选）：缓冲/加载不算暂停，避免起播或
    // 卡顿时把歌词闪隐；继续播放由播放态监听自动恢复。
    if (desktopLyricsSettings.hideOnPause && !isPlaying && !isBuffering) {
      return false;
    }
    // 桌面端（Windows 等）：开启即显示，与前台/后台无关（PC 软件逻辑）。
    // AppLifecycleState 在桌面基本恒为 resumed，沿用移动端的
    // “后台才悬浮”判断会导致前台点开启毫无反应（图4问题）。
    if (isDesktopFormFactor) return true;
    // 移动端：本次会话里点过悬浮窗关闭 → 保持隐藏，直到回前台/重新开启。
    if (_desktopLyricsUserDismissed) return false;
    return !_isAppForeground;
  }

  /// 可见性同步的在途/排队标记：同步过程中又有新请求（快速「暂停→继续」）
  /// 时不能直接丢弃，记 pending 让当前这一轮结束后按最新状态重算。
  bool _desktopVisibilitySyncInFlight = false;
  bool _desktopVisibilitySyncPending = false;

  /// 主窗侧记录的悬浮窗目标可见态（show/hide 的目标，而非平台查询）。
  /// 暂停隐藏用它判断目标是否已达成，避免每个播放态事件都重复同步；
  /// 在途操作先乐观置位，pending 循环才能把「show 途中又暂停」收敛成隐藏。
  bool _desktopLyricsShown = false;

  @override
  Future<void> _syncDesktopLyricsVisibility() async {
    if (_desktopVisibilitySyncInFlight) {
      _desktopVisibilitySyncPending = true;
      return;
    }
    _desktopVisibilitySyncInFlight = true;
    try {
      do {
        _desktopVisibilitySyncPending = false;
        await _syncDesktopLyricsVisibilityInner();
      } while (_desktopVisibilitySyncPending);
    } finally {
      _desktopVisibilitySyncInFlight = false;
    }
  }

  Future<void> _syncDesktopLyricsVisibilityInner() async {
    if (!_shouldShowDesktopLyrics) {
      _desktopLyricsShown = false;
      // transient=true 仅当“本会展示、只因 App 在前台而隐藏”：原生保留
      // 自愈标记与缓存歌词，回桌面可即时重建；关开关/无歌/用户点过关闭
      // 是显式隐藏，原生清除标记与缓存，不复活。
      await _desktopLyrics.hide(
        transient: desktopLyricsEnabled &&
            currentSong != null &&
            !_desktopLyricsUserDismissed,
      );
      return;
    }

    final song = currentSong;
    if (song == null) return;
    // 建窗前先把当前句写进主窗侧缓存：show 请求随内容一起下发，窗口一建出来
    // 就有字（伴奏期没有换句推送，空窗会一直挂到下一句）。
    _syncDesktopLyrics();
    // 乐观置位：show 在途期间若用户又暂停，_syncDesktopPlayState 会因
    // 目标（隐藏）≠ 本标记（显示）而排入 pending，show 完成后立即收起。
    _desktopLyricsShown = true;
    final shown = await _desktopLyrics.show(
      title: song.title,
      artist: song.artist,
    );
    if (!shown) {
      _desktopLyricsShown = false;
      debugPrint(
        '[时音][桌面歌词] 悬浮窗创建失败：检查 desktop_multi_window/window_manager 插件注册与窗口权限',
      );
    } else {
      // 原生设置在每次 ACTION_UPDATE_SETTINGS 时已落盘、onCreate 恢复，
      // 正常与 Flutter 侧一致；这里补推只为兜住"首次安装尚无持久化/原生
      // 偏好被清"的首帧（幂等）。歌词内容不再补推：show 请求自带
      // （上方 _syncDesktopLyrics 已把镜像备好），Windows 子窗创建参数同
      // 样自带，重复推送只会多一次 IPC。
      unawaited(_desktopLyrics.updateSettings(desktopLyricsSettings));
      _syncDesktopPlayState();
      _syncDesktopKaraokeProgress();
    }
  }

  @override
  void _syncDesktopLyrics() {
    final index = activeLyricIndex;
    if (lyrics.isEmpty) {
      // 无歌词也要把缓存清成空：否则切到没歌词的歌后回桌面，重建出来的是
      // 上一首的句子（show 请求自带空内容，原生不会再回退到旧缓存）。
      // 隐藏期间只写缓存，不发"上屏"类推送（悬浮窗本来就不在）。
      if (_shouldShowDesktopLyrics) {
        _desktopLyrics.updateLyrics(
          current: '',
          next: '',
          activeOnBottom: false,
        );
      } else if (desktopLyricsEnabled && !_desktopLyricsUserDismissed) {
        unawaited(
          _desktopLyrics.cacheNativeLyrics(
            current: '',
            next: '',
            activeOnBottom: false,
          ),
        );
      } else {
        _desktopLyrics.cacheLyrics(
          current: '',
          next: '',
          activeOnBottom: false,
        );
      }
      return;
    }
    final clamped = index.clamp(0, lyrics.length - 1);
    final current = lyrics[clamped].text;
    final nextIndex = clamped + 1;
    final next = nextIndex < lyrics.length ? lyrics[nextIndex].text : '';
    // 双行交替（乒乓）高亮：偶数句落在上行、奇数句落在下行。子窗据此把
    // 逐字进度交给"正在唱的那一行"，另一行换成下一句 —— 正在唱的那句
    // 文字始终不移动（历史实现里它每句都要从下行跳到上行）。
    final activeOnBottom = clamped.isOdd;
    // 翻译（issue #36）：只送当前句的翻译原文与「本歌是否带翻译」，显示与否
    // 由原生按桌面歌词设置裁决——设置开关走 updateSettings，不必重推歌词。
    final currentTranslation = lyrics[clamped].translation ?? '';
    final hasTranslation = _lyricsHaveTranslation;
    if (!_shouldShowDesktopLyrics) {
      // App 在前台：悬浮窗被原生隐藏（移动端产品行为），但内容缓存必须继续
      // 跟随播放。回桌面时原生用这份缓存即刻重建 —— 伴奏（间奏）期间没有
      // 换句推送，只有缓存里存着"最后一次唱到的句子"，窗口才不会空到下一句。
      // 歌词开着时同步推给原生（原生只缓存、不建窗）；关开关时不推，避免
      // 无谓地把服务拉起来。用户点过关闭（临时隐藏）同样不推：此时开关
      // 仍是开的，逐句 cacheNativeLyrics 会反复 startService 把歌词服务
      // 拉起（每条歌词一次），长会话下是白耗电；下次真正展示前
      // _syncDesktopLyricsVisibility 会先 seeding 再 show，内容不会丢。
      if (desktopLyricsEnabled && !_desktopLyricsUserDismissed) {
        unawaited(
          _desktopLyrics.cacheNativeLyrics(
            current: current,
            next: next,
            activeOnBottom: activeOnBottom,
            currentTranslation: currentTranslation,
            hasTranslation: hasTranslation,
          ),
        );
      } else {
        _desktopLyrics.cacheLyrics(
          current: current,
          next: next,
          activeOnBottom: activeOnBottom,
          currentTranslation: currentTranslation,
          hasTranslation: hasTranslation,
        );
      }
      return;
    }
    _desktopLyrics.updateLyrics(
      current: current,
      next: next,
      activeOnBottom: activeOnBottom,
      currentTranslation: currentTranslation,
      hasTranslation: hasTranslation,
    );
  }

  /// 这首歌是否带翻译（任意一句翻译非空，与歌词页「译」的可用判定同口径）。
  /// 移动端桌面歌词据此决定翻译行是否占位。
  bool get _lyricsHaveTranslation =>
      lyrics.any((line) => line.translation?.isNotEmpty == true);

  void _syncDesktopPlayState() {
    if (desktopLyricsSettings.hideOnPause &&
        _shouldShowDesktopLyrics != _desktopLyricsShown) {
      // 暂停/继续改变了悬浮窗该不该展示：走可见性同步（内部排队收敛）。
      // 目标已达成时不重复调用，show 成功后的回调不会自激。
      // 隐藏期间的歌词缓存仍由 _syncDesktopLyrics 继续更新，恢复播放时
      // show 自带最新一句。
      unawaited(_syncDesktopLyricsVisibility());
    }
    if (!_shouldShowDesktopLyrics) return;
    _desktopLyrics.updatePlayState(isPlaying: isPlaying);
  }

  void _maybeSyncDesktopLyricFromPosition() {
    // 换句检测不按可见性提前返回：App 在前台（悬浮窗被原生隐藏）时也要把
    // 新句子送进缓存，回桌面重建才能立刻显示当前句（伴奏期的关键）。
    if (lyrics.isEmpty) return;
    final index = activeLyricIndex;
    if (index != _lastDesktopLyricIndex) {
      _lastDesktopLyricIndex = index;
      _syncDesktopLyrics();
    }
    // Karaoke progress for current line
    if (_shouldShowDesktopLyrics) {
      _syncDesktopKaraokeProgress();
    }
  }

  @override
  void _syncDesktopKaraokeProgress() {
    if (!_shouldShowDesktopLyrics || lyrics.isEmpty) return;
    final index = activeLyricIndex;
    final line = lyrics[index.clamp(0, lyrics.length - 1)];
    // 用带偏移的歌词位置：偏移只作用于歌词，不改变真实播放进度条。
    final position = lyricPosition;
    final lineDuration = line.duration ?? _estimatedLineDuration(index);
    // 有逐字时间时按字符占比分段映射（字间间隙停住不动），无逐字时间才
    // 退回整行线性推进。历史实现里 word 分支算的是与行级完全相同的线性
    // 进度（死分支），且行时长不可得时干脆不推送——高亮会停在半途。
    final progress = PlayerLyricProgressLogic.forLine(
      line: line,
      position: position,
      lineDuration: lineDuration,
    );
    _desktopLyrics.updateKaraokeProgress(
      progress: progress,
      lineDuration: lineDuration,
      isPlaying: isPlaying,
    );
  }

  Future<void> updateDesktopLyricsSettings(
    DesktopLyricsSettings settings,
  ) async {
    desktopLyricsSettings = settings;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _desktopLyricsSettingsKey,
      jsonEncode(settings.toMap()),
    );
    await prefs.setInt(
      _desktopLyricsSettingsVersionKey,
      _desktopLyricsSettingsVersion,
    );
    debugPrint(
      '[时音][桌面歌词] 设置已保存 opacity=${settings.opacity} '
      'fontSize=${settings.fontSize}',
    );
    notifyListeners();
    await _desktopLyrics.updateSettings(settings);
  }

  bool get isDesktopLyricsSupported => DesktopLyricsService.isSupportedPlatform;

  void setAppForeground(bool isForeground) {
    // 回到前台即结束「临时关闭」：下次退到桌面/锁屏，悬浮窗自动恢复，
    // 不需要用户再去设置里重新打开（上游 166e84b）。
    // 必须在首行同值早退之前重置，否则 resumed→resumed 的重复通知会漏掉。
    if (isForeground) _desktopLyricsUserDismissed = false;
    if (_isAppForeground == isForeground) return;
    _isAppForeground = isForeground;
    if (desktopLyricsEnabled) {
      _desktopLyrics.setAppForeground(isForeground: isForeground);
      unawaited(_syncDesktopLyricsVisibility());
    }
  }

  Future<void> setDesktopLyricsPreviewVisible(bool visible) async {
    if (visible) _desktopLyricsUserDismissed = false;
    if (_desktopLyricsPreviewVisible == visible) return;
    _desktopLyricsPreviewVisible = visible;
    await _syncDesktopLyricsVisibility();
  }

  Future<void> _handleDesktopLyricsVisibility({
    required bool visible,
    required bool userClosed,
  }) async {
    if (!userClosed || !desktopLyricsEnabled) {
      return;
    }
    _desktopLyricsPreviewVisible = false;
    if (isDesktopFormFactor) {
      // PC：关闭悬浮窗 = 关闭功能（既有语义，保持不变）。
      desktopLyricsEnabled = false;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_desktopLyricsEnabledSettingKey, false);
    } else {
      // 移动端：仅本次后台会话临时隐藏，不写死持久化开关；回前台后
      // 下次退桌面/锁屏自动恢复自启动（上游 166e84b / issue #160）。
      _desktopLyricsUserDismissed = true;
    }
    notifyListeners();
    // 原生已自行关窗停服，这里再补一次显式关闭：既是幂等兜底，也能清掉
    // "用户点关闭那一刻正好在途的换句推送"刚写回原生的歌词缓存 —— 否则那份
    // 缓存会让原生把它当成"应展示"，在下次回桌面时把刚关掉的悬浮窗重建出来
    // （而 Flutter 侧开关已关，再也不会下发 hide，窗口会一直挂着）。
    await _desktopLyrics.hide();
  }

  void _handleDesktopLyricsPlaybackAction(String action) {
    switch (action) {
      case 'previous':
        unawaited(previous());
      case 'togglePlay':
        unawaited(togglePlay());
      case 'next':
        unawaited(next());
      // 悬浮窗快捷菜单的歌词进度调整：主窗是偏移的唯一真相源，子窗只发指令，
      // 调整结果沿既有推送链路（换行文本 + 逐字进度）自动回流到悬浮窗。
      case 'lyricOffsetEarlier':
        unawaited(adjustLyricOffset(kLyricOffsetStep));
      case 'lyricOffsetLater':
        unawaited(adjustLyricOffset(-kLyricOffsetStep));
      case 'lyricOffsetReset':
        unawaited(resetLyricOffset());
      default:
        debugPrint('[时音][player] 未知桌面歌词播控指令: $action');
    }
  }

  bool get desktopLyricsLocked => desktopLyricsSettings.locked;

  Future<void> setDesktopLyricsLocked(bool locked) async {
    if (desktopLyricsSettings.locked == locked) return;
    await updateDesktopLyricsSettings(
      desktopLyricsSettings.copyWith(locked: locked),
    );
  }

  Future<void> unlockDesktopLyrics() => setDesktopLyricsLocked(false);

  /// 子窗工具栏请求切换锁定：统一走 updateDesktopLyricsSettings（落盘 +
  /// notifyListeners 通知设置页 + 回推子窗后子窗重建并重设穿透）。
  /// 锁定语义 = QQ 音乐式全穿透；解锁入口为托盘/设置页。
  void _handleDesktopLyricsLockChanged(bool locked) {
    if (desktopLyricsSettings.locked == locked) return;
    unawaited(setDesktopLyricsLocked(locked));
  }

  Future<bool> checkDesktopLyricsPermission() =>
      _desktopLyrics.checkPermission();

  Future<void> requestDesktopLyricsPermission() =>
      _desktopLyrics.requestPermission();

  void _setupDesktopLyricsListeners() {
    _desktopLyrics.setVisibilityChangedHandler(_handleDesktopLyricsVisibility);
    _desktopLyrics.setPlaybackActionHandler(_handleDesktopLyricsPlaybackAction);
    _desktopLyrics.setLockChangedHandler(_handleDesktopLyricsLockChanged);
    _desktopLyrics.setSettingsChangedHandler((settings) async {
      await updateDesktopLyricsSettings(settings);
    });
    _desktopLyrics.setOpenSettingsHandler(_handleDesktopLyricsOpenSettings);
    _desktopLyrics.setLikeToggleHandler(_handleDesktopLyricsLikeToggle);
  }

  void _handleDesktopLyricsOpenSettings() {
    openDesktopLyricsSettingsPage();
  }

  /// 桌面歌词红心状态同步（main 在收藏态/登录态/当前歌曲变化时调用）：
  /// 桥接层负责缓存并在子窗就绪后补发。
  Future<void> syncDesktopLyricsLikeState({
    required bool liked,
    required bool canLike,
    required String songHash,
  }) => _desktopLyrics.updateLikeState(
    liked: liked,
    canLike: canLike,
    songHash: songHash,
  );

  /// 子窗红心点击（带点击时刻的歌曲 hash）：只有仍是当前歌曲才切换收藏，
  /// 避免切歌瞬间的异步窗口里把收藏打到新歌上。
  void _handleDesktopLyricsLikeToggle(String songHash) {
    final song = currentSong;
    if (song == null || song.hash != songHash) return;
    final toggle = onDesktopLyricsToggleLike;
    if (toggle == null) return;
    unawaited(toggle(song));
  }

  /// 请求打开桌面歌词设置页（悬浮窗工具栏调起或外部手动调起）。
  void openDesktopLyricsSettingsPage() {
    if (_disposed) return;
    openLyricsSettingsRequest.value = false;
    openLyricsSettingsRequest.value = true;
    onOpenDesktopLyricsSettings?.call();
  }
}
