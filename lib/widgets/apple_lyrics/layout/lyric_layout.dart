import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:shiyin_music/widgets/apple_lyrics/models/lyric_line.dart';
import 'lyric_preferences.dart';
import 'package:shiyin_music/core/utils/lyric_wrap_plan.dart';

/// Apple Music 风格歌词布局常量
///
/// 参照 spec.md "Requirement: 字号与行距" 与 "行为参数" / "alpha 参数" 章节，
/// 集中定义所有字号、行距、缩放、弹簧、滚动等布局常量与计算函数。
///
/// 字号与行距支持用户偏好调节（[LyricPreferences]），不再使用固定值。
/// 行高倍率直接取 [LyricPreferences.lineSpacing]（线性口径，不随字号二次放大）。
class LyricLayout {
  LyricLayout._();

  // ============== 可读性下限 ==============

  /// 歌词最小可读字号（px）：歌词是主内容，取 Material 的 12 而非 11 硬下限。
  static const double minReadableFontSize = 12;

  /// 细体歌词的最小可读字号（px）：笔画过细时小字号无法辨认，下限再抬一档。
  static const double minThinWeightReadableFontSize = 13;

  /// 判定"细体"的字重分界（低于 w400 走 [minThinWeightReadableFontSize]）。
  static const int thinWeightBoundary = 400;

  /// 把缩放链路算出的**最终**字号钳到可读下限（保留"背景行更小"的观感，只消除不可读）。
  ///
  /// 各缩放系数（[backgroundLineFontScale] / [translationFontSize] 的 0.7em /
  /// [LyricPreferences.minInactiveScale]）继续生效，只是结果不再低于下限；
  /// 字重可由调用方按行传入，未传时取用户全局偏好。
  static double clampReadableFontSize(double size, {int? fontWeightValue}) {
    final weight =
        fontWeightValue ?? LyricPreferences.instance.fontWeightValue;
    final floor = weight < thinWeightBoundary
        ? minThinWeightReadableFontSize
        : minReadableFontSize;
    return size < floor ? floor : size;
  }

  // ============== 字号与行高（主行） ==============

  /// 字号：返回用户偏好的字号（[LyricPreferences.fontSize]），并按字重钳可读下限。
  ///
  /// 之前是 `max(8vw, 12px)` 固定公式，导致字号过大且不可调。
  /// 现在改为从 [LyricPreferences] 读取，默认 15px，范围 12~30px。
  /// 调用方仍传 [BuildContext]，保留以便未来根据屏幕尺寸自适应缩放。
  static double fontSize(BuildContext context) {
    return clampReadableFontSize(LyricPreferences.instance.fontSize);
  }

  /// 行高倍率（相对字号）：直接取用户偏好的行距系数（[LyricPreferences.lineSpacing]）。
  ///
  /// 公式：`lineHeight = lineSpacing`，`mainLineHeight = fontSize × lineHeight`。
  /// 旧公式 `(fontSize / 15) * lineSpacing` 会让 29px 字号得到 2.7 倍行高，
  /// 车机上句间/换行行距明显过大（issue #51），现已改为线性口径。
  static double get lineHeight => LyricPreferences.instance.lineHeightMultiplier;

  /// 歌词 fontFamily：返回用户偏好的字体 family（system 模式为 null）。
  ///
  /// 所有歌词渲染/测量路径的 [TextStyle] 必须显式传入此值，否则
  /// TextPainter + Canvas 直接绘制路径不会继承 [ThemeData.fontFamily]。
  /// - null：Flutter 走系统字体链（Android 默认 Roboto + Noto Sans CJK）
  /// - 'LyricUserCustomFont'：用户通过 SAF 选择并加载的自定义字体
  /// （内置 SimHei 已移除；bundled 为废弃遗留值，行为等同 null）
  static String? get fontFamily => LyricPreferences.instance.effectiveFontFamily;

  /// 歌词字重：返回用户偏好的字重。
  ///
  /// 所有歌词渲染/测量路径的 [TextStyle] 必须显式传入此值，
  /// 否则 TextPainter + Canvas 直接绘制路径不会继承 `TextStyle.fontWeight`。
  static FontWeight get fontWeight => LyricPreferences.instance.fontWeight;

  // ============== 行 wrapper 间距 ==============

  /// 行 wrapper padding（垂直 0.4em，水平 1em）
  ///
  /// em 基于当前字号，需在调用处传入 [fontSize] 计算结果。
  static EdgeInsets linePadding(double fontSize) {
    return EdgeInsets.symmetric(
      vertical: fontSize * 0.4,
      horizontal: fontSize * 1.0,
    );
  }

  /// 行 wrapper 内 gap：0.3em
  static double lineGap(double fontSize) => fontSize * 0.3;

  // ============== 自动换行 ==============

  /// 换行行高系数：换行的内部行高 = 主行高 × 0.9。
  ///
  /// 与 clean-room 灵动口径一致：换行行比首行略紧但不贴字
  /// （线性行高 1.45× 下为 1.305×，旧口径 2.7××0.8 仍高达 2.16×）。
  /// 即一行歌词若换为 N 个视觉行（N≥1），总高度为：
  /// `mainLineHeight + (N - 1) * mainLineHeight * wrapLineHeightFactor`
  static const double wrapLineHeightFactor = 0.9;

  /// 计算视口内单行歌词可用的最大文字宽度（像素）。
  ///
  /// 左右边距各 1em（与 [linePadding] horizontal 一致，左对齐到 startX）。
  /// 超出此宽度即触发自动换行。
  static double maxLineWidth(double viewportWidth, double fontSize) {
    final sidePadding = fontSize * 1.0;
    final w = viewportWidth - sidePadding * 2;
    return w > 0 ? w : 0;
  }

  /// 按视觉行数算主文本高度（换行行按 [wrapLineHeightFactor] 压缩）。
  ///
  /// 这是「测量」侧唯一的行高公式：行数一律来自 `LyricWrapPlan.rowCount`，
  /// 不再由测量方自己数一遍（历史上测量与绘制各数各的，导致过歌词重叠）。
  static double lineHeightForRows(double mainLineHeight, int rowCount) =>
      rowCount <= 1
      ? mainLineHeight
      : mainLineHeight + (rowCount - 1) * mainLineHeight * wrapLineHeightFactor;

  /// 主行测量样式：必须与各 renderer 绘制主行时用的样式逐字段一致，
  /// 否则测出的断点与画出的断点会岔开。颜色不参与宽度，故不带 color。
  static TextStyle mainStyle(double fontSize) => TextStyle(
    fontSize: fontSize,
    height: lineHeight,
    fontFamily: fontFamily,
    fontWeight: fontWeight,
  );

  /// 副行（翻译/罗马音）测量样式，口径同 [mainStyle]。
  static TextStyle auxStyle(double fontSize) => TextStyle(
    fontSize: translationFontSize(fontSize),
    height: translationLineHeight,
    fontFamily: fontFamily,
    fontWeight: fontWeight,
  );

  // ============== 字体柔边抗锯齿 ==============

  /// 歌词字体柔边抗锯齿开关（AM 歌词专用，默认关闭）。
  static bool get softEdgeAntiAlias =>
      LyricPreferences.instance.softEdgeAntiAlias;

  /// 柔边 sigma（逻辑 px）：随字号缓慢增长，限制在 [0.35, 1.0]。
  static double softEdgeSigma(double fontSize) =>
      (fontSize * 0.02).clamp(0.35, 1.0);

  /// 柔边外扩（逻辑 px）：3σ，保证模糊衰减不被图层/图片边界裁断。
  static double softEdgePad(double fontSize) => softEdgeSigma(fontSize) * 3;

  /// 歌词文字绘制样式（统一注入柔边抗锯齿）。
  ///
  /// - 关闭柔边：普通 `color` 绘制，与改造前逐像素一致；
  /// - 开启柔边：改用 `foreground` Paint + `MaskFilter.blur`，字形 alpha 边缘
  ///   多一圈亚像素过渡。**不要同时设置 color**（两者互斥）。
  ///
  /// [softSigma] 供超采样烘焙覆盖：字形图按 `fontSize × 超采样倍数` 渲染时，
  /// 传入 `softEdgeSigma(逻辑字号) × 超采样倍数`，缩回逻辑尺寸后柔边宽度才一致。
  static TextStyle paintStyle({
    required double fontSize,
    required double height,
    required Color color,
    double? softSigma,
  }) {
    final TextStyle base = TextStyle(
      fontSize: fontSize,
      height: height,
      fontFamily: fontFamily,
      fontWeight: fontWeight,
    );
    if (!softEdgeAntiAlias) return base.copyWith(color: color);
    return base.copyWith(
      foreground: Paint()
        ..color = color
        ..isAntiAlias = true
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          softSigma ?? softEdgeSigma(fontSize),
        ),
    );
  }

  /// 测量指定行在视口宽度内实际占用的总高度（含自动换行）。
  ///
  /// 行数一律由 `LyricWrapPlanner` 的换行计划给出，测量方不再自行数行。
  ///
  /// [showTranslation] 为 true 时，把副行高度（[auxSubHeight]，按副行实际视觉行数
  /// 计算，含 0.3em 间隙）追加到返回值。调用方应仅对当前行
  /// 传 true，非当前行不预留空间，符合"只在当前行显示翻译"的视觉要求。
  ///
  /// 返回值即该行在垂直方向占用的像素高度。
  static double measureLineHeight(
    LyricLine line,
    double fontSize,
    double mainLineHeight,
    double maxWidth, {
    bool showTranslation = false,
  }) {
    if (maxWidth <= 0 || line.text.isEmpty) return mainLineHeight;

    // 行数只认换行计划：与 WordRenderer / LineRenderer / 模糊层读同一份断点
    final LyricWrapPlan plan = LyricWrapPlanner.forLine(
      line,
      mainStyle(fontSize),
      maxWidth,
      balanced: LyricPreferences.instance.lineBalance,
    );
    double mainHeight = lineHeightForRows(mainLineHeight, plan.rowCount);

    // 副行高度：按 displayMode 预留翻译或罗马音（与 renderer 绘制逻辑对齐——
    // 只音译无翻译的歌（粤语等）罗马音同样预留空间，否则副行会与下一行重叠）。
    // 副行过长换行时按实际视觉行数预留（见 [auxSubHeight]）。
    if (showTranslation) {
      final auxText =
          LyricPreferences.instance.displayMode == LyricDisplayMode.roma
          ? line.roma
          : line.translation;
      mainHeight += auxSubHeight(fontSize, measureAuxRows(auxText, fontSize, maxWidth));
    }
    return mainHeight;
  }

  // ============== 副行（翻译） ==============

  /// 副行（翻译）字号：`max(0.7em, 可读下限)`
  ///
  /// 0.7em 为主行字号的 70%，再由 [clampReadableFontSize] 兜住下限
  /// （12px，字重低于 w400 时 13px），缩放观感不变但不再出现不可读的小字。
  static double translationFontSize(double fontSize) {
    return clampReadableFontSize(fontSize * 0.7);
  }

  /// 副行行高：1.5em
  static const double translationLineHeight = 1.5;

  /// 副行（翻译/罗马音）占用的垂直高度。
  ///
  /// 公式：`rows × transFontSize × translationLineHeight + transFontSize × 0.3`，
  /// 其中 0.3em 为副行与主行之间的间隙（与 renderer 绘制位置一致）。
  ///
  /// [rows] 为该副行在可用宽度内的**实际视觉行数**（过长换行时 > 1）；
  /// `rows <= 0` 表示无副行，返回 0。
  ///
  /// **行数必须参与高度计算**：副行过长换行时若仍按单行预留，多出来的视觉行
  /// 会压到下一行歌词上（行距未调整）。布局预留（`AppleLyricsView` 的逐行副行
  /// 占位）与绘制位移（`LineRenderer` / `WordRenderer` 的副行"长出"偏移）必须
  /// 共用本公式且取值相等，否则副行最终位置与预留槽位错位。
  static double auxSubHeight(double fontSize, int rows) {
    if (rows <= 0) return 0;
    final trans = translationFontSize(fontSize);
    return rows * trans * translationLineHeight + trans * 0.3;
  }

  /// 副行与主行之间的形变间隙（0.3em 副行字号），与 [auxSubHeight] 同口径。
  ///
  /// 模糊层副行定位与缩放补偿都要用它，避免两处各写一遍 `transFontSize * 0.3`。
  static double auxGap(double fontSize) => translationFontSize(fontSize) * 0.3;

  /// 模糊层「主行图」的缩放中心补偿量（垂直像素，正值 = 下移）。
  ///
  /// **问题**：清晰层（`_LyricsPainter.paint`）对**整行**做一次 `canvas.scale`，
  /// pivotY = `y + (主行高 + 副行高 × 进度) / 2`——副行一展开这个中心就往下走。
  /// 而模糊层是「主行图 + 副行图」两张图各自绕**自身块中心**缩放（缓存图不可能
  /// 每帧重烘一个新 pivot）。两个中心相差 `d`，同一内容缩放后落点相差
  /// `d × (1 - scale)`：副行展开（进度 1、scale 0.85、副行高约 30px）时约 2px，
  /// 观感就是「清晰字与模糊影上下错开」。
  ///
  /// 本函数给出 `d_main = 副行高 × 进度 / 2`；调用方把它乘 `(1 - scale)` 作为纯
  /// 位移加到合成期的 top 上（不动烘焙内容、不加缓存键、不触发重烘）。
  static double blurPivotShiftMain({
    required double auxSubHeight,
    required double auxProgress,
  }) => auxSubHeight * auxProgress / 2;

  /// 模糊层「副行图」的缩放中心补偿量（垂直像素，负值 = 上移）。
  ///
  /// `d_aux = -(主行高/2 + 形变间隙) + 副行高 × (1 - 进度) / 2`。
  /// 副行满进度时退化为 `-(主行高/2 + gap)`：约 -(24~30)px，乘 `(1 - scale)`
  /// 后是 3~5px——这是副行展开后「模糊副行明显低于清晰副行」的主因。
  static double blurPivotShiftAux({
    required double mainHeight,
    required double auxSubHeight,
    required double auxProgress,
    required double auxGap,
  }) =>
      -(mainHeight / 2 + auxGap) + auxSubHeight * (1 - auxProgress) / 2;

  /// 测量副行文本在 [maxWidth] 内的视觉行数（无副行文本 → 0）。
  ///
  /// 行数一律由 `LyricWrapPlanner` 的换行计划给出，测量方不再自行数行；
  /// 样式口径见 [auxStyle]（与 renderer 绘制副行所用的样式一致）。
  static int measureAuxRows(String? auxText, double fontSize, double maxWidth) {
    if (auxText == null || auxText.isEmpty) return 0;
    final LyricWrapPlan plan = LyricWrapPlanner.forText(
      auxText,
      auxStyle(fontSize),
      maxWidth,
      balanced: LyricPreferences.instance.lineBalance,
    );
    return plan.rowCount < 1 ? 1 : plan.rowCount;
  }

  /// 副行透明度
  ///
  /// 0.5 居中于"已播字(0.8~1.0)"和"未播字(0.2~0.4)"之间，符合"翻译半透明介于已播未播之间"的视觉要求。
  static const double translationOpacity = 0.5;

  /// 离屏模糊图的烘焙 alpha（主行）。
  ///
  /// 不在缓存签名里——用户调「已播 / 未播歌词透明度」时由合成期
  /// `blurOpacityScaleFor` 的比例系数生效，避免逐次拖动都重烘焙整行图。
  static const double blurBakedAlpha = 0.5;

  /// 离屏模糊图的烘焙 alpha（副行）。
  ///
  /// 取主行烘焙值再乘 [translationOpacity]，才能让模糊层里的主副行亮度关系
  /// 与清晰层一致（主行一半）。此前副行图也用 0.5，模糊态下主副行一样亮，
  /// 调透明度时层次错乱。
  static const double blurAuxBakedAlpha = blurBakedAlpha * translationOpacity;

  // ============== 背景行（人声） ==============

  /// 背景行（人声）透明度
  static const double backgroundLineOpacity = 0.4;

  /// 背景行字号缩放
  static const double backgroundLineFontScale = 0.7;

  // ============== 行缩放 ==============

  /// 当前行缩放
  static const double activeScale = 1.0;

  /// 非当前行缩放（enableScale=true 时）。
  ///
  /// 由用户在设置页调节（[LyricPreferences.inactiveScale]），默认 0.850。
  /// 清晰层非当前行与 AM 歌词模糊层共用此值：模糊图在离屏渲染时烘焙同一
  /// pivot+scale 变换，保证两层字形尺寸在任何取值下都严格一致。
  ///
  /// 用户可把范围拖到 0~1；缩放为 0 会让离屏模糊矩阵退化（canvas.scale(0)
  /// 不可逆），故对外暴露时钳到一个极小正数，避免黑屏/异常。
  static const double _minEffectiveInactiveScale = 0.01;

  static double get inactiveScale {
    final raw = LyricPreferences.instance.inactiveScale;
    return raw < _minEffectiveInactiveScale
        ? _minEffectiveInactiveScale
        : raw;
  }

  /// 模糊层离屏渲染缩放：与清晰层非当前行 scale 完全同源，不叠任何额外因子。
  ///
  /// 必须与 `_LyricsPainter.paint` 中非当前行的 scale 取值口径一致
  /// （enableScale=false 时清晰层非当前行为 [activeScale]），否则两层再次错位。
  static double blurRenderScale({required bool enableScale}) =>
      enableScale ? inactiveScale : activeScale;

  /// 背景行：当前行缩放
  static const double backgroundActiveScale = 1.0;

  /// 背景行：非当前行缩放
  static const double backgroundInactiveScale = 0.75;

  /// 缩放基准点：默认 left（对唱行 right）
  static const Alignment scaleOrigin = Alignment.centerLeft;

  /// 对唱行缩放基准点
  static const Alignment scaleOriginDuet = Alignment.centerRight;

  // ============== 颜色 ==============

  /// 文字颜色（默认白色 #FFFFFF，浅色主题下改为黑色）
  ///
  /// 由 [AppleLyricsView] 在 build 时根据主题亮度设置：
  /// - 深色背景（AM 风格 / 暗色主题）→ 白色 0xFFFFFFFF
  /// - 浅色背景（非 AM 风格 + 亮色主题）→ 黑色 0xFF000000
  static int textColorValue = 0xFFFFFFFF;

  /// 文字颜色的 RGB 分量（0-255），供 Color.fromRGBO 使用
  static int get textRed => (textColorValue >> 16) & 0xFF;
  static int get textGreen => (textColorValue >> 8) & 0xFF;
  static int get textBlue => textColorValue & 0xFF;

  /// 背景颜色（半透明黑 rgba(0,0,0,0.35)）
  ///
  /// 0.35 * 255 ≈ 89 = 0x59，故 ARGB 为 0x59000000。
  static const int backgroundColorValue = 0x59000000;

  // ============== alpha 参数 ==============

  /// 当前字已播亮态 alpha（满 scale 时 1.0）
  static const double currentBrightAlpha = 1.0;

  /// 当前字未播暗态 alpha（满 scale 时 0.2）
  static const double currentDarkAlpha = 0.2;

  /// 已播歌词透明度（满 factor 时的亮态目标 alpha）。
  static double get playedOpacity => LyricPreferences.instance.playedOpacity;

  /// 未播歌词透明度（满 factor 时的暗态目标 alpha）。
  static double get unplayedOpacity => LyricPreferences.instance.unplayedOpacity;

  /// alpha 渐隐基线：默认 0.4 × 0.5 = 0.2，逐点复刻原公式的常数项。
  static double get alphaBase => unplayedOpacity * 0.5;

  /// 亮态 alpha：默认代入后等于原 `factor * 0.8 + 0.2`。
  static double brightAlphaFor(double factor) {
    final double f = factor.clamp(0.0, 1.0).toDouble();
    return alphaBase + f * (playedOpacity - alphaBase);
  }

  /// 暗态 alpha：默认代入后等于原 `factor * 0.2 + 0.2`。
  static double darkAlphaFor(double factor) {
    final double f = factor.clamp(0.0, 1.0).toDouble();
    return alphaBase + f * (unplayedOpacity - alphaBase);
  }

  /// 上方已播行的清晰层 alpha（仅「上方行使用已播颜色」开启时启用）。
  ///
  /// 非当前行的 factor 恒为 0，按 [darkAlphaFor] 只会得到渐隐基线（默认 0.2），
  /// 与模糊层的有效 alpha（烘焙 0.5）差距过大：关闭模糊或滚动使模糊层淡出后，
  /// 已播色在细笔画上几乎不可见。这里取已播透明度的一半（默认 0.5），与模糊层
  /// 视觉权重对齐，同时仍弱于当前行（满 factor 的 `playedOpacity`）。
  static double get aboveLineAlpha => playedOpacity * 0.5;

  /// 由行缩放求 factor（0~1）；`inactiveScale == activeScale` 时退化为 1.0，
  /// 与 WordRenderer.factor 同款分母保护，避免 LineRenderer 侧产生 NaN。
  static double factorFor(double scale) {
    final double denom = activeScale - inactiveScale;
    if (denom.abs() < 1e-9) return 1.0;
    return ((scale - inactiveScale) / denom).clamp(0.0, 1.0).toDouble();
  }

  /// 高斯模糊层合成期系数：让**模糊层的有效 alpha 严格等于同一行清晰层的
  /// alpha**（模糊全开时非当前行的清晰层被 P2-I 跳过，模糊图就是该行唯一的
  /// 呈现，两者不同就等于"开关模糊会改变歌词亮度"）。
  ///
  /// 目标 alpha：
  /// - 上方已播行 = [aboveLineAlpha]（= playedOpacity × 0.5）；
  /// - 下方未播行 = [alphaBase]（= unplayedOpacity × 0.5）。
  ///
  /// 烘焙图 alpha 恒为 [blurBakedAlpha]，故系数 = 目标 α ÷ 烘焙 α。
  ///
  /// **旧口径的坑**：此前按「相对默认偏好的比例」缩放（`U ÷ 0.4`），与清晰层的
  /// 绝对基线（`U × 0.5`）不是同一口径——默认偏好下未播模糊行就已比清晰层亮
  /// 2.5 倍（0.5 vs 0.2），未播透明度调得越低偏差越大，观感"下方未播歌词的
  /// 模糊层偏白"（用户 2026-11-13 反馈）。上方已播行两种口径数值相同，所以只有
  /// 未播行露馅。
  ///
  /// 只压暗不提亮：`Opacity` 上限为 1.0，目标 α 最大 0.5（= 烘焙 α）时系数到顶，
  /// 调高透明度不再叠加（清晰层仍会生效）；离屏模糊图仍不随偏好重烘焙。
  static double blurOpacityScaleFor({required bool isAbove}) {
    final prefs = LyricPreferences.instance;
    final double targetAlpha = isAbove
        ? prefs.playedOpacity * 0.5
        : prefs.unplayedOpacity * 0.5;
    return (targetAlpha / blurBakedAlpha).clamp(0.0, 1.0).toDouble();
  }

  /// ATTACK 速度：当前字变亮指数渐变系数
  static const double attackSpeed = 50.0;

  /// RELEASE 速度：当前字变暗指数渐变系数
  static const double releaseSpeed = 7.0;

  /// alpha 渐变阈值：低于此值认为已收敛
  static const double alphaEpsilon = 0.001;

  // ============== 滚动与对齐 ==============

  /// 对齐位置：行中心位于视口高度的该比例处（默认 0.35，不是 0.5）。
  ///
  /// 由用户在设置页调节（[LyricPreferences.alignPosition]）。
  static double get alignPosition => LyricPreferences.instance.alignPosition;

  /// overscan：视口上下额外预渲染像素
  static const double overscanPx = 300;

  /// 间奏阈值：相邻行间隔 >= 此值时渲染间奏点
  static const int interludeThresholdMs = 4000;

  /// 间奏提前结束：间奏动画提前此毫秒数结束以准备下一行
  static const int interludeEarlyEndMs = 250;

  /// 点击判定阈值：< 此像素值视为点击，否则视为滚动
  static const double clickThresholdPx = 10;

  /// 用户滚动后自动回弹到当前行的超时时间
  /// （时音：对齐原 MobileLyricList 的 3.5s 恢复跟随行为）
  static const int autoReturnMs = 3500;

  // ============== 弹簧参数：行缩放 ==============

  /// 主行缩放弹簧：mass
  static const double scaleSpringMass = 2;

  /// 主行缩放弹簧：damping
  static const double scaleSpringDamping = 25;

  /// 主行缩放弹簧：stiffness
  static const double scaleSpringStiffness = 100;

  // ============== 弹簧参数：背景行缩放 ==============

  /// 背景行缩放弹簧：mass
  static const double bgScaleSpringMass = 1;

  /// 背景行缩放弹簧：damping
  static const double bgScaleSpringDamping = 20;

  /// 背景行缩放弹簧：stiffness
  static const double bgScaleSpringStiffness = 50;

  // ============== 弹簧参数：posY seeking/间奏模式 ==============

  /// posY seeking/间奏模式：stiffness
  static const double posYSeekingStiffness = 90;

  /// posY seeking/间奏模式：damping
  static const double posYSeekingDamping = 15;

  // ============== 弹簧参数：posY 普通播放动态范围 ==============

  /// posY 普通播放 stiffness 下限
  static const double posYNormalStiffnessMin = 110;

  /// posY 普通播放 stiffness 上限
  static const double posYNormalStiffnessMax = 140;

  /// posY 普通播放 interval 下限（ms）
  static const int posYNormalIntervalMinMs = 100;

  /// posY 普通播放 interval 上限（ms）
  static const int posYNormalIntervalMaxMs = 800;

  /// 计算 posY 普通播放的 stiffness
  ///
  /// 公式（spec.md "Scenario: posY 滚动弹簧（普通播放）"）：
  /// ```
  /// ratio = (1 - (interval - 100) / 700) ** 0.2
  /// stiffness = 110 + ratio * 30
  /// ```
  /// 其中 intervalMs 会被 clamp 到 [100, 800]：
  /// - interval=100ms（密集）→ ratio=1.0 → stiffness=140（最灵敏）
  /// - interval=800ms（稀疏）→ ratio=0.0 → stiffness=110（最迟缓）
  static double posYNormalStiffness(int intervalMs) {
    final clamped =
        intervalMs.clamp(posYNormalIntervalMinMs, posYNormalIntervalMaxMs)
            .toDouble();
    final ratio = math.pow(1 - (clamped - 100) / 700, 0.2).toDouble();
    return posYNormalStiffnessMin + ratio * (posYNormalStiffnessMax - posYNormalStiffnessMin);
  }

  /// 计算 posY 普通播放的 damping
  ///
  /// 公式：`damping = sqrt(stiffness) * 2.2`
  ///
  /// 例：stiffness=220 → damping≈32.63；stiffness=170 → damping≈28.68。
  static double posYNormalDamping(double stiffness) {
    return math.sqrt(stiffness) * 2.2;
  }
}
