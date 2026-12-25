import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../models/playlist.dart';
import '../../services/music_api.dart';
import '../widgets/toast.dart';
import 'album_detail_page.dart';
import 'playlist_detail_page.dart';

/// 把媒体目录解析出的歌单转为现有歌单详情页需要的 [PlaylistSummary]。
///
/// 打开详情优先用 `global_collection_id`（无则回退 specialid / 主 id），
/// 原始 `listid` 透传给详情页做翻页 / 列表操作。
PlaylistSummary mediaPlaylistSummary(MediaPlaylist playlist) {
  return PlaylistSummary(
    id: playlist.globalId ?? playlist.id,
    title: playlist.title,
    subtitle: playlist.intro,
    coverUrl: playlist.coverUrl,
    songCount: playlist.songCount,
    playCount: playlist.playCount,
    creatorName: playlist.author,
    listId: playlist.listId,
    sourceGlobalId: playlist.globalId,
  );
}

/// 打开歌单详情（IP 歌单 / 场景合集等复用现有歌单详情页）。
void openMediaPlaylist(
  BuildContext context, {
  required MusicApi api,
  required AuthController auth,
  required PlayerController player,
  required MediaPlaylist playlist,
}) {
  final summary = mediaPlaylistSummary(playlist);
  if (summary.id.trim().isEmpty) {
    Toast.info('该歌单暂不支持打开');
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PlaylistDetailPage(
        api: api,
        auth: auth,
        player: player,
        playlist: summary,
      ),
    ),
  );
}

/// 打开专辑详情（IP 专辑等复用现有专辑详情页）。
void openMediaAlbum(
  BuildContext context, {
  required MusicApi api,
  required AuthController auth,
  required PlayerController player,
  required MediaAlbum album,
}) {
  if (album.id.trim().isEmpty) {
    Toast.info('该专辑暂不支持打开');
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AlbumDetailPage(
        api: api,
        auth: auth,
        player: player,
        albumId: album.id,
        initialTitle: album.title,
        initialCoverUrl: album.coverUrl,
        initialArtistName: album.author,
      ),
    ),
  );
}
