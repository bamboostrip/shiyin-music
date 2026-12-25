import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/music_api.dart';
import 'comment_list_view.dart';

class CommentPage extends StatelessWidget {
  const CommentPage({
    super.key,
    required this.api,
    required this.mixsongid,
    this.currentUserId,
    this.hash,
    this.specialId,
    this.onCountChanged,
  });

  final MusicApi api;
  final String mixsongid;

  /// 当前登录用户 id（未登录为 null），透传给 [CommentListView] 判断本人评论可否删除。
  final int? currentUserId;

  /// 评论数刷新（`commentCount`）可选参数，透传给 [CommentListView]。
  final String? hash;
  final String? specialId;

  /// 评论总数变化回调（首屏/翻页/手动刷新评论数成功时触发），透传给 [CommentListView]。
  final ValueChanged<int?>? onCountChanged;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        // iOS 语义是「背景明暗」，与 Android 前景图标亮度取镜像值，
        // 否则浅色页面会出现白字白底不可见。
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        appBar: AppBar(title: const Text('评论'), centerTitle: false),
        body: CommentListView(
          api: api,
          mixsongid: mixsongid,
          currentUserId: currentUserId,
          hash: hash,
          specialId: specialId,
          onCountChanged: onCountChanged,
        ),
      ),
    );
  }
}
