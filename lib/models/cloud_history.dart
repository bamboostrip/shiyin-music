import 'model_parsing.dart';

/// 概念版（youth）播放历史中的歌手信息。
class CloudHistorySinger {
  const CloudHistorySinger({this.id = '', this.name = '', this.singerPic});

  final String id;
  final String name;
  final String? singerPic;

  Map<String, dynamic> toCacheJson() => <String, dynamic>{
    'id': id,
    'name': name,
    if (singerPic != null) 'pic': singerPic,
  };

  /// 从本地同步缓存还原（字段已是解析后的规范值，不再走接口容错解析）。
  factory CloudHistorySinger.fromCacheJson(Map<String, dynamic> json) {
    return CloudHistorySinger(
      id: json['id'] is String ? json['id'] as String : '',
      name: json['name'] is String ? json['name'] as String : '',
      singerPic: json['pic'] is String ? json['pic'] as String : null,
    );
  }

  factory CloudHistorySinger.fromJson(Map<String, dynamic> json) {
    return CloudHistorySinger(
      id:
          _pickString(json, const [
            'id',
            'singerid',
            'singer_id',
            'singerId',
            'SingerId',
            'SingerID',
            'author_id',
            'authorId',
            'userid',
            'user_id',
          ]) ??
          '',
      name:
          _pickString(json, const [
            'name',
            'singer_name',
            'singerName',
            'singername',
            'SingerName',
            'author_name',
            'authorName',
            'author',
          ]) ??
          '',
      singerPic: _normalizeCloudImageUrl(
        _pickString(json, const [
          'singer_pic',
          'singerPic',
          'sizable_avatar',
          'avatar',
          'pic',
          'avatar_url',
          'avatarUrl',
        ]),
      ),
    );
  }
}

/// 概念版播放历史条目里的歌曲详情。
class CloudPlayHistorySongInfo {
  const CloudPlayHistorySongInfo({
    this.name = '未知歌曲',
    this.singerText = '未知歌手',
    this.singers = const [],
    this.hash = '',
    this.albumId,
    this.albumName,
    this.cover,
    this.durationMs,
    this.mixSongId,
    this.audioId,
    this.fileId,
  });

  final String name;
  final String singerText;
  final List<CloudHistorySinger> singers;
  final String hash;
  final String? albumId;
  final String? albumName;
  final String? cover;
  final int? durationMs;
  final int? mixSongId;
  final String? audioId;
  final String? fileId;

  Map<String, dynamic> toCacheJson() => <String, dynamic>{
    'name': name,
    'singerText': singerText,
    'singers': <Map<String, dynamic>>[
      for (final singer in singers) singer.toCacheJson(),
    ],
    'hash': hash,
    if (albumId != null) 'albumId': albumId,
    if (albumName != null) 'albumName': albumName,
    if (cover != null) 'cover': cover,
    if (durationMs != null) 'durationMs': durationMs,
    if (mixSongId != null) 'mixSongId': mixSongId,
    if (audioId != null) 'audioId': audioId,
    if (fileId != null) 'fileId': fileId,
  };

  /// 从本地同步缓存还原（跳过 `fromJson` 的歌名/歌手推断，保证原样往返）。
  factory CloudPlayHistorySongInfo.fromCacheJson(Map<String, dynamic> json) {
    final rawSingers = json['singers'];
    return CloudPlayHistorySongInfo(
      name: json['name'] is String ? json['name'] as String : '未知歌曲',
      singerText: json['singerText'] is String
          ? json['singerText'] as String
          : '未知歌手',
      singers: rawSingers is List
          ? rawSingers
                .whereType<Map>()
                .map(
                  (singer) => CloudHistorySinger.fromCacheJson(asMap(singer)),
                )
                .toList()
          : const [],
      hash: json['hash'] is String ? json['hash'] as String : '',
      albumId: json['albumId'] is String ? json['albumId'] as String : null,
      albumName: json['albumName'] is String
          ? json['albumName'] as String
          : null,
      cover: json['cover'] is String ? json['cover'] as String : null,
      durationMs: _cacheInt(json['durationMs']),
      mixSongId: _cacheInt(json['mixSongId']),
      audioId: json['audioId'] is String ? json['audioId'] as String : null,
      fileId: json['fileId'] is String ? json['fileId'] as String : null,
    );
  }

  /// 复制并覆盖指定字段（用于根 mxid 回填 info.mixSongId）。
  CloudPlayHistorySongInfo copyWith({int? mixSongId}) {
    return CloudPlayHistorySongInfo(
      name: name,
      singerText: singerText,
      singers: singers,
      hash: hash,
      albumId: albumId,
      albumName: albumName,
      cover: cover,
      durationMs: durationMs,
      mixSongId: mixSongId ?? this.mixSongId,
      audioId: audioId,
      fileId: fileId,
    );
  }

  factory CloudPlayHistorySongInfo.fromJson(Map<String, dynamic> json) {
    final albumInfo = asMap(
      json['albuminfo'] ?? json['album_info'] ?? json['albumInfo'],
    );
    final audioInfo = asMap(json['audio_info'] ?? json['audioInfo']);
    final transParam = asMap(json['trans_param'] ?? json['transParam']);

    // 根字段优先，缺失/空白时回退嵌套 audio_info（对齐 .NET ParseSongInfo）。
    var singers = _parseCloudSingers(json);
    if (singers.isEmpty && audioInfo.isNotEmpty) {
      singers = _parseCloudSingers(audioInfo);
    }
    final singerFallback =
        _pickString(json, _cloudSingerTextKeys) ??
        _pickString(audioInfo, _cloudSingerTextKeys);
    var singerText = singers.isNotEmpty
        ? singers.map((singer) => singer.name).join('、')
        : singerFallback;

    final rawName =
        _pickString(json, _cloudSongNameKeys) ??
        _pickString(audioInfo, _cloudSongNameKeys);
    var name = rawName ?? '未知歌曲';

    // 对齐 .NET：`歌手 - 歌名` 形式且前缀与歌手匹配时剥离前缀作为歌名，
    // 否则保留原始歌名；无歌手信息时用 dash 前缀补歌手名。
    final dashIndex = rawName?.indexOf(' - ') ?? -1;
    if (rawName != null && dashIndex > 0) {
      final prefix = rawName.substring(0, dashIndex).trim();
      final title = rawName.substring(dashIndex + 3).trim();
      if ((singerText == null || singerText.isEmpty) && prefix.isNotEmpty) {
        singerText = prefix;
      }
      final lowerPrefix = prefix.toLowerCase();
      final allSingersInPrefix =
          singers.isNotEmpty &&
          singers.every(
            (singer) =>
                singer.name.isNotEmpty &&
                lowerPrefix.contains(singer.name.toLowerCase()),
          );
      final prefixMatchesSingerText =
          singerText != null &&
          singerText.isNotEmpty &&
          lowerPrefix == singerText.toLowerCase();
      if (title.isNotEmpty &&
          (allSingersInPrefix || prefixMatchesSingerText)) {
        name = title;
      }
    }

    // 歌手列表缺失但歌手文本已知：补一个占位歌手（对齐 .NET）。
    if (singers.isEmpty &&
        singerText != null &&
        singerText.isNotEmpty) {
      singers = [CloudHistorySinger(id: '0', name: singerText)];
    }
    final resolvedSingerText = singers.isNotEmpty
        ? singers.map((singer) => singer.name).join('、')
        : '未知歌手';

    final coverRaw =
        _pickString(json, const [
          'cover',
          'pic',
          'img',
          'album_sizable_cover',
          'albumSizableCover',
        ]) ??
        _pickString(transParam, const ['union_cover', 'unionCover']) ??
        _pickString(albumInfo, const [
          'cover',
          'sizable_cover',
          'sizableCover',
          'pic',
        ]) ??
        _pickString(audioInfo, const ['img', 'cover', 'pic']);

    final albumId =
        _pickString(json, const [
          'album_id',
          'albumId',
          'albumid',
          'AlbumID',
        ]) ??
        _pickString(albumInfo, const ['album_id', 'albumId', 'albumid', 'id']) ??
        _pickString(audioInfo, const ['album_id', 'albumId', 'albumid']);
    final albumName =
        _pickString(json, const [
          'album_name',
          'albumName',
          'albumname',
          'AlbumName',
        ]) ??
        _pickString(albumInfo, const ['album_name', 'albumName', 'name']) ??
        _pickString(audioInfo, const ['album_name', 'albumName']);

    final hash =
        _pickString(json, const [
          'hash',
          'hash_std',
          'hash_128',
          'Hash',
          'FileHash',
        ]) ??
        _pickString(audioInfo, const [
          'hash_128',
          'hash',
          'hash_std',
          'Hash',
          'FileHash',
        ]) ??
        '';
    final mixSongId =
        _pickInt(json, const [
          'mixsongid',
          'mix_song_id',
          'mixSongId',
          'MixSongId',
          'MixSongID',
          'mxid',
          'album_audio_id',
          'albumAudioId',
        ]) ??
        _pickInt(audioInfo, const [
          'mixsongid',
          'mix_song_id',
          'mixSongId',
          'mxid',
          'album_audio_id',
          'albumAudioId',
        ]);
    final audioId =
        _pickString(json, const [
          'audio_id',
          'audioId',
          'audioid',
          'AudioID',
        ]) ??
        _pickString(audioInfo, const [
          'audio_id',
          'audioId',
          'audioid',
          'AudioID',
        ]);
    final fileId =
        _pickString(json, const [
          'fileid',
          'file_id',
          'fileId',
          'FileId',
          'FileID',
        ]) ??
        _pickString(audioInfo, const [
          'fileid',
          'file_id',
          'fileId',
          'FileId',
          'FileID',
        ]);

    return CloudPlayHistorySongInfo(
      name: name,
      singerText: resolvedSingerText,
      singers: singers,
      hash: hash,
      albumId: albumId,
      albumName: albumName,
      cover: _normalizeCloudImageUrl(coverRaw),
      durationMs: _parseCloudDurationMs(json, audioInfo),
      mixSongId: mixSongId,
      audioId: audioId,
      fileId: fileId,
    );
  }
}

/// 概念版播放历史单条记录（含删除墓碑记录）。
class CloudPlayHistoryItem {
  const CloudPlayHistoryItem({
    this.mixSongId,
    this.playedAtUnixSeconds = 0,
    this.playCount = 0,
    this.operation = 1,
    this.historyId,
    this.info,
  });

  final int? mixSongId;
  final int playedAtUnixSeconds;
  final int playCount;

  /// 1 为新增/播放记录，0 为删除墓碑。
  final int operation;
  final String? historyId;
  final CloudPlayHistorySongInfo? info;

  bool get isTombstone => operation == 0;

  Map<String, dynamic> toCacheJson() => <String, dynamic>{
    if (mixSongId != null) 'mxid': mixSongId,
    'ot': playedAtUnixSeconds,
    'pc': playCount,
    'op': operation,
    if (historyId != null) 'historyId': historyId,
    if (info != null) 'info': info!.toCacheJson(),
  };

  /// 从本地同步缓存还原（保留根/id 信息回填后的最终状态）。
  factory CloudPlayHistoryItem.fromCacheJson(Map<String, dynamic> json) {
    final rawInfo = json['info'];
    return CloudPlayHistoryItem(
      mixSongId: _cacheInt(json['mxid']),
      playedAtUnixSeconds: _cacheInt(json['ot']) ?? 0,
      playCount: _cacheInt(json['pc']) ?? 0,
      operation: _cacheInt(json['op']) ?? 1,
      historyId: json['historyId'] is String
          ? json['historyId'] as String
          : null,
      info: rawInfo is Map
          ? CloudPlayHistorySongInfo.fromCacheJson(asMap(rawInfo))
          : null,
    );
  }

  factory CloudPlayHistoryItem.fromJson(Map<String, dynamic> json) {
    final nestedInfo = asMap(json['info']);
    CloudPlayHistorySongInfo? info;
    if (nestedInfo.isNotEmpty) {
      info = CloudPlayHistorySongInfo.fromJson(nestedInfo);
    } else if (_hasCloudSongInfoFields(json)) {
      info = CloudPlayHistorySongInfo.fromJson(json);
    } else {
      info = null;
    }

    final rawRootMixSongId = _pickInt(json, const [
      'mxid',
      'mixsongid',
      'mix_song_id',
      'mixSongId',
      'MixSongId',
      'MixSongID',
      'album_audio_id',
      'albumAudioId',
    ]);
    // 对齐 .NET：根 mxid <= 0 视为未提供，回退 info.mixSongId；
    // 根 mxid > 0 且 info.mixSongId 缺失/非正时，把 info.mixSongId 回填为根 mxid。
    final rootMixSongId =
        rawRootMixSongId != null && rawRootMixSongId > 0
        ? rawRootMixSongId
        : null;
    final infoMixSongId = info?.mixSongId;
    final positiveInfoMixSongId =
        infoMixSongId != null && infoMixSongId > 0 ? infoMixSongId : null;
    final mixSongId = rootMixSongId ?? positiveInfoMixSongId;
    if (info != null &&
        rootMixSongId != null &&
        (infoMixSongId == null || infoMixSongId <= 0)) {
      info = info.copyWith(mixSongId: rootMixSongId);
    }

    return CloudPlayHistoryItem(
      mixSongId: mixSongId,
      playedAtUnixSeconds:
          _pickInt(json, const [
            'ot',
            'operated_at',
            'operatedAt',
            'operate_time',
            'operateTime',
            'played_at',
            'playedAt',
            'play_time',
            'playTime',
            'time',
            'timestamp',
          ]) ??
          0,
      playCount:
          _pickInt(json, const ['pc', 'play_count', 'playCount', 'count']) ?? 0,
      operation:
          _pickInt(json, const [
            'op',
            'operation',
            'operate',
            'operate_type',
            'action',
          ]) ??
          1,
      historyId: _pickString(json, const [
        'history_id',
        'historyId',
        'historyid',
        'hid',
        'id',
      ]),
      info: info,
    );
  }
}

/// 概念版播放历史分页。
class CloudPlayHistoryPage {
  const CloudPlayHistoryPage({
    this.cursor,
    this.hasMore = false,
    this.items = const [],
  });

  final String? cursor;
  final bool hasMore;
  final List<CloudPlayHistoryItem> items;

  factory CloudPlayHistoryPage.fromJson(Map<String, dynamic> json) {
    final payload = _unwrapCloudPagePayload(json);
    final rawItems = payload['songs'] is List
        ? asList(payload['songs'])
        : payload['list'] is List
        ? asList(payload['list'])
        : json['data'] is List
        ? asList(json['data'])
        : const <dynamic>[];

    final cursor = _pickString(payload, const [
      'bp',
      'cursor',
      'next_bp',
      'nextBp',
      'next_cursor',
      'nextCursor',
    ]);
    final items = rawItems
        .whereType<Map>()
        .map((item) => CloudPlayHistoryItem.fromJson(asMap(item)))
        .toList();
    // 对齐 .NET：has_more 存在时按标志位且必须有游标；缺省时列表非空且有
    // 游标才认为还有下一页（避免空列表 + 旧 bp 造成无限翻页）。
    final rawHasMore = _pickRaw(payload, const [
      'has_more',
      'hasMore',
      'has_next',
      'hasNext',
      'more',
    ]);
    final bool hasMore;
    if (rawHasMore != null) {
      hasMore = _toCloudBool(rawHasMore) && cursor != null;
    } else {
      hasMore = items.isNotEmpty && cursor != null;
    }

    return CloudPlayHistoryPage(
      cursor: cursor,
      hasMore: hasMore,
      items: items,
    );
  }
}

/// 概念版播放历史上传结果。
class YouthPlayHistoryUploadResult {
  const YouthPlayHistoryUploadResult({
    required this.accepted,
    this.nextCursor,
    this.uploadedMixSongIds = const [],
    this.failedMixSongIds = const [],
    this.errorMessage,
  });

  final bool accepted;
  final String? nextCursor;
  final List<int> uploadedMixSongIds;
  final List<int> failedMixSongIds;
  final String? errorMessage;

  factory YouthPlayHistoryUploadResult.fromJson(Map<String, dynamic> json) {
    final uploaded = _parseIdList(
      _pickRaw(json, const [
        'uploadedMixSongIds',
        'uploaded_mix_song_ids',
        'uploaded_mixsong_ids',
        'uploadedIds',
        'uploaded_ids',
        'successIds',
        'success_ids',
      ]),
    );
    final failed = _parseIdList(
      _pickRaw(json, const [
        'failedMixSongIds',
        'failed_mix_song_ids',
        'failed_mixsong_ids',
        'failedIds',
        'failed_ids',
      ]),
    );
    final errorMessage = _pickString(json, const [
      'errorMessage',
      'error_message',
      'message',
      'msg',
      'error',
      'err',
    ]);

    final acceptedRaw = _pickRaw(json, const [
      'accepted',
      'is_accepted',
      'isAccepted',
      'ok',
      'success',
    ]);
    final bool accepted;
    if (acceptedRaw != null) {
      accepted = _toCloudBool(acceptedRaw);
    } else if (_hasEnvelopeFields(json)) {
      accepted = _envelopeAccepted(json) && failed.isEmpty;
    } else {
      accepted = uploaded.isNotEmpty && failed.isEmpty && errorMessage == null;
    }

    return YouthPlayHistoryUploadResult(
      accepted: accepted,
      nextCursor: _pickString(json, const [
        'nextCursor',
        'next_cursor',
        'cursor',
        'bp',
      ]),
      uploadedMixSongIds: uploaded,
      failedMixSongIds: failed,
      errorMessage: errorMessage,
    );
  }
}

/// CSCC 听歌事件上报结果。
class CsccListenReportResult {
  const CsccListenReportResult({
    required this.accepted,
    this.stage,
    this.status,
    this.errorCode,
    this.message,
  });

  final bool accepted;
  final String? stage;
  final int? status;
  final int? errorCode;
  final String? message;

  factory CsccListenReportResult.fromJson(Map<String, dynamic> json) {
    final status = _toInt(
      _pickRaw(json, const ['status', 'http_status', 'httpStatus']),
    );
    final errorCode = _toInt(
      _pickRaw(json, const [
        'err_code',
        'error_code',
        'errcode',
        'errorCode',
        'errCode',
      ]),
    );
    final message = _pickString(json, const [
      'message',
      'msg',
      'error_message',
      'errorMessage',
      'error',
      'err',
    ]);

    final acceptedRaw = _pickRaw(json, const [
      'accepted',
      'is_accepted',
      'isAccepted',
      'ok',
      'success',
    ]);
    final bool accepted;
    if (acceptedRaw != null) {
      accepted = _toCloudBool(acceptedRaw);
    } else if (_hasEnvelopeFields(json)) {
      accepted = _envelopeAccepted(json);
    } else {
      accepted = false;
    }

    return CsccListenReportResult(
      accepted: accepted,
      stage: _pickString(json, const [
        'stage',
        'step',
        'phase',
        'current_stage',
        'currentStage',
      ]),
      status: status,
      errorCode: errorCode,
      message: message,
    );
  }
}

const List<String> _cloudSongInfoKeys = [
  'songname',
  'song_name',
  'songName',
  'SongName',
  'name',
  'filename',
  'fileName',
  'FileName',
  'audio_name',
  'audioName',
  'ori_audio_name',
  'audio_info',
  'audioInfo',
  'singerinfo',
  'singer_info',
  'authors',
  'singers',
  'singer',
  'author_name',
  'authorName',
  'author',
  'singername',
  'singer_name',
  'singerName',
  'hash',
  'hash_std',
  'hash_128',
  'Hash',
  'FileHash',
  'cover',
  'pic',
  'img',
  'album_sizable_cover',
  'albumSizableCover',
  'trans_param',
  'transParam',
  'albuminfo',
  'album_info',
  'albumInfo',
  'album_id',
  'albumId',
  'album_name',
  'albumName',
  'timelen',
  'timelength',
  'time_length',
  'timelength_128',
  'duration',
  'duration_128',
  'duration_ms',
  'durationMs',
  'mixsongid',
  'mix_song_id',
  'mixSongId',
  'audio_id',
  'fileid',
  'file_id',
];

bool _hasCloudSongInfoFields(Map<String, dynamic> json) {
  for (final key in _cloudSongInfoKeys) {
    if (json.containsKey(key)) return true;
  }
  return false;
}

Map<String, dynamic> _unwrapCloudPagePayload(Map<String, dynamic> json) {
  final data = json['data'];
  if (data is Map && json['songs'] is! List && json['list'] is! List) {
    return asMap(data);
  }
  return json;
}

Object? _pickRaw(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = json[key];
    if (value != null) return value;
  }
  return null;
}

String? _pickString(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = _scalarString(json[key]);
    if (value != null) return value;
  }
  return null;
}

int? _pickInt(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = _toInt(json[key]);
    if (value != null) return value;
  }
  return null;
}

String? _scalarString(Object? value) {
  if (value == null || value is Map || value is List) return null;
  if (value is String) {
    final text = value.trim();
    return text.isEmpty ? null : text;
  }
  if (value is num || value is bool) {
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }
  return null;
}

int? _toInt(Object? value) {
  if (value == null || value is bool) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final text = value.trim();
    if (text.isEmpty) return null;
    return int.tryParse(text) ?? double.tryParse(text)?.toInt();
  }
  return null;
}

double? _toDouble(Object? value) {
  if (value == null || value is bool) return null;
  if (value is num) return value.toDouble();
  if (value is String) {
    final text = value.trim();
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }
  return null;
}

bool _toCloudBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final text = value.trim().toLowerCase();
    if (text.isEmpty) return false;
    if (text == 'true' || text == 'yes' || text == 'y') return true;
    if (text == 'false' || text == 'no' || text == 'n') return false;
    final number = double.tryParse(text);
    if (number != null) return number != 0;
  }
  return false;
}

List<CloudHistorySinger> _parseCloudSingers(Map<String, dynamic> json) {
  for (final key in const [
    'singerinfo',
    'singer_info',
    'authors',
    'singers',
    'singer',
  ]) {
    final raw = json[key];
    if (raw is! List) continue;
    final parsed = <CloudHistorySinger>[];
    for (final item in raw) {
      final singer = item is Map
          ? CloudHistorySinger.fromJson(asMap(item))
          : CloudHistorySinger(name: _scalarString(item) ?? '');
      if (singer.name.isEmpty) continue;
      parsed.add(singer);
    }
    if (parsed.isNotEmpty) return parsed;
  }
  return const [];
}

const List<String> _cloudSongNameKeys = [
  'songname',
  'song_name',
  'songName',
  'SongName',
  'name',
  'filename',
  'fileName',
  'FileName',
  'audio_name',
  'audioName',
  'ori_audio_name',
];

const List<String> _cloudSingerTextKeys = [
  'author_name',
  'authorName',
  'author',
  'singername',
  'singer_name',
  'singerName',
  'singer_text',
  'singerText',
  'singertext',
  'singerinfo',
  'authors',
  'singer',
];

/// 解析时长（毫秒），对齐 .NET CloudPlayHistoryParser.ParseSongInfo：
/// - 先取根 `timelen`/`timelength`，直接按毫秒（不再用 1000 阈值重解释）；
/// - 其次取 `audio_info` 内 `timelength_128`/`timelength`/`timelen`（毫秒）；
/// - 再取根 `duration`：按秒，仅当 > 10000 时视为毫秒，否则 ×1000；
/// - 最后取 `audio_info` 内 `duration_128`/`duration`（同一秒规则）。
int? _parseCloudDurationMs(
  Map<String, dynamic> json,
  Map<String, dynamic> audioInfo,
) {
  int? zero;

  int? pickMilliseconds(Map<String, dynamic> source, List<String> keys) {
    for (final key in keys) {
      final value = _toDouble(source[key]);
      if (value == null || value < 0) continue;
      if (value > 0) return value.round();
      zero ??= 0;
    }
    return null;
  }

  int? pickDuration(Map<String, dynamic> source, List<String> keys) {
    for (final key in keys) {
      final value = _toDouble(source[key]);
      if (value == null || value < 0) continue;
      if (value > 0) {
        return value > 10000 ? value.round() : (value * 1000).round();
      }
      zero ??= 0;
    }
    return null;
  }

  final direct = pickMilliseconds(json, const [
    'timelen',
    'timelength',
    'duration_ms',
    'durationMs',
  ]);
  if (direct != null) return direct;

  // audio_info 内明确毫秒时长优先于秒级 duration（对齐 .NET）。
  if (audioInfo.isNotEmpty) {
    final audioDirect = pickMilliseconds(audioInfo, const [
      'timelength_128',
      'timelength',
      'timelen',
    ]);
    if (audioDirect != null) return audioDirect;
  }

  final seconds =
      pickDuration(json, const ['duration', 'time_length', 'timeLength']);
  if (seconds != null) return seconds;

  if (audioInfo.isNotEmpty) {
    final audioSeconds = pickDuration(audioInfo, const [
      'duration_128',
      'duration',
    ]);
    if (audioSeconds != null) return audioSeconds;
  }

  return zero;
}

/// 缓存反序列化用的宽松整数读取（缓存由本应用写入，只容忍数字/数字字符串）。
int? _cacheInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

String? _normalizeCloudImageUrl(String? raw) {
  final text = _scalarString(raw);
  if (text == null) return null;
  var url = text.replaceAll('{size}', '400').replaceAll('{SIZE}', '400');
  if (url.startsWith('//')) {
    url = 'https:$url';
  } else if (url.startsWith('http://')) {
    url = 'https://${url.substring('http://'.length)}';
  }
  return url.replaceAll('c1.kgimg.com', 'imge.kugou.com');
}

List<int> _parseIdList(Object? value) {
  if (value is List) {
    final ids = <int>[];
    for (final item in value) {
      final id = item is Map
          ? _toInt(
              _pickRaw(asMap(item), const [
                'mixsongid',
                'mix_song_id',
                'mixSongId',
                'mxid',
                'id',
              ]),
            )
          : _toInt(item);
      if (id != null) ids.add(id);
    }
    return ids;
  }
  final single = _toInt(value);
  return single == null ? const [] : [single];
}

bool _hasEnvelopeFields(Map<String, dynamic> json) {
  return json.containsKey('status') ||
      json.containsKey('err_code') ||
      json.containsKey('error_code') ||
      json.containsKey('errcode') ||
      json.containsKey('errorCode') ||
      json.containsKey('errCode');
}

bool _envelopeAccepted(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final rawErrorCode =
      json['err_code'] ??
      json['error_code'] ??
      json['errcode'] ??
      json['errorCode'] ??
      json['errCode'];
  final hasStatus = rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  final hasErrorCode =
      rawErrorCode != null && rawErrorCode.toString().trim().isNotEmpty;
  final status = _toInt(rawStatus);
  final errorCode = _toInt(rawErrorCode);
  final okStatus = !hasStatus || status == 1 || status == 200;
  final okCode = !hasErrorCode || errorCode == 0;
  return okStatus && okCode;
}
