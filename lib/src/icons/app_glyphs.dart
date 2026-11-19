import 'package:prism_ui/icons/icons.dart';

// 让页面只需 import 本文件即可拿到 Glyph、GlyphIcon 与内置图标
export 'package:prism_ui/icons/icons.dart' show Glyph, GlyphIcon, Glyphs;

/// OpenList 客户端自绘的图标集。
///
/// prism_ui 的 [Glyph] 是可组合的矢量原语（[GlyphBox]、[GlyphCircle]、
/// [GlyphLink]、[GlyphPolyline]、[GlyphPath]），全部在 24×24 的坐标系里绘制，
/// 描边统一 1.8，带圆头。这保证了和 prism_ui 内置图标同样的笔画质感。
abstract final class AppGlyphs {
  // ---------------------------------------------------------------------------
  // 导航
  // ---------------------------------------------------------------------------

  /// 文件：文件夹。导航「文件」页签的专用图标。
  ///
  /// 之前误用了 [home]（一座房子的轮廓），在 28dp 下轮廓闭合后看起来
  /// 像一个向上箭头，语义完全不指向「文件」。这里改用标准文件夹：
  /// 顶盖 + 标签页形状，是文件管理器最常见的隐喻。
  static const files = Glyph([
    GlyphPath(
      'M3 7.2 Q3 5.4 4.8 5.4 L8.9 5.4 Q9.9 5.4 10.6 6.2 L11.9 7.8 '
      'L19.2 7.8 Q21 7.8 21 9.6 L21 17 Q21 18.8 19.2 18.8 '
      'L4.8 18.8 Q3 18.8 3 17 Z',
    ),
  ]);

  /// 文件夹：一个带顶盖的圆角矩形。
  static const folder = Glyph([
    GlyphPath(
      'M3 8 Q3 6 5 6 L9 6 L11 8.5 L19 8.5 Q21 8.5 21 10.5 L21 17 '
      'Q21 19 19 19 L5 19 Q3 19 3 17 Z',
    ),
  ]);

  /// 实心文件夹，用于选中态。
  static const folderFilled = Glyph([
    GlyphPath(
      'M3 8 Q3 6 5 6 L9 6 L11 8.5 L19 8.5 Q21 8.5 21 10.5 L21 17 '
      'Q21 19 19 19 L5 19 Q3 19 3 17 Z',
      role: GlyphRole.body,
      solid: true,
    ),
  ]);

  /// 首页：一座房子的轮廓。
  static const home = Glyph([
    GlyphPolyline([
      GlyphVertex(3.5, 10.5),
      GlyphVertex(12, 3.5),
      GlyphVertex(20.5, 10.5),
    ]),
    GlyphPath(
      'M5.5 9.5 L5.5 18.5 Q5.5 20 7 20 L17 20 Q18.5 20 18.5 18.5 L18.5 9.5',
    ),
    GlyphPath('M9.8 20 L9.8 14.2 L14.2 14.2 L14.2 20'),
  ]);

  /// 最近访问：带指针的时钟，导航页签专用。
  ///
  /// 原实现直接复用 [clock]，而 Dock 对每个图标都以 `fill: 1` 绘制，
  /// 时钟的 [GlyphCircle] 属于 body 角色 → 被整块填充成**纯黑实心圆**，
  /// 指针又被填充覆盖，于是只剩一个没有语义的黑色圆球。
  ///
  /// 这里所有部件都用 line 角色，保证在任何 fill 下都是线性绘制，
  /// 「钟面 + 指针」的隐喻始终可读。回卷箭头放在钟面外侧，
  /// 避免与钟面描边叠压出缺口。
  static const history = Glyph([
    GlyphCircle(12, 12, 8.2, role: GlyphRole.line),
    // 时针与分针
    GlyphPolyline([
      GlyphVertex(12, 7.4),
      GlyphVertex(12, 12),
      GlyphVertex(15.6, 14),
    ], role: GlyphRole.line),
  ]);

  /// 最近：时钟。
  static const clock = Glyph([
    GlyphCircle(12, 12, 8.6, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 7.2),
      GlyphVertex(12, 12),
      GlyphVertex(15.6, 14.2),
    ], role: GlyphRole.line),
  ]);

  /// 书签：底部带缺口的缎带，用于「收藏文件夹」。
  ///
  /// 不复用 [pin]（定位钉）——钉表示「在地图上标点」，书签才是文件夹收藏的语义。
  static const bookmark = Glyph([
    GlyphPath(
      'M6.8 4.4 Q6.8 3.4 7.8 3.4 L16.2 3.4 Q17.2 3.4 17.2 4.4 '
      'L17.2 20 L12 15.7 L6.8 20 Z',
    ),
  ]);

  /// 实心书签，用于「已收藏」态。
  static const bookmarkFilled = Glyph([
    GlyphPath(
      'M6.8 4.4 Q6.8 3.4 7.8 3.4 L16.2 3.4 Q17.2 3.4 17.2 4.4 '
      'L17.2 20 L12 15.7 L6.8 20 Z',
      role: GlyphRole.body,
      solid: true,
    ),
  ]);

  /// 传输：上下双向箭头，代表数据双向流动。
  ///
  /// 原实现用 [cloudUpload]（云 + 上箭头），既像「上传」又和云存储混淆，
  /// 而「传输」页的核心是**双向**——上传与下载并列。
  static const transfers = Glyph([
    // 上行箭头（左列）：一次画完 杆 + 箭头，避免两段折线在顶点叠压发毛
    GlyphPolyline([
      GlyphVertex(8.0, 19.0),
      GlyphVertex(8.0, 5.2),
      GlyphVertex(4.8, 8.4),
    ], role: GlyphRole.line),
    // 下行箭头（右列）
    GlyphPolyline([
      GlyphVertex(16.0, 5.0),
      GlyphVertex(16.0, 18.8),
      GlyphVertex(19.2, 15.6),
    ], role: GlyphRole.line),
  ]);

  /// 上传箭头（指向云）。
  static const cloudUpload = Glyph([
    GlyphPath(
      'M7.5 16.5 Q4.5 16.5 4.5 13.6 Q4.5 10.9 7.3 10.6 '
      'Q8.1 7.2 11.6 7.2 Q14.6 7.2 15.6 9.9 '
      'Q19.5 9.9 19.5 13.2 Q19.5 16.5 16.4 16.5',
    ),
    GlyphPolyline([GlyphVertex(12, 18.5), GlyphVertex(12, 12.2)]),
    GlyphPolyline([
      GlyphVertex(9.4, 14.5),
      GlyphVertex(12, 12),
      GlyphVertex(14.6, 14.5),
    ]),
  ]);

  /// 下载箭头（指向托盘）。
  static const download = Glyph([
    GlyphPolyline([GlyphVertex(12, 4), GlyphVertex(12, 14.5)]),
    GlyphPolyline([
      GlyphVertex(8, 10.6),
      GlyphVertex(12, 14.8),
      GlyphVertex(16, 10.6),
    ]),
    GlyphPolyline([
      GlyphVertex(4.5, 16.5),
      GlyphVertex(4.5, 19),
      GlyphVertex(19.5, 19),
      GlyphVertex(19.5, 16.5),
    ]),
  ]);

  /// 上传。
  static const upload = Glyph([
    GlyphPolyline([GlyphVertex(12, 20), GlyphVertex(12, 9.5)]),
    GlyphPolyline([
      GlyphVertex(8, 13.4),
      GlyphVertex(12, 9.2),
      GlyphVertex(16, 13.4),
    ]),
    GlyphPolyline([
      GlyphVertex(4.5, 8),
      GlyphVertex(4.5, 5),
      GlyphVertex(19.5, 5),
      GlyphVertex(19.5, 8),
    ]),
  ]);

  /// 设置：齿轮。
  ///
  /// 全部改为 line 角色，保证在 `fill: 1` 的 Dock 里与其他线性图标
  /// 拥有同样的描边质感，不会退化成一团实心色块。
  static const gear = Glyph([
    GlyphArc(12, 12, 7.4, 0, 6.283185307179586, role: GlyphRole.line),
    GlyphCircle(12, 12, 3, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 3.2),
      GlyphVertex(12, 4.6),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 19.4),
      GlyphVertex(12, 20.8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(3.2, 12),
      GlyphVertex(4.6, 12),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(19.4, 12),
      GlyphVertex(20.8, 12),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5.9, 5.9),
      GlyphVertex(6.9, 6.9),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(17.1, 17.1),
      GlyphVertex(18.1, 18.1),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5.9, 18.1),
      GlyphVertex(6.9, 17.1),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(17.1, 6.9),
      GlyphVertex(18.1, 5.9),
    ], role: GlyphRole.line),
  ]);

  // ---------------------------------------------------------------------------
  // 文件类型
  // ---------------------------------------------------------------------------

  /// 通用文档：折角纸张。
  static const file = Glyph([
    GlyphPath(
      'M6 3.5 L14 3.5 L18.5 8 L18.5 20 Q18.5 20.5 18 20.5 '
      'L6 20.5 Q5.5 20.5 5.5 20 L5.5 4 Q5.5 3.5 6 3.5 Z',
    ),
    GlyphPolyline([
      GlyphVertex(14, 3.8),
      GlyphVertex(14, 8.2),
      GlyphVertex(18.2, 8.2),
    ]),
  ]);

  /// 视频：播放三角。
  static const video = Glyph([
    GlyphBox(3, 5.5, 21, 18.5, 3.2),
    GlyphPath('M10.2 9.4 L15 12 L10.2 14.6 Z', solid: true),
  ]);

  /// 音频：音符。
  static const audio = Glyph([
    GlyphPolyline([
      GlyphVertex(10, 17.5),
      GlyphVertex(10, 5.5),
      GlyphVertex(19, 3.8),
    ]),
    GlyphPolyline([GlyphVertex(19, 15.8), GlyphVertex(19, 3.8)]),
    GlyphOval(5.6, 15.4, 10.4, 19.6),
    GlyphOval(14.6, 13.7, 19.4, 17.9),
  ]);

  /// 图片：山与太阳。
  static const image = Glyph([
    GlyphBox(3, 4.5, 21, 19.5, 3.4),
    GlyphCircle(8.4, 9.6, 1.7),
    GlyphPolyline([
      GlyphVertex(4.4, 17.2),
      GlyphVertex(9.6, 12),
      GlyphVertex(13.4, 15.8),
      GlyphVertex(16.2, 13.2),
      GlyphVertex(19.6, 16.6),
    ]),
  ]);

  /// 文本：文档加横线。
  static const text = Glyph([
    GlyphPath(
      'M6 3.5 L14 3.5 L18.5 8 L18.5 20 Q18.5 20.5 18 20.5 '
      'L6 20.5 Q5.5 20.5 5.5 20 L5.5 4 Q5.5 3.5 6 3.5 Z',
    ),
    GlyphPolyline([
      GlyphVertex(14, 3.8),
      GlyphVertex(14, 8.2),
      GlyphVertex(18.2, 8.2),
    ]),
    GlyphPolyline([GlyphVertex(8.4, 12.4), GlyphVertex(15.4, 12.4)]),
    GlyphPolyline([GlyphVertex(8.4, 15.6), GlyphVertex(15.4, 15.6)]),
    GlyphPolyline([GlyphVertex(8.4, 18.6), GlyphVertex(12.6, 18.6)]),
  ]);

  /// 压缩包。
  static const archive = Glyph([
    GlyphBox(4.5, 3.5, 19.5, 20.5, 2.4),
    GlyphPolyline([GlyphVertex(12, 3.8), GlyphVertex(12, 12.4)]),
    GlyphPolyline([
      GlyphVertex(10.4, 10.6),
      GlyphVertex(12, 12.4),
      GlyphVertex(13.6, 10.6),
    ]),
    GlyphBox(10.4, 13.4, 13.6, 17, 1.6),
  ]);

  // ---------------------------------------------------------------------------
  // 操作
  // ---------------------------------------------------------------------------

  /// 新建文件夹：带加号的文件夹。
  static const folderPlus = Glyph([
    GlyphPath(
      'M3 8 Q3 6 5 6 L9 6 L11 8.5 L19 8.5 Q21 8.5 21 10.5 L21 17 '
      'Q21 19 19 19 L5 19 Q3 19 3 17 Z',
    ),
    GlyphPolyline([GlyphVertex(12, 11), GlyphVertex(12, 16)]),
    GlyphPolyline([GlyphVertex(9.5, 13.5), GlyphVertex(14.5, 13.5)]),
  ]);

  /// 编辑（铅笔）。
  static const edit = Glyph([
    GlyphPolyline([
      GlyphVertex(15.6, 4.4),
      GlyphVertex(19.6, 8.4),
      GlyphVertex(9.2, 18.8),
      GlyphVertex(4.6, 19.4),
      GlyphVertex(5.2, 14.8),
      GlyphVertex(15.6, 4.4),
    ]),
    GlyphPolyline([GlyphVertex(13.6, 6.4), GlyphVertex(17.6, 10.4)]),
  ]);

  /// 移动：两个文件夹之间的箭头。
  static const moveTo = Glyph([
    GlyphPath(
      'M3 8.5 Q3 6.5 5 6.5 L8 6.5 L9.6 8.6 L11 8.6 Q13 8.6 13 10.6 '
      'L13 16.5 Q13 18.5 11 18.5 L5 18.5 Q3 18.5 3 16.5 Z',
    ),
    GlyphPolyline([GlyphVertex(15.4, 4.6), GlyphVertex(20.4, 4.6)]),
    GlyphPolyline([GlyphVertex(20.4, 4.6), GlyphVertex(20.4, 12)]),
    GlyphPolyline([GlyphVertex(13.4, 12.2), GlyphVertex(20.4, 4.8)]),
  ]);

  /// 复制：两张叠放的纸。
  static const copyFile = Glyph([
    GlyphBox(8.5, 8.5, 20, 20.5, 2.6),
    GlyphPath('M15.5 5.5 L6 5.5 Q4 5.5 4 7.5 L4 16'),
  ]);

  /// 删除（垃圾桶）。
  static const trash = Glyph([
    GlyphPolyline([GlyphVertex(3.6, 6.4), GlyphVertex(20.4, 6.4)]),
    GlyphPath(
      'M6 6.6 L6.9 19.2 Q7 20.5 8.3 20.5 L15.7 20.5 '
      'Q17 20.5 17.1 19.2 L18 6.6',
    ),
    GlyphPath(
      'M9.6 6.2 L9.6 4.4 Q9.6 3.5 10.5 3.5 L13.5 3.5 Q14.4 3.5 14.4 4.4 L14.4 6.2',
    ),
    GlyphPolyline([GlyphVertex(10.4, 10.2), GlyphVertex(10.4, 16.8)]),
    GlyphPolyline([GlyphVertex(13.6, 10.2), GlyphVertex(13.6, 16.8)]),
  ]);

  /// 刷新。
  static const refresh = Glyph([
    GlyphArc(12, 12, 7.6, 0.7, 4.9),
    GlyphPolyline([
      GlyphVertex(18.4, 5.2),
      GlyphVertex(19.2, 10),
      GlyphVertex(14.6, 9.2),
    ]),
  ]);

  /// 排序（上下双向箭头）。
  static const sortArrows = Glyph([
    GlyphPolyline([GlyphVertex(8, 4.6), GlyphVertex(8, 19)]),
    GlyphPolyline([
      GlyphVertex(4.8, 7.8),
      GlyphVertex(8, 4.4),
      GlyphVertex(11.2, 7.8),
    ]),
    GlyphPolyline([GlyphVertex(16, 19.4), GlyphVertex(16, 5)]),
    GlyphPolyline([
      GlyphVertex(12.8, 16.2),
      GlyphVertex(16, 19.6),
      GlyphVertex(19.2, 16.2),
    ]),
  ]);

  /// 网格视图。
  static const grid = Glyph([
    GlyphBox(3.5, 3.5, 10.5, 10.5, 2.6),
    GlyphBox(13.5, 3.5, 20.5, 10.5, 2.6),
    GlyphBox(3.5, 13.5, 10.5, 20.5, 2.6),
    GlyphBox(13.5, 13.5, 20.5, 20.5, 2.6),
  ]);

  /// 列表视图。
  static const listView = Glyph([
    GlyphPolyline([GlyphVertex(8.6, 6.4), GlyphVertex(20.4, 6.4)]),
    GlyphPolyline([GlyphVertex(8.6, 12), GlyphVertex(20.4, 12)]),
    GlyphPolyline([GlyphVertex(8.6, 17.6), GlyphVertex(20.4, 17.6)]),
    GlyphCircle(4.6, 6.4, 1.25),
    GlyphCircle(4.6, 12, 1.25),
    GlyphCircle(4.6, 17.6, 1.25),
  ]);

  /// 播放。
  static const play = Glyph([GlyphPath('M8 5.6 L18.6 12 L8 18.4 Z')]);

  /// 暂停。
  static const pause = Glyph([
    GlyphBox(7.4, 5.4, 10.4, 18.6, 1.2),
    GlyphBox(13.6, 5.4, 16.6, 18.6, 1.2),
  ]);

  /// 外链。
  static const externalLink = Glyph([
    GlyphPath('M13 4.5 L19.5 4.5 L19.5 11'),
    GlyphPolyline([GlyphVertex(11.4, 12.6), GlyphVertex(19.2, 4.8)]),
    GlyphPath(
      'M17 14.4 L17 19 Q17 20 16 20 L5 20 Q4 20 4 19 L4 8 Q4 7 5 7 L9.6 7',
    ),
  ]);

  /// 分享（三节点连接）。
  static const share = Glyph([
    GlyphCircle(17.4, 5.6, 2.5),
    GlyphCircle(6.4, 12, 2.5),
    GlyphCircle(17.4, 18.4, 2.5),
    GlyphPolyline([GlyphVertex(8.5, 10.8), GlyphVertex(15.4, 6.8)]),
    GlyphPolyline([GlyphVertex(8.5, 13.2), GlyphVertex(15.4, 17.2)]),
  ]);

  /// 退出登录。
  static const logout = Glyph([
    GlyphPath('M10.6 4 L5 4 Q4 4 4 5 L4 19 Q4 20 5 20 L10.6 20'),
    GlyphPolyline([GlyphVertex(9.6, 12), GlyphVertex(20.4, 12)]),
    GlyphPolyline([
      GlyphVertex(17.2, 8.6),
      GlyphVertex(20.6, 12),
      GlyphVertex(17.2, 15.4),
    ]),
  ]);

  /// 用户（单人）。
  static const person = Glyph([
    GlyphCircle(12, 8.2, 3.8),
    GlyphPath('M4.6 20.4 Q4.6 14.6 12 14.6 Q19.4 14.6 19.4 20.4'),
  ]);

  /// 服务器。
  static const server = Glyph([
    GlyphBox(3.5, 3.5, 20.5, 10, 2.4),
    GlyphBox(3.5, 14, 20.5, 20.5, 2.4),
    GlyphCircle(7, 6.75, 1.05),
    GlyphCircle(7, 17.25, 1.25),
  ]);

  /// 存储 / 磁盘。
  static const storage = Glyph([
    GlyphBox(3.5, 4.5, 20.5, 19.5, 3.4),
    GlyphPolyline([GlyphVertex(3.8, 13), GlyphVertex(20.2, 13)]),
    GlyphCircle(7.2, 16.2, 1.15),
  ]);

  /// 速度 / 仪表。
  static const speed = Glyph([
    GlyphArc(12, 14, 8.2, 3.14159, 3.14159),
    GlyphPolyline([GlyphVertex(12, 14), GlyphVertex(16.4, 9.6)]),
    GlyphCircle(12, 14, 1.5),
  ]);

  /// 锁。
  static const lock = Glyph([
    GlyphBox(4.5, 10.5, 19.5, 20.5, 3),
    GlyphPath(
      'M7.8 10.2 L7.8 7.6 Q7.8 3.8 12 3.8 Q16.2 3.8 16.2 7.6 L16.2 10.2',
    ),
    GlyphCircle(12, 15.4, 1.4),
  ]);

  /// 眼睛（显示密码）。
  static const eye = Glyphs.eye;
  static const eyeOff = Glyphs.eyeOff;

  static const back = Glyphs.arrowBack;

  /// 主题：太阳。
  static const sun = Glyph([
    GlyphCircle(12, 12, 4.2),
    GlyphPolyline([GlyphVertex(12, 2.6), GlyphVertex(12, 4.4)]),
    GlyphPolyline([GlyphVertex(12, 19.6), GlyphVertex(12, 21.4)]),
    GlyphPolyline([GlyphVertex(2.6, 12), GlyphVertex(4.4, 12)]),
    GlyphPolyline([GlyphVertex(19.6, 12), GlyphVertex(21.4, 12)]),
    GlyphPolyline([GlyphVertex(5.4, 5.4), GlyphVertex(6.7, 6.7)]),
    GlyphPolyline([GlyphVertex(17.3, 17.3), GlyphVertex(18.6, 18.6)]),
    GlyphPolyline([GlyphVertex(5.4, 18.6), GlyphVertex(6.7, 17.3)]),
    GlyphPolyline([GlyphVertex(17.3, 6.7), GlyphVertex(18.6, 5.4)]),
  ]);

  /// 亮度（播放器左侧下滑调光）：太阳内部空一个减号。
  ///
  /// 和 [sun] 区分开：播放器的亮度 HUD 要读出「调暗」的语义，
  /// 纯太阳容易被误读成「调亮」。
  static const brightness = Glyph([
    GlyphCircle(12, 12, 4.2),
    GlyphPolyline([GlyphVertex(9.6, 12), GlyphVertex(14.4, 12)]),
    GlyphPolyline([GlyphVertex(12, 2.6), GlyphVertex(12, 4.4)]),
    GlyphPolyline([GlyphVertex(12, 19.6), GlyphVertex(12, 21.4)]),
    GlyphPolyline([GlyphVertex(2.6, 12), GlyphVertex(4.4, 12)]),
    GlyphPolyline([GlyphVertex(19.6, 12), GlyphVertex(21.4, 12)]),
    GlyphPolyline([GlyphVertex(5.4, 5.4), GlyphVertex(6.7, 6.7)]),
    GlyphPolyline([GlyphVertex(17.3, 17.3), GlyphVertex(18.6, 18.6)]),
    GlyphPolyline([GlyphVertex(5.4, 18.6), GlyphVertex(6.7, 17.3)]),
    GlyphPolyline([GlyphVertex(17.3, 6.7), GlyphVertex(18.6, 5.4)]),
  ]);

  /// 主题：月亮。
  static const moon = Glyph([
    GlyphPath('M20 14.4 A 8.4 8.4 0 1 1 9.6 4 A 6.8 6.8 0 0 0 20 14.4 Z'),
  ]);

  /// 主题：跟随系统（半明半暗）。
  static const autoBrightness = Glyph([
    GlyphCircle(12, 12, 7.8),
    GlyphPath('M12 4.2 A 7.8 7.8 0 0 0 12 19.8 Z', solid: true),
  ]);

  /// 色板。
  static const palette = Glyph([
    GlyphPath(
      'M12 3.6 Q20.4 3.6 20.4 12 Q20.4 15.2 17.6 15.2 L15.6 15.2 '
      'Q14 15.2 14 16.8 Q14 17.6 14.6 18.2 Q15.4 19.2 14.4 20 '
      'Q13.4 20.4 12 20.4 Q3.6 20.4 3.6 12 Q3.6 3.6 12 3.6 Z',
    ),
    GlyphCircle(8.2, 9, 1.3),
    GlyphCircle(12, 7.2, 1.3),
    GlyphCircle(15.8, 9, 1.3),
  ]);

  /// 收藏（空心爱心）。
  static const heart = Glyph([
    GlyphPath(
      'M12 20.2 Q4 15 4 9.2 Q4 5.4 7.6 5.4 Q10.2 5.4 12 8 '
      'Q13.8 5.4 16.4 5.4 Q20 5.4 20 9.2 Q20 15 12 20.2 Z',
    ),
  ]);

  /// 收藏（实心爱心）。
  static const heartFilled = Glyph([
    GlyphPath(
      'M12 20.2 Q4 15 4 9.2 Q4 5.4 7.6 5.4 Q10.2 5.4 12 8 '
      'Q13.8 5.4 16.4 5.4 Q20 5.4 20 9.2 Q20 15 12 20.2 Z',
      role: GlyphRole.body,
      solid: true,
    ),
  ]);

  /// 全屏。
  static const fullscreen = Glyph([
    GlyphPolyline([GlyphVertex(4, 9), GlyphVertex(4, 4), GlyphVertex(9, 4)]),
    GlyphPolyline([GlyphVertex(15, 4), GlyphVertex(20, 4), GlyphVertex(20, 9)]),
    GlyphPolyline([
      GlyphVertex(20, 15),
      GlyphVertex(20, 20),
      GlyphVertex(15, 20),
    ]),
    GlyphPolyline([GlyphVertex(9, 20), GlyphVertex(4, 20), GlyphVertex(4, 15)]),
  ]);

  /// 退出全屏。
  static const fullscreenExit = Glyph([
    GlyphPolyline([GlyphVertex(9, 4), GlyphVertex(9, 9), GlyphVertex(4, 9)]),
    GlyphPolyline([GlyphVertex(15, 4), GlyphVertex(15, 9), GlyphVertex(20, 9)]),
    GlyphPolyline([
      GlyphVertex(20, 15),
      GlyphVertex(15, 15),
      GlyphVertex(15, 20),
    ]),
    GlyphPolyline([GlyphVertex(4, 15), GlyphVertex(9, 15), GlyphVertex(9, 20)]),
  ]);

  /// 字幕：带两条字幕行的屏幕。
  static const subtitles = Glyph([
    GlyphBox(3, 5, 21, 19, 2.4),
    GlyphPolyline([GlyphVertex(6.5, 13.2), GlyphVertex(13, 13.2)]),
    GlyphPolyline([GlyphVertex(15, 13.2), GlyphVertex(17.5, 13.2)]),
    GlyphPolyline([GlyphVertex(6.5, 16.2), GlyphVertex(10, 16.2)]),
    GlyphPolyline([GlyphVertex(12, 16.2), GlyphVertex(17.5, 16.2)]),
  ]);

  /// 后退 10 秒（逆时针圆弧箭头）。
  static const replay10 = Glyph([
    GlyphArc(12, 12, 7.2, 2.8, 5.6),
    GlyphPolyline([
      GlyphVertex(6.4, 3.2),
      GlyphVertex(6.0, 7.6),
      GlyphVertex(10.2, 7.0),
    ]),
  ]);

  /// 前进 10 秒（顺时针圆弧箭头）。
  static const forward10 = Glyph([
    GlyphArc(12, 12, 7.2, 0.2, 5.6),
    GlyphPolyline([
      GlyphVertex(17.6, 3.2),
      GlyphVertex(18.0, 7.6),
      GlyphVertex(13.8, 7.0),
    ]),
  ]);

  /// 音量。
  static const volume = Glyph([
    GlyphPath('M4 9.6 L7.4 9.6 L11.4 5.8 L11.4 18.2 L7.4 14.4 L4 14.4 Z'),
    GlyphPath('M14.4 9.2 Q16.8 12 14.4 14.8'),
    GlyphPath('M17.2 6.8 Q21 12 17.2 17.2'),
  ]);

  /// 静音。
  static const volumeMute = Glyph([
    GlyphPath('M4 9.6 L7.4 9.6 L11.4 5.8 L11.4 18.2 L7.4 14.4 L4 14.4 Z'),
    GlyphPolyline([GlyphVertex(14.6, 9.4), GlyphVertex(20, 14.8)]),
    GlyphPolyline([GlyphVertex(20, 9.4), GlyphVertex(14.6, 14.8)]),
  ]);

  /// 画面适配（两个重叠画框）。
  static const fit = Glyph([
    GlyphBox(3, 6, 16.5, 19.5, 2.2),
    GlyphBox(7.5, 3, 21, 16.5, 2.2),
  ]);

  /// 下一集。
  static const skipNext = Glyph([
    GlyphPath('M6 5.6 L15 12 L6 18.4 Z'),
    GlyphPolyline([GlyphVertex(17.6, 5.6), GlyphVertex(17.6, 18.4)]),
  ]);

  /// 上一集。
  static const skipPrevious = Glyph([
    GlyphPath('M18 5.6 L9 12 L18 18.4 Z'),
    GlyphPolyline([GlyphVertex(6.4, 5.6), GlyphVertex(6.4, 18.4)]),
  ]);

  /// 播放列表。
  static const queue = Glyph([
    GlyphPolyline([GlyphVertex(4, 6.4), GlyphVertex(14, 6.4)]),
    GlyphPolyline([GlyphVertex(4, 11.4), GlyphVertex(14, 11.4)]),
    GlyphPolyline([GlyphVertex(4, 16.4), GlyphVertex(10.5, 16.4)]),
    GlyphPath('M15.6 10.4 L21 13.4 L15.6 16.4 Z'),
  ]);

  // ---------------------------------------------------------------------------
  // 转发 prism_ui 内置图标（保持同一命名空间，调用处只写 AppGlyphs.xxx）
  // ---------------------------------------------------------------------------

  static const arrowBack = Glyphs.arrowBack;
  static const chevronBack = Glyphs.chevronBack;
  static const chevronForward = Glyphs.chevronForward;
  static const chevronDown = Glyphs.chevronDown;
  static const picker = Glyphs.picker;
  static const caretDown = Glyphs.caretDown;
  static const close = Glyphs.close;
  static const clearField = Glyphs.clearField;
  static const check = Glyphs.check;
  static const more = Glyphs.more;
  static const dragHandle = Glyphs.dragHandle;
  static const sort = Glyphs.sort;
  static const search = Glyphs.search;
  static const pin = Glyphs.pin;
  static const copy = Glyphs.copy;
  static const cut = Glyphs.cut;
  static const paste = Glyphs.paste;
  static const selectAll = Glyphs.selectAll;
}
