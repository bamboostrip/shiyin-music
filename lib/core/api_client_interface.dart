abstract class ApiClientInterface {
  String? token;
  String? t1;
  String? sessionId;

  Future<dynamic> get(String path, [Map<String, Object?> query = const {}]);

  /// GET 并保留响应外层结构（不剥离 `data`）。
  ///
  /// 分页接口（如 `/artist/albums`）的总数/总页数与列表同级，被 [get] 的
  /// `unwrapData` 剥离后就读取不到分页元数据。真实通道 [RustApiClient]
  /// 覆写为返回原始响应；默认实现直接转发 [get]，让不关心信封结构的
  /// 简单替身也能走通上层调用（`implements` 仍需覆写）。
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    return get(path, query);
  }

  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  });

  /// POST 并保留响应外层结构（不剥离 `data`）。
  ///
  /// 需要读取顶层 `status` / `error_code` / `errcode` 判断服务端是否接受
  /// 请求的接口用这个方法。真实通道 [RustApiClient] 覆写为返回原始响应；
  /// 默认实现把 [post] 解包后的结果包装成成功信封（`status: 1`、
  /// `error_code: 0`），让不关心信封协议的简单替身也能走通上层调用。
  /// 注意：Dart 的 `implements` 不会继承这里的默认实现，实现类仍需覆写。
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    return <String, dynamic>{
      'status': 1,
      'error_code': 0,
      'data': await post(path, query: query, body: body),
    };
  }

  void close();
}
