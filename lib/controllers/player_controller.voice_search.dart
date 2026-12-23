// player_controller.voice_search.dart —— PlayerController 的职责分片：语音点歌
// （系统语音助手 / 车机语音）。成员声明与字段见 player_controller.dart。
//
// 三条入口最终都汇到 [voiceSearchPlay]：
// - 媒体会话热路径：audio_service 把 MediaSession.onPlayFromSearch 转成
//   MusicAudioHandler.playFromSearch → attachVoiceSearch 注入的闭包；
// - Activity 热路径：onNewIntent 收到 MEDIA_PLAY_FROM_SEARCH → 原生通道
//   推 onVoiceSearch → VoiceSearchService → main.dart 接线；
// - Activity 冷启动：同一 action 落在 onCreate → 原生暂存 → Dart 主动
//   takePending 取走。
//
// 解析规则全部在 player_voice_search_logic.dart（纯逻辑、可单测），这里只
// 负责「把解析结果落到播放器上」。与参考实现的差异见该文件头注释。
part of 'player_controller.dart';

mixin _PlayerVoiceSearch on _PlayerControllerBase {
  /// 语音点歌请求序号：两次语音先后解析、后发者却先返回时，只让**最后一句**
  /// 落地。没有它，「播放稻香」的搜索响应晚于随后的「下一首」就会把用户刚
  /// 切到的歌顶掉（参考实现的乱序者胜）。
  int _voiceSearchSeq = 0;

  /// 上一次处理的原话与时刻。
  ///
  /// 两条入口（媒体会话 `playFromSearch` / Activity intent）没有共享去重：
  /// 部分车机会两条都发，同一句会搜两次、起播两次（第二次打断第一次的
  /// 加载）。这里在业务入口按「原话 + 800ms 窗口」合并——真实连说两句
  /// （「下一首」「下一首」）通常间隔也大于这个窗口。
  String? _lastVoiceQueryText;
  DateTime? _lastVoiceQueryAt;

  /// 语音点歌主入口：播控指令直接执行，其余按关键词搜索并起播。
  ///
  /// [query] 是原话（未归一化），解析与判定见 [resolveVoiceSearchCommand]。
  Future<void> voiceSearchPlay(String query) async {
    if (_disposed) {
      return;
    }
    final normalizedQuery = query.trim();
    final now = DateTime.now();
    final lastAt = _lastVoiceQueryAt;
    if (normalizedQuery.isNotEmpty &&
        normalizedQuery == _lastVoiceQueryText &&
        lastAt != null &&
        now.difference(lastAt) < const Duration(milliseconds: 800)) {
      debugPrint('[shiyin][voice] 丢弃重复投递的语音: $normalizedQuery');
      return;
    }
    _lastVoiceQueryText = normalizedQuery;
    _lastVoiceQueryAt = now;
    final command = resolveVoiceSearchCommand(query);
    final control = command.control;
    var keyword = command.query;
    if (control != null) {
      // 播控同样要推进序号：用户先说「播放稻香」（搜索在途）、紧接着说
      // 「下一首」时，那一句搜索返回后不得把刚切到的歌连同队列一起顶掉。
      // 序号只防「过期搜索落地」，这里是它的另一半——最后一句永远赢。
      _voiceSearchSeq++;
      // 空闲态（没歌也没队列）说「播放」「暂停」更像在报歌名（《Play》《Stop》
      // 都是常见歌名）：这两个动作在没有执行对象时本来什么都不会发生，转搜索
      // 至少能给出「没有找到」的反馈。切歌类指令没有这种歧义，保持原语义。
      final idle = currentSong == null && queue.isEmpty;
      final isToggle = control == VoiceSearchControl.play ||
          control == VoiceSearchControl.pause;
      if (idle && isToggle) {
        keyword = query.trim();
      } else {
        await _runVoiceSearchControl(control);
        return;
      }
    }

    if (keyword == null || keyword.isEmpty) {
      // 没解析出关键词：说了话就提示一句（否则「来一首」变成完全无反馈的死键），
      // 纯空串（原生偶发空参数）静默返回。
      if (query.trim().isNotEmpty) {
        debugPrint('[shiyin][voice] 未解析出关键词: "$query"');
        _voiceNotify('没听清要听什么歌');
      }
      return;
    }

    // 序号在**发请求之前**登记：await 期间新到的语音会推进它，从而让这次
    // 响应自行作废。
    final seq = ++_voiceSearchSeq;
    // 播放企图代次同样记一份：搜索期间用户可能自己点了别的歌或按了暂停，
    // 那一句话的意图优先级高于晚到的语音结果（playSong 只认它自己取到的
    // 当前代次，这里不判就等于没判）。
    final intentSerial = _playbackIntentSerial;
    try {
      final songs = await _api.searchSongs(keyword, page: 1, pageSize: 100);
      if (seq != _voiceSearchSeq || _disposed) {
        debugPrint('[shiyin][voice] 丢弃过期搜索结果: "$keyword"');
        return;
      }
      if (intentSerial != _playbackIntentSerial) {
        debugPrint('[shiyin][voice] 用户已接管播放，丢弃搜索结果: "$keyword"');
        return;
      }
      if (songs.isEmpty) {
        _voiceNotify('没有找到「$keyword」');
        return;
      }
      final song = songs.first;
      if (voiceSearchMode == 'first') {
        // 仅播首曲：先查重再插。同 hash 已在队列里时直接播队列里那首——
        // 参考实现无脑 insert，插入位置之后的所有索引集体右移，currentIndex
        // 指向的歌与真正在播的那首错位（上一首/下一首会跳错）。
        final existingIndex = song.hash.isEmpty
            // 无 hash 的歌（云盘等）退回身份比较，否则会被队列里任意一首
            // 空 hash 歌当成「同一首」。
            ? queue.indexWhere((item) => _isSameSongIdentity(item, song))
            : queue.indexWhere((item) => item.hash == song.hash);
        if (existingIndex >= 0) {
          await _playSongWithOrigin(
            queue[existingIndex],
            origin: PlayOrigin.systemMedia,
            queue: queue,
          );
        } else {
          final newQueue = List<Song>.of(queue);
          // currentIndex 源自 queue（≤ length-1），+1 后必落在 [0, length]。
          final insertAt = currentIndex < 0 ? 0 : currentIndex + 1;
          newQueue.insert(insertAt, song);
          await _playSongWithOrigin(
            song,
            origin: PlayOrigin.systemMedia,
            queue: newQueue,
          );
        }
      } else {
        // 全部结果（默认）：搜索结果整队替换，从第一首开始。
        await _playSongWithOrigin(
          song,
          origin: PlayOrigin.systemMedia,
          queue: songs,
        );
      }
      // playSong 失败不抛异常、只写 errorMessage（见 playback 的失败收尾），
      // 所以这里必须据此区分「已起播」与「起播失败」：否则日志永远说成功，
      // 排查时和用户看到的失败 Toast 互相矛盾。
      if (errorMessage != null) {
        debugPrint('[shiyin][voice] 起播失败「${song.title}」: $errorMessage');
      } else if (!isPlaying && !isPreparing) {
        // playSong 的 blocked / timeoutSilent 两条分支既不播放也不写
        // errorMessage（断连保护、打断闩锁、引擎静默）。语音是「说完就等
        // 结果」的场景，不补一句反馈等于助手没听懂，而且没有任何日志。
        debugPrint('[shiyin][voice] 起播被状态机拦下「${song.title}」');
        _voiceNotify('暂时无法播放，请稍后重试');
      } else {
        debugPrint(
          '[shiyin][voice] 已起播「${song.title}」'
          '（mode=$voiceSearchMode, results=${songs.length}）',
        );
      }
    } catch (error) {
      if (seq != _voiceSearchSeq || _disposed) {
        return;
      }
      // 异常必须让用户看见：语音点歌是「说完就等结果」的场景，静默失败会
      // 让人以为助手根本没识别到。
      debugPrint('[shiyin][voice] 搜索失败: $error');
      _voiceNotify('语音点歌失败');
    }
  }

  /// 语音点歌的用户反馈。
  ///
  /// 不走 `Toast.info` 直接弹：语音点歌的主场景是车机/锁屏，此时 Flutter 的
  /// 应用内 Toast 要么没有 overlay、要么插进去不渲染（见 toast.dart 的
  /// navigatorKey 判空），用户等于没收到任何反馈。Android 优先走原生 Toast，
  /// 其余平台/通道不可用时由服务回落到应用内 Toast。
  void _voiceNotify(String message) {
    debugPrint('[shiyin][voice] 反馈: $message');
    unawaited(VoiceSearchService.instance.notifyUser(message));
  }

  /// 执行播控指令。
  ///
  /// 暂停只在播放中做、播放只在暂停时做（与通知栏/媒体键的 togglePlay 同义）：
  /// 否则「暂停」落在已暂停状态会反而起播，形成双触发。
  Future<void> _runVoiceSearchControl(VoiceSearchControl control) async {
    debugPrint('[shiyin][voice] 播控指令: ${control.name}');
    final action = switch (control) {
      VoiceSearchControl.next =>
        nextWithOrigin(PlayOrigin.systemMedia),
      VoiceSearchControl.previous =>
        previousWithOrigin(PlayOrigin.systemMedia),
      VoiceSearchControl.pause => isPlaying
          ? togglePlayWithOrigin(PlayOrigin.systemMedia)
          : Future<void>.value(),
      VoiceSearchControl.play => isPlaying
          ? Future<void>.value()
          : togglePlayWithOrigin(PlayOrigin.systemMedia),
    };
    await action;
  }
}
