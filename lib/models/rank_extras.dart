import 'model_parsing.dart';

/// 榜单相关 Raw 接口的容错解析模型（往期期数 / 榜单信息 / 推荐榜单）。
///
/// 透传读接口在失败时可能返回原始失败信封（status / err_code / error 等）
/// 而不是抛异常，解析前先按统一口径区分「失败」与「空数据」：
/// status 为 1/200 或缺省，且 err_code/error_code/errcode/errorCode/errCode
/// 为 0 或缺省才算成功。
///
/// 往期真实字段依据（只读核对本机参考实现与公开接口）：
/// - .NET RankClient.GetRankSongsAsync 注释：rankCid「榜单 CID（可选，部分往期
///   榜单需要）」，并同时传给 /rank/audio 与 /rank/info；
/// - 旧版 /api/v3/rank/vol 实测返回按年份分组的
///   data.info[].vols[]：volid / volname / voltitle / volname2 / voltime /
///   outer_text；当前期第一项 volid（如飙升榜 241087）与榜单歌曲里的
///   rank_cid 完全一致。因此 volid（以及新接口的 rank_cid）就是切期时需要
///   传给 rankAudio / rankInfo 的 rankCid，rankId 仍是榜单自身 ID。

const _errorCodeKeys = [
  'err_code',
  'error_code',
  'errcode',
  'errorCode',
  'errCode',
];

const _errorMessageKeys = [
  'error',
  'err',
  'msg',
  'message',
  'errmsg',
  'error_message',
  'error_msg',
];

bool _isFailureEnvelope(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final hasStatus =
      rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  final status = asInt(rawStatus);
  final okStatus = !hasStatus || status == 1 || status == 200;
  Object? rawErrorCode;
  for (final key in _errorCodeKeys) {
    final value = json[key];
    if (value != null && value.toString().trim().isNotEmpty) {
      rawErrorCode = value;
      break;
    }
  }
  final okCode = rawErrorCode == null || asInt(rawErrorCode) == 0;
  return !(okStatus && okCode);
}

String? _envelopeMessage(Map<String, dynamic> json) {
  for (final key in _errorMessageKeys) {
    final value = json[key];
    if (value == null || value is List || value is Map) continue;
    final text = asString(value);
    if (text != null) return text;
  }
  for (final key in _errorCodeKeys) {
    final text = asString(json[key]);
    if (text != null && text != '0') return text;
  }
  return asString(json['status']);
}

class _Envelope {
  const _Envelope({this.payload, this.error, this.failed = false});

  final dynamic payload;
  final String? error;
  final bool failed;
}

/// 逐层剥离 data 包裹并识别失败信封。
///
/// [listDataAsFirst] 为 true 时，data 是列表则取第一条（单对象接口）；
/// 为 false 时保留列表本身（列表接口）。
_Envelope _resolveEnvelope(dynamic raw, {bool listDataAsFirst = false}) {
  dynamic current = raw;
  for (var depth = 0; depth < 6; depth++) {
    if (current == null) return const _Envelope(payload: null);
    if (current is List) {
      if (!listDataAsFirst) return _Envelope(payload: current);
      if (current.isEmpty) return const _Envelope(payload: null);
      current = current.first;
      continue;
    }
    if (current is Map) {
      final map = asMap(current);
      if (_isFailureEnvelope(map)) {
        return _Envelope(failed: true, error: _envelopeMessage(map));
      }
      final data = map['data'];
      if (data is Map) {
        current = data;
        continue;
      }
      if (data is List) {
        if (listDataAsFirst) {
          if (data.isEmpty) return const _Envelope(payload: null);
          current = data.first;
          continue;
        }
        return _Envelope(payload: data);
      }
      return _Envelope(payload: map);
    }
    return _Envelope(payload: current);
  }
  return const _Envelope(payload: null);
}

String? _dateText(Object? value) {
  final raw = asString(value);
  if (raw == null) return null;
  if (RegExp(r'^\d{10}$').hasMatch(raw)) {
    final dt = DateTime.fromMillisecondsSinceEpoch(int.parse(raw) * 1000);
    return _formatYmd(dt);
  }
  if (RegExp(r'^\d{13}$').hasMatch(raw)) {
    final dt = DateTime.fromMillisecondsSinceEpoch(int.parse(raw));
    return _formatYmd(dt);
  }
  // "2026-12-25 08:30:00" / "2026-12-25 更新" / "2026/12/25" 统一取日期部分。
  final match = RegExp(
    r'(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})',
  ).firstMatch(raw);
  if (match != null) {
    final y = match.group(1)!;
    final m = match.group(2)!.padLeft(2, '0');
    final d = match.group(3)!.padLeft(2, '0');
    return '$y-$m-$d';
  }
  return raw;
}

String _formatYmd(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

int? _positiveInt(Object? value) {
  final parsed = asInt(value);
  return parsed != null && parsed > 0 ? parsed : null;
}

Object? _firstNonEmpty(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = json[key];
    if (value == null) continue;
    if (value is String && value.trim().isEmpty) continue;
    if (value is List && value.isEmpty) continue;
    return value;
  }
  return null;
}

/// 榜单往期（/rank/vol）中的一期。
///
/// 兼容两类真实形态：
/// - 旧版/年份分组：info[].vols[] 下的 volid / volname / voltitle /
///   volname2 / voltime / outer_text，其中 volid 映射为切期用 rankCid；
/// - 扁平/新接口：rank_id / rank_cid / vol_name / vol_date 等字段。
class RankVolItem {
  const RankVolItem({
    this.rankId,
    this.rankCid,
    this.vol,
    this.name = '',
    this.date,
    this.isCurrent = false,
  });

  /// 该期显式携带的榜单 ID（未携带为 null，切期时沿用榜单自身 rankId）。
  final int? rankId;

  /// 该期显式携带的期数/分类 ID：来自 rank_cid 或 volid。
  ///
  /// 切期时作为 rankAudio / rankInfo 的 rankCid 参数回传。
  final int? rankCid;

  /// 期数序号或期数标识（如 "359" / "vol.32"）。
  final String? vol;

  /// 展示标题（如 "359期" / "12月25日"）。
  final String name;

  /// 展示日期（规范化为 yyyy-MM-dd；无法识别时保留原文）。
  final String? date;

  /// 上游是否显式标记为当前期（旧接口无此标记时靠 base rankCid 匹配）。
  final bool isCurrent;

  static const _volSourceKeys = [
    'rank_id',
    'rankId',
    'rankid',
    'rankID',
    'rank_cid',
    'rankCid',
    'rankcid',
    'rankCID',
    'cid',
    'volid',
    'vol_id',
    'volId',
    'volID',
    'vol',
    'vol_name',
    'volName',
    'volname',
    'voltitle',
    'voltime',
    'vol_date',
    'volDate',
    'is_current',
    'isCurrent',
  ];

  static Map<String, dynamic> _pickSource(Map<String, dynamic> json) {
    for (final key in const [
      'vol_info',
      'volInfo',
      'info',
      'rank_info',
      'rankInfo',
      'base',
    ]) {
      final nested = json[key];
      if (nested is Map) {
        final map = asMap(nested);
        if (map.isNotEmpty && map.keys.any(_volSourceKeys.contains)) {
          return {...json, ...map};
        }
      } else if (nested is List &&
          nested.isNotEmpty &&
          nested.first is Map) {
        final map = asMap(nested.first);
        if (map.isNotEmpty && map.keys.any(_volSourceKeys.contains)) {
          return {...json, ...map};
        }
      }
    }
    return json;
  }

  factory RankVolItem.fromJson(Map<String, dynamic> json) {
    final source = _pickSource(json);
    final rankId = _positiveInt(
      _firstNonEmpty(source, const ['rank_id', 'rankId', 'rankid', 'rankID']),
    );
    // rank_cid 优先，其次旧版/年份分组里的 volid（与榜单歌曲 rank_cid 同值）。
    final rawCid = _firstNonEmpty(source, const [
      'rank_cid',
      'rankCid',
      'rankcid',
      'rankCID',
      'cid',
      'volid',
      'vol_id',
      'volId',
      'volID',
    ]);
    final rankCid = rawCid == null ? null : asInt(rawCid);
    final vol = asString(
      _firstNonEmpty(source, const [
        'vol',
        'volume',
        'vol_num',
        'volNum',
        'vol_no',
        'volNo',
        'period_no',
        'periodNo',
        'issue',
      ]),
    );
    final rawName = asString(
      _firstNonEmpty(source, const [
        'vol_name',
        'volName',
        'volname',
        'voltitle',
        'vol_title',
        'volTitle',
        'name',
        'period_name',
        'periodName',
        'issue_name',
        'title',
      ]),
    );
    final date = _dateText(
      _firstNonEmpty(source, const [
        'vol_date',
        'volDate',
        'date',
        'voltime',
        'volTime',
        'outer_text',
        'outerText',
        'volname2',
        'update_date',
        'updateDate',
        'update_time',
        'updateTime',
        'publish_date',
        'publishDate',
        'period_date',
        'periodDate',
        'time',
      ]),
    );
    final isCurrent =
        asBool(
          _firstNonEmpty(source, const [
            'is_current',
            'isCurrent',
            'current',
            'is_now',
            'isNow',
            'is_new',
            'isNew',
          ]),
        ) ??
        false;
    var name = rawName ?? '';
    if (name.isEmpty && vol != null) {
      name = RegExp(r'^\d+$').hasMatch(vol) ? '第$vol期' : vol;
    }
    if (name.isEmpty && date != null) name = date;
    if (name.isEmpty && (rankId != null || rankCid != null)) {
      name = '期数 ${rankCid ?? rankId}';
    }
    return RankVolItem(
      rankId: rankId,
      rankCid: rankCid,
      vol: vol,
      name: name,
      date: date,
      isCurrent: isCurrent,
    );
  }

  int resolveRankId(int baseRankId) => rankId ?? baseRankId;

  int resolveRankCid(int baseRankCid) => rankCid ?? baseRankCid;

  /// 响应是否显式携带了任何可用于请求该期的区分参数。
  bool get hasExplicitTarget => rankId != null || rankCid != null;

  /// 是否代表「当前最新榜单」（显式当前标记，或参数与当前榜单一致）。
  bool isBasePeriod({required int baseRankId, required int baseRankCid}) {
    if (isCurrent) return true;
    if (!hasExplicitTarget) return false;
    return resolveRankId(baseRankId) == baseRankId &&
        resolveRankCid(baseRankCid) == baseRankCid;
  }

  /// 能否通过 rankAudio(rankId, rankCid) 加载到不同的一期歌曲。
  ///
  /// 真实场景：rankId 通常保持榜单 ID 不变，期数由 rankCid（volid）区分；
  /// 仅当响应显式给出且与当前榜单参数不同时才成立。
  bool canSwitchFrom({required int baseRankId, required int baseRankCid}) {
    if (!hasExplicitTarget) return false;
    return resolveRankId(baseRankId) != baseRankId ||
        resolveRankCid(baseRankCid) != baseRankCid;
  }

  bool canSelect({required int baseRankId, required int baseRankCid}) =>
      isBasePeriod(baseRankId: baseRankId, baseRankCid: baseRankCid) ||
      canSwitchFrom(baseRankId: baseRankId, baseRankCid: baseRankCid);

  String get displayTitle => name;

  /// 去重/选中比较用的稳定标识。
  String get selectionKey {
    if (hasExplicitTarget) {
      return 'id:${rankId ?? ''}:${rankCid ?? ''}';
    }
    final parts = <String>[
      if (vol != null && vol!.isNotEmpty) vol!,
      if (name.isNotEmpty) name,
      if (date != null && date!.isNotEmpty) date!,
    ];
    return 'v:${parts.join('|')}';
  }
}

/// rankVol 解析结果：区分失败信封与成功空列表。
class RankVolResult {
  const RankVolResult({this.items = const [], this.failed = false, this.message});

  final List<RankVolItem> items;
  final bool failed;
  final String? message;
}

bool _looksLikeVolItem(Map<String, dynamic> map) {
  for (final key in const [
    'volid',
    'vol_id',
    'volId',
    'volID',
    'volname',
    'vol_name',
    'volName',
    'voltitle',
    'voltime',
    'volTime',
    'outer_text',
    'volname2',
    'vol_date',
    'volDate',
    'rank_cid',
    'rankCid',
    'rankcid',
    'rank_id',
    'rankId',
    'rankid',
    'period',
    'issue',
    'vol',
  ]) {
    if (map.containsKey(key)) return true;
  }
  return false;
}

bool _hasVolDescendant(dynamic node, int depth) {
  if (node == null || depth > 5) return false;
  if (node is List) {
    for (final child in node) {
      if (_hasVolDescendant(child, depth + 1)) return true;
    }
    return false;
  }
  if (node is Map) {
    final map = asMap(node);
    if (_looksLikeVolItem(map)) return true;
    for (final value in map.values) {
      if ((value is Map || value is List) &&
          _hasVolDescendant(value, depth + 1)) {
        return true;
      }
    }
  }
  return false;
}

/// 解析 /rank/vol 返回。
///
/// 同时兼容：
/// - 年份分组结构 data.info[].vols[]（旧版实测形态，含 volid / volname 等）；
/// - 扁平列表 info[] / data[] / list[]（可能含 rank_id / rank_cid）；
/// - 单条记录对象。
RankVolResult parseRankVolResponse(dynamic raw) {
  final resolved = _resolveEnvelope(raw);
  if (resolved.failed) {
    return RankVolResult(
      failed: true,
      message: resolved.error ?? '加载往期失败',
    );
  }
  final collected = <Map<String, dynamic>>[];

  void visit(dynamic node, int depth) {
    if (node == null || depth > 6) return;
    if (node is List) {
      for (final child in node) {
        visit(child, depth + 1);
      }
      return;
    }
    if (node is Map) {
      final map = asMap(node);
      // 先展开列表/分组包装层：避免把带 rank_id/rank_cid 的响应根误当单条
      // 记录（如 {rank_id, rank_cid, info: [vols...]}）而丢掉真正的往期列表。
      var expanded = false;
      for (final key in const [
        'vols',
        'info',
        'vol_list',
        'volList',
        'list',
        'items',
        'records',
        'data',
      ]) {
        final child = map[key];
        if ((child is Map || child is List) &&
            _hasVolDescendant(child, depth + 1)) {
          visit(child, depth + 1);
          expanded = true;
        }
      }
      if (expanded) return;
      if (_looksLikeVolItem(map)) {
        collected.add(map);
        return;
      }
      for (final value in map.values) {
        if (value is Map || value is List) visit(value, depth + 1);
      }
    }
  }

  visit(resolved.payload, 0);
  final items = <RankVolItem>[];
  final seen = <String>{};
  for (final map in collected) {
    final item = RankVolItem.fromJson(map);
    if (item.name.isEmpty && !item.hasExplicitTarget) continue;
    if (seen.add(item.selectionKey)) items.add(item);
  }
  return RankVolResult(items: items);
}

/// 榜单头部增强信息（/rank/info 或 /rank/top 中的一项）。
class RankHeaderMeta {
  const RankHeaderMeta({
    this.rankId,
    this.rankCid,
    this.rankName = '',
    this.intro = '',
    this.updateFrequency = '',
    this.updateDate,
    this.coverUrl,
    this.songCount,
  });

  final int? rankId;

  /// 该条信息对应的期数 CID（rank_cid，未提供为 null）。
  final int? rankCid;
  final String rankName;
  final String intro;
  final String updateFrequency;
  final String? updateDate;
  final String? coverUrl;
  final int? songCount;

  bool get hasContent =>
      rankName.isNotEmpty ||
      intro.isNotEmpty ||
      updateFrequency.isNotEmpty ||
      (updateDate != null && updateDate!.isNotEmpty) ||
      (coverUrl != null && coverUrl!.isNotEmpty) ||
      (rankCid != null && rankCid! > 0) ||
      (songCount != null && songCount! > 0);

  /// 用 [fallback] 补全本对象缺失的字段（本对象已有值优先）。
  RankHeaderMeta mergeFallback(RankHeaderMeta? fallback) {
    if (fallback == null) return this;
    return RankHeaderMeta(
      rankId: rankId ?? fallback.rankId,
      rankCid: rankCid ?? fallback.rankCid,
      rankName: rankName.isNotEmpty ? rankName : fallback.rankName,
      intro: intro.isNotEmpty ? intro : fallback.intro,
      updateFrequency: updateFrequency.isNotEmpty
          ? updateFrequency
          : fallback.updateFrequency,
      updateDate: (updateDate != null && updateDate!.isNotEmpty)
          ? updateDate
          : fallback.updateDate,
      coverUrl: (coverUrl != null && coverUrl!.isNotEmpty)
          ? coverUrl
          : fallback.coverUrl,
      songCount: songCount ?? fallback.songCount,
    );
  }

  factory RankHeaderMeta.fromJson(Map<String, dynamic> json) {
    var source = json;
    for (final key in const [
      'rank_info',
      'rankInfo',
      'info',
      'base',
    ]) {
      final nested = source[key];
      if (nested is Map) {
        final map = asMap(nested);
        if (map.isNotEmpty &&
            (map.containsKey('rankid') ||
                map.containsKey('rank_id') ||
                map.containsKey('rankname') ||
                map.containsKey('rank_name') ||
                map.containsKey('name'))) {
          source = {...source, ...map};
          break;
        }
      } else if (nested is List && nested.isNotEmpty && nested.first is Map) {
        final map = asMap(nested.first);
        if (map.isNotEmpty &&
            (map.containsKey('rankid') ||
                map.containsKey('rank_id') ||
                map.containsKey('rankname') ||
                map.containsKey('rank_name') ||
                map.containsKey('name'))) {
          source = {...source, ...map};
          break;
        }
      }
    }
    final rawName = asString(
      _firstNonEmpty(source, const [
        'rankname',
        'rank_name',
        'rankName',
        'name',
        'title',
      ]),
    );
    return RankHeaderMeta(
      rankId: _positiveInt(
        _firstNonEmpty(source, const ['rankid', 'rank_id', 'rankId', 'id']),
      ),
      rankCid: _positiveInt(
        _firstNonEmpty(source, const [
          'rank_cid',
          'rankCid',
          'rankcid',
          'rankCID',
        ]),
      ),
      rankName: rawName ?? '',
      intro:
          asString(
            _firstNonEmpty(source, const [
              'intro',
              'description',
              'desc',
              'summary',
              'rank_intro',
              'rankIntro',
            ]),
          ) ??
          '',
      updateFrequency:
          asString(
            _firstNonEmpty(source, const [
              'update_frequency',
              'updateFrequency',
              'frequency',
              'period',
              'update_period',
              'updatePeriod',
            ]),
          ) ??
          '',
      updateDate: _dateText(
        _firstNonEmpty(source, const [
          'update_date',
          'updateDate',
          'update_time',
          'updateTime',
          'publish_date',
          'publishDate',
          'publish_time',
          'publishTime',
          'pubdate',
          'date',
          'timestamp',
        ]),
      ),
      coverUrl: normalizeImageUrl(
        asString(
          _firstNonEmpty(source, const [
            'imgurl',
            'img_url',
            'imgUrl',
            'img_cover',
            'imgCover',
            'img_9',
            'sizable_cover',
            'sizableCover',
            'bannerurl',
            'banner_url',
            'bannerUrl',
            'banner7url',
            'cover',
            'pic',
            'img',
          ]),
        ),
      ),
      songCount: _positiveInt(
        _firstNonEmpty(source, const [
          'song_total',
          'songTotal',
          'song_count',
          'songCount',
          'songcount',
          'song_num',
          'songNum',
          'total',
          'count',
        ]),
      ),
    );
  }
}

/// 解析 /rank/info 返回；失败/空返回 null（调用方静默降级）。
RankHeaderMeta? parseRankInfoResponse(dynamic raw) {
  final resolved = _resolveEnvelope(raw, listDataAsFirst: true);
  if (resolved.failed) return null;
  final payload = resolved.payload;
  if (payload is! Map) return null;
  final map = asMap(payload);
  if (map.isEmpty) return null;
  var source = map;
  final inner = map['info'] ?? map['rank_info'] ?? map['rankInfo'];
  if (inner is Map) {
    source = {...map, ...asMap(inner)};
  } else if (inner is List && inner.isNotEmpty && inner.first is Map) {
    source = {...map, ...asMap(inner.first)};
  }
  final meta = RankHeaderMeta.fromJson(source);
  return meta.hasContent ? meta : null;
}

/// 解析 /rank/top 返回的推荐榜单列表（容错取所有含榜单字段的对象）。
List<RankHeaderMeta> parseRankTopResponse(dynamic raw) {
  final resolved = _resolveEnvelope(raw);
  if (resolved.failed) return const [];
  final collected = <Map<String, dynamic>>[];

  void visit(dynamic node, int depth) {
    if (node == null || depth > 5) return;
    if (node is List) {
      for (final item in node) {
        visit(item, depth + 1);
      }
      return;
    }
    if (node is! Map) return;
    final map = asMap(node);
    final hasId =
        _positiveInt(
          _firstNonEmpty(map, const ['rankid', 'rank_id', 'rankId', 'id']),
        ) !=
        null;
    final hasName =
        asString(
          _firstNonEmpty(map, const [
            'rankname',
            'rank_name',
            'rankName',
            'name',
          ]),
        ) !=
        null;
    if ((hasId || hasName) &&
        (map.containsKey('intro') ||
            map.containsKey('update_frequency') ||
            map.containsKey('imgurl') ||
            map.containsKey('songinfo') ||
            map.containsKey('rankname') ||
            map.containsKey('rank_name') ||
            map.containsKey('rankid') ||
            map.containsKey('rank_id'))) {
      collected.add(map);
    }
    for (final key in const [
      'info',
      'list',
      'ranks',
      'rank_list',
      'rankList',
      'data',
      'items',
      'children',
      'groups',
    ]) {
      final child = map[key];
      if (child is Map || child is List) visit(child, depth + 1);
    }
  }

  visit(resolved.payload, 0);
  final metas = <RankHeaderMeta>[];
  final seen = <String>{};
  for (final map in collected) {
    final meta = RankHeaderMeta.fromJson(map);
    if (!meta.hasContent) continue;
    final key = '${meta.rankId ?? ''}|${meta.rankCid ?? ''}|${meta.rankName}';
    if (seen.add(key)) metas.add(meta);
  }
  return metas;
}

/// 在 /rank/top 结果中匹配榜单。
///
/// 匹配优先级：显式 rankCid（历史期必须精确命中）→ rankId → 同名
/// （[allowNameFallback] 为 false 时禁用同名回退，防止历史期串入当前期信息）。
RankHeaderMeta? findRankTopMeta(
  List<RankHeaderMeta> metas, {
  required int rankId,
  String? rankName,
  int? rankCid,
  bool allowNameFallback = true,
}) {
  if (rankCid != null && rankCid > 0) {
    for (final meta in metas) {
      if (meta.rankCid == rankCid &&
          (meta.rankId == null || rankId <= 0 || meta.rankId == rankId)) {
        return meta;
      }
    }
  }
  if (rankId > 0) {
    for (final meta in metas) {
      if (meta.rankId != rankId) continue;
      // 给定历史期 rankCid 时，若条目明确属于另一个期数（rank_cid 不同），
      // 不按 rankId 回退匹配，避免把当前期简介显示到历史期。
      if (rankCid != null &&
          rankCid > 0 &&
          meta.rankCid != null &&
          meta.rankCid != rankCid) {
        continue;
      }
      return meta;
    }
  }
  if (!allowNameFallback) return null;
  final name = rankName?.trim() ?? '';
  if (name.isNotEmpty) {
    for (final meta in metas) {
      if (meta.rankName.trim() == name) return meta;
    }
  }
  return null;
}
