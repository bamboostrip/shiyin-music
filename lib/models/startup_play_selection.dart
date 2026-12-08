/// 启动播放来源（issue #43）。
///
/// [lastSession] 保持旧行为：有上次播放快照就续播，否则播每日推荐。
/// 其余来源需要用户在设置里显式选择；需要目标的来源（歌单/榜单）由
/// [StartupPlaySelection.targetId] 指定，[targetName] 只用于设置页展示。
enum StartupPlaySource {
  lastSession('last_session', '上次播放', '接着上次退出时的歌曲继续'),
  dailyRecommend('daily_recommend', '每日推荐', '每天根据听歌口味更新'),
  liked('liked', '我喜欢的音乐', '红心歌单'),
  playlist('playlist', '指定歌单', '自建或收藏的歌单'),
  rank('rank', '指定排行榜', '如 TOP500、飙升榜'),
  personalFm('personal_fm', '猜你喜欢', '红心 Radio 私人 FM');

  const StartupPlaySource(this.storageValue, this.label, this.description);

  final String storageValue;
  final String label;
  final String description;

  /// 冷启动解析时需要登录态/账号数据的来源。
  bool get needsLogin =>
      this == liked || this == playlist || this == personalFm;

  /// 需要用户在二级列表里再选一个目标（歌单 / 榜单）。
  bool get needsTarget => this == playlist || this == rank;

  static StartupPlaySource fromStorageValue(String? raw) {
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return StartupPlaySource.lastSession;
  }
}

/// 启动播放来源 + 目标（issue #43）的不可变值对象。
class StartupPlaySelection {
  const StartupPlaySelection({
    this.source = StartupPlaySource.lastSession,
    this.targetId,
    this.targetName,
  });

  final StartupPlaySource source;

  /// 歌单 id / 榜单 rankId（字符串存储，避免 int 与上游格式耦合）。
  final String? targetId;

  /// 设置页副标题用的展示名；不参与解析。
  final String? targetName;

  bool get needsTarget => source.needsTarget;

  String get summary {
    switch (source) {
      case StartupPlaySource.lastSession:
        return '上次播放的歌曲';
      case StartupPlaySource.dailyRecommend:
        return '每日推荐';
      case StartupPlaySource.liked:
        return '我喜欢的音乐';
      case StartupPlaySource.playlist:
        return targetName == null ? '指定歌单' : '歌单 · $targetName';
      case StartupPlaySource.rank:
        return targetName == null ? '指定排行榜' : '排行榜 · $targetName';
      case StartupPlaySource.personalFm:
        return '猜你喜欢';
    }
  }

  StartupPlaySelection copyWith({
    StartupPlaySource? source,
    String? targetId,
    String? targetName,
  }) {
    return StartupPlaySelection(
      source: source ?? this.source,
      targetId: targetId ?? this.targetId,
      targetName: targetName ?? this.targetName,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'source': source.storageValue,
      if (needsTarget) 'targetId': targetId,
      if (needsTarget) 'targetName': targetName,
    };
  }

  /// 读盘容错：未知来源、需要目标却缺目标，一律回退「上次播放」，
  /// 不信任半截数据（否则启动时会静默不播）。
  factory StartupPlaySelection.fromJson(Map<String, dynamic> json) {
    final rawSource = json['source'];
    final source = StartupPlaySource.fromStorageValue(
      rawSource is String ? rawSource : null,
    );
    if (!source.needsTarget) {
      return StartupPlaySelection(source: source);
    }
    final id = json['targetId'];
    if (id is! String || id.isEmpty) {
      return const StartupPlaySelection();
    }
    final name = json['targetName'];
    return StartupPlaySelection(
      source: source,
      targetId: id,
      targetName: name is String && name.isNotEmpty ? name : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is StartupPlaySelection &&
        other.source == source &&
        other.targetId == targetId &&
        other.targetName == targetName;
  }

  @override
  int get hashCode => Object.hash(source, targetId, targetName);
}
