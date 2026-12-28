import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/api_client.dart' show ApiException;
import '../core/rust_api_client.dart';
import '../models/model_parsing.dart'
    show asMap, asString, normalizeImageUrl;
import '../models/song.dart'
    show ArtistRef, NoPlayableSourceException, PlayUrl, Song;
import 'music_api.dart' show MusicApi;
import '../src/rust/api.dart' as rust;
// api.dart 只 import 不 re-export IdentifyCandidate,需直接引入声明文件
// (与 local_music_controller.dart 引 LocalSongEntry 同款做法)。
import '../src/rust/services/identify.dart' show IdentifyCandidate;

/// 采集后端接口(UI 测试可注入 fake;生产按平台选择)。
abstract class IdentifyCaptureBackend {
  /// 开始采集。[source] 仅桌面后端消费:"mic" 麦克风 / "system" 系统内录;
  /// Android 后端忽略(只有麦克风)。
  Future<void> start({String source = 'mic'});

  /// 停止并取末尾 [durationMs] 毫秒的 PCM;数据不足时返回已有部分,
  /// 完全无数据返回 null(Android 通道空缓冲即回 null,UI 层据此走空态)。
  Future<Uint8List?> stopAndCollect({int durationMs = 10000});

  /// 丢弃采集(用户取消/关页)。
  Future<void> cancel();
}

/// 听歌识曲服务:平台分流采集 PCM,识别统一走 Rust
/// (fingerprint.service,协议见 rust/src/services/identify.rs)。
///
/// - Windows/Linux:Rust cpal 采集(麦克风,或 WASAPI loopback 系统内录)
/// - Android:原生 AudioRecord 通道(原生 8000Hz 采集,免重采样)
/// - iOS/macOS/Web:不支持(Rust 引擎未接入,同响度分析的平台边界)
///
/// 采集生命周期(start/stop/cancel)由 UI 持有的 [IdentifyCaptureBackend]
/// 管理,本类只负责平台选择与候选映射,静态方法均可独立测试。
class IdentifyService {
  IdentifyService._();

  /// 入口防抖窗口:识曲页独占全局采集流(麦克风/系统内录),快速双击入口
  /// 会推出两个页面互相抢采集——后页的 start/cancel 会掐掉前页的流。
  static const Duration entryDebounce = Duration(milliseconds: 700);

  static DateTime? _lastEntryAt;

  /// 入口节流:窗口内重复调用返回 false,调用方忽略本次点击。
  static bool tryConsumeEntry() {
    final now = DateTime.now();
    final last = _lastEntryAt;
    if (last != null && now.difference(last) < entryDebounce) return false;
    _lastEntryAt = now;
    return true;
  }

  /// 死链探测的候选数上限:指纹接口正常只回 1-5 条,上限仅防御异常响应。
  static const int _deadLinkProbeLimit = 8;

  /// Android(原生通道)与桌面(Rust cpal)支持;iOS/macOS/Web 不支持。
  static bool get isSupported {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isWindows || Platform.isLinux;
  }

  /// 桌面走 Rust 采集,其余(即 Android)走原生通道。
  static bool get _useRustCapture =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// 当前平台的采集后端。仅应在 [isSupported] 为 true 的平台调用。
  static IdentifyCaptureBackend platformDefault() =>
      _useRustCapture ? _RustCaptureBackend() : _AndroidCaptureBackend();

  /// 上传 PCM 识别,返回按置信度降序的歌曲。识别失败(Rust Err/网络)
  /// 直接向上抛异常,由 UI 决定提示方式,这里不做静默兜底。
  ///
  /// 返回前按 hash 去重,并并发探测 `/song/url` 过滤死链候选(上游指纹
  /// 接口不带回可播性字段,死链只能客户端验证):无地址且非 VIP/购买
  /// 限制的候选视为死链剔除;探测本身失败(网络抖动)则保留该候选,
  /// 宁可多显示也不误杀。
  static Future<List<({Song song, double confidence})>> identify(
    RustApiClient api,
    Uint8List pcm,
  ) async {
    final candidates = await api.identify(pcm);
    var matches = _candidatesToMatches(candidates);
    matches = await _dropDeadLinks(api, matches);
    return matches;
  }

  /// 统一识曲入口：经 [MusicApi.audioMatch]（POST /audio/match，engine 解码
  /// base64 PCM 后调用与 FRB 相同的 Rust 识曲服务）上传 PCM。
  ///
  /// 响应为上游 Raw JSON（transport 可能已把 `data` 提升到根），由
  /// [parseAudioMatch] 按与 Rust `parse_candidates` 相同的规则容错解析。
  /// 成功空结果返回空列表（页面走空态）；失败信封/网络异常抛 [ApiException]
  /// （页面走错误态）。不自动回退旧 FRB 路径：两条路径调用同一个 Rust 识曲
  /// 实现，回退只会在上游失败时重复上传一次，没有额外收益。
  static Future<List<({Song song, double confidence})>> identifyWithApi(
    MusicApi api,
    List<int> pcm,
  ) async {
    final raw = await api.audioMatch(pcm);
    final candidates = parseAudioMatch(raw);
    var matches = _candidatesToMatches(candidates);
    matches = await _dropDeadLinksByApi(api, matches);
    return matches;
  }

  static List<({Song song, double confidence})> _candidatesToMatches(
    List<IdentifyCandidate> candidates,
  ) {
    final seenHashes = <String>{};
    return candidates.map(candidateToSong).where((match) {
      final hash = match.song.hash;
      if (hash.isEmpty || seenHashes.contains(hash)) return false;
      seenHashes.add(hash);
      return true;
    }).toList()
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
  }

  /// /audio/match 响应里包裹候选数组的常见字段（与 Rust parse_candidates 一致）。
  static const List<String> _wrapperArrayKeys = [
    'lists',
    'songs',
    'list',
    'items',
    'info',
  ];

  static const List<String> _errorCodeKeys = [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
  ];

  /// 与 Rust `identify::parse_candidates` 对齐的容错解析：
  /// - 失败信封（status 非 1/200、任一错误码非 0；或缺少 status/错误码但带
  ///   非空 error 文本）抛 [ApiException]，与「成功但无候选」区分；
  /// - 候选容器兼容根数组（`_asRawMap` 包成 `{'data': [...]}`）、`data` 内嵌
  ///   数组/单条对象、`lists/songs/list/items/info` 包裹字段与单条根对象；
  /// - 字段 string/number、snake_case/camelCase 混用时多候选兜底；缺 hash 的
  ///   条目、非 Map 脏数据直接跳过，解析异常不外抛。
  static List<IdentifyCandidate> parseAudioMatch(Map<String, dynamic> json) {
    if (_isFailureEnvelope(json)) {
      final message = _failureMessage(json);
      debugPrint('[IdentifyService] 识曲失败信封: ${message ?? json}');
      throw ApiException(
        message == null || message.isEmpty ? '识曲失败，请稍后重试' : '识曲失败：$message',
      );
    }
    final indexed = <(int, IdentifyCandidate)>[];
    try {
      final items = _candidateItems(json);
      for (var i = 0; i < items.length; i++) {
        try {
          final candidate = _candidateFromItem(items[i]);
          if (candidate != null) indexed.add((i, candidate));
        } catch (_) {
          // 单条脏数据跳过，不影响其余候选。
        }
      }
    } catch (error) {
      debugPrint('[IdentifyService] 解析识曲响应失败（按空处理）: $error');
      return const [];
    }
    indexed.sort((a, b) {
      final byDist = a.$2.dist.compareTo(b.$2.dist);
      return byDist != 0 ? byDist : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  static bool _isFailureEnvelope(Map<String, dynamic> json) {
    if (json.isEmpty) return false;
    final rawStatus = json['status'];
    final hasStatus =
        rawStatus != null && rawStatus.toString().trim().isNotEmpty;
    if (hasStatus) {
      final status = int.tryParse(rawStatus.toString().trim());
      if (status != 1 && status != 200) return true;
    }
    var hasErrorCode = false;
    for (final key in _errorCodeKeys) {
      final raw = json[key];
      if (raw == null || raw.toString().trim().isEmpty) continue;
      hasErrorCode = true;
      final code = int.tryParse(raw.toString().trim());
      if (code != 0) return true;
    }
    // 与 models/user_activity.isSuccessEnvelope 同口径：既无 status 也无错误码、
    // 却带非空 error 文本时按失败信封处理，避免把上游错误误判成「空数据」。
    if (!hasStatus && !hasErrorCode) {
      for (final key in const [
        'error',
        'err',
        'errmsg',
        'error_message',
        'error_msg',
      ]) {
        final raw = json[key];
        if (raw == null || raw is List || raw is Map) continue;
        if (asString(raw) != null) return true;
      }
    }
    return false;
  }

  static String? _failureMessage(Map<String, dynamic> json) {
    for (final key in const [
      'error',
      'err',
      'msg',
      'message',
      'errmsg',
      'error_message',
      'error_msg',
    ]) {
      final raw = json[key];
      if (raw == null || raw is List || raw is Map) continue;
      final text = asString(raw);
      if (text != null) return text;
    }
    for (final key in _errorCodeKeys) {
      final text = asString(json[key]);
      if (text != null) return '错误码 $text';
    }
    return null;
  }

  static List<Map<String, dynamic>> _candidateItems(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is List) return _mapItems(data);
    if (data is Map) {
      final inner = asMap(data);
      if (inner.isEmpty) return const [];
      final wrapped = _wrapperArray(inner);
      if (wrapped != null) return _mapItems(wrapped);
      return [inner];
    }
    if (json.containsKey('data')) return const [];
    final wrapped = _wrapperArray(json);
    if (wrapped != null) return _mapItems(wrapped);
    if (json.isEmpty) return const [];
    // transport 成功时可能把单条对象提升为根（并补 status=1）；无 hash 会在
    // _candidateFromItem 里被过滤。
    return [json];
  }

  static List<Map<String, dynamic>> _mapItems(List<dynamic> raw) {
    final out = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is Map) {
        final map = asMap(item);
        if (map.isNotEmpty) out.add(map);
      }
    }
    return out;
  }

  static List<dynamic>? _wrapperArray(Map<String, dynamic> obj) {
    final data = obj['data'];
    if (data is List) return data;
    for (final key in _wrapperArrayKeys) {
      final value = obj[key];
      if (value is List) return value;
    }
    return null;
  }

  static Map<String, dynamic>? _firstEntry(
    Map<String, dynamic> item,
    List<String> keys,
  ) {
    for (final key in keys) {
      final raw = item[key];
      if (raw is List && raw.isNotEmpty) {
        final first = raw.first;
        if (first is Map) {
          final map = asMap(first);
          if (map.isNotEmpty) return map;
        }
      } else if (raw is Map) {
        final map = asMap(raw);
        if (map.isNotEmpty) return map;
      }
    }
    return null;
  }

  /// 字符串/数字双兜底取值；空白字符串视为缺失。多候选 key 按顺序取首个非空。
  static String _field(Map<String, dynamic> item, List<String> keys) {
    for (final key in keys) {
      final raw = item[key];
      if (raw == null) continue;
      if (raw is String) {
        final text = raw.trim();
        if (text.isNotEmpty) return text;
      } else if (raw is int) {
        return raw.toString();
      } else if (raw is num) {
        if (raw.isFinite) {
          return raw == raw.truncateToDouble()
              ? raw.toInt().toString()
              : raw.toString();
        }
      }
    }
    return '';
  }

  static String _fieldWithFallback(
    Map<String, dynamic> item,
    List<String> keys,
    Map<String, dynamic>? fallback,
    List<String> fallbackKeys,
  ) {
    final direct = _field(item, keys);
    if (direct.isNotEmpty) return direct;
    if (fallback == null) return '';
    return _field(fallback, fallbackKeys);
  }

  /// 时长(毫秒)：兼容整数、浮点与数字字符串；字段顺序与 Rust duration_ms 一致。
  static int _durationMs(Map<String, dynamic> item) {
    for (final key in const [
      'timelength',
      'timelength_128',
      'duration',
      'duration_ms',
      'durationMs',
    ]) {
      final raw = item[key];
      if (raw == null) continue;
      final value = raw is num
          ? raw.toDouble()
          : double.tryParse(raw.toString().trim());
      if (value != null && value.isFinite) return value.round();
    }
    return 0;
  }

  /// 匹配距离(0~1，越小越准)；缺失/非法按最差 1.0 处理。
  static double _dist(Map<String, dynamic> item) {
    final raw = item['dist'];
    final value = raw is num
        ? raw.toDouble()
        : (raw == null ? null : double.tryParse(raw.toString().trim()));
    if (value == null || !value.isFinite) return 1.0;
    return value.clamp(0.0, 1.0).toDouble();
  }

  static IdentifyCandidate? _candidateFromItem(Map<String, dynamic> item) {
    final hash320 = _field(item, const ['hash_320', 'hash320']);
    final hashFlac = _field(item, const ['hash_flac', 'hashFlac']);
    // .NET MapToSongItem 兜底顺序：Hash128 → Hash320 → HashFlac。
    final directHash = _field(item, const [
      'hash',
      'hash_128',
      'hash128',
      'FileHash',
      'file_hash',
      'fileHash',
    ]);
    final hash = directHash.isNotEmpty
        ? directHash
        : (hash320.isNotEmpty ? hash320 : hashFlac);
    if (hash.isEmpty) return null;

    final album = _firstEntry(item, const ['album', 'albums']);
    final albumName = _fieldWithFallback(
      item,
      const ['albumname', 'album_name', 'albumName'],
      album,
      const ['albumname', 'album_name', 'albumName', 'name'],
    );
    final albumId = _fieldWithFallback(
      item,
      const ['album_id', 'albumid', 'albumId'],
      album,
      const ['albumid', 'album_id', 'albumId', 'id'],
    );
    final cover = _fieldWithFallback(
      item,
      const [
        'union_cover',
        'unionCover',
        'sizable_cover',
        'sizableCover',
        'cover',
        'img',
      ],
      album,
      const ['img', 'cover', 'union_cover', 'sizable_cover'],
    );
    final authors = _firstEntry(item, const ['authors', 'author']);
    final singer = _fieldWithFallback(
      item,
      const [
        'singername',
        'singer_name',
        'singerName',
        'author_name',
        'authorName',
        'singer',
      ],
      authors,
      const [
        'author_name',
        'authorName',
        'author',
        'name',
        'singer_name',
        'singername',
        'singer',
      ],
    );
    final name = _field(item, const [
      'songname',
      'song_name',
      'songName',
      'filename',
      'file_name',
      'fileName',
      'name',
      'title',
    ]);
    final albumAudioId = _field(item, const [
      'album_audio_id',
      'albumAudioId',
      'mixsongid',
      'mix_song_id',
      'mixSongId',
      'audio_id',
      'audioId',
    ]);

    return IdentifyCandidate(
      name: name,
      singer: singer,
      hash: hash,
      albumAudioId: albumAudioId,
      albumId: albumId,
      albumName: albumName,
      cover: cover,
      durationMs: _durationMs(item),
      dist: _dist(item),
      hash320: hash320,
      hashFlac: hashFlac,
    );
  }

  /// 并发探测候选的可播性,剔除死链(见 [identify] 文档)。
  static Future<List<({Song song, double confidence})>> _dropDeadLinks(
    RustApiClient api,
    List<({Song song, double confidence})> matches,
  ) => _filterDeadLinks(matches, (song) => _isPlayable(api, song));

  /// engine 路径的死链探测：经 [MusicApi.songUrl] 查询播放地址。
  static Future<List<({Song song, double confidence})>> _dropDeadLinksByApi(
    MusicApi api,
    List<({Song song, double confidence})> matches,
  ) => _filterDeadLinks(matches, (song) => _isPlayableByApi(api, song));

  static Future<List<({Song song, double confidence})>> _filterDeadLinks(
    List<({Song song, double confidence})> matches,
    Future<bool> Function(Song song) probeSong,
  ) async {
    if (matches.isEmpty) return matches;
    final probe = matches.take(_deadLinkProbeLimit).toList();
    final playable = await Future.wait(
      probe.map((match) => probeSong(match.song)),
    );
    final dead = <int>{};
    for (var i = 0; i < probe.length; i++) {
      if (!playable[i]) dead.add(i);
    }
    if (dead.isEmpty) return matches;
    debugPrint('[IdentifyService] 过滤 ${dead.length} 条死链候选');
    return [
      for (var i = 0; i < matches.length; i++)
        if (i >= probe.length || !dead.contains(i)) matches[i],
    ];
  }

  /// 单个候选可播性探测:有任意 url 即可播;无 url 但带 VIP/购买限制的
  /// 不是死链(受限曲库,保留);探测抛异常(网络等)按可播处理(不误杀)。
  static Future<bool> _isPlayable(RustApiClient api, Song song) async {
    try {
      final json = await api.get('/song/url', {
        'hash': song.hash,
        'album_id': song.albumId,
        'album_audio_id': song.albumAudioId,
      });
      if (json is! Map) return true;
      final playUrl = PlayUrl.fromJson(Map<String, dynamic>.from(json));
      return playUrl.url.isNotEmpty || playUrl.privStatus != 0;
    } catch (_) {
      return true;
    }
  }

  /// engine 路径的单个候选可播性探测：songUrl 成功时无地址且无 VIP/购买限制
  /// 视为死链；抛异常（网络/VIP 限制/失败信封）按可播处理，不误杀候选。
  static Future<bool> _isPlayableByApi(MusicApi api, Song song) async {
    try {
      final playUrl = await api.songUrl(song);
      return playUrl.url.isNotEmpty || playUrl.privStatus != 0;
    } on NoPlayableSourceException {
      // 与 _isPlayable 解析原始响应的口径一致：无地址且无 VIP/购买限制
      // 的确定性无源结果是死链。只有真正的探测异常才保守保留候选。
      return false;
    } catch (_) {
      return true;
    }
  }

  /// 候选 → 可播放 Song(纯函数)。置信度 = 1 - dist(dist 是上游匹配
  /// 距离,0~1 越小越准;钳制防脏数据算出负置信度)。
  static ({Song song, double confidence}) candidateToSong(
    IdentifyCandidate c,
  ) {
    final song = Song(
      // 生成层对酷狗指纹接口字段做了别名兜底,缺省为空串:无
      // albumAudioId 时用 hash 兜底 id,保证候选始终可被播放链路定位。
      id: c.albumAudioId.isNotEmpty ? c.albumAudioId : c.hash,
      title: c.name.isNotEmpty ? c.name : '未知歌曲',
      artist: c.singer.isNotEmpty ? c.singer : '未知艺人',
      hash: c.hash,
      albumId: c.albumId.isNotEmpty ? c.albumId : null,
      albumAudioId: c.albumAudioId.isNotEmpty ? c.albumAudioId : null,
      albumName: c.albumName.isNotEmpty ? c.albumName : null,
      coverUrl: c.cover.isNotEmpty ? _normalizeCover(c.cover) : null,
      duration: c.durationMs > 0 ? Duration(milliseconds: c.durationMs) : null,
      artists: c.singer.isNotEmpty
          ? [ArtistRef(id: '', name: c.singer)]
          : const [],
    );
    return (song: song, confidence: 1.0 - c.dist.clamp(0.0, 1.0));
  }

  /// 酷狗指纹接口返回的封面常是图床相对路径(Rust 侧取自
  /// union_cover/sizable_cover/cover/img,与搜索接口同源),补前缀;
  /// 完整 URL 原样保留。sizable_cover 常带 {size} 占位符,占位符清洗
  /// 复用 model_parsing.normalizeImageUrl,不复制第二份逻辑。
  static String _normalizeCover(String raw) {
    final url = raw.startsWith('http') ? raw : 'https://imge.kugou.com/$raw';
    // normalizeImageUrl 签名返回 String?(null 入 → null 出),这里入参
    // 必非 null,结果也必非 null,用 ! 收窄。
    return normalizeImageUrl(url)!;
  }
}

/// 桌面 Rust 采集后端(cpal 采集 + 环形缓冲,生成函数 Err 时抛异常,
/// Dart 不再包一层 try)。
class _RustCaptureBackend implements IdentifyCaptureBackend {
  @override
  Future<void> start({String source = 'mic'}) {
    debugPrint('[IdentifyService] _RustCaptureBackend.start(source: $source)');
    return rust.identifyStartCapture(source: source);
  }

  @override
  Future<Uint8List?> stopAndCollect({int durationMs = 10000}) async {
    debugPrint('[IdentifyService] _RustCaptureBackend.stopAndCollect(durationMs: $durationMs)');
    try {
      final pcm = await rust.identifyCaptureSnapshot(durationMs: durationMs);
      debugPrint('[IdentifyService] _RustCaptureBackend 收到 PCM 大小: ${pcm.length} 字节');
      return pcm;
    } finally {
      await rust.identifyCancelCapture();
    }
  }

  @override
  Future<void> cancel() {
    debugPrint('[IdentifyService] _RustCaptureBackend.cancel()');
    return rust.identifyCancelCapture();
  }
}

/// Android 原生 AudioRecord 采集后端(通道实现见
/// android/.../AudioCaptureHandler.kt)。
class _AndroidCaptureBackend implements IdentifyCaptureBackend {
  static const _channel = MethodChannel('shiyin_music/audio_capture');

  @override
  Future<void> start({String source = 'mic'}) async {
    // 先确保 RECORD_AUDIO 运行时权限,拒绝则抛错让 UI 提示去设置页。
    final granted = await _channel.invokeMethod<bool>('requestPermission');
    if (granted != true) {
      throw Exception('麦克风权限未授权');
    }
    await _channel.invokeMethod<dynamic>('start');
  }

  @override
  Future<Uint8List?> stopAndCollect({int durationMs = 10000}) =>
      _channel.invokeMethod<Uint8List>('stop', {'durationMs': durationMs});

  @override
  Future<void> cancel() => _channel.invokeMethod<dynamic>('cancel');
}
