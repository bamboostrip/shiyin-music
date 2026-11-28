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

  /// 语音点歌主入口：播控指令直接执行，其余按关键词搜索并起播。
  ///
  /// [query] 是原话（未归一化），解析与判定见 [resolveVoiceSearchCommand]。
  Future<void> voiceSearchPlay(String query) async {
    if (_disposed) {
      return;
    }
    final command = resolveVoiceSearchCommand(query);
    final control = command.control;
    if (control != null) {
      // 播控同样要推进序号：用户先说「播放稻香」（搜索在途）、紧接着说
      // 「下一首」时，那一句搜索返回后不得把刚切到的歌连同队列一起顶掉。
      // 序号只防「过期搜索落地」，这里是它的另一半——最后一句永远赢。
      _voiceSearchSeq++;
      await _runVoiceSearchControl(control);
      return;
    }

    final keyword = command.query;
    if (keyword == null || keyword.isEmpty) {
      // 没解析出关键词：说了话就提示一句（否则「来一首」变成完全无反馈的死键），
      // 纯空串（原生偶发空参数）静默返回。
      if (query.trim().isNotEmpty) {
        debugPrint('[shiyin][voice] 未解析出关键词: "$query"');
        Toast.info('没听清要听什么歌');
      }
      return;
    }

    // 序号在**发请求之前**登记：await 期间新到的语音会推进它，从而让这次
    // 响应自行作废。
    final seq = ++_voiceSearchSeq;
    try {
      final songs = await _api.searchSongs(keyword, page: 1, pageSize: 100);
      if (seq != _voiceSearchSeq || _disposed) {
        debugPrint('[shiyin][voice] 丢弃过期搜索结果: "$keyword"');
        return;
      }
      if (songs.isEmpty) {
        Toast.info('没有找到「$keyword」');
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
          await playSong(queue[existingIndex], queue: queue);
        } else {
          final newQueue = List<Song>.of(queue);
          // currentIndex 源自 queue（≤ length-1），+1 后必落在 [0, length]。
          final insertAt = currentIndex < 0 ? 0 : currentIndex + 1;
          newQueue.insert(insertAt, song);
          await playSong(song, queue: newQueue);
        }
      } else {
        // 全部结果（默认）：搜索结果整队替换，从第一首开始。
        await playSong(song, queue: songs);
      }
      // playSong 失败不抛异常、只写 errorMessage（见 playback 的失败收尾），
      // 所以这里必须据此区分「已起播」与「起播失败」：否则日志永远说成功，
      // 排查时和用户看到的失败 Toast 互相矛盾。
      if (errorMessage == null) {
        debugPrint(
          '[shiyin][voice] 已起播「${song.title}」'
          '（mode=$voiceSearchMode, results=${songs.length}）',
        );
      } else {
        debugPrint('[shiyin][voice] 起播失败「${song.title}」: $errorMessage');
      }
    } catch (error) {
      if (seq != _voiceSearchSeq || _disposed) {
        return;
      }
      // 异常必须让用户看见：语音点歌是「说完就等结果」的场景，静默失败会
      // 让人以为助手根本没识别到。
      debugPrint('[shiyin][voice] 搜索失败: $error');
      Toast.error('语音点歌失败');
    }
  }

  /// 执行播控指令。
  ///
  /// 暂停只在播放中做、播放只在暂停时做（与通知栏/媒体键的 togglePlay 同义）：
  /// 否则「暂停」落在已暂停状态会反而起播，形成双触发。
  Future<void> _runVoiceSearchControl(VoiceSearchControl control) async {
    debugPrint('[shiyin][voice] 播控指令: ${control.name}');
    final action = switch (control) {
      VoiceSearchControl.next => next(),
      VoiceSearchControl.previous => previous(),
      VoiceSearchControl.pause =>
        isPlaying ? togglePlay() : Future<void>.value(),
      VoiceSearchControl.play =>
        isPlaying ? Future<void>.value() : togglePlay(),
    };
    await action;
  }
}
