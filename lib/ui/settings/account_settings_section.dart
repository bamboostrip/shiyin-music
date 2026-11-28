import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../services/music_api.dart';
import '../widgets/account_switcher_sheet.dart';
import 'settings_widgets.dart';

/// 设置页「账号」分节。
///
/// [onClaimVip]/[onLogout] 由页面注入（导航/弹窗逻辑保留在 settings_page）。
/// [api] 只透传给账号切换面板（其中的「添加账号」需要真实 API 打开登录页）。
class AccountSettingsSection extends StatelessWidget {
  const AccountSettingsSection({
    super.key,
    required this.api,
    required this.auth,
    required this.onClaimVip,
    required this.onLogout,
  });

  final MusicApi api;
  final AuthController auth;
  final VoidCallback? onClaimVip;
  final VoidCallback? onLogout;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader(title: '账号'),
        const SizedBox(height: 8),
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.sync_rounded,
              iconColor: const Color(0xFF1E88E5),
              title: '同步个人信息',
              subtitle: '刷新头像、昵称和歌单数据',
              loading: auth.isLoading,
              onTap: auth.isLoading ? null : () => auth.refreshProfile(),
            ),
            SettingsDivider(),
            // 多账号：本机已保存账号的一键切换（免验证码）。
            SettingsTile(
              icon: Icons.switch_account_rounded,
              iconColor: const Color(0xFF26A69A),
              title: '切换账号',
              subtitle: '已保存 ${auth.savedAccounts.length} 个账号',
              loading: auth.isLoading,
              onTap: auth.isLoading
                  ? null
                  : () => showAccountSwitcherSheet(context, auth, api),
            ),
            SettingsDivider(),
            SettingsSwitchTile(
              icon: Icons.card_giftcard_rounded,
              iconColor: const Color(0xFFFFA000),
              title: '自动领取VIP',
              subtitle: auth.vipClaim.statusText(),
              value: auth.vipClaim.autoEnabled,
              onChanged: auth.vipClaim.setAutoEnabled,
            ),
            SettingsDivider(),
            SettingsTile(
              icon: Icons.redeem_rounded,
              iconColor: const Color(0xFFFF5722),
              title: '立即领取',
              subtitle: auth.vipClaim.lastMessage,
              loading: auth.vipClaim.isClaiming,
              onTap: auth.vipClaim.isClaiming ? null : onClaimVip,
            ),
            SettingsDivider(),
            SettingsTile(
              icon: Icons.logout_rounded,
              iconColor: colorScheme.error,
              title: '退出登录',
              titleColor: colorScheme.error,
              onTap: auth.isLoading ? null : onLogout,
            ),
          ],
        ),
        const SizedBox(height: 20),
      ],
    );
  }
}
