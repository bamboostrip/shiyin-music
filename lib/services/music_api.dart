import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config/app_config.dart';
import '../core/api_client.dart';
import '../core/api_client_interface.dart';
import '../core/rust_api_client.dart';
import '../models/music_models.dart';
import '../models/search_extras.dart';
import 'qq_playlist_service.dart';

part 'music_api_audio.dart';
part 'music_api_auth.dart';
part 'music_api_artist.dart';
part 'music_api_discover.dart';
part 'music_api_lyric.dart';
part 'music_api_lyric_parser.dart';
part 'music_api_media.dart';
part 'music_api_playlist.dart';
part 'music_api_rank.dart';
part 'music_api_report.dart';
part 'music_api_search.dart';
part 'music_api_song.dart';
part 'music_api_youth.dart';

/// 统一 API 门面。
///
/// 各领域方法（登录/歌单/排行/歌手/搜索/歌曲/歌词）以 [mixin] 形式拆分到
/// 同目录的 music_api_*.dart part 文件中，这里仅保留客户端状态。
/// 注意：域方法刻意保持为真实实例成员而非 extension——extension 走静态派发，
/// 会让测试替身（implements MusicApi 的 Fake）覆写的方法失效。
// 注意: _MusicApiSearch 声明 on _MusicApiBase, _MusicApiArtist,故 Artist 须在 Search 之前,重排会编译失败。
class MusicApi extends _MusicApiBase
    with
        _MusicApiAuth,
        _MusicApiPlaylist,
        _MusicApiRank,
        _MusicApiArtist,
        _MusicApiSearch,
        _MusicApiSong,
        _MusicApiLyric,
        _MusicApiReport,
        _MusicApiMedia,
        _MusicApiAudio,
        _MusicApiDiscover,
        _MusicApiYouth {
  MusicApi(super.client);

  String? get clientSessionId => _client.sessionId;
}

/// 各领域 mixin 共享的客户端状态（HTTP 通道）。
abstract class _MusicApiBase {
  _MusicApiBase(ApiClientInterface client) : _client = client;

  final ApiClientInterface _client;

  Object? _firstListValue(Map<String, dynamic> json) {
    for (final value in json.values) {
      if (value is List) {
        return value;
      }
      if (value is Map) {
        final nested = _firstListValue(asMap(value));
        if (nested != null) {
          return nested;
        }
      }
    }
    return null;
  }

  /// 将 Raw 透传响应归一化为 Map。
  ///
  /// 传输层会把 `{status, data}` 中的结构化 `data` 解包成根（数组会变成裸
  /// `List`），而 `asMap(List)` 返回空表，导致所有数组型 Raw 接口在真实
  /// 通道里静默丢数据。这里统一包成 `{'data': raw}`，与未解包信封形态及既有
  /// 解析器的 `data` 分支保持一致；Map 响应原样透传。
  Map<String, dynamic> _asRawMap(Object? raw) {
    if (raw is List) return {'data': raw};
    return asMap(raw);
  }

  /// 写操作统一信封校验：成功条件为 `status` 为 1/200 或缺省，且
  /// `err_code`/`error_code`/`errcode`/`errorCode`/`errCode` 错误码为 0
  /// 或缺省；否则抛 [ApiException]。
  /// 错误消息优先取 `error`/`err`/`msg`/`message`，再兼容
  /// `errmsg`/`error_message`/`error_msg`，缺失时回退错误码。
  void _ensureWriteSuccess(dynamic raw, String action) {
    final json = asMap(raw);
    final rawStatus = json['status'];
    final status = asInt(rawStatus);
    final hasStatus =
        rawStatus != null && rawStatus.toString().trim().isNotEmpty;
    final rawErrorCode = _rawErrorCode(json);
    final errorCode = asInt(rawErrorCode);
    final hasErrorCode = rawErrorCode != null;
    final okStatus = !hasStatus || status == 1 || status == 200;
    final okCode = !hasErrorCode || errorCode == 0;
    if (okStatus && okCode) return;

    final message = _writeErrorMessage(json);
    final detail = message != null
        ? '：$message'
        : hasErrorCode
        ? '（错误码：${rawErrorCode.toString().trim()}）'
        : hasStatus
        ? '（状态码：${rawStatus.toString().trim()}）'
        : '';
    throw ApiException('$action失败$detail', statusCode: errorCode);
  }

  /// 读取错误码字段：.NET 响应优先 `err_code`，兼容其余常见别名；
  /// null/空白字符串视为缺省。
  Object? _rawErrorCode(Map<String, dynamic> json) {
    for (final key in const [
      'err_code',
      'error_code',
      'errcode',
      'errorCode',
      'errCode',
    ]) {
      final value = json[key];
      if (value != null && value.toString().trim().isNotEmpty) return value;
    }
    return null;
  }

  String? _writeErrorMessage(Map<String, dynamic> json) {
    for (final key in const [
      'error',
      'err',
      'msg',
      'message',
      'errmsg',
      'error_message',
      'error_msg',
    ]) {
      final value = json[key];
      if (value == null || value is List) continue;
      if (value is Map) {
        final nested =
            asString(value['message']) ??
            asString(value['msg']) ??
            asString(value['error']) ??
            asString(value['errmsg']) ??
            asString(value['error_message']) ??
            asString(value['error_msg']);
        if (nested != null) return nested;
        continue;
      }
      final message = asString(value);
      if (message != null) return message;
    }
    return null;
  }
}
