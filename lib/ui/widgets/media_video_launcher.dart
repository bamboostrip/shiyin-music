import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/media_extras.dart';
import '../../models/song_extras.dart'
    show parseVideoDetailHash, parseVideoUrl;
import '../../services/music_api.dart';
import 'app_feedback.dart';
import 'toast.dart';

/// 外部链接打开函数；测试可注入替身避免平台通道。
typedef MediaUrlOpener = Future<bool> Function(Uri uri);

/// 视频外部打开结果：成功或携带用户可读失败原因。
class MediaVideoOpenOutcome {
  const MediaVideoOpenOutcome.success()
      : ok = true,
        message = null;

  const MediaVideoOpenOutcome.failure(this.message) : ok = false;

  final bool ok;
  final String? message;
}

/// 默认打开实现：系统外部浏览器（项目无 video_player 依赖，不内置视频播放）。
Future<bool> defaultMediaUrlOpener(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// 把一条视频解析为可外部打开的 URL 并交给 [openUrl]（缺省系统浏览器）。
///
/// 取址顺序（与 MvPreviewPage 一致）：
/// 1. 条目自带 hash（`/scene/video/list`、`/ip` videos 等）→ `videoUrl(hash)`；
/// 2. 无 hash 但有 id → `videoDetail(id)` 取 hash 再 `videoUrl(hash)`；
/// 3. 失败 / 无地址 / 打开失败 → 返回可读文案，不抛异常。
Future<MediaVideoOpenOutcome> openMediaVideo({
  required MusicApi api,
  required MediaVideo video,
  MediaUrlOpener? openUrl,
}) async {
  try {
    var hash = video.hash.trim();
    if (hash.isEmpty && video.id.trim().isNotEmpty) {
      try {
        final detail = await api.videoDetail(video.id.trim());
        hash = parseVideoDetailHash(detail) ?? '';
      } catch (_) {
        hash = '';
      }
    }
    if (hash.isEmpty) {
      return const MediaVideoOpenOutcome.failure('该视频暂不支持播放');
    }
    String? url;
    try {
      final raw = await api.videoUrl(hash);
      url = parseVideoUrl(raw);
    } catch (_) {
      url = null;
    }
    if (url == null || url.isEmpty) {
      return const MediaVideoOpenOutcome.failure('视频地址获取失败，请稍后重试');
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      return const MediaVideoOpenOutcome.failure('视频地址无效');
    }
    final opener = openUrl ?? defaultMediaUrlOpener;
    bool opened;
    try {
      opened = await opener(uri);
    } catch (_) {
      opened = false;
    }
    if (!opened) {
      return const MediaVideoOpenOutcome.failure('无法打开视频链接');
    }
    return const MediaVideoOpenOutcome.success();
  } catch (error) {
    return MediaVideoOpenOutcome.failure(friendlyServiceErrorMessage(error));
  }
}

/// 页面侧的视频外部打开防抖 mixin：
/// - 同一时刻只允许一个视频在解析 / 打开中（重复点击直接忽略）；
/// - 无来源条目降级提示；失败用 Toast 展示可读原因；异步后检查 mounted。
mixin MediaVideoOpenState<T extends StatefulWidget> on State<T> {
  String? openingVideoKey;

  MusicApi get videoApi;
  MediaUrlOpener? get videoUrlOpener;

  Future<void> openVideo(MediaVideo video) async {
    if (openingVideoKey != null) return;
    if (!video.hasSource) {
      Toast.info('该视频暂不支持播放');
      return;
    }
    final key = mediaVideoKey(video);
    setState(() => openingVideoKey = key);
    try {
      final outcome = await openMediaVideo(
        api: videoApi,
        video: video,
        openUrl: videoUrlOpener,
      );
      if (!mounted) return;
      final message = outcome.message;
      if (!outcome.ok && message != null && message.isNotEmpty) {
        Toast.error(message);
      }
    } finally {
      if (mounted) {
        setState(() => openingVideoKey = null);
      } else {
        openingVideoKey = null;
      }
    }
  }
}
