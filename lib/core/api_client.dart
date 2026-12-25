class ApiException implements Exception {
  ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// 失败信封判定：status 非 1/200，或任一错误码字段非 0 即视为失败。
///
/// 失败响应同样可能带 `data: {}` / `data: []`（如风控/限流时的空壳），
/// 若只看 `data is Map/List` 就解包，会把失败信封展平成空表，上层既看不到
/// status 也看不到 errcode，只能误判为「成功但无数据」。
bool isFailureEnvelope(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  if (rawStatus != null && rawStatus.toString().trim().isNotEmpty) {
    final status = int.tryParse(rawStatus.toString().trim());
    if (status != 1 && status != 200) return true;
  }
  for (final key in const [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
  ]) {
    final raw = json[key];
    if (raw == null || raw.toString().trim().isEmpty) continue;
    final code = int.tryParse(raw.toString().trim());
    if (code != 0) return true;
  }
  return false;
}

dynamic unwrapData(dynamic json) {
  if (json is Map<String, dynamic>) {
    final data = json['data'];
    // 仅当 data 是结构化数据（Map/List）且外层不是失败信封时才解包；
    // 失败信封必须原样保留 status/err_code 供上层识别与重试。
    if ((data is Map || data is List) && !isFailureEnvelope(json)) {
      return data;
    }
  }
  return json;
}
