/// 开源 Folia 的歌词渲染样式清单（与上游 `src/components/visualizer/*/entry.tsx` 一一对应）。
///
/// 顺序沿用上游 registry 的 `order`，`id` 是上游的 `mode`，也是传给 WebView
/// 嵌入渲染器的唯一标识。枚举名保持英文便于检索，`label` / `description`
/// 是给用户看的中文说明。
enum FoliaStageStyle {
  tune(
    id: 'tune',
    label: '调谐',
    upstreamName: 'Tune',
    description: '像素角色漫步在字符画场景里，歌词是漂过画面上方的像素横幅',
  ),
  sonnet(
    id: 'sonnet',
    label: '商籁',
    upstreamName: 'Sonnet',
    description: 'Pixi 多镜头分镜、段落场景缓存与溶解转场的歌词短片',
  ),
  tempera(
    id: 'tempera',
    label: '凝彩',
    upstreamName: 'Tempera',
    description: '编译成分镜与拼贴排版，逐字入场，带片尾卡',
  ),
  lumiere(
    id: 'lumiere',
    label: '绘光',
    upstreamName: 'Lumiere',
    description: '体积光束、烟雾、线稿与浮尘，歌词随光束逐字点亮',
  ),
  hanabi(
    id: 'hanabi',
    label: '花火',
    upstreamName: 'Hanabi',
    description: '日系色块字、烟花与贴纸拼贴的歌词 PV',
  ),
  machi(
    id: 'machi',
    label: '町景',
    upstreamName: 'Machi',
    description: 'Three.js 实时街角微缩模型，歌词写在场景里的屏幕和招牌上',
  ),
  metaphor(
    id: 'metaphor',
    label: '隐喻',
    upstreamName: 'Metaphor',
    description: '墨、融球与半调网点构成的实验动画，镜头随词硬切',
  ),
  nebbia(
    id: 'nebbia',
    label: '雾笺',
    upstreamName: 'Nebbia',
    description: '雨夜起雾的车窗上逐笔写字，窗外是霓虹街景或流萤水族箱',
  ),
  classic(
    id: 'classic',
    label: '流光',
    upstreamName: 'Luminous',
    description: '上游经典样式：逐词发光与柔和光晕，轻量耐看',
  ),
  cadenza(
    id: 'cadenza',
    label: '心象',
    upstreamName: 'Mindscape',
    description: 'Canvas 测量排版的散点文字动画',
  ),
  partita(
    id: 'partita',
    label: '云阶',
    upstreamName: 'Partita',
    description: '顺序排版、分栏卡片与逐词发光的歌词排版',
  ),
  fume(
    id: 'fume',
    label: '浮名',
    upstreamName: 'Fume',
    description: '对排版测量敏感的浮动态文章式歌词',
  ),
  tilt(
    id: 'tilt',
    label: '倾斜',
    upstreamName: 'Tilt',
    description: '带透视与倾斜动效的文字卡片',
  ),
  claddagh(
    id: 'claddagh',
    label: '克拉达',
    upstreamName: 'Claddagh',
    description: '环形文字与光环式的歌词呈现',
  ),
  monet(
    id: 'monet',
    label: '莫奈',
    upstreamName: 'Monet',
    description: '歌词栏搭配封面、主题色与浮动装饰的艺术画报排版',
  ),
  pendolo(
    id: 'pendolo',
    label: '时计',
    upstreamName: 'Pendolo',
    description: '齿轮时钟与表盘机芯，歌词沿表盘环绕',
  ),
  cappella(
    id: 'cappella',
    label: '群唱',
    upstreamName: 'Cappella',
    description: '头像、聊天气泡与表情包，歌词像群聊消息一样蹦出来',
  ),
  diorama(
    id: 'diorama',
    label: '镜台',
    upstreamName: 'Diorama',
    description: 'Three.js 三维场景、粒子与相机路径',
  ),
  still(
    id: 'still',
    label: '静帧',
    upstreamName: 'Still',
    description: '静止低占用的居中歌词，保留主题与译文排版',
  );

  const FoliaStageStyle({
    required this.id,
    required this.label,
    required this.upstreamName,
    required this.description,
  });

  /// 上游 visualizer mode id。
  final String id;

  /// 中文显示名。
  final String label;

  /// 上游 `labelFallback`。
  final String upstreamName;

  /// 一句话说明。
  final String description;

  /// 默认样式：绘光（与旧版 Folia 原生舞台「流光、星尘、逐字点亮」的定位一致）。
  static const FoliaStageStyle fallback = FoliaStageStyle.lumiere;

  /// 读盘容错：未知或损坏的 id 回退到 [fallback]，不阻断启动。
  static FoliaStageStyle fromId(String? id) {
    for (final style in values) {
      if (style.id == id) return style;
    }
    return fallback;
  }
}
