import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import '../models/music_models.dart';
import '../services/audio_file_format.dart';
import '../services/desktop_system_integration.dart';
import '../services/download_metadata_writer.dart';
import '../services/download_service.dart';
import '../services/lyric_cache_service.dart';
import '../services/music_api.dart';
import '../services/path_utils.dart';
import '../ui/widgets/toast.dart';

/// 下载状态枚举。
enum DownloadStatus { notDownloaded, downloading, downloaded, failed }

/// 批量下载结果统计。
class BatchDownloadResult {
  const BatchDownloadResult({
    required this.enqueued,
    required this.skipped,
    required this.failed,
  });

  /// 成功加入下载队列的歌曲数。
  final int enqueued;

  /// 跳过的歌曲数（已下载或已在下载中）。
  final int skipped;

  /// 加入队列失败（无播放地址/网络错误）的歌曲数。
  final int failed;

  /// 已加入队列（含已下载与失败）的总处理数量。
  int get total => enqueued + skipped + failed;
}

/// 已下载文件修复（旧库迁移）的汇总。
///
/// 只服务「字节判型 → 扩展名纠正 → 写标签 → 媒体库扫描」这条收尾链路，
/// 不涉及重新下载：失败条目原文件与索引都保持不动，可直接重试。
class DownloadRepairResult {
  const DownloadRepairResult({
    required this.total,
    required this.repaired,
    required this.renamed,
    required this.skipped,
    required this.failed,
  });

  static const empty = DownloadRepairResult(
    total: 0,
    repaired: 0,
    renamed: 0,
    skipped: 0,
    failed: 0,
  );

  /// 本轮参与修复的已下载条目数。
  final int total;

  /// 成功补写标签（可能伴随扩展名纠正）的条目数。
  final int repaired;

  /// 其中扩展名按真实编码改过名的条目数。
  final int renamed;

  /// 跳过数：在播、文件缺失、认不出编码（AAC/APE/WAV 等）、修复期间条目被
  /// 删/重下。
  final int skipped;

  /// 失败数：读/写/改名抛错，或标签实际没写进去（writer 把异常吞成
  /// `tagsWritten: false`）。原文件与索引不变，可重试。
  final int failed;
}

/// 下载条目。
class DownloadEntry {
  const DownloadEntry({
    required this.song,
    required this.quality,
    required this.status,
    this.progress = 0,
    this.filePath,
    this.error,
    this.downloadedAt,
  });

  final Song song;
  final AudioQuality quality;
  final DownloadStatus status;
  final double progress;
  final String? filePath;
  final String? error;
  final DateTime? downloadedAt;

  DownloadEntry copyWith({
    DownloadStatus? status,
    double? progress,
    String? filePath,
    String? error,
    DateTime? downloadedAt,
  }) {
    return DownloadEntry(
      song: song,
      quality: quality,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      filePath: filePath ?? this.filePath,
      error: error,
      downloadedAt: downloadedAt ?? this.downloadedAt,
    );
  }
}

/// 播放缓存条目。
class PlayCacheEntry {
  const PlayCacheEntry({
    required this.cacheKey,
    required this.song,
    required this.quality,
    required this.filePath,
    required this.size,
    required this.cachedAt,
  });

  final String cacheKey;
  final Song song;
  final AudioQuality quality;
  final String filePath;
  final int size;
  final DateTime cachedAt;
}

/// 下载与播放缓存控制器。
///
/// 管理用户主动下载（持久目录）和播放缓存（临时目录）。
/// 下载状态通过 [DownloadStatus] + [entryFor] 查询，UI 用 AnimatedBuilder 监听。
class DownloadController extends ChangeNotifier {
  DownloadController(this._service, this._api);

  final DownloadService _service;
  final MusicApi _api;

  static const _downloadsIndexKey = 'shiyin_downloads_index';
  static const _playCacheIndexKey = 'shiyin_play_cache_index';
  static const _playCacheLimitKey = 'settings.play_cache_limit';
  static const _playLosslessCacheLimitKey =
      'settings.play_lossless_cache_limit';

  /// 下载时是否额外留一份同名 `.lrc`（默认关）。
  ///
  /// 关着也会在「标签写不进去」（不支持的编码/文件被占用）时兜底落 `.lrc`；
  /// 开着则无条件落一份，方便拷到车机/U 盘给第三方播放器用。
  static const _saveLyricsFileKey = 'settings.download_save_lyrics_file';

  /// 下载音质覆盖值：缺失或 `'follow'` = 跟随播放音质。
  ///
  /// 值取 [AudioQuality.apiValue]（`128` / `320` / `flac`）。脏值一律按
  /// 「跟随」处理（见 [_parseDownloadQuality]），避免手改/旧数据把下载
  /// 锁死在某档后用户找不到恢复入口。
  static const downloadQualityKey = 'settings.download_quality';

  /// 归一化 hash（下载识别键）：`trim + 小写`。
  ///
  /// 同一首歌在不同入口（歌单导入、搜索、云盘、历史恢复）返回的 hash
  /// 大小写/首尾空格可能不一致；旧实现按原始 hash 存/查索引，导致
  /// 「明明已下载却被判未下载而走网络」（歌单导入链路
  /// `playlist_import_service` 已用小写 hash 比对）。Song.hash 本身必须
  /// 保留原始值（播放地址等接口靠它请求），因此只归一索引键，不改 Song。
  static String _normalizeHash(String hash) => hash.trim().toLowerCase();

  /// 歌曲在下载索引里的 key（见 [_normalizeHash]）。
  String _downloadKey(Song song) => _normalizeHash(song.hash);

  final Map<String, DownloadEntry> _downloads = {}; // key = 归一 hash
  final Map<String, PlayCacheEntry> _playCache = {}; // key = hash_quality
  // 同曲索引：归一 hash -> cacheKey 集合，避免 AnyQuality 查询时 O(n) 全表
  // 扫描 + 逐条 existsSync。内存增量仅为 key 字符串引用复用
  // （Song/路径对象本身不复制），千条约几十 KB，车机可忽略。
  final Map<String, Set<String>> _playCacheByHash = {};
  bool _initialized = false;

  /// 在途播放缓存任务（cacheKey 去重）：同一首歌重复触发缓存时直接跳过，
  /// 避免并发任务争抢同一个 .part 文件（service 层同键去重是第二道兜底）。
  final Set<String> _inFlightCacheKeys = {};

  /// 桌面下载完成通知（仅桌面形态由 main.dart 注入；移动端/车机为 null，
  /// 全部通知逻辑零开销跳过）。
  DesktopDownloadNotifier? desktopNotifier;

  /// 代际：clearAll 时递增，在途传输与批量 worker 凭此丢弃过期结果，
  /// 避免清空后复活 failed/downloaded 条目。
  int _generation = 0;

  /// 控制器是否已销毁。地址解析（最多 20s）与文件传输（分钟级）期间
  /// 可能跨 dispose 存活，回调里凭此不再写回条目、不再 notifyListeners
  /// （对已 dispose 的 ChangeNotifier，debug 构建会抛 used after being
  /// disposed）。_generation 只服务 clearAllDownloads，不服务 dispose。
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 在播本地路径提供方（main.dart 注入 player 的当前歌曲路径）。
  /// 清理/裁剪时保护该文件，避免播一半被删导致后续 Range 404。
  String? Function()? playingPathProvider;

  int _playCacheLimit = 300 * 1024 * 1024; // 默认 300MB（有损缓存池）
  int get playCacheLimit => _playCacheLimit;

  /// 无损播放缓存独立预算（默认 800MB）。
  int _playLosslessCacheLimit = AppConfig.playLosslessCacheMaxBytes;
  int get playLosslessCacheLimit => _playLosslessCacheLimit;

  bool _saveLyricsFile = false;
  bool get saveLyricsFile => _saveLyricsFile;

  /// 设「同时保存 LRC 歌词」。
  ///
  /// 内嵌写入始终会尝试；本开关只决定「内嵌成功之后」是否再留一份可移植副本
  /// （上游 3.3.0 `d688884` 的同名设置）。
  Future<void> setSaveLyricsFile(bool enabled) async {
    if (_saveLyricsFile == enabled) return;
    _saveLyricsFile = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_saveLyricsFileKey, enabled);
    notifyListeners();
  }

  /// 元数据收尾的并发上限。
  ///
  /// 批量下载时地址解析几乎瞬时完成，几十首歌会同时进入「拉歌词 + 写标签」，
  /// 每个任务都要读整份音频再重写（无损动辄 30~80MB），并发铺开会把磁盘和
  /// 内存打满、并让 UI 掉帧。上限 3 与上游一致。
  static const int _metadataConcurrency = 3;
  int _metadataRunning = 0;
  final List<Completer<void>> _metadataWaiters = [];

  Future<void> _acquireMetadataSlot() async {
    if (_metadataRunning < _metadataConcurrency) {
      _metadataRunning++;
      return;
    }
    final ready = Completer<void>();
    _metadataWaiters.add(ready);
    await ready.future;
  }

  void _releaseMetadataSlot() {
    if (_metadataWaiters.isNotEmpty) {
      // 直接把槽位转交给下一个等待者，避免计数在交接瞬间被第三个任务抢走。
      _metadataWaiters.removeAt(0).complete();
    } else {
      _metadataRunning--;
    }
  }

  /// 下载音质覆盖值；null = 跟随播放音质（默认行为，等同加设置前的版本）。
  AudioQuality? _downloadQualityOverride;
  AudioQuality? get downloadQualityOverride => _downloadQualityOverride;

  /// 生效的下载音质：独立设置优先，未设置时跟随 [playbackQuality]。
  ///
  /// UI 下载入口继续传 `player.audioQuality`（11 处调用点不改），由这里
  /// 统一解析，保证单曲/批量/行内下载口径一致。
  AudioQuality resolveDownloadQuality(AudioQuality playbackQuality) =>
      _downloadQualityOverride ?? playbackQuality;

  /// 写入 / 清除下载音质设置（null = 跟随播放音质）。
  Future<void> setDownloadQuality(AudioQuality? quality) async {
    if (_downloadQualityOverride == quality) return;
    _downloadQualityOverride = quality;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (quality == null) {
      await prefs.remove(downloadQualityKey);
    } else {
      await prefs.setString(downloadQualityKey, quality.apiValue);
    }
    debugPrint(
      '[设置] 下载音质已更新: ${quality?.apiValue ?? 'follow'}',
    );
  }

  /// 脏值一律按「跟随播放音质」处理，避免旧/手改数据把下载锁死在某档。
  static AudioQuality? _parseDownloadQuality(String? raw) {
    if (raw == null || raw.isEmpty || raw == 'follow') return null;
    for (final quality in AudioQuality.values) {
      if (quality.apiValue == raw) return quality;
    }
    return null;
  }

  Future<void> setPlayCacheLimit(int limitInBytes) async {
    _playCacheLimit = limitInBytes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_playCacheLimitKey, limitInBytes);
    notifyListeners();
    await _prunePlayCache(excludePaths: const {});
  }

  /// 设置无损缓存独立预算。`-1` 表示无限制。
  Future<void> setPlayLosslessCacheLimit(int limitInBytes) async {
    _playLosslessCacheLimit = limitInBytes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_playLosslessCacheLimitKey, limitInBytes);
    notifyListeners();
    await _prunePlayCache(excludePaths: const {});
  }

  /// 启动时加载索引并校验文件存在性。
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();
    _playCacheLimit = prefs.getInt(_playCacheLimitKey) ?? (300 * 1024 * 1024);
    _playLosslessCacheLimit =
        prefs.getInt(_playLosslessCacheLimitKey) ??
        AppConfig.playLosslessCacheMaxBytes;
    _downloadQualityOverride = _parseDownloadQuality(
      prefs.getString(downloadQualityKey),
    );
    _saveLyricsFile = prefs.getBool(_saveLyricsFileKey) ?? false;
    await _loadDownloads();
    // 磁盘对账：历史目录迁移（桌面）+ 外部删除同步，随加载一次完成
    await reconcileDownloads();
    await _loadPlayCache();
    // 启动时 LRU 清理播放缓存
    await _prunePlayCache(excludePaths: const {});
  }

  Future<void> _loadDownloads() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_downloadsIndexKey);
    if (raw == null || raw.isEmpty) return;
    late final List decoded;
    try {
      decoded = jsonDecode(raw) as List;
    } catch (_) {
      return;
    }
    // 逐条容错：单条损坏只跳过该条，避免一条坏数据吃掉全表；
    // 有裁剪则回写，把坏条一次性清理，下次启动不再重复解析。
    // 不做常规的文件存在性校验——外部删除/目录布局变迁的找回与裁剪
    // 统一交给 [reconcileDownloads]（加载即裁会误删"改名迁移只重写了
    // 索引、文件仍在旧目录"的错位条目）；仅同 hash 重复条目在加载时
    // 择优（见循环内注释），避免丢失条目顶掉好条目。
    //
    // 旧索引兼容（加载时迁移）：持久化 JSON 只存 Song 对象、不存 map key，
    // 索引键始终由 Song.hash 派生。这里插入时统一走 [_downloadKey]，旧版本
    // 以原始大小写写入的条目会被归一到同一 key（幂等，无需回写 prefs，
    // 也不改写 Song.hash 原始值——播放地址接口仍按原始 hash 请求）。
    var dropped = 0;
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) {
        dropped++;
        continue;
      }
      try {
        final songMap = item['song'];
        if (songMap is! Map) throw const FormatException('bad song');
        final song = Song.fromCache(songMap.cast<String, dynamic>());
        final quality = AudioQuality.fromApiValue(item['quality'] as String?);
        final filePath = item['filePath'] as String?;
        if (filePath == null) throw const FormatException('no path');
        final key = _downloadKey(song);
        // 同 hash 重复条目（历史索引里同一首歌以不同音质记了两条）：
        // 优先保留文件仍在磁盘上的那条——"后条覆盖前条"会让丢失条目
        // 顶掉好条目，随后被对账清掉，下载凭空消失。
        final existing = _downloads[key];
        if (existing?.filePath != null) {
          final newPathExists = await File(filePath).exists();
          final oldPathExists = await File(existing!.filePath!).exists();
          if (!newPathExists && oldPathExists) {
            dropped++;
            continue;
          }
        }
        final downloadedAtStr = item['downloadedAt'] as String?;
        _downloads[key] = DownloadEntry(
          song: song,
          quality: quality,
          status: DownloadStatus.downloaded,
          filePath: filePath,
          downloadedAt: downloadedAtStr != null
              ? DateTime.tryParse(downloadedAtStr)
              : null,
        );
      } catch (_) {
        dropped++;
      }
    }
    if (dropped > 0) {
      debugPrint('[时音][download] 索引裁剪 $dropped 条坏数据并回写');
      await _persistDownloads();
    }
  }

  Future<void> _loadPlayCache() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_playCacheIndexKey);
    if (raw == null || raw.isEmpty) return;
    late final List decoded;
    try {
      decoded = jsonDecode(raw) as List;
    } catch (_) {
      return;
    }
    var dropped = 0;
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) {
        dropped++;
        continue;
      }
      try {
        final cacheKey = item['cacheKey'] as String? ?? '';
        final filePath = item['filePath'] as String?;
        if (filePath == null) throw const FormatException('no path');
        // 校验文件存在性
        final size = await _service.fileSize(filePath);
        if (size == 0) {
          dropped++;
          continue;
        }
        final songMap = item['song'];
        if (songMap is! Map) throw const FormatException('bad song');
        final song = Song.fromCache(songMap.cast<String, dynamic>());
        final quality = AudioQuality.fromApiValue(item['quality'] as String?);
        final cachedAtStr = item['cachedAt'] as String?;
        final entry = PlayCacheEntry(
          cacheKey: cacheKey,
          song: song,
          quality: quality,
          filePath: filePath,
          size: size,
          cachedAt: cachedAtStr != null
              ? DateTime.tryParse(cachedAtStr) ?? DateTime.now()
              : DateTime.now(),
        );
        _playCache[cacheKey] = entry;
        _indexPlayCacheEntry(entry);
      } catch (_) {
        dropped++;
      }
    }
    if (dropped > 0) {
      debugPrint('[时音][download] 播放缓存裁剪 $dropped 条坏数据并回写');
      await _persistPlayCache();
    }
  }

  void _indexPlayCacheEntry(PlayCacheEntry entry) {
    // 同曲索引按归一 hash 建表：查询侧（localPathForAnyQuality）即使拿到
    // 大小写不同的 hash 也能命中同一首歌的缓存候选。
    final set = _playCacheByHash.putIfAbsent(
      _normalizeHash(entry.song.hash),
      () => <String>{},
    );
    set.add(entry.cacheKey);
  }

  void _unindexPlayCacheEntry(PlayCacheEntry entry) {
    final hashKey = _normalizeHash(entry.song.hash);
    final set = _playCacheByHash[hashKey];
    if (set == null) return;
    set.remove(entry.cacheKey);
    if (set.isEmpty) _playCacheByHash.remove(hashKey);
  }

  Future<void> _persistDownloads() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _downloads.values
        .where((e) => e.status == DownloadStatus.downloaded)
        .map(
          (e) => {
            'song': e.song.toCache(),
            'quality': e.quality.apiValue,
            'filePath': e.filePath,
            'downloadedAt': e.downloadedAt?.toIso8601String(),
          },
        )
        .toList();
    await prefs.setString(_downloadsIndexKey, jsonEncode(list));
  }

  Future<void> _persistPlayCache() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _playCache.values
        .map(
          (e) => {
            'cacheKey': e.cacheKey,
            'song': e.song.toCache(),
            'quality': e.quality.apiValue,
            'filePath': e.filePath,
            'size': e.size,
            'cachedAt': e.cachedAt.toIso8601String(),
          },
        )
        .toList();
    await prefs.setString(_playCacheIndexKey, jsonEncode(list));
  }

  // ===== 查询 =====

  /// 返回本地文件路径：优先已下载 > 播放缓存（按当前音质）。无则 null。
  ///
  /// 下载识别键归一（[_downloadKey]，大小写/首尾空格不敏感）；文件存在性
  /// 校验保持同步 `existsSync`（切歌主路径，不能为一次磁盘探测引入异步）。
  String? localPathFor(Song song, AudioQuality quality) {
    final key = _service.cacheKeyFor(song, quality);
    // 优先已下载（同音质）：归一 key 命中后按 DownloadEntry 记录的
    // quality 判定同音质（旧实现用 cacheKey 字符串相等，隐含要求 hash
    // 原文完全一致，大小写漂移时会漏判）。
    final download = _downloads[_downloadKey(song)];
    if (download?.status == DownloadStatus.downloaded &&
        download?.filePath != null &&
        download!.quality == quality) {
      if (File(download.filePath!).existsSync()) {
        return download.filePath;
      }
    }
    // 其次播放缓存
    final cache = _playCache[key];
    if (cache != null && File(cache.filePath).existsSync()) {
      return cache.filePath;
    }
    // 播放缓存 key 由 service 按「原始 hash + 音质」生成（文件命名相关，
    // 不能改）。hash 大小写漂移时 cacheKey 不同，再经同曲索引找同音质
    // 候选（同一首歌、同一音质）；不是当前音质的缓存留给 AnyQuality 降级。
    final cacheKeys = _playCacheByHash[_normalizeHash(song.hash)];
    if (cacheKeys != null) {
      for (final cacheKey in cacheKeys) {
        final entry = _playCache[cacheKey];
        if (entry != null &&
            entry.quality == quality &&
            File(entry.filePath).existsSync()) {
          return entry.filePath;
        }
      }
    }
    return null;
  }

  /// 返回本地文件路径：优先首选音质（已下载 > 播放缓存）；
  /// 若未命中首选音质，降级检索该歌曲已下载或播放缓存中的任意有效文件。无则 null。
  ///
  /// 性能：同曲索引 [_playCacheByHash] 使降级只检查同 hash 的 1~2 条，
  /// 而非全表 O(n) existsSync。切歌主流程同步 IO 从 n 次降到常数次。
  String? localPathForAnyQuality(Song song, {AudioQuality? preferredQuality}) {
    if (preferredQuality != null) {
      final exact = localPathFor(song, preferredQuality);
      if (exact != null) return exact;
    }
    // 降级1：遍历同 hash 的已下载文件（不限音质），key 归一后大小写不敏感
    final download = _downloads[_downloadKey(song)];
    if (download?.status == DownloadStatus.downloaded &&
        download?.filePath != null &&
        File(download!.filePath!).existsSync()) {
      return download.filePath;
    }
    // 降级2：同曲索引取候选（通常 1 条），只做常数次 existsSync
    final keys = _playCacheByHash[_normalizeHash(song.hash)];
    if (keys != null) {
      for (final key in keys) {
        final entry = _playCache[key];
        if (entry != null && File(entry.filePath).existsSync()) {
          return entry.filePath;
        }
      }
    }
    return null;
  }

  bool isDownloaded(Song song) =>
      _downloads[_downloadKey(song)]?.status == DownloadStatus.downloaded;

  DownloadEntry? entryFor(Song song) => _downloads[_downloadKey(song)];

  List<Song> get downloadedSongs => _downloads.values
      .where((e) => e.status == DownloadStatus.downloaded)
      .map((e) => e.song)
      .toList();

  List<DownloadEntry> get downloadEntries => _downloads.values.toList();

  List<PlayCacheEntry> get playCacheEntries => _playCache.values.toList();

  /// 获取下载目录大小（字节）。
  Future<int> getDownloadDirSize() => _service.getDownloadDirSize();

  /// 获取播放缓存目录大小（字节）。
  Future<int> getPlayCacheDirSize() => _service.getPlayCacheDirSize();

  /// 当前实际生效的下载目录绝对路径（缓存管理弹层展示用）。
  Future<String> getDownloadDirPath() async {
    final dir = await _service.downloadDir();
    return dir.path;
  }

  /// 用户自定义的下载目录；未配置（跟随系统默认）返回 null。
  Future<String?> getCustomDownloadDir() =>
      DownloadService.customDownloadDirOverride();

  // ===== 下载操作 =====

  /// 用户主动下载歌曲。
  ///
  /// [playbackQuality] 是调用点传入的播放音质；真正用于下载的档位由
  /// [resolveDownloadQuality] 解析（设置页「下载音质」优先，否则跟随）。
  /// [respectQualityOverride] 传 false 表示「失败重试」：按条目原档位重下，
  /// 不跟随新设置——否则用户改了设置再点重试，重试请求会被悄悄换档。
  Future<void> download(
    Song song,
    AudioQuality playbackQuality, {
    bool respectQualityOverride = true,
  }) async {
    final quality = respectQualityOverride
        ? resolveDownloadQuality(playbackQuality)
        : playbackQuality;
    final downloadKey = _downloadKey(song);
    final key = _service.cacheKeyFor(song, quality);
    final existing = _downloads[downloadKey];
    if (existing?.status == DownloadStatus.downloading) return;
    if (existing?.status == DownloadStatus.downloaded) return;
    // 同键下载任务已在途/排队（service 按 kind:cacheKey 去重，此处为
    // 快速路径）：跳过。播放缓存与下载写不同目录，互不阻塞。
    if (_service.inFlightKeysFor(DownloadTaskKind.download).contains(key)) {
      return;
    }

    _downloads[downloadKey] = DownloadEntry(
      song: song,
      quality: quality,
      status: DownloadStatus.downloading,
      progress: 0,
    );
    notifyListeners();

    try {
      final source = await _resolveDownloadUrl(song, quality);
      await _transfer(song, source.quality, source.url);
    } catch (error) {
      // 等待地址解析期间已被清空/取消（条目移除）：不再写回失败条目。
      // _transfer 内部自捕获不会抛到此处，能到这里只会是解析本身失败。
      if (_downloads[downloadKey]?.status != DownloadStatus.downloading) {
        return;
      }
      _downloads[downloadKey] = DownloadEntry(
        song: song,
        quality: quality,
        status: DownloadStatus.failed,
        error: error.toString(),
      );
      notifyListeners();
    }
  }

  /// 批量下载：把一组歌曲一次性加入现有下载队列。
  ///
  /// - 已下载、正在下载的歌曲自动跳过；
  /// - 播放地址解析失败或无地址的歌曲进入失败列表，可单独重试；
  /// - 地址解析采用有限并发（4 路），避免一次性发起大量请求；
  /// - 文件传输复用 [DownloadService] 的并发队列（上限
  ///   [AppConfig.maxConcurrentDownloads]），支持进度与断点续传。
  Future<BatchDownloadResult> enqueueBatch(
    List<Song> songs,
    AudioQuality playbackQuality,
  ) async {
    // 批量没有「同曲重试」语义，恒尊重设置：整单按解析后的档位取地址，
    // 与单曲下载口径一致。
    final quality = resolveDownloadQuality(playbackQuality);
    // 批次内按归一 hash 去重，避免同一首歌（入口不同导致 hash 大小写
    // 漂移）被重复下载。
    final seen = <String>{};
    songs = songs.where((song) => seen.add(_downloadKey(song))).toList();
    const urlConcurrency = 4;
    var enqueued = 0;
    var skipped = 0;
    var failed = 0;
    var cursor = 0;
    // 代际快照：中途 clearAll 会递增代际，worker 凭此停掉，
    // 不再把旧批次结果写回已清空的表
    final gen = _generation;

    // 桌面形态：整个批次结束后一次性通知（[BatchDownloadTracker]），
    // 避免批量下载每曲一弹刷屏；移动端 desktopNotifier 为 null 直接跳过。
    // tracker 作为参数随传输闭包传递，并发批次互不串扰（旧批次残留事件
    // 计入旧 tracker，不再影响新批次）。
    BatchDownloadTracker? tracker;
    if (desktopNotifier != null) {
      tracker = BatchDownloadTracker(onComplete: _onBatchDownloadCompleted)
        ..begin();
    }

    Future<void> worker() async {
      while (cursor < songs.length && gen == _generation && !_disposed) {
        final song = songs[cursor++];
        final downloadKey = _downloadKey(song);
        final existing = _downloads[downloadKey];
        if (existing?.status == DownloadStatus.downloading ||
            existing?.status == DownloadStatus.downloaded) {
          skipped++;
          continue;
        }

        _downloads[downloadKey] = DownloadEntry(
          song: song,
          quality: quality,
          status: DownloadStatus.downloading,
          progress: 0,
        );
        notifyListeners();

        // 一个通知单元 = 一首歌的完整处理（地址解析 + 文件传输）：
        // 开始即计数，结束（无论成败）恰好一次，保证计数守恒。
        tracker?.trackStarted();
        try {
          // 解析地址按档位降级（无源才降；网络异常直接进 catch 记失败）。
          final source = await _resolveDownloadUrl(song, quality);
          // 等待解析期间已被清空/取消（代际过期或条目不在下载态）：
          // 静默中止，不写回条目；tracker 仍要结束计数以保守恒。
          if (_disposed ||
              gen != _generation ||
              _downloads[downloadKey]?.status != DownloadStatus.downloading) {
            tracker?.trackFinished(succeeded: false);
            continue;
          }
          enqueued++;
          unawaited(
            _transfer(
              song,
              source.quality,
              source.url,
              partOfBatch: true,
              batchTracker: tracker,
            ),
          );
        } catch (error) {
          if (_disposed ||
              gen != _generation ||
              _downloads[downloadKey]?.status != DownloadStatus.downloading) {
            tracker?.trackFinished(succeeded: false);
            continue;
          }
          _downloads[downloadKey] = DownloadEntry(
            song: song,
            quality: quality,
            status: DownloadStatus.failed,
            error: error.toString(),
          );
          notifyListeners();
          failed++;
          tracker?.trackFinished(succeeded: false);
        }
      }
    }

    final workerCount = songs.length < urlConcurrency
        ? songs.length
        : urlConcurrency;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    return BatchDownloadResult(
      enqueued: enqueued,
      skipped: skipped,
      failed: failed,
    );
  }

  /// 按档位降级解析下载地址。
  ///
  /// 只在「服务端明确没有该档音源」时降档（空地址 / 需要 VIP / 明确不放行）；
  /// 网络异常、超时等直接抛出，由调用方按原错误写失败条目——否则弱网
  /// 会被伪装成「这首歌只有低音质」，用户以为音源就这样而不再重试。
  Future<({AudioQuality quality, String url})> _resolveDownloadUrl(
    Song song,
    AudioQuality requested,
  ) async {
    // 历史缓存里已下线的外部歌曲（source='netease' → removed）没有音源，
    // 其 ne_ hash 是假 hash，打酷狗 /song/url 只会拿到空地址并写失败条目。
    if (song.source == SongSource.removed) {
      throw const NoPlayableSourceException('这首歌的来源已下线，无法下载');
    }
    Object? lastError;
    for (final quality in _downloadQualityFallbackChain(requested)) {
      try {
        final playUrl = await _api.songUrl(song, quality: quality);
        if (playUrl.url.isNotEmpty) {
          if (quality != requested) {
            debugPrint(
              '[时音][download] 音质降级 ${requested.badge} → '
              '${quality.badge}: ${song.hash}',
            );
          }
          return (quality: quality, url: playUrl.url);
        }
        lastError = Exception('这首歌暂时没有可播放地址');
      } on VipRequiredException catch (error) {
        lastError = error;
      } on NoPlayableSourceException catch (error) {
        // 播放链路把服务端的确定性不放行折成 NoPlayableSourceException，
        // 以便一次即跳；下载仍应像空地址一样继续尝试下一档，不能因为
        // 首选无损被拒就跳过整条降级链。
        lastError = error;
      }
    }
    throw lastError ?? Exception('这首歌暂时没有可播放地址');
  }

  /// 降级顺序：flac → 320 → 128（128 是最低档，无源即失败）。
  static List<AudioQuality> _downloadQualityFallbackChain(
    AudioQuality quality,
  ) =>
      switch (quality) {
        AudioQuality.lossless => const [
          AudioQuality.lossless,
          AudioQuality.high,
          AudioQuality.standard,
        ],
        AudioQuality.high => const [AudioQuality.high, AudioQuality.standard],
        AudioQuality.standard => const [AudioQuality.standard],
      };

  /// 文件传输（播放地址已解析）。成功后写入已下载索引，失败进入失败列表。
  ///
  /// [partOfBatch] 为 true 时完成事件交给本批次自带的 [batchTracker]
  /// （整个批次只通知一次，一次批量 = 一个任务 = 一条通知）；
  /// 为 false 时（单曲下载）成功即弹一次桌面通知。播放缓存不经过本方法，
  /// 不会被通知。
  Future<void> _transfer(
    Song song,
    AudioQuality quality,
    String url, {
    bool partOfBatch = false,
    BatchDownloadTracker? batchTracker,
  }) async {
    final downloadKey = _downloadKey(song);
    // 代际快照：clearAll 后完成的传输直接丢弃，不复活条目
    final gen = _generation;
    var succeeded = false;
    try {
      // 启动前复核：等待地址解析期间条目可能已被清空/取消（移除），
      // 此时不再发起传输，避免已清空的歌"复活"。守卫放 try 内，
      // finally 的桌面通知/tracker 记账仍恰好一次（单曲失败不弹、
      // 批次照常 trackFinished，计数守恒不破坏）。
      if (_downloads[downloadKey]?.status != DownloadStatus.downloading) {
        return;
      }
      final path = await _service.download(
        song: song,
        quality: quality,
        url: url,
        onProgress: (received, total) {
          if (_disposed) return;
          final progress = total > 0 ? received / total : 0.0;
          final entry = _downloads[downloadKey];
          if (entry?.status == DownloadStatus.downloading) {
            _downloads[downloadKey] = entry!.copyWith(progress: progress);
            notifyListeners();
          }
        },
      );
      if (gen != _generation || _disposed) {
        debugPrint('[时音][download] 代际过期，丢弃传输结果: ${song.title}');
        return;
      }
      // 元数据与歌词写进音频文件（MP3 → ID3v2，FLAC → Vorbis comment），
      // 并负责扩展名纠正后的最终路径。必须在「标记已下载」之前完成：
      // 索引里记录的路径要是最终文件，否则会出现「已入库但播放器读不到标签」
      // 的窗口，第三方扫描也会把半成品当成品。
      final enrichedPath = await _enrichDownload(path, song);
      if (gen != _generation || _disposed) {
        debugPrint('[时音][download] 元数据期间代际过期，丢弃结果: ${song.title}');
        return;
      }
      _downloads[downloadKey] = DownloadEntry(
        song: song,
        quality: quality,
        status: DownloadStatus.downloaded,
        progress: 1,
        filePath: enrichedPath,
        downloadedAt: DateTime.now(),
      );
      notifyListeners();
      await _persistDownloads();
      succeeded = true;
    } catch (error) {
      if (gen != _generation || _disposed) {
        // 清空后落地的过期结果（含取消）：直接丢弃，不复活条目
        return;
      }
      if (error is DioException && error.type == DioExceptionType.cancel) {
        // 用户主动取消：保持移除状态，不写失败条目（否则“已取消”变“下载失败”）
        _downloads.remove(downloadKey);
        notifyListeners();
        return;
      }
      _downloads[downloadKey] = DownloadEntry(
        song: song,
        quality: quality,
        status: DownloadStatus.failed,
        error: error.toString(),
      );
      notifyListeners();
    } finally {
      _notifyDesktopDownloadCompleted(
        song,
        partOfBatch: partOfBatch,
        succeeded: succeeded,
        batchTracker: batchTracker,
      );
    }
  }

  /// 写标签与歌词，返回入库用的最终路径。
  ///
  /// 只服务用户主动下载（播放缓存不进这里）：缓存文件不写标签、不拉歌词，
  /// 免得为「听过一次」的歌白花一次联网与一次整文件重写。
  ///
  /// 全程吞错——标签/歌词只是锦上添花，任何失败都不能把已下载成功的歌
  /// 判为失败（用户失去的是封面，不是音频）。
  Future<String> _enrichDownload(String path, Song song) async {
    await _acquireMetadataSlot();
    try {
      String? lyricsText;
      try {
        // 8s 上限：弱网下宁可没歌词，也不能让「已下载」卡在收尾态。
        final lines = await _api
            .lyrics(song)
            .timeout(const Duration(seconds: 8));
        final text = downloadLyricsText(lines);
        if (text.isNotEmpty) lyricsText = text;
      } catch (error) {
        debugPrint('[时音][download] 拉取歌词失败（已忽略）: ${song.title} $error');
      }
      if (_disposed) return path;
      try {
        await _service.writeDownloadMetadata(
          filePath: path,
          song: song,
          lyricsText: lyricsText,
          saveLyricsFile: _saveLyricsFile,
        );
      } catch (error) {
        debugPrint('[时音][download] 写入元数据失败（已忽略）: ${song.title} $error');
      }
      // Android：按路径写进公共目录的文件不会自动进系统媒体库。扫描必须在
      // **标签写入尝试之后**——MediaStore 在扫描当刻快照艺人/专辑/封面，
      // 先扫后写会让系统音乐库与车机蓝牙列表长期显示「未知艺人」。
      //
      // 标签写失败也要扫（所以放在写标签的 try/catch 之外）：文件至少得先
      // 被系统看见；标签稍后由「修复已下载文件」补写并重扫，而漏扫则连
      // 条目都没有。
      await _scanMediaLibrary(path);
      return path;
    } finally {
      _releaseMetadataSlot();
    }
  }

  /// 触发一次媒体库扫描；失败/超时只记日志。
  ///
  /// 扫描是锦上添花：既不能把已下载成功的歌判成失败，也不能让平台通道
  /// 挂死拖住收尾（原生侧只是把扫描排队后立刻返回，5s 只是防呆窗口）。
  /// 用 await 而不是 unawaited，是为了让「扫描先于写索引」成为确定顺序。
  Future<void> _scanMediaLibrary(String path) async {
    try {
      await _service
          .scanForMediaLibrary(path)
          .timeout(const Duration(seconds: 5));
    } catch (error) {
      debugPrint('[时音][download] 媒体库扫描失败（已忽略）: $error');
    }
  }

  /// 桌面下载完成通知入口（非桌面 desktopNotifier 为 null 时零开销）。
  void _notifyDesktopDownloadCompleted(
    Song song, {
    required bool partOfBatch,
    required bool succeeded,
    BatchDownloadTracker? batchTracker,
  }) {
    if (partOfBatch) {
      // 交给本批次的聚合器：全部单元结束后统一通知一次。
      batchTracker?.trackFinished(succeeded: succeeded);
      return;
    }
    // 单曲下载：只对成功弹通知；失败沿用页内失败列表提示。
    if (!succeeded) return;
    desktopNotifier?.notifyDownloadCompleted(
      title: kDownloadNotificationTitle,
      body: singleDownloadNotificationBody(
        songTitle: song.title,
        artist: song.artist,
      ),
    );
  }

  /// 批量下载全部结束后的一次性通知。
  void _onBatchDownloadCompleted(int succeeded, int failed) {
    desktopNotifier?.notifyDownloadCompleted(
      title: kDownloadNotificationTitle,
      body: batchDownloadNotificationBody(
        succeeded: succeeded,
        failed: failed,
      ),
    );
  }

  /// 移除一条失败记录（从失败列表清除）。
  void removeFailed(Song song) {
    final key = _downloadKey(song);
    final entry = _downloads[key];
    if (entry?.status != DownloadStatus.failed) return;
    _downloads.remove(key);
    notifyListeners();
  }

  /// 取消下载。
  Future<void> cancelDownload(Song song) async {
    final downloadKey = _downloadKey(song);
    final entry = _downloads[downloadKey];
    if (entry?.status != DownloadStatus.downloading) return;
    final key = _service.cacheKeyFor(song, entry!.quality);
    await _service.cancel(key);
    _downloads.remove(downloadKey);
    notifyListeners();
  }

  /// 目标路径是否为当前正在播放的文件（在播保护，同 [clearPlayCache] 口径）。
  ///
  /// 索引里的路径可能来自旧版本（混合分隔符），与播放器给出的路径按归一化
  /// 比较，避免在播文件保护漏判。
  bool _isPlayingFile(String path) {
    final playing = playingPathProvider?.call();
    return playing != null && isSamePath(playing, path);
  }

  /// 删除单个已下载歌曲。
  Future<void> deleteDownload(Song song) async {
    final key = _downloadKey(song);
    final entry = _downloads[key];
    if (entry?.filePath != null) {
      if (_isPlayingFile(entry!.filePath!)) {
        // 在播文件删了会打断播放（代理后续 Range 404），保留条目待播完再删。
        Toast.show('正在播放，已跳过文件删除');
        return;
      }
      await _service.deleteFile(entry.filePath!);
    }
    _downloads.remove(key);
    notifyListeners();
    await _persistDownloads();
  }

  /// 清空所有已下载歌曲。
  ///
  /// 快照后删除：传输协程可能在 await 间隙改 [_downloads]，直接遍历
  /// values 会抛 ConcurrentModificationError。先取消在途任务再删文件，
  /// 并递增代际使在途传输与批量 worker 丢弃过期结果（不复活条目）。
  /// 注意：在播文件如正被代理 openRead serving，删后后续 Range 会 404；
  /// 跨控制器停播/跳过需 player 协作，属大改，另开分支处理，这里只保不崩。
  Future<void> clearAllDownloads() async {
    _generation++;
    final snapshot = List.of(_downloads.values);
    for (final entry in snapshot) {
      if (entry.status == DownloadStatus.downloading) {
        try {
          await _service.cancel(
            _service.cacheKeyFor(entry.song, entry.quality),
          );
        } catch (_) {}
      }
    }
    for (final entry in snapshot) {
      if (entry.filePath != null) {
        await _service.deleteFile(entry.filePath!);
      }
    }
    _downloads.clear();
    notifyListeners();
    await _persistDownloads();
  }

  // ===== 索引与磁盘对账 =====

  /// 下载索引对账：让列表回到与磁盘一致的真实状态。
  ///
  /// 两个来源会造成索引与磁盘脱节：
  /// 1. 下载落点变迁（桌面 ka_music 改名、Windows 从文档目录对齐系统
  ///    Downloads；各平台用户换过自定义下载位置），旧条目的绝对路径可能
  ///    指向历史目录；
  /// 2. 用户在文件管理器里手动删除/移动歌曲文件，索引无从感知。
  ///
  /// 对每个已下载条目（现代桌面软件"以文件为准、列表随磁盘"的口径）：
  /// - 文件仍在历史目录 → 搬入当前下载目录并重写路径（桌面与 Android
  ///   的历史自定义目录都参与，见 [DownloadService.legacyDownloadDirs]）；
  /// - 索引路径已失效，但同名文件在当前/历史目录 → 采用（覆盖改名
  ///   迁移只重写了索引字符串、文件仍在旧目录的错位）；
  /// - 到处不存在 → 移除条目（外部删除同步）。
  ///
  /// 启动时（[initialize]）静默执行；「已下载」页打开时再次执行并按
  /// 返回值提示。搬移/采用不提示（一次性迁移，不打扰）。在播文件不
  /// 参与搬移（rename 会中断播放，留待下次对账）。返回移除的条目数。
  Future<int> reconcileDownloads() async {
    if (_disposed) return 0;
    Directory? currentDir;
    List<Directory> legacyDirs = const [];
    try {
      currentDir = await _service.downloadDir();
    } catch (_) {}
    try {
      legacyDirs = await _service.legacyDownloadDirs();
    } catch (_) {}
    // 下载根都解析/创建失败（下载卷未挂载、共享盘断开等）时 exists()
    // 会全员 false，此时裁剪等于把整张索引清空，存储恢复后"下载全丢"。
    // 只在下载根可用时才判定"外部删除"；根不可用时本轮保留所有条目。
    // 「自定义目录配置了但当前解析不到」（Android 存储权限被回收等）同理：
    // downloadDir 已回退默认目录，不能据此认定文件被删。
    var customDirUnavailable = false;
    if (currentDir != null) {
      try {
        customDirUnavailable = await _service.customDownloadDirUnavailable();
      } catch (_) {}
    }
    final canPrune = currentDir != null && !customDirUnavailable;

    var changed = false;
    var removed = 0;
    // 快照遍历：搬移/移除结果先记账，循环后统一写回表。
    // 记账与表 key 同口径（归一 hash，见 [_downloadKey]）。
    final snapshot = List.of(_downloads.values);
    final rewrites = <String, String>{}; // 归一 hash -> 磁盘上的真实路径
    final drops = <String>{};
    for (final entry in snapshot) {
      if (entry.status != DownloadStatus.downloaded) continue;
      final downloadKey = _downloadKey(entry.song);
      final path = entry.filePath;
      if (path == null || path.isEmpty) continue;
      final file = File(path);
      final name = _basenameOf(path);

      if (await file.exists()) {
        // 文件在历史目录中 → 搬入当前目录（同目录体系的条目不动）。
        // 目录比较按归一化分隔符进行：用户自定义目录/历史索引可能来自
        // 旧版本（手拼 `/` 混用 `\`），字符串精确比较会漏搬移。
        if (currentDir != null &&
            legacyDirs.any((d) => isSamePath(d.path, file.parent.path)) &&
            !_isPlayingFile(path)) {
          final moved = await _moveIntoDownloadDir(file, currentDir);
          if (moved != null) {
            rewrites[downloadKey] = moved;
            changed = true;
          }
        }
        continue;
      }

      // 索引路径失效：同名文件找回——当前目录优先，其次历史目录（搬入）
      if (currentDir != null && name != null) {
        final candidate = File(joinPath(currentDir.path, name));
        if (await candidate.exists()) {
          rewrites[downloadKey] = candidate.path;
          changed = true;
          continue;
        }
      }
      String? legacyHit;
      if (name != null) {
        for (final dir in legacyDirs) {
          final candidate = File(joinPath(dir.path, name));
          if (await candidate.exists()) {
            legacyHit = candidate.path;
            break;
          }
        }
      }
      if (legacyHit != null) {
        var resolved = legacyHit;
        if (currentDir != null && !_isPlayingFile(legacyHit)) {
          final moved = await _moveIntoDownloadDir(File(legacyHit), currentDir);
          if (moved != null) resolved = moved;
          // 搬移失败（文件被占用等）：索引指向历史路径原地采用，仍可播
        }
        rewrites[downloadKey] = resolved;
        changed = true;
        continue;
      }

      // 到处不存在：外部已删除，移除条目。两级保守门控：
      // - 当前下载根不可用（canPrune，见上）→ 全员保留；
      // - 条目所在目录本身不可见（历史自定义目录在外置盘/NAS 上，卷未
      //   挂载）→ 无法区分「文件被删」与「整个卷离线」，保留条目等卷
      //   恢复后再判。换过下载位置后旧卷离线时启动/打开已下载页，若只看
      //   canPrune 会把文件仍在盘上的条目从索引清掉（存储恢复后「下载
      //   全丢」）。目录在而文件不在才是可判定的「外部删除」。
      if (!canPrune) continue;
      if (!await file.parent.exists()) continue;
      drops.add(downloadKey);
      removed++;
      changed = true;
    }

    if (!changed) return 0;
    for (final entry in snapshot) {
      final downloadKey = _downloadKey(entry.song);
      // 对账期间用户已对该条目发起删除/重下（表内对象已换）：以最新
      // 状态为准，不回写过期结论（如删掉刚重下的条目、复活刚删的）。
      if (!identical(_downloads[downloadKey], entry)) continue;
      if (drops.contains(downloadKey)) {
        _downloads.remove(downloadKey);
      } else if (rewrites.containsKey(downloadKey)) {
        _downloads[downloadKey] = entry.copyWith(
          filePath: rewrites[downloadKey],
        );
      }
    }
    debugPrint(
      '[时音][download] 对账完成：搬移/采用 ${rewrites.length} 条，'
      '移除 $removed 条',
    );
    notifyListeners();
    await _persistDownloads();
    return removed;
  }

  /// 把历史目录中的文件搬入当前下载目录，返回新路径；失败返回 null
  /// （条目保持旧路径继续可播）。同名冲突沿用下载完成时的口径
  /// （[DownloadService.resolveNonCollidingPath]）：目标已存在且同大小
  /// 视为同一内容，索引直接指向现有文件、源文件留在原地（绝不自动
  /// 删除用户数据）；不同大小换 "(n)" 名保留两份。
  Future<String?> _moveIntoDownloadDir(File source, Directory dir) async {
    try {
      final name = _basenameOf(source.path);
      if (name == null) return null;
      final target = joinPath(dir.path, name);
      final finalPath = _service.resolveNonCollidingPath(target, source.path);
      if (finalPath == target && File(target).existsSync()) {
        // resolve 判定为同内容重复：采用现有文件，不动源文件
        return target;
      }
      await source.rename(finalPath);
      return finalPath;
    } on FileSystemException catch (_) {
      // 跨盘/跨卷 rename（如 C 盘默认目录 ↔ D 盘自定义目录）必失败：
      // 外层 try 的局部变量在 catch 子句不可见，这里按源路径重算目标
      // （对账是快照遍历，无并发改名，结论一致）。
      final name = _basenameOf(source.path);
      if (name == null) return null;
      final target = joinPath(dir.path, name);
      final retryPath = _service.resolveNonCollidingPath(target, source.path);
      // 此分支里 retryPath 必然是本次新建的（外层已排除「目标已存在且同
      // 内容」的采用分支，"(n)" 备选名选的也是不存在路径）。复制与删源
      // 分别接错：复制中途失败（空间不足/网络盘断开）可能残留半截目标，
      // 不能凭 existsSync() 判「已落地」——索引会指向残缺文件，显示已
      // 下载却播不动；删源失败则目标已完整，属成功。
      try {
        await source.copy(retryPath);
      } catch (error) {
        debugPrint('[时音][download] 历史目录文件跨盘复制失败（保留原路径）: $error');
        try {
          final partial = File(retryPath);
          if (partial.existsSync()) await partial.delete();
        } catch (_) {
          // 残片删除失败（被占用等）：仍保留原路径，残片由用户清理
        }
        return null;
      }
      try {
        await source.delete();
      } catch (error) {
        // 删源失败：目标已完整落地，索引指向新路径，源残留由用户清理。
        debugPrint('[时音][download] 跨盘搬移删源失败（源残留）: $error');
      }
      return retryPath;
    } catch (error) {
      debugPrint('[时音][download] 历史目录文件搬移失败（保留原路径）: $error');
      return null;
    }
  }

  /// 路径最后一段文件名（兼容 `\` 与 `/` 分隔）；空路径返回 null。
  String? _basenameOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    final name = index >= 0 ? normalized.substring(index + 1) : normalized;
    return name.isEmpty ? null : name;
  }

  // ===== 已下载文件修复（旧库迁移） =====

  /// 同一时刻只允许一次修复（设置页连点 / 前后台切换重复触发）。
  bool _repairing = false;

  /// 是否正在修复已下载文件。
  ///
  /// 供设置页在「弹层被关掉又重开」时还原按钮态：进度计数在弹层 State 里，
  /// 重开后拿不到，但至少不能让人以为没在跑而再点一次。
  bool get isRepairing => _repairing;

  /// 修复已下载文件：补做「字节判型 → 扩展名纠正 → 写标签 → 重扫媒体库」。
  ///
  /// 收尾链路（`_download` → `_enrichDownload`）只覆盖升级后的新下载；升级
  /// 前落盘的旧文件名可能撒谎（`.flac` 里是降档后的 MP3）、没有内嵌标签，
  /// 第三方播放器/车机会按扩展名选错解析器或显示「未知艺人」。本方法把
  /// 同一套收尾补做一遍。
  ///
  /// 边界（与 `docs/handover/2026-11-18-download-migration-and-scan-order-test.md`）：
  /// - 只遍历索引里状态为 [DownloadStatus.downloaded] 且文件存在的条目，
  ///   绝不扫描索引之外的目录（不碰用户手动放进去的未知文件），不删任何文件；
  /// - 不重新下载、不改音质、不碰播放缓存目录；
  /// - 在播文件跳过（rename/整文件重写会打断播放），文件缺失跳过（交给
  ///   [reconcileDownloads]）；
  /// - 串行处理且与批量下载共用 [_metadataConcurrency] 槽位：整文件重写大
  ///   无损动辄几十 MB，并发铺开会打满磁盘与内存；
  /// - 每首处理完立即落盘索引（改名后不落盘的话，杀进程重跑会找不到文件），
  ///   重跑幂等：已正确的文件只重写标签，不会产生 `(n)` 副本。
  ///
  /// 刻意**不联网**：歌词只取 `LyricCacheService` 里已有的文本，封面只取
  /// `ImageDiskCache` 已落盘的字节。旧库几十首逐首等 8s 歌词接口，会把一次
  /// 修复拖成几分钟，弱网下还大概率空手而归。
  ///
  /// [onProgress] 回调 (已处理数, 总数)，供设置页展示进度。
  Future<DownloadRepairResult> repairDownloadedFiles({
    void Function(int processed, int total)? onProgress,
  }) async {
    if (_repairing || _disposed) return DownloadRepairResult.empty;
    _repairing = true;
    try {
      // 快照遍历：修复期间可能有下载完成/删除，按快照处理并以 identity 守卫
      // 写回（见 [_updateRepairedPath]），不回写过期结论。
      final snapshot = _downloads.values
          .where((e) => e.status == DownloadStatus.downloaded)
          .toList();
      final total = snapshot.length;
      var repaired = 0;
      var renamed = 0;
      var skipped = 0;
      var failed = 0;
      onProgress?.call(0, total);
      for (var index = 0; index < snapshot.length; index++) {
        if (_disposed) break;
        final outcome = await _repairOneDownload(snapshot[index]);
        if (outcome.repaired) {
          repaired++;
          if (outcome.renamed) renamed++;
        } else if (outcome.failed) {
          failed++;
        } else {
          skipped++;
        }
        onProgress?.call(index + 1, total);
      }
      // 顺手回收崩溃残留的标签临时文件（`.id3.tmp` / `.tag.tmp`）：下载目录
      // 一直没有对应的清理器，公共「下载」目录里会一直堆着几十 MB 的残片。
      await _sweepStaleTagTempFiles(snapshot);
      debugPrint(
        '[时音][download] 修复完成：共 $total 首，修复 $repaired'
        '（改名 $renamed），跳过 $skipped，失败 $failed',
      );
      return DownloadRepairResult(
        total: total,
        repaired: repaired,
        renamed: renamed,
        skipped: skipped,
        failed: failed,
      );
    } finally {
      _repairing = false;
    }
  }

  /// 修复单个条目。返回值三态：成功（含是否改名）/ 跳过 / 失败。
  ///
  /// 跳过与失败的差别只在可重试性：跳过是「这条本来就不该处理」（在播、
  /// 文件没了、编码不支持、修复期间被删/重下），失败是「该处理但抛错了」或
  /// 「标签实际没写进去」，用户重试有机会成功。
  Future<({bool repaired, bool renamed, bool failed})> _repairOneDownload(
    DownloadEntry entry,
  ) async {
    final path = entry.filePath;
    if (path == null || path.isEmpty) {
      return (repaired: false, renamed: false, failed: false);
    }
    // 快照与实表已经不一致（修复期间被删除/重下/退到失败重试）：这一条跳过。
    // 否则改名会落在新下载正在用的目标路径上，索引还因 identity 守卫不更新，
    // 变成「文件换了名字、索引还指旧名」。
    if (!identical(_downloads[_downloadKey(entry.song)], entry)) {
      debugPrint('[时音][download] 修复跳过（条目已变化）: ${entry.song.title}');
      return (repaired: false, renamed: false, failed: false);
    }
    // 在播文件：rename 会让正在播放的 Range 请求 404，整文件重写更会直接
    // 把文件短暂替换掉，留到下次（与删下载/历史目录搬移同一条保护口径）。
    if (_isPlayingFile(path)) {
      debugPrint('[时音][download] 修复跳过（正在播放）: ${entry.song.title}');
      return (repaired: false, renamed: false, failed: false);
    }
    if (!await File(path).exists()) {
      // 文件缺失不在这里判生死：找回/裁剪是 reconcileDownloads 的职责。
      return (repaired: false, renamed: false, failed: false);
    }
    await _acquireMetadataSlot();
    try {
      // 认不出编码（AAC/APE/WAV…）就整条跳过：既不改名也不写标签，
      // 避免在真正的音频数据中间下刀。
      final format = await inspectAudioFile(path);
      if (format.format == AudioFileFormat.unsupported) {
        debugPrint('[时音][download] 修复跳过（编码不支持）: $path');
        return (repaired: false, renamed: false, failed: false);
      }
      var finalPath = path;
      var renamed = false;
      // 1) 按真实字节纠正扩展名；改名成功立刻落索引，不等整批结束。
      final corrected = await _service.correctExtension(path);
      if (corrected != path) {
        finalPath = corrected;
        renamed = true;
        // 落到 `(n)` 备选名时 stem 变了，边文件要跟着走（纯换扩展名时
        // 两边 `.lrc` 同路径，方法内部直接返回）。
        await _relocateLyricsSidecar(path, corrected);
        await _updateRepairedPath(entry, corrected);
        debugPrint(
          '[时音][download] 修复：扩展名已纠正 '
          '${_basenameOf(path)} -> ${_basenameOf(corrected)}',
        );
      }
      // 2) 写标签（+ 按当前设置决定是否留 `.lrc` 副本）。
      //
      // writer 自己把异常吞成 `tagsWritten: false`，所以必须看返回值：没写
      // 进去就等于这次没修好（典型场景是改名被占用、`.flac` 名字里塞 ID3 被
      // 拒），谎报「已更新标签」会让用户以为车机下次就能看到艺人名。
      final metadata = await _service.writeDownloadMetadata(
        filePath: finalPath,
        song: entry.song,
        lyricsText: await _cachedLyricsText(entry.song),
        saveLyricsFile: _saveLyricsFile,
      );
      if (!metadata.tagsWritten) {
        debugPrint('[时音][download] 修复未生效（标签没写进去）: $finalPath');
        return (repaired: false, renamed: false, failed: true);
      }
      // 3) 只对公共目录重扫媒体库：应用专属目录系统不索引，扫了没意义。
      if (await _service.isSharedStoragePath(finalPath)) {
        // 改过名的话顺手扫一次旧路径：部分 ROM 在路径已不存在时会移除
        // MediaStore 里的旧条目（行为不保证）。没移除的接受残留——
        // 原生侧只有 scanFile 没有删除能力，做 MediaStore 删除需要另开
        // 分区存储/权限/回滚一整套，风险远大于收益。
        if (renamed) await _scanMediaLibrary(path);
        await _scanMediaLibrary(finalPath);
      }
      return (repaired: true, renamed: renamed, failed: false);
    } catch (error) {
      debugPrint('[时音][download] 修复失败（保留原文件）: ${entry.song.title} $error');
      return (repaired: false, renamed: false, failed: true);
    } finally {
      _releaseMetadataSlot();
    }
  }

  /// 把索引里 [entry] 的路径改成 [newPath]（仅在条目仍是同一条时写回）。
  ///
  /// 修复期间用户可能已经删掉/重下这首歌（表内对象已换）：以最新状态为准，
  /// 不能把旧条目的路径盖回去。
  Future<void> _updateRepairedPath(DownloadEntry entry, String newPath) async {
    final key = _downloadKey(entry.song);
    if (!identical(_downloads[key], entry)) return;
    _downloads[key] = entry.copyWith(filePath: newPath);
    // 销毁后（弹层关闭 + 控制器退场）不要再 notify：ChangeNotifier 已释放，
    // 但索引必须落盘——文件真的改名了，不写盘重启后就找不回它。
    if (!_disposed) notifyListeners();
    await _persistDownloads();
  }

  /// 扩展名改名后同步搬走同名 `.lrc` 边文件（否则留下孤儿歌词）。
  ///
  /// 只在「歌名（stem）也变了」时才搬（改名落到 `(n)` 备选名的情形）：
  /// 同名 `.lrc` 属于谁本就无从判定，硬搬会把另一首歌的歌词抢走；而只是
  /// 换扩展名时两边 `.lrc` 路径完全相同，本来就不需要搬。
  Future<void> _relocateLyricsSidecar(String from, String to) async {
    try {
      final source = File(DownloadMetadataWriter.lyricsFilePath(from));
      if (!await source.exists()) return;
      final target = DownloadMetadataWriter.lyricsFilePath(to);
      if (target == source.path) return;
      // 目标已有边文件（另一首歌的歌词）：不覆盖，两边各留各的。
      if (await File(target).exists()) return;
      await source.rename(target);
    } catch (error) {
      // 边文件只是可移植副本：搬不动不影响音频与标签，下次写 `.lrc` 会覆盖。
      debugPrint('[时音][download] 迁移 LRC 边文件失败（已忽略）: $error');
    }
  }

  /// 手边已有的歌词文本（歌词磁盘缓存），没有则 null。
  Future<String?> _cachedLyricsText(Song song) async {
    try {
      final lines = await LyricCacheService.instance.read(song.hash);
      if (lines == null || lines.isEmpty) return null;
      final text = downloadLyricsText(lines);
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// 清理各下载目录里崩溃残留的标签临时文件（见
  /// [DownloadService.cleanStaleTagTempFilesIn]）。
  ///
  /// 按条目的实际父目录去重：换过下载位置后文件散落在自定义目录/历史目录，
  /// 只清当前目录会漏。
  Future<void> _sweepStaleTagTempFiles(List<DownloadEntry> entries) async {
    final dirs = <String, Directory>{};
    for (final entry in entries) {
      final path = entry.filePath;
      if (path == null || path.isEmpty) continue;
      final parent = File(path).parent;
      dirs[parent.path] = parent;
    }
    for (final dir in dirs.values) {
      try {
        await _service.cleanStaleTagTempFilesIn(dir);
      } catch (error) {
        debugPrint('[时音][download] 清理标签临时文件失败（已忽略）: $error');
      }
    }
  }

  // ===== 播放缓存 =====

  /// 当前在途的后台播放缓存 key（一次只跑一个，切歌时取消旧传输）。
  String? _activePlayCacheKey;

  /// 取消当前正在进行的后台播放缓存传输（切歌时调用，避免快速切歌浪费流量）。
  ///
  /// 手动下载（DownloadTaskKind.download）与播放缓存写不同目录、共用同一
  /// song+quality key：若该 key 同时有用户主动下载任务在跑，不取消它。
  Future<void> cancelActivePlayCache() async {
    final activeKey = _activePlayCacheKey;
    if (activeKey == null) return;
    _activePlayCacheKey = null;
    final isManualDownload = _downloads.values.any(
      (entry) =>
          entry.status == DownloadStatus.downloading &&
          _service.cacheKeyFor(entry.song, entry.quality) == activeKey,
    );
    if (!isManualDownload) {
      _inFlightCacheKeys.remove(activeKey);
      await _service.cancel(activeKey, kind: DownloadTaskKind.playCache);
    }
  }

  /// 后台缓存当前播放歌曲（稳定播放后调用）。url 来自 songUrl 结果。
  Future<void> cacheForPlayback(
    Song song,
    AudioQuality quality,
    String url,
  ) async {
    // 按音质分池检查限额：有损走 _playCacheLimit，无损走 _playLosslessCacheLimit。
    // -1 表示无限制，> 0 表示有上限，0 表示禁用。
    final limit = quality == AudioQuality.lossless
        ? _playLosslessCacheLimit
        : _playCacheLimit;
    if (limit != -1 && limit <= 0) return;
    final key = _service.cacheKeyFor(song, quality);
    // 已有缓存、已下载/正在下载或在途缓存任务则跳过
    if (_playCache[key] != null) return;
    final downloadStatus = _downloads[_downloadKey(song)]?.status;
    if (downloadStatus == DownloadStatus.downloading ||
        downloadStatus == DownloadStatus.downloaded) {
      return;
    }
    if (_inFlightCacheKeys.contains(key)) return;
    if (_activePlayCacheKey != null && _activePlayCacheKey != key) {
      await cancelActivePlayCache();
    }
    _activePlayCacheKey = key;
    _inFlightCacheKeys.add(key);

    try {
      final path = await _service.cacheForPlayback(
        song: song,
        quality: quality,
        url: url,
      );
      final size = await _service.fileSize(path);
      // 取消传输/异常时可能只有 .part 半成品（size=0），不得写入索引。
      if (size <= 0) return;
      final entry = PlayCacheEntry(
        cacheKey: key,
        song: song,
        quality: quality,
        filePath: path,
        size: size,
        cachedAt: DateTime.now(),
      );
      _playCache[key] = entry;
      _indexPlayCacheEntry(entry);
      notifyListeners();
      await _persistPlayCache();
      // LRU 清理
      await _prunePlayCache(excludePaths: {path});
    } catch (_) {
      // 播放缓存失败静默忽略
    } finally {
      _inFlightCacheKeys.remove(key);
      if (_activePlayCacheKey == key) {
        _activePlayCacheKey = null;
      }
    }
  }

  /// 清空所有播放缓存（保留在播文件与在途任务条目）。
  ///
  /// 在播文件由 [playingPathProvider] 提供保护（删了播一半会 404 中断）；
  /// 在途任务的索引条目保留，任务结束自己写回；service 层同时跳过
  /// exclude 与 .part 半成品。
  Future<void> clearPlayCache({Set<String> excludePaths = const {}}) async {
    final effective = <String>{...excludePaths};
    final playing = playingPathProvider?.call();
    if (playing != null) effective.add(playing);
    final inFlight = _service.inFlightKeysFor(DownloadTaskKind.playCache);
    await _service.clearPlayCacheDir(excludePaths: effective);
    _playCache.removeWhere(
      (key, e) =>
          !effective.any((path) => isSamePath(path, e.filePath)) &&
          !inFlight.contains(key),
    );
    _playCacheByHash.clear();
    for (final e in _playCache.values) {
      _indexPlayCacheEntry(e);
    }
    notifyListeners();
    await _persistPlayCache();
  }

  /// 删除单首播放缓存。
  Future<void> deletePlayCache(Song song, AudioQuality quality) async {
    final key = _service.cacheKeyFor(song, quality);
    final entry = _playCache[key];
    if (entry == null) return;
    if (_isPlayingFile(entry.filePath)) {
      // 在播文件暂不删（播一半 404），保留条目，与 clearPlayCache 的在播保护一致。
      Toast.show('正在播放，已跳过文件删除');
      return;
    }
    await _service.deleteFile(entry.filePath);
    _playCache.remove(key);
    _unindexPlayCacheEntry(entry);
    notifyListeners();
    await _persistPlayCache();
  }

  Future<void> _prunePlayCache({Set<String> excludePaths = const {}}) async {
    // 在播文件永远不参与 LRU 驱逐（调小上限/启动清理时正在播的最旧文件
    // 也不能删，否则播一半 404）
    final playing = playingPathProvider?.call();
    final effective =
        playing == null ? excludePaths : {...excludePaths, playing};
    // 无损与有损分池淘汰：避免无损把有损缓存挤空，反之亦然。
    List<({String cacheKey, String filePath, DateTime cachedAt})> entriesOf(
      bool lossless,
    ) => _playCache.values
        .where((e) => (e.quality == AudioQuality.lossless) == lossless)
        .map(
          (e) => (
            cacheKey: e.cacheKey,
            filePath: e.filePath,
            cachedAt: e.cachedAt,
          ),
        )
        .toList()
      ..sort((a, b) => a.cachedAt.compareTo(b.cachedAt));

    await _service.prunePlayCache(
      entriesOf(true),
      maxBytes: _playLosslessCacheLimit,
      excludePaths: effective,
    );
    await _service.prunePlayCache(
      entriesOf(false),
      maxBytes: _playCacheLimit,
      excludePaths: effective,
    );

    // 清理后校验索引，移除已删除的条目
    final toRemove = <String>[];
    for (final entry in _playCache.values) {
      final size = await _service.fileSize(entry.filePath);
      if (size == 0 &&
          !effective.any((path) => isSamePath(path, entry.filePath))) {
        toRemove.add(entry.cacheKey);
      }
    }
    if (toRemove.isNotEmpty) {
      for (final key in toRemove) {
        final removed = _playCache.remove(key);
        if (removed != null) _unindexPlayCacheEntry(removed);
      }
      notifyListeners();
      await _persistPlayCache();
    }
  }
}
