import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../models/saved_account.dart';
import 'app_dialog.dart';
import 'artwork.dart';
import 'toast.dart';

/// 登录页「已保存账号」快速登录区。
///
/// 只在「本机存过账号 + 当前没有活动会话」时出现：`logout()` 会把当前账号
/// 从 `savedAccounts` 里移除（退出即移除本机凭证），所以这里列出的都是
/// **其他**可以免验证码切回的账号。
///
/// 切号成功后由 main.dart 按 `isLoggedIn` 切树，本区块**不做导航**——自己
/// pop/push 会与根路由的切树撞在一起（登录页这时已经被卸载）。
///
/// 间距全部由区块自己携带（顶部 20；收尾的「或使用其他方式登录」分割行
/// 与下方向登录 Tab 的间隔仍用登录页原有的 28）。无账号时整块返回
/// [SizedBox.shrink]，若把间距留在登录页外层，空列表时就会凭空多出一段
/// 空白——故一律放在区块内部。
class SavedAccountsQuickLogin extends StatefulWidget {
  const SavedAccountsQuickLogin({super.key, required this.auth});

  final AuthController auth;

  @override
  State<SavedAccountsQuickLogin> createState() =>
      _SavedAccountsQuickLoginState();
}

class _SavedAccountsQuickLoginState extends State<SavedAccountsQuickLogin> {
  /// 局部在途标记。切号本身有 `_authOpLock` 串行，但那只能防重复请求；
  /// 弱网下点击到响应之间的空窗里用户会以为「没点上」而连点，UI 必须在
  /// 第一帧就给出禁用 + 进度反馈。
  bool _busy = false;

  /// 在途：本地标记或控制器侧在途（切号/移除也可能由别的入口发起）。
  bool get _inFlight => _busy || widget.auth.isLoading;

  Future<void> _switch(SavedAccount account) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await widget.auth.switchAccount(account.userId);
      if (!mounted) return;
      if (ok) {
        // 根路由随即切树、本页被卸载，这条 toast 只是过渡反馈。
        Toast.success('已切换到 ${account.displayName}');
        return;
      }
      // errorMessage 为空 = 控制器的「静默拒绝」（正在忙 / 已是当前账号 /
      // 条目已不存在）：不是失败，不弹无信息量的错误，也不该引导用户去删条目。
      final message = widget.auth.errorMessage;
      if (message == null || message.isEmpty) return;
      Toast.error(message);
      // 登录态失效是脏数据：凭证已不可能再用，留着只会让用户反复点、反复
      // 失败。就地弹确认让用户删掉这条（拒绝则保留，之后仍可手动移除）。
      if (message.contains('失效')) {
        await _confirmRemove(account, expired: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(SavedAccount account) async {
    if (_busy) return;
    await _confirmRemove(account, expired: false);
  }

  /// 二次确认后移除本机保存条目。
  ///
  /// [expired] 为 true 时说明这条凭证刚被判定失效——文案随之调整，否则
  /// 「移除后需要重新登录」在失效场景下读起来像是用户自己弄丢的。
  Future<void> _confirmRemove(
    SavedAccount account, {
    required bool expired,
  }) async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: expired ? '移除失效账号' : '移除账号',
      message: expired
          ? '「${account.displayName}」的本机登录凭证已失效，移除后将不再出现在这里。'
          : '确定将「${account.displayName}」从本机移除吗？移除后需要重新登录才能使用。',
      confirmText: '移除',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.auth.removeAccount(account.userId);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.auth,
      builder: (context, _) {
        final accounts = widget.auth.savedAccounts;
        // 恢复中列表可能还没读出来（先别闪一下再消失）；已登录时这一段
        // 没有意义——登录页只在未登录时展示，但切号/重登的中间态会出现
        // 「会话与列表同时存在」，此时不渲染。
        if (widget.auth.isRestoring ||
            accounts.isEmpty ||
            widget.auth.currentUserId != null) {
          return const SizedBox.shrink();
        }

        final colorScheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;

        return Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '已保存账号',
                      style: textTheme.titleSmall?.copyWith(
                        color: colorScheme.onSurface,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Text(
                    '点按直接登录',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              if (_inFlight) ...[
                const SizedBox(height: 8),
                const LinearProgressIndicator(minHeight: 2),
              ],
              const SizedBox(height: 10),
              // 在途时整块禁点：连点会把同一次切换重复入队（请求会串行，
              // 但用户会看到重复的 toast 与重复的失败提示）。
              IgnorePointer(
                ignoring: _inFlight,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < accounts.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      _QuickLoginTile(
                        account: accounts[i],
                        onTap: () => _switch(accounts[i]),
                        onRemove: () => _remove(accounts[i]),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // 与下方登录 Tab 的视觉分隔：本区块之上是「一键回到老账号」，
              // 之下才是「重新登录/扫码」这些其他方式。
              Row(
                children: [
                  Expanded(
                    child: Divider(
                      height: 1,
                      color: colorScheme.outlineVariant.withValues(alpha: .7),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '或使用其他方式登录',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Divider(
                      height: 1,
                      color: colorScheme.outlineVariant.withValues(alpha: .7),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 单个已保存账号行：头像 + 昵称 + UID + 尾部移除按钮。
///
/// 比切换面板里的 `_SavedAccountTile` 更紧凑（头像 48→34、整行恒 56 高）：
/// 登录页里它只是「顺手切回老账号」的入口，不能抢主登录表单的位置。
class _QuickLoginTile extends StatelessWidget {
  const _QuickLoginTile({
    required this.account,
    required this.onTap,
    required this.onRemove,
  });

  final SavedAccount account;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final avatarUrl = account.avatarUrl;
    const avatarSize = 34.0;

    // 头像失败回退首字母圆形（昵称可能为空，displayName 兜底成「账号 uid」）。
    Widget initialFallback() => ColoredBox(
      color: colorScheme.primary.withValues(alpha: .12),
      child: Center(
        child: Text(
          account.displayName.substring(0, 1),
          style: TextStyle(
            color: colorScheme.primary,
            fontWeight: FontWeight.w900,
            fontSize: 14,
          ),
        ),
      ),
    );

    return Material(
      color: colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.only(left: 12, right: 4),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: avatarSize,
                  child: ClipOval(
                    child: avatarUrl == null || avatarUrl.isEmpty
                        ? initialFallback()
                        : RetryableNetworkImage(
                            url: avatarUrl,
                            fit: BoxFit.cover,
                            cacheWidth: decodeSizeFor(avatarSize),
                            cacheHeight: decodeSizeFor(avatarSize),
                            errorBuilder: (_, _, _) => initialFallback(),
                          ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        account.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'UID ${account.userId}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                // 尾部移除：图标按钮自带命中区域扩到 40x40，行高压在 56 内。
                IconButton(
                  tooltip: '移除账号',
                  icon: const Icon(Icons.close_rounded, size: 16),
                  color: colorScheme.onSurfaceVariant,
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 40,
                    height: 40,
                  ),
                  onPressed: onRemove,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
