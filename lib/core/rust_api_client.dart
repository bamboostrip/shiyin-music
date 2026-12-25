import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
// ExternalLibrary 只在「自定义加载方式」时用，属 frb 的 generated 接口面
// （默认的 RustLib.init() 内部也走它）。
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:path_provider/path_provider.dart';

import '../src/rust/api.dart';
import '../src/rust/frb_generated.dart';
// api.dart 只 import 不 re-export IdentifyCandidate,需直接引入声明文件
// (与 local_music_controller.dart 引 LocalSongEntry 同款做法)。
import '../src/rust/services/identify.dart' show IdentifyCandidate;
import 'api_client.dart';
import 'api_client_interface.dart';

/// 后台 isolate 解析用回调：必须是顶层/静态函数才能跨 isolate 发送
/// （jsonDecode 自带 reviver 命名参数，签名不满足 compute 的要求）。
Future<dynamic> _decodeJsonOffThread(String body) => jsonDecode(body);

class RustApiClient implements ApiClientInterface {
  RustApiClient._(this._engine);

  static RustApiClient? _instance;
  final Engine _engine;

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  static Future<RustApiClient> getInstance() async {
    if (_instance != null) return _instance!;
    final initWatch = Stopwatch()..start();
    // iOS 的 Rust 引擎以静态库形式链入 Runner 主二进制（见 project.pbxproj
    // 里 Runner target 的 OTHER_LDFLAGS），不是随 App 分发的 dylib/framework。
    // frb 默认的 loader 按 `libkugou_engine.dylib` → `rust_builder.framework`
    // → `kugou_engine.framework` 顺序 dlopen，iOS 上三者都不存在；改用
    // DynamicLibrary.process() 在当前进程（即主二进制）的符号表里解析。
    // 其余平台保持默认加载逻辑不变。
    await RustLib.init(
      externalLibrary: Platform.isIOS ? ExternalLibrary.process(
        iKnowHowToUseIt: true,
      ) : null,
    );
    debugPrint('[startup] RustLib.init +${initWatch.elapsedMilliseconds}ms');
    final dirWatch = Stopwatch()..start();
    final dir = await getApplicationSupportDirectory();
    debugPrint(
      '[startup] Rust support 目录 +${dirWatch.elapsedMilliseconds}ms',
    );
    final engineWatch = Stopwatch()..start();
    final engine = await createEngine(dataDir: dir.path);
    debugPrint(
      '[startup] Rust createEngine +${engineWatch.elapsedMilliseconds}ms',
    );
    _instance = RustApiClient._(engine);
    return _instance!;
  }

  @override
  Future<dynamic> get(String path, [Map<String, Object?> query = const {}]) {
    return _request('GET', path, query, null);
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) {
    return _request('GET', path, query, null, unwrap: false);
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) {
    return _request('POST', path, query, body);
  }

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) {
    return _request('POST', path, query, body, unwrap: false);
  }

  /// 播放主链路统一超时：Rust 引擎弱网下可能不返回，不加超时 playSong
  /// 会无限挂起，智能降级/重试拿不到错误。取 20s 给长尾留余量；
  /// 超时转为 408 ApiException 进正常错误处理链。
  static const Duration defaultRequestTimeout = Duration(seconds: 20);

  /// 听歌识曲（POST /audio/match）专用超时：PCM 上传指纹比对耗时远超普通
  /// 请求（旧 FRB 路径特意不加超时，Rust 识曲上传约 2–15s，10s PCM 经
  /// base64 约 213KB）；沿用 20s 会在弱网误杀，放宽到 90s。
  static const Duration audioMatchTimeout = Duration(seconds: 90);

  /// 路径级请求超时：`/audio/match` 使用 [audioMatchTimeout]，其余路径统一
  /// [defaultRequestTimeout]。抽成静态纯函数便于单测覆盖。
  static Duration timeoutForPath(String path) =>
      path.trim() == '/audio/match' ? audioMatchTimeout : defaultRequestTimeout;

  /// 超过该长度的响应体交给后台 isolate 解析。大响应（电台分类目录等
  /// 可达数百 KB）在主 isolate 上 jsonDecode 会同步卡住 UI 线程数百毫秒，
  /// 刷新期间帧率掉光（顶部均衡器动画冻结直到刷新结束才弹出）。小响应
  /// 仍就地解析，省去 isolate 启动的固定开销。
  static const int _offThreadDecodeThreshold = 32 * 1024;

  /// 大响应在后台 isolate 解析，避免阻塞 UI 线程；解析结果为纯
  /// JSON 值（Map/List/String/num/bool/null），可跨 isolate 传输。
  Future<dynamic> _decodeBody(String body) async {
    if (body.length < _offThreadDecodeThreshold) {
      return jsonDecode(body);
    }
    try {
      return await compute(_decodeJsonOffThread, body);
    } catch (_) {
      // isolate 启动/传输异常时退回主 isolate 解析，保证接口可用性。
      return jsonDecode(body);
    }
  }

  Future<dynamic> _request(
    String method,
    String path,
    Map<String, Object?> query,
    Map<String, Object?>? body, {
    bool unwrap = true,
  }) async {
    final queryJson = jsonEncode(
      query.map((k, v) => MapEntry(k, v?.toString() ?? '')),
    );
    final bodyJson = body != null ? jsonEncode(body) : null;

    try {
      final result = await engineRequest(
        engine: _engine,
        method: method,
        path: path,
        query: queryJson,
        body: bodyJson,
      ).timeout(timeoutForPath(path));
      if (result.isEmpty || result == 'null') return null;
      final decoded = await _decodeBody(result);
      return unwrap ? unwrapData(decoded) : decoded;
    } on TimeoutException {
      throw ApiException('请求超时，请检查网络后重试', statusCode: 408);
    } catch (e) {
      throw ApiException(e.toString(), statusCode: 500);
    }
  }

  void setSession(String? userid, String? token, String? t1) {
    this.token = token;
    this.t1 = t1;
    engineSetSession(
      engine: _engine,
      userid: userid ?? '',
      token: token ?? '',
      t1: t1 ?? '',
    );
  }

  /// 听歌识曲:上传 8000Hz/16bit/单声道 PCM,返回按匹配度降序的候选。
  /// 透传 Rust identifyMusic(Err 会抛异常,由上层处理),不包 try、不加
  /// 超时——指纹上传比对耗时远超普通请求,复用 defaultRequestTimeout(20s)
  /// 会误杀（engine /audio/match 路径已由 [timeoutForPath] 放宽到 90s）。
  Future<List<IdentifyCandidate>> identify(Uint8List pcm) =>
      identifyMusic(engine: _engine, pcm: pcm);

  @override
  void close() {}
}
