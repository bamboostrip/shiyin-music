import '../models/music_models.dart';

/// 最近一次解析到的「服务端实际音质」（码率/容器格式），仅内存。
///
/// 从控制器抽出为独立状态单例：UI（播放页音质菜单等）直接读取，不经过
/// [PlayerController] 接口——否则 94 个测试替身都得补新成员，且替身未实现
/// 时会在渲染期抛 `NoSuchMethodError`。真实控制器在解析/切换音质/本地
/// 音源时通过 [update] 刷新。
class PlaybackQualityStatus {
  PlaybackQualityStatus._();

  static final PlaybackQualityStatus instance = PlaybackQualityStatus._();

  /// 服务端实际返回的码率（kbps 或 bps，null = 未知/本地音源）。
  int? actualBr;

  /// 服务端实际返回的格式（"mp3"/"flac" 等，null = 未知）。
  String? actualFormat;

  /// 与请求档位比较后的降级标签：仅当实际低于 [requested] 时非空。
  String labelFor(AudioQuality requested) => PlayUrl.qualityLabelFor(
    br: actualBr,
    format: actualFormat,
    requested: requested,
  );

  /// 记录最近一次解析结果（本地音源/未返回码率时传 null 清空）。
  void update({int? br, String? format}) {
    actualBr = br;
    actualFormat = format;
  }

  /// 测试复位。
  void reset() => update();
}
