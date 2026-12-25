part of 'music_api.dart';

/// 登录提示文案。
const _registerHint = '若没有账号请先在酷狗音乐概念版App注册';

/// `/login/token` 明确判定当前登录态失效。
///
/// 继承 [ApiException] 且固定 `statusCode: 401`：切号路径已有「401/403 →
/// 回滚并提示登录态失效」的分支；独立类型让 [AuthController.restore] 能区分
/// **服务端明确判定失效**（清理本地会话）与**网络/超时等临时失败**（保留本地
/// 会话继续尝试）。旧实现不校验 `/login/token` 响应，业务失败信封会被当成
/// 「成功但凭证为空」，进而把本地会话写成空（冷启动静默登出）。
class SessionExpiredException extends ApiException {
  SessionExpiredException([super.message = '登录状态已失效，请重新登录'])
    : super(statusCode: 401);
}

/// 登录 / 会话 / 用户资料 / 会员权益。
mixin _MusicApiAuth on _MusicApiBase {
  void setSession(LoginSession? session) {
    if (session == null) {
      _client.token = null;
      _client.t1 = null;
      _client.sessionId = null;
      if (_client case RustApiClient rust) {
        rust.setSession(null, null, null);
      }
      return;
    }
    _client.token = session.token;
    _client.t1 = session.t1;
    final sid = session.sessionId;
    if (sid != null && sid.isNotEmpty) {
      _client.sessionId = sid;
    }
    if (_client case RustApiClient rust) {
      rust.setSession(session.userId, session.token, session.t1);
    }
  }

  /// 只清客户端上属于「上一个账号」的 session key。
  ///
  /// 「添加账号」时用：多账号下 `_client.sessionId` 仍是当前账号的，紧接着的
  /// [loginWithPhone] 会拿它当新会话的 sessionId 返回，于是 B 的会话、保存
  /// 条目、活动键都写着 A 的会话 key。
  ///
  /// 刻意不等价于 `setSession(null)`：那会把 token/t1 一起清掉、还通知 Rust
  /// 层作废会话，正在用的当前账号会被直接废掉（短信登录失败/要求选账号时
  /// 用户就退回未登录了）。这里只动 sessionId 这一个字段。
  void clearClientSessionId() {
    _client.sessionId = null;
  }

  Future<void> sendLoginCode(String mobile) async {
    final json = asMap(
      await _client.post('/captcha/sent', query: {'mobile': mobile}),
    );
    if (!_isSuccess(json)) {
      throw ApiException('发送验证码失败，$_registerHint${_failureSuffix(json)}');
    }
  }

  Future<PhoneLoginResult> loginWithPhone({
    required String mobile,
    required String code,
    String? userId,
  }) async {
    final json = asMap(
      await _client.post(
        '/login/cellphone',
        body: {
          'mobile': mobile,
          'code': code,
          if (userId != null && userId.isNotEmpty) 'userId': userId,
        },
      ),
    );
    // 先解析候选账号：多账号选择必须真的拿到账号，否则 PhoneLoginResult 的
    // requiresUserSelection 为 false，调用方会拿 null session 走成功分支。
    final accounts = asList(json['accounts'])
        .whereType<Map>()
        .map((item) => MobileLoginAccount.fromJson(asMap(item)))
        .where((item) => item.userId.isNotEmpty)
        .toList();
    if (_requiresUserSelection(json) && accounts.isNotEmpty) {
      return PhoneLoginResult.accountSelection(
        accounts: accounts,
        message:
            asString(json['message']) ?? asString(json['msg']) ?? '请选择需要登录的账号',
        errorCode: asInt(json['errorCode'] ?? json['error_code']),
      );
    }
    if (!_isSuccess(json)) {
      // 34175 但没有可用账号：真实原因是账号列表缺失/不可用，
      // 不能再提示「没有账号请先注册」，否则会误导用户去注册。
      if (asInt(json['errorCode'] ?? json['error_code']) == 34175) {
        throw ApiException('该手机号绑定了多个账号，但未能获取账号列表，请稍后重试');
      }
      throw ApiException('登录失败，$_registerHint${_failureSuffix(json)}');
    }
    final session = LoginSession.fromJson(json);
    return PhoneLoginResult.success(
      LoginSession(
        userId: session.userId,
        token: session.token,
        t1: session.t1,
        sessionId: _client.sessionId,
      ),
    );
  }

  Future<LoginSession> refreshToken() async {
    final json = asMap(await _client.post('/login/token'));
    final status = asInt(json['status']);
    final errorCode = asInt(json['error_code'] ?? json['errcode']);
    final okStatus = status == null || status == 1 || status == 200;
    final okCode = errorCode == null || errorCode == 0;
    if (!okStatus || !okCode) {
      throw SessionExpiredException('登录状态已失效，请重新登录${_failureSuffix(json)}');
    }
    final session = LoginSession.fromJson(json);
    final token = session.token;
    if (token == null || token.isEmpty) {
      if (status == null && errorCode == null) {
        // 既没有信封状态也没有 token：空响应/协议异常，按临时失败处理，
        // 避免一次畸形响应被误判成登录失效而清掉本地会话。
        throw ApiException('登录刷新响应异常，请稍后重试', statusCode: 500);
      }
      throw SessionExpiredException();
    }
    return LoginSession(
      userId: session.userId,
      token: token,
      t1: session.t1,
      sessionId: _client.sessionId,
    );
  }

  Future<void> logout() async {
    await _client.post('/login/logout');
  }

  Future<QrCodeInfo> getQrCode() async {
    final json = asMap(await _client.get('/login/qr/key'));
    return QrCodeInfo.fromJson(json);
  }

  Future<QrCheckResult> checkQrStatus(String key) async {
    final json = asMap(await _client.get('/login/qr/check', {'key': key}));
    return QrCheckResult.fromJson(json);
  }

  Future<UserProfile> userDetail() async {
    final json = asMap(await _client.get('/user/detail'));
    return UserProfile.fromJson(json);
  }

  Future<VipReceiveHistory> vipReceiveHistory() async {
    final json = asMap(await _client.get('/youth/month/vip/record'));
    return VipReceiveHistory.fromJson(json);
  }

  Future<UserVipInfo> userVipDetail() async {
    final json = asMap(await _client.get('/user/vip/detail'));
    return UserVipInfo.fromJson(json);
  }

  Future<OneDayVipResult> dailyVip() async {
    final json = asMap(await _client.get('/youth/day/vip'));
    return OneDayVipResult.fromJson(json);
  }

  Future<UpgradeVipResult> upgradeVipReward() async {
    final json = asMap(await _client.get('/youth/day/vip/upgrade'));
    return UpgradeVipResult.fromJson(json);
  }

  /// 服务端当前时间（`POST /server/now`）。
  ///
  /// Rust 成功时会把 `data` 提升为根，标量 `data` 经通道解包后会变成裸
  /// `num`/`String`；直接 `asMap` 会退化成空表导致校时永远回退本机时间。
  /// 这里把标量包装成 `{'time': raw}`、裸 `List` 包装成 `{'data': raw}`；
  /// Map（含失败信封）原样保留，供上层 [ServerClock] 解析或识别失败。
  Future<Map<String, dynamic>> serverNow() async {
    final raw = await _client.post('/server/now');
    if (raw is Map) return asMap(raw);
    if (raw is num || raw is String) return <String, dynamic>{'time': raw};
    if (raw is List) return <String, dynamic>{'data': raw};
    return _asRawMap(raw);
  }

  /// 设备注册（`GET /register/dev`）：已注册或注册成功返回 true。
  Future<bool> registerDev() async {
    final raw = await _client.get('/register/dev');
    if (raw is bool) return raw;
    final json = asMap(raw);
    if (json.isNotEmpty) {
      final value = json.containsKey('data') ? json['data'] : json;
      return value is Map ? false : asBool(value) ?? false;
    }
    return asBool(raw) ?? false;
  }

  /// 查询服务端听歌等级累计时长（秒）。
  ///
  /// `POST /listen/timeadd` 不带参数时为查询模式。兼容 .NET
  /// `GradeInfoModel.EffectiveListenSeconds` 语义：优先取 `d_sec`（秒），
  /// 缺失或无效时回退到 `duration`（分钟）× 60；未登录或响应无效时返回 null。
  Future<int?> listeningGradeSeconds() async {
    final json = asMap(await _client.postEnvelope('/listen/timeadd'));
    if (!_gradeResponseAccepted(json)) return null;
    // Rust 通道的 api_response::parse 会把成功的 `data` 提升为顶层并注入
    // status/error_code，而 Dart ApiClient.postEnvelope 保留原始信封；两处
    // 都要兼容，否则真机查询基线恒为 null、上报永远不会发出。
    final data = asMap(json['data']);
    final dSec =
        _nonNegativeInt(data['d_sec']) ?? _nonNegativeInt(json['d_sec']);
    if (dSec != null) return dSec;
    final durationMinutes =
        _nonNegativeInt(data['duration']) ??
        _nonNegativeInt(json['duration']);
    if (durationMinutes != null) return durationMinutes * 60;
    return null;
  }

  /// 解析非负整数；支持数字与数字字符串，负数或非法值返回 null。
  int? _nonNegativeInt(Object? value) {
    if (value == null || value is bool) return null;
    final parsed = value is num
        ? value.toInt()
        : int.tryParse(value.toString().trim()) ??
              double.tryParse(value.toString().trim())?.toInt();
    if (parsed == null || parsed < 0) return null;
    return parsed;
  }

  /// 上报本次新增听歌时长（上报模式）。
  ///
  /// `d_sec` 为服务端基线累计秒数，`diff_sec` 为本次新增秒数，两者必须同时
  /// 传入才会进入上报模式（无参只查询不累加）。返回服务端是否接受本次入账。
  Future<bool> reportListeningTime({
    required int baselineSeconds,
    required int deltaSeconds,
  }) async {
    final json = asMap(
      await _client.postEnvelope(
        '/listen/timeadd',
        query: {'d_sec': baselineSeconds, 'diff_sec': deltaSeconds},
      ),
    );
    return _gradeResponseAccepted(json);
  }

  /// 外层信封是否表示服务端接受了本次请求。
  ///
  /// `status` 为 0 或 >=400、`error_code`/`errcode` 非 0 均视为拒绝；
  /// 空响应（未登录/协议异常）同样不接受。
  bool _gradeResponseAccepted(Map<String, dynamic> json) {
    if (json.isEmpty) return false;
    final status = asInt(json['status']);
    if (status != null && (status == 0 || status >= 400)) return false;
    final errorCode = asInt(json['error_code']) ?? asInt(json['errcode']);
    if (errorCode != null && errorCode != 0) return false;
    return true;
  }

  bool _isSuccess(Map<String, dynamic> json) {
    return asInt(json['status']) == 1;
  }

  bool _requiresUserSelection(Map<String, dynamic> json) {
    final requiresUserSelection = json['requiresUserSelection'];
    if (requiresUserSelection is bool) {
      return requiresUserSelection;
    }
    final errorCode = asInt(json['errorCode'] ?? json['error_code']);
    final accounts = asList(json['accounts']);
    return errorCode == 34175 && accounts.isNotEmpty;
  }

  String _failureSuffix(Map<String, dynamic> json) {
    final message =
        asString(json['msg']) ??
        asString(json['message']) ??
        asString(json['errmsg']) ??
        asString(json['error']) ??
        asString(json['error_msg']);
    if (message != null) {
      return '：$message';
    }

    final errorCode =
        asString(json['error_code']) ??
        asString(json['errcode']) ??
        asString(json['code']);
    if (errorCode != null) {
      return '（错误码：$errorCode）';
    }

    return '';
  }
}
