import 'model_parsing.dart';
import 'user_vip.dart';

/// 本机已保存的酷狗账号（多账号：免验证码一键切换）。
///
/// 只落在本机 SharedPreferences（[AuthController] 的 `savedAccounts`），不上传。
/// [token]/[t1]/[sessionId] 是「上一次登录成功时的凭据」：切号时先用它建立
/// 会话，再调 `/login/token` 换取新票据；换取失败才说明凭据确实过期。
///
/// [lastUsedAt]（毫秒时间戳）用于「最近使用」排序——列表恒按它降序，首个
/// 即最近使用的账号。
class SavedAccount {
  const SavedAccount({
    required this.userId,
    this.nickname,
    this.avatarUrl,
    this.token,
    this.t1,
    this.sessionId,
    required this.lastUsedAt,
  });

  /// 唯一键。解析时会丢弃空 userId 的条目，因此有效条目恒非空。
  final String userId;
  final String? nickname;
  final String? avatarUrl;
  final String? token;
  final String? t1;
  final String? sessionId;
  final int lastUsedAt;

  bool get isValid => userId.isNotEmpty;

  String get displayName {
    final name = nickname?.trim();
    return (name != null && name.isNotEmpty) ? name : '账号 $userId';
  }

  LoginSession toLoginSession() => LoginSession(
    userId: userId,
    token: token,
    t1: t1,
    sessionId: sessionId,
    nickname: nickname,
    avatarUrl: avatarUrl,
  );

  factory SavedAccount.fromLoginSession(
    LoginSession session, {
    int? lastUsedAt,
  }) {
    return SavedAccount(
      userId: session.userId?.trim() ?? '',
      nickname: session.nickname,
      avatarUrl: session.avatarUrl,
      token: session.token,
      t1: session.t1,
      sessionId: session.sessionId,
      lastUsedAt: lastUsedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'nickname': nickname,
    'avatarUrl': avatarUrl,
    'token': token,
    't1': t1,
    'sessionId': sessionId,
    'lastUsedAt': lastUsedAt,
  };

  /// 容错解析（列表是本机自写的 JSON，但历史版本/手改/平台差异都可能让
  /// 字段类型漂移）：
  /// - `userId` 可能是 JSON 数字（酷狗接口有时下发 int 1001），统一转字符串，
  ///   否则数字 1001 与字符串 '1001' 会被当成两个账号，切号时互相覆盖；
  /// - 空串归一为空串（[isValid] 为 false，由调用方丢弃），不产生空条目；
  /// - `lastUsedAt` 缺失/非法退 0（排到最后，但仍可切）。
  factory SavedAccount.fromJson(Map<String, dynamic> json) {
    return SavedAccount(
      userId: asString(json['userId'] ?? json['userid']) ?? '',
      nickname: asString(json['nickname']),
      avatarUrl: asString(json['avatarUrl']),
      token: asString(json['token']),
      t1: asString(json['t1']),
      sessionId: asString(json['sessionId']),
      lastUsedAt: asInt(json['lastUsedAt']) ?? 0,
    );
  }
}
