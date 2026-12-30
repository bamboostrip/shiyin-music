import '../../models/music_models.dart';

/// 云端播放记录的展示辅助：时间解析、日期分组标题、副标题与歌曲映射。
///
/// 云端播放记录页与「全部 / 本机 / 云端」统一历史页共用，避免两处各写一套
/// 时间/时长格式化导致展示不一致。

DateTime? cloudHistoryPlayedAt(int raw) {
  if (raw <= 0) return null;
  final ms = raw > 100000000000 ? raw : raw * 1000;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

String? cloudHistoryDayLabel(int raw) {
  final time = cloudHistoryPlayedAt(raw);
  if (time == null) return null;
  return '${time.year}年${time.month}月${time.day}日';
}

/// 云端记录副标题：歌手 · 时间 · 时长 · 播放次数。
///
/// [playedAt] 可由「全部」合并视图传入本机/云端中较新的播放时间，保证
/// 排序依据与行内显示的时间一致；不传时使用云端记录自身时间。
String cloudHistorySubtitle(
  CloudPlayHistoryItem item, {
  DateTime? playedAt,
  bool includeTime = true,
  bool includeDuration = true,
}) {
  final parts = <String>[];
  final singer = item.info?.singerText.trim();
  if (singer != null && singer.isNotEmpty) parts.add(singer);
  final time = includeTime
      ? (playedAt ?? cloudHistoryPlayedAt(item.playedAtUnixSeconds))
      : null;
  if (time != null) {
    parts.add(
      '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}',
    );
  }
  final durationMs = includeDuration ? item.info?.durationMs : null;
  if (durationMs != null && durationMs > 0) {
    final totalSeconds = durationMs ~/ 1000;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final mm = minutes.toString().padLeft(hours > 0 ? 2 : 1, '0');
    final ss = seconds.toString().padLeft(2, '0');
    parts.add(hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss');
  }
  if (item.playCount > 1) parts.add('播放${item.playCount}次');
  return parts.isEmpty ? '未知歌手' : parts.join(' · ');
}

/// 将云端记录映射为用于展示的 [Song]（缺少 hash 也能展示标题/歌手/封面，
/// 只是不可播放）。缺少歌曲信息时返回 null。
Song? cloudHistoryDisplaySong(CloudPlayHistoryItem item) {
  final info = item.info;
  if (info == null) return null;
  final hash = info.hash.trim();
  final mixSongId = info.mixSongId ?? item.mixSongId;
  final audioId = info.audioId?.trim();
  final id =
      mixSongId?.toString() ??
      (audioId != null && audioId.isNotEmpty ? audioId : hash);
  final artists = <ArtistRef>[
    for (final singer in info.singers)
      if (singer.name.trim().isNotEmpty)
        ArtistRef(
          id: singer.id,
          name: singer.name,
          avatarUrl: singer.singerPic,
        ),
  ];
  return Song(
    id: id.isEmpty ? 'cloud:${item.historyId ?? item.playedAtUnixSeconds}' : id,
    title: info.name,
    artist: info.singerText,
    hash: hash,
    albumId: info.albumId,
    albumAudioId:
        mixSongId?.toString() ??
        (audioId != null && audioId.isNotEmpty ? audioId : null),
    albumName: info.albumName,
    coverUrl: info.cover,
    duration: info.durationMs != null && info.durationMs! > 0
        ? Duration(milliseconds: info.durationMs!)
        : null,
    artists: artists,
  );
}

/// 云端记录映射为可播放 [Song]；缺少 hash 或歌曲信息时返回 null。
Song? cloudHistoryPlayableSong(CloudPlayHistoryItem item) {
  final song = cloudHistoryDisplaySong(item);
  if (song == null || song.hash.trim().isEmpty) return null;
  return song;
}
