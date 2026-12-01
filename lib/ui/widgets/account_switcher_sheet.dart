import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../pages/login_page.dart';
import 'app_dialog.dart';
import 'artwork.dart';
import 'toast.dart';

/// 弹出「切换账号」面板。
///
/// 面板自身负责切换/移除；「添加账号」以 true 关闭面板，由本函数接着 push
/// 添加账号模式的登录页（登录页在检测到活动 userId 变化后自动 pop 回来）。
///
/// 空闲时点遮罩可关闭（符合底部抽屉的常规预期）；但切号/移除在途时由面板内的
/// [PopScope] 拦下遮罩点击与系统返回——否则面板被划走，切号其实已完成，用户却
/// 看不到结果、也没有任何提示，是最难排查的一类「静默成功」。下滑始终不关闭；
/// 面板也始终可通过标题栏的关闭按钮退出。
///
/// [api] 只用于构造添加账号的 [LoginPage]（登录页需要真实 API 发验证码/拉二维码）。
Future<void> showAccountSwitcherSheet(
  BuildContext context,
  AuthController auth,
  MusicApi api,
) async {
  final addAccount = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    // 空闲时允许点遮罩关闭；在途态由面板内 PopScope(canPop:false) 拦下
    // 这次 pop，保证切号结果/提示不会被「静默」吞掉。
    isDismissible: true,
    // 下滑仍不关闭：列表滚动手势更稳，且同样受在途保护。
    enableDrag: false,
    barrierLabel: '关闭切换账号面板',
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (_) => AccountSwitcherSheet(auth: auth),
  );
  if (addAccount == true && context.mounted) {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LoginPage(auth: auth, api: api, isAddAccount: true),
      ),
    );
  }
}

/// 账号切换面板：本机已保存账号列表（点击切换、尾部移除）+ 添加账号。
///
/// 视觉对齐登录页的账号选择面板（`_AccountOptionTile`）：同款圆角瓦片、
/// 头像、UID 副标题；弹层期间监听 [AuthController] 实时刷新列表与在途态。
class AccountSwitcherSheet extends StatefulWidget {
  const AccountSwitcherSheet({super.key, required this.auth});

  final AuthController auth;

  @override
  State<AccountSwitcherSheet> createState() => _AccountSwitcherSheetState();
}

class _AccountSwitcherSheetState extends State<AccountSwitcherSheet> {
  /// 局部在途标记：只用于面板交互，不放进控制器（切换/移除是面板的生命
  /// 周期内的事）。为 true 时整块 IgnorePointer 忽略指针，防止连点把同一
  /// 次切换/移除重复入队（队列串行但会重复发请求、重复弹 toast）。
  bool _busy = false;

  Future<void> _setBusy(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _switch(SavedAccount account) async {
    if (_busy || widget.auth.isLoading) return;
    await _setBusy(() async {
      final ok = await widget.auth.switchAccount(account.userId);
      if (!mounted) return;
      if (ok) {
        // 昵称优先用刷新后的真实资料，其次保存条目里的，最后退回 displayName
        final nickname = widget.auth.profile?.nickname.trim();
        Toast.success(
          '已切换到 ${(nickname != null && nickname.isNotEmpty) ? nickname : account.displayName}',
        );
        Navigator.of(context).pop();
        return;
      }
      // 失败保持面板打开：用户可以换个账号，或先「移除」掉失效账号。
      // errorMessage 为空 = 控制器的「静默拒绝」（正在忙 / 已是当前账号 /
      // 条目已不存在）：那不是失败，不该弹一句无信息量的「切换失败」。
      final error = widget.auth.errorMessage;
      if (error == null || error.isEmpty) return;
      Toast.error(error);
    });
  }

  Future<void> _remove(SavedAccount account) async {
    if (_busy) return;
    final wasCurrent = account.userId == widget.auth.currentUserId;
    final confirmed = await showAppConfirmDialog(
      context,
      title: '移除账号',
      message: '确定将「${account.displayName}」从本机移除吗？移除后需要重新登录才能使用。',
      confirmText: '移除',
    );
    if (!confirmed || !mounted) return;
    await _setBusy(() async {
      await widget.auth.removeAccount(account.userId);
      if (!mounted) return;
      // 移除的是当前账号：本机已无活动会话，根路由会切换到登录页；
      // 先把面板关掉，避免它悬在登录页上方。
      if (wasCurrent) Navigator.of(context).pop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    // 系统返回键：在途时拦住（同「不可下滑/不可点遮罩关闭」的理由），空闲时
    // 放行——面板此时只是一个普通的可选弹层。
    return PopScope(
      // 与关闭按钮同口径：「在途」不只看本地 _busy，也要看控制器（切号可能
      // 由别的入口发起，例如登录页快速登录）。
      canPop: !_busy && !widget.auth.isLoading,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: AnimatedBuilder(
            animation: widget.auth,
            builder: (context, _) {
              final accounts = widget.auth.savedAccounts;
              final currentUserId = widget.auth.currentUserId;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '切换账号',
                          style: textTheme.titleLarge?.copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      // 面板不能下滑/点遮罩关闭，必须留一个显式出口；
                      // 在途时禁用，避免用户把「正在切」的面板关掉后
                      // 看不到结果（切号仍会在后台完成）。
                      IconButton(
                        tooltip: '关闭',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.close_rounded,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        // 「在途」不能只看本地 _busy：切号也可能由别的入口发起
                        // （auth.isLoading 为真、_busy 为假），此时关掉面板会把
                        // 成功/失败提示一起吞掉，又回到「静默成功」。
                        onPressed: _busy || widget.auth.isLoading
                            ? null
                            : () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '点击账号快速切换，右侧按钮从本机移除',
                    style: textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (_busy) ...[
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      minHeight: 2.5,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Flexible(
                    // 切换/移除在途时整块禁点：防连点重复入队。
                    child: IgnorePointer(
                      ignoring: _busy,
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: accounts.length + 1,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          if (index == accounts.length) {
                            return _AddAccountTile(
                              onTap: () => Navigator.of(context).pop(true),
                            );
                          }
                          final account = accounts[index];
                          return _SavedAccountTile(
                            account: account,
                            isCurrent: account.userId == currentUserId,
                            onTap: () => _switch(account),
                            onRemove: () => _remove(account),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SavedAccountTile extends StatelessWidget {
  const _SavedAccountTile({
    required this.account,
    required this.isCurrent,
    required this.onTap,
    required this.onRemove,
  });

  final SavedAccount account;
  final bool isCurrent;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final avatarUrl = account.avatarUrl;

    return Material(
      color: colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        // 当前账号不可点（控制器也会返回 false，这里让交互上一眼看懂）
        onTap: isCurrent ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 48,
                child: ClipOval(
                  child: avatarUrl == null || avatarUrl.isEmpty
                      ? ColoredBox(
                          color: colorScheme.primary.withValues(alpha: .12),
                          child: Center(
                            child: Text(
                              account.displayName.substring(0, 1),
                              style: TextStyle(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        )
                      : RetryableNetworkImage(
                          url: avatarUrl,
                          fit: BoxFit.cover,
                          cacheWidth: decodeSizeFor(48),
                          cacheHeight: decodeSizeFor(48),
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: colorScheme.primary.withValues(alpha: .12),
                            child: Center(
                              child: Icon(
                                Icons.person_rounded,
                                size: 22,
                                color: colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            account.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleMedium?.copyWith(
                              color: colorScheme.onSurface,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (isCurrent) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.primary.withValues(alpha: .12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '当前',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: colorScheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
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
              IconButton(
                tooltip: '移除账号',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.close_rounded,
                  size: 20,
                  color: colorScheme.onSurfaceVariant,
                ),
                onPressed: onRemove,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddAccountTile extends StatelessWidget {
  const _AddAccountTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: colorScheme.primary.withValues(alpha: .10),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.person_add_alt_1_rounded,
                  size: 22,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 14),
              Text(
                '添加账号',
                style: textTheme.titleMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
