# OpenList 安卓客户端

一个 **OpenList 网盘的 Android 客户端**，视觉与动效体系完整沿用
[FlClash](https://github.com/chen08209/FlClash) 与 [prism_ui](https://github.com/chen08209/prism_ui)：
液态玻璃、弹簧动效、超椭圆圆角、悬浮 Dock、单一主色生成整套配色。

> 这是模板级工程 —— 结构、动效、组件、API 层都已就位，业务边界清晰，
> 可以直接替换文案与品牌色后作为自有产品的起点。

---

## 一、它为什么"像 FlClash"

不是抄外观，而是**直接复用同一套底层设计系统**：

| 能力 | 来源 | 在本项目中的体现 |
|---|---|---|
| 液态玻璃 `LiquidGlass` | prism_ui（含 GLSL 着色器折射） | 底部 Dock、悬浮头 |
| 弹簧动效 `SpringDescription` / `dropletSpring` | prism_ui `motion.dart` | 按钮按压回弹、缩放 |
| 超椭圆圆角 `AppShape` / `RSuperellipse` | prism_ui `shape.dart` | 全部卡片、图标底、Dock |
| 单色生成配色 `ColorScheme.fromSeed` + 4 种风格 | prism_ui `color.dart`（HCT 色彩空间） | 设置页色板 + 风格切换 |
| 主题交叉淡入 `ThemeCrossFade` | prism_ui | 切换深浅色不闪屏 |
| 通知横幅 `BannerHost` | prism_ui | 所有非阻塞反馈 |
| 卡片转场 `CardPageRoute` | prism_ui | 页面推入动画 |
| Riverpod 3 无代码生成写法 | FlClash `providers/` | 全部状态层 |

`AppGlyphs` 里另有一整套**自绘图标**（文件夹、视频、音频、图片、压缩包、
上传下载、存储、速度、锁、色板……），与 prism_ui 内置图标同一套笔画规范：
24×24 网格、1.8 描边、圆头。

---

## 二、动效清单

| 位置 | 效果 |
|---|---|
| 登录页 | 标题/表单逐项交错浮起（70ms 递增）、图标呼吸缩放、错误横幅展开、两步验证字段高度动画 |
| 文件列表 | 长按/选中底色渐变、网格项按压缩放 `AnimatedScale`；进入目录时前 24 项一次性交错淡入（`StaggeredFadeIn`），约 0.9s 的入场窗口一过即静态渲染——滚动把行重新挂载也不再重播（旧逻辑按 `index<24` 永久挂动画，Sliver 复用会让「每滑一下就又触发一次」）；「加载更多」续页把新页静态贴到尾部、不逐项重放入场动画（避免每滚到底又触发一次、新行先停在透明/下移态显得位置跳动）；「分页」模式翻页则整页从顶部重新浮现一次；滚动一开始就提前关闭入场窗口，晚一步才懒构建出来的行不再补播淡入 |
| 文件列表状态切换 | 加载 / 加密 / 未授权 / 错误 / 空 / 有内容 之间用 `AnimatedSwitcher` 200ms 交叉淡入淡出，不再硬切；同阶段（滚动、翻页、原地更新）沿用同一棵子树，滚动位置与控制器不受影响；已有内容时的刷新 / 加载更多保持列表，不闪一下转圈 |
| 列表 / 网格选中反馈 | 两个视图统一为「底色渐变 + 轻微缩放」同时进行（列表 0.98、网格 0.96，180ms `easeOutCubic`），不再一个只变色、一个只缩放 |
| 多选态进入/退出 | 上传按钮缩退（0.9×）并淡出、底部多选动作条自底上滑 25% 淡入、头部动作按钮交叉淡入（`FadeSwap` 配 `AnimatedSize` 平滑收放宽度，避免标题跳动）、行首复选框与行尾按钮从侧边挤出/收回；统一 180ms `easeOutCubic`，均走 `context.motionDuration` 尊重减弱动态效果 |
| 删除 / 移动后 | 行折叠 + 淡出 220ms（`SizeTransition` + `FadeTransition`），动画结束才从列表数据摘除，不会「啪」地消失；多行删除按列表顺序每行错开几十毫秒依次收走（总时长封顶约 200ms），避免整表在同一帧一起重排的抖动，摘数据前等最后一帧提交以消除 1 帧闪动 |
| 文件页返回 | Android 预测性返回将系统 `progress` 经 `easeOutQuad` 阻尼映射至最多 56% 屏宽，并由 65ms 临界阻尼弹簧跟随器按屏幕刷新率插值，消除回调抖动且保留实时速度；松手确认走 280ms 轻微欠阻尼弹簧（`bounce: 0.08`）+ `ArrivingSimulation` 抵达即截停（收紧容差告别慢爬长尾，起步按剩余距离补足保底速度，点击返回键起步 5.5×/s），取消走 240ms 严格临界阻尼弹簧无过冲回位。拖拽与预测性返回期间前景真实页与底层父目录预览页均由 `SnapshotWidget` 固化为 GPU 纹理，并在单层 `RenderProxyBox` 内完成物理像素对齐平移、屏幕圆角裁切、浅色左缘 36dp 高斯渐变投影与下层 30% 视差 / 10% 压暗（零 rebuild、零 `OpacityLayer`）；预览页跳过头部动画按钮、多选条、上传菜单与逐行折叠控制器，且按钮返回将父目录静默刷新推迟到动画落定后再发 |
| 上传按钮 | 旋转 45° 展开两个子动作，子动作滑入淡入；旋转 / 滑移 / 透明度统一 240ms 同步收放 |
| 目录横幅 / 根目录快捷条 | header/readme、书签/最近出现，或 readme 由「空目录展开」变「有文件折行」时，用 `AnimatedSize` 220ms 平滑收放高度，列表不再「跳一下」 |
| 列表 / 网格视图切换 | 切换时整块内容 180ms 快速淡入（按视图模式重播），不再整块硬重排 |
| 底部加载更多 / 分页条 | 共用同一槽位，显隐与互换用 `AnimatedSize` 200ms 收放，滚到底不再突然多出一行 / 少掉一行 |
| 传输进度 | 下载卡片使用方向图标和一条横向进度条；进度条 260ms 缓出填充（填充条按 `heightFactor: 1` 撑满轨道）、百分比为静态等宽数字、未知大小走不定进度扫光 |
| 上传/下载百分比 | 数字上下滚动切换 `RollingNumber` |
| 存储环 | 进度弧 0→目标 1.1s 扫入 |
| 在线状态 | 扩散环呼吸 `PulsingDot` |
| 底部 Dock | prism_ui 液态玻璃 + 弹性镜片（lens）跟随 |
| 底部页签切换 | 切换时整块内容淡出—换页—淡入（160ms，`FadeTransition` + 极轻缩放 0.985→1），仍用单实例 `IndexedStack` 保活，不重建子树、各 tab 滚动位置不丢 |
| 传输角标 | 数字变化时弹性缩放 |
| 播放器控制条 | 显隐 200ms 淡出 + 上下 8% 位移（`AnimatedOpacity` + `AnimatedSlide`）；锁定态只让左侧解锁手柄留下来 |
| 播放器音量/亮度提示条 | 手指拖动期间常亮，松手 800ms 后收起；两者各用一条计时器，互不打断 |
| 字幕样式面板 | 拖动滑块时字幕实时重绘（不做防抖），关闭面板才落盘 |
| 全局 | 尊重系统「减弱动态效果」：`context.motionDuration` 会把时长归零 |

---

## 三、功能

- **登录**：支持多站点保存；密码在本地先做 OpenList 的加盐摘要再发送，**明文不出设备**；
  自动识别两步验证（服务端 402）并展开验证码输入；**token 失效时自动用保存的加盐摘要重新登录并重试原请求**
- **浏览**：目录进出、面包屑路径、列表/网格双视图、排序（名称/大小/时间/类型 + 升降序）、
  隐藏文件开关、目录横幅与说明（`header` / `readme`）、**加密目录密码解锁**、
  **分页加载**（设置 →「浏览」可选分页方式：加载更多 / 分页 / 全部，每页数量 10/20/30/50/100/200/500 可选，默认加载更多 + 30；首屏只拉第 1 页立即出内容，滚到底续页或底部翻页条切页；2000 张图这类大目录不再一次性串行打 10 个请求，底部显示 N/total）、
  加载失败显示「重试」，点了立即切回加载动画重新请求（不会停在错误页看着像没反应）
- **书签**：右上角书签按钮打开「书签」面板，列出收藏的文件夹，点一下直达；
  根目录顶部还有一排书签胶囊（`管理` 进面板），常去的目录一进来就能点。
  数据按站点分桶存在本地，文件夹长按菜单里也能「加入 / 移出书签」
- **最近访问**：根目录顶部还自动记录一排「最近」胶囊（目录 / 文件混排、按站点分桶、可一键清除），
  打开过的内容点一下就能回到原处，不用重新一层层翻
- **返回**：系统返回键、侧滑、头部返回键都先退一级目录（目录是页面内的栈，
  不是路由），到根目录才交回系统。左侧边缘拖动及 Android 预测性返回会显示上一级目录，
  其中预测性返回把系统 `progress` 经阻尼曲线映射到最多 56% 屏宽并用 65ms 弹簧跟随平滑
  帧率抖动，同时前景真实页与底层父目录预览页均由 `SnapshotWidget` 固化为 GPU 纹理平移；
  松手确认承接拖动速度走 280ms 轻微欠阻尼弹簧 + `ArrivingSimulation` 干脆滑出（约 270–290ms
  落定），取消走 240ms 临界阻尼弹簧无过冲回位并保留原目录与滚动位置。
  系统返回键与头部按钮沿用同一套卡片转场：先退栈（底层立刻是真实的上一级页面，
  不重新挂载、动画落定后再静默刷新避免网络回包打断帧率），再把刚离开的那一页作为幽灵副本、
  当作一张带屏幕圆角和浅色左缘 36dp 渐变投影的卡片像素对齐右滑出场，下层向左让出 30% 屏宽
  并压一层随卡片离开淡出的 10% 黑。
  目录状态用 `keepAlive` 常驻 + `directorySnapshotsProvider` 快照兜底；
  每个目录记住离开时的滚动位置，返回时原地还原（侧滑返回不再跳回顶部）
- **操作**：新建文件夹、重命名、**批量重命名**（查找替换 / 前后缀 / 序号）、
  **移动 / 复制**（目录树选择器）、**解压**、**浏览压缩包内容**（不整包下载即可翻目录、取单个文件）、
  删除（单删走独立确认，不会弹出多选框）、上传、下载、**打包下载整个目录**（客户端流式写 ZIP）；
  **多选**：列表和网格长按文件或文件夹直接选中，随后点按或长按可追加或取消选择。
  同目录翻页时保留选择，支持混合批量**下载 / 移动 / 复制 / 重命名 / 删除**。
  单项操作从「更多」打开
- **分享**：新建 / 编辑分享（整页表单：提取码 / 有效期 / 次数上限 / 备注）、启停、删除、复制链接；
  入口在文件「更多」菜单；右上角「打开分享」可粘贴别人发来的分享链接，
  在 App 内以游客身份只读浏览（列目录、经浏览器下载），不用再跳浏览器
- **多站点**：设置页可切换已登录的站点，切换后整个 App 的请求、目录、任务一起换站；
  切换面板底部有「添加站点」，直接登录另一个 OpenList 站点，不用先退出（新站点写入本地列表并立即切过去）
- **文件预览**：图片、视频、音频、文本/代码、PDF 都在详情页里看。
  **图片详情直接用原图看**（不再拿列表缩略图，放大才清楚），**视频封面由系统缩略图 API
  在代表性时间点抽帧并缓存**（不走「渲染首帧」那套）；
  **视频与音频直接复用媒体库的全屏播放器**（转码、倍速、续播、手势都跟着来），
  文本/代码按等宽只读展示（前 256KB，可一键复制），PDF 用 pdfx 就地翻页；
  其余格式（Office / 压缩包 / 种子）交给「打开方式」
- **打开方式**：预览页的「打开方式」会先把文件下到缓存，再用 FileProvider 的
  `content://` + MIME 唤起系统应用选择器——直接把 http 地址交给 `url_launcher`
  只会落到浏览器下载，这正是之前那个 bug。超过 80 MB 会先确认一次
- **设置页只放全局项**：账户（管理员的管理后台入口也在这组里）→ 外观 → 连接 → 传输（二级页）→ 诊断 → 关于。
  并发 / 限速 / 下载落点这类「项多、低频」的设置在主页只留一行摘要，点进「传输」二级页再改。
  浏览类（视图/排序/隐藏文件）归文件页「更多」；播放行为（自动连播/续播/手势，固定常开）
  与字幕样式归播放器，不在设置页重复放入口。
  「在哪用就在哪改」——显示方式 / 排序字段 / 排序方向 / 显示隐藏文件挪回文件页右上角的「更多」菜单
  （排序字段与方向在同一个菜单里，改完立刻看到列表变化）；默认倍速挪进播放器
  （点倍速按钮循环切档，长按拉出整排档位直接选，选完记成下次默认值）。
  设置里「外观」只剩主题，另加一行指路说明。多选项一律 `SegmentedControl` / `PopupMenu`，
  不再「点一下切到下一个」。**运行日志默认关闭**：只在需要排查问题时打开，开关状态随偏好持久化，重启后保持
- **存储与缓存**：设置 → 诊断 → 存储与缓存，把本机占用摊开——图片缓存 / 视频封面 /「打开方式」临时文件分别统计，
  一键清理只删这些可重建的派生物，**不碰 `.part` 断点、已下载文件与离线固定内容**；另单列「已下载文件」占用做空间参照
- **媒体库**：视频/音乐/图片/书籍浏览、封面墙、**搜索（350ms 防抖）**、
  **按名称/大小/时间排序**、**滚动分页**、**收藏视图**、播放进度与「继续观看」；
  音乐支持**专辑 / 全部曲目 / 艺术家**三种视图，专辑页按音轨号排序并「播放全部」，
  艺术家页聚合该艺术家的全部专辑；封面会带 `Authorization` 取私有站点图片。
  **视频封面**：媒体列表接口本身不带封面，客户端按目录批量请求 `/api/fs/list`
  的 `thumb`（139 云等存储会直接返回视频首帧），同一目录只请求一次；
  取不到时用主色渐变 + 类型图标的占位海报兜底
- **媒体详情**：海报头图、类型 / 年份 / 评分 / 题材 / 集数标签，
  **剧情简介**（优先 `plot`，其次 `description`，并展示 `reviews`），
  以及完整媒体元数据（文件名、大小、时长、目录、加入时间、刮削时间、
  外部 ID、出版方、ISBN 等）；未刮削时给出自动摘要与补全提示
- **播放器**（`player_page.dart`）：
  - 视频 / 音频共用一套全屏播放器，服务端转码优先，**转码流起不来自动回退直链**
  - **播放内核是 fvp（FFmpeg / libmdk），不是系统 ExoPlayer**：`main()` 里先
    `PlayerKernel.install()` 再 `runApp`，同一个 `VideoPlayerController` 就改走
    FFmpeg 解封装 + 硬解优先。MKV 里的 DTS / EAC3 / TrueHD 音轨、RMVB、WMV、
    TS、APE / FLAC / TAK 这些原来「黑屏或没声音」的都能播了。
    **硬解优先、失败自动切纯软解重试一次**：x265/HEVC 10bit、部分 DTS 片源
    的硬件解码器会「创建成功但首帧报错」，这时 `PlayerKernel.preferSoftwareDecode()`
    顶上去，本会话后续都用 FFmpeg 软解兜底。软解也不成时再换传输链路
    （媒体库 `stream_url` → 通用直链 `/p/?token=`）重试。**站点路由的 token 一律
    塞进 URL 的 `?token=`**，不靠播放器转发 `Authorization` 头（ffmpeg 的 http
    数据源对自定义头透传不可靠，是「能取到流却 401」的根因）。关掉时
    （`install(enabled: false)`）自动回到官方实现，排查某部片反而放不了时用
  - **免流提示胶囊**：移动蜂窝下，跟一次 302 看落点域名——命中移动云盘免流域名
    （`*.cmecloud.cn` / `*.139.com`）显示绿色「移动免流」，否则灰色「通用流量」；
    WiFi 或判定不出时不显示。**点一下胶囊会弹说明：为什么判成这个状态、这次实际
    连到的是哪个直链地址**。只做提示，以运营商账单为准
  - 拖动进度条、**双击左右 ±10 秒**、**右侧上下滑调音量**、**左侧上下滑调暗**
  - 倍速（0.5×–2×：点一下循环切档，**长按弹出整排档位**直接选；记忆默认值）、**画面比例三档**（适应 / 裁剪 / 拉伸）、
    **横屏全屏 + 沉浸式状态栏**、**锁定屏幕**防误触
  - **锁定后左侧常驻解锁手柄**：带底色、可上下拖动换位，任何浮层都压不住它；
    锁定时画面手势全部失效，只留「解锁」一个动作
  - **选集面板**（多集直接切换）、上一集 / 下一集、**播完自动连播**
  - **续播（任意入口）**：本地按「路径#集号」记进度，从「文件」页直接打开的片子
    也能续播（这类没有媒体库 itemId）；媒体库条目另有服务端进度，两者取较大者。
    看完（≥95%）自动清除，不会再续到片尾
  - **字幕支持云端与本地两种来源**：点字幕面板 → 选「从云端选择」会先问去哪找
    （当前目录的同名字幕 / 上一级目录 / 逐级浏览网盘），选中后直接读字节解析，
    不用先下载到手机再选文件；也仍然支持从本地挑文件。
    **选过一次会记住（按影片路径），下次进入自动重载，不用再选**
  - **格式**：SRT / WebVTT / ASS（含 SSA），自动识别 UTF-8 / UTF-16 与 **GBK**
    （国内字幕组老资源大量是 GBK，内置解码表，不引第三方包）
  - 字幕开关、整体提前 / 延后 0.5 秒、时间轴重置；面板顶部显示当前字幕文件名
  - **字幕时间轴缩放（修帧率错位）**：除了整体平移，还能按帧率档位缩放
    （23.976↔25、24↔25、23.976↔24 …）。「越播越偏」是字幕与视频帧率不一致，
    固定延迟修不了；这里用和 mpv `--sub-speed` 同一套模型，面板里选对应档位即可
  - **默认字幕样式：黑底白字**（白字 + 80% 黑底，默认关描边/投影，最清爽）；
    老版本没改过样式的用户会自动升级到这个默认。
  - **字幕样式自定义**：字号、颜色（6 种预设）、加粗、描边、投影、底衬及其透明度、
    左右边距、最大宽度（配合边距控制「长宽」）、距底部位置（0–240dp，
    控制条出现时自动上抬）、最多一行 / 两行、是否避开刘海与导航条。
    播放器面板里改，改一项画面立即重绘（画面即预览），关闭面板写回偏好；
    **只在播放器面板里改，设置页不再有入口**。样式跨视频跨集沿用
  - 进度每 10 秒上报，退出 / 切后台 / 切集都会补一次；看完自动标记已播
  - 音频模式显示封面、标题与艺术家，可直接播放整张专辑 / 当前列表
- **外部连接**：WebDAV / S3 挂载地址一键复制；签发 / 删除媒体应用密钥
  （给 Infuse、Symfonium、MoviePilot 这类走 Emby / Subsonic 协议的客户端用）
- **服务端转码**：播放前问一次 `/api/fs/transcode/play`，需要转码时播 HLS（m3u8），
  MKV / HEVC / DTS 不再黑屏；播放器角标显示当前转码档位
- **个人资料**：设置 → 账户 → 个人资料。改用户名 / 密码（两次确认，改完同步本地登录摘要）、
  **两步验证自助绑定**（出二维码与密钥，输 6 位码确认）、查看自己的 16 项权限、
  管理 SSH 公钥（SFTP 免密登录）；访客账号只显示只读提示
- **用户管理**（仅管理员）：设置 → 管理 → 管理后台 → 用户。与网页版 `manage/users` 对齐：
  新建用户、编辑（用户名 / 密码 / 基础目录（目录树选择）/ **16 个权限开关** / 停用 / 允许 LDAP）、
  删除、取消两步验证、清除目录缓存、查看与删除该用户的 SSH 公钥；角色只读（服务端拒绝改角色）
- **管理后台**（仅管理员）：索引重建/增量/停止/清空、全站扫描、**存储节点新增/编辑/删除**（驱动字段动态表单、启停、重载）、用户管理、转码队列、站点设置
  - 站点设置做了**中文化**：约 80 个常见配置项配了中文名与说明，按「站点信息 / 外观 / 文件预览 /
    分享 / 索引 / 离线下载 / SSO / LDAP / 媒体库 / 限速 / 安全」分组折叠，控件按类型自动选
    （开关 / 下拉 / 数字 / 单行 / 多行 / 密码）；未收录的项收在「其它」里，需要时展开仍可改
- **多种登录**：本地账号（密码不出设备，摘要可自动续期）、LDAP（明文交服务端 bind，提示须 HTTPS，明文只在本次运行内保留用于续期）、SSO（外部浏览器 + 深链回跳，无本地凭据可续期）
- **任务中心**：按 OpenList 分类显示上传、复制、移动、离线下载与转存、解压与解压上传、生成种子及种子保存。
  卡片显示中文类型、任务内容和进度，已知的名称格式可提取来源及目标。点击卡片通过
  `POST /api/task/{kind}/info?tid=...` 查看服务端状态、时间、大小、创建者及错误信息。
  支持状态筛选、取消、重试和清理任务记录，种子保存不提供重试
- **离线下载**：把 http / magnet 链接交给服务端工具（aria2、qBittorrent、
  Transmission、115、迅雷等）下载，完成后直接落进网盘；工具列表由
  `/api/public/offline_download_tools` 决定，站点没配就不显示入口
- **搜索**：输入防抖 350ms；范围「全部 / 文件夹 / 文件」，并新增**类型过滤**（图片 / 视频 / 音频 / 文档 / 其它，
  本地筛选不重复请求）与**路径范围**（全站 / 仅当前目录，默认全站）；**最近搜索**胶囊一点回填；
  文件结果进详情预览，文件夹结果直接进入该目录（不会再停在一个「无法预览」的详情页）
- **预览**：图片查看器（左右翻页、双指缩放、双击放大、下滑关闭）、
  视频 / 音频走完整播放器，其他类型给出外部打开
- **传输**：上传/下载队列、实时进度、取消/重试/清理已完成、下载落盘后可一键打开；
  失败任务有醒目的「重试」按钮与「全部重试」；下载完成且走移动云盘免流直链时，
  卡片上挂一枚「移动免流」小胶囊（`dio` 跟随 302 后的 `realUri` 命中免流域名 + 移动蜂窝），
  点开可看到本次实际连接的直链地址
- **断点续传**：
  - 上传：**超过 8MB 自动分片**，会话在服务端，按 `(路径, 大小)` 找回，只补缺片
  - 下载：HTTP `Range` 续传，`.part` 与 `.part.meta` 落盘；服务端不认 Range 时自动从头重下
- **刷新动画**：所有页面的刷新按钮在请求期间持续旋转并禁用重复点击
- **传输设置**：设置 → 传输 里可调**同时下载（1–4）/ 同时上传（1–3）/ 上下行限速（不限 / 1 / 2 / 5 MB/s）/ 仅 WiFi 传输**；
  上传默认仍串行——单个上传片内已按分片并发，多文件叠加易撞服务端 `max_connections` 或存储端 429
- **离线可用**：文件长按选「离线可用」→ 下载到本机私有 `offline` 目录，完成即写进离线清单；
  设置 → 传输 → 离线文件 可查看占用、断网打开、重新下载、移除（按站点分桶，不走系统 Download）；
  列表/网格给已就绪文件加「离线」角标，图片 / 文本 / PDF 详情**优先读本地**，断网也能看
- **下载目录**：默认落到**系统公共 `Download/OpenList`**（不再埋在应用私有目录，文件管理器可见、重装不丢），
  设置里可改成任意目录；首次写公共目录会按系统版本申请存储权限（Android 11+ 为「所有文件访问」），
  权限被拒时自动回退到应用目录，下载不至于直接失败
- **后台传输**：队列一开跑就拉起 `dataSync` 前台服务，通知栏显示实时进度；
  下载完成后卡片直接提供「打开文件」和「分享文件」。文件信息、重命名、移除记录和删除本地文件放在「更多」，
  本地路径可在文件信息里查看和复制；
  退出 App、划掉最近任务都继续传；通知栏自带「全部取消」按钮
- **外观**：深浅色、6 套预设色板、4 种配色风格、跟随系统

---

## 四、工程结构

```
lib/
├── main.dart                     # 入口：读偏好 → PrismApp + 登录态路由
└── src/
    ├── api/
    │   ├── alist_client.dart     # OpenList HTTP 层（见第五节）
    │   ├── admin_api.dart        # 管理后台 /api/admin/*（含用户与权限位）
    │   ├── account_api.dart      # 个人资料 / 两步验证 / SSH 公钥 /api/me*
    │   ├── media_api.dart        # 媒体库 /api/fs/media/*
    │   └── torrent_api.dart      # 种子 /api/fs/torrent|seed/*
    ├── icons/
    │   └── app_glyphs.dart       # 自绘图标集 + prism 内置图标转发
    ├── l10n/
    │   └── app_localizations.dart# UiLocalizations 实现 + 中文文案
    ├── pages/
    │   ├── login_page.dart       # 登录（交错入场动效）
    │   ├── home_shell.dart       # 主壳层：IndexedStack + 玻璃 Dock
    │   ├── files_page.dart       # 文件浏览（列表/网格/多选/上传）
    │   ├── file_detail_page.dart # 详情 + 图片/视频/音频/文本/PDF 预览
    │   ├── search_page.dart      # 搜索
    │   ├── transfers_page.dart   # 传输队列（客户端侧，跑在手机上）
    │   ├── media_page.dart       # 媒体库：搜索/排序/分页/收藏/专辑/艺术家/详情
    │   ├── player_page.dart      # 全屏播放器：手势/倍速/字幕/选集/全屏
    │   ├── subtitle_picker_page.dart # 云端字幕选择：同名字幕匹配 + 目录浏览
    │   ├── image_viewer_page.dart# 图片查看器：翻页/缩放/下滑关闭
    │   ├── admin_page.dart       # 管理后台（索引/存储/用户/转码/设置）
    │   ├── storage_editor_page.dart # 存储节点新建/编辑（驱动字段动态表单）
    │   ├── user_editor_page.dart # 用户新建/编辑（权限位、基础目录、公钥）
    │   ├── profile_page.dart     # 个人资料：改密、两步验证、SSH 公钥
    │   ├── share_page.dart       # 我的分享
    │   ├── share_editor_page.dart # 分享新建/编辑（整页表单）
    │   ├── connections_page.dart # 外部连接：挂载地址 + 媒体应用密钥
    │   ├── server_tasks_page.dart# 任务中心（服务端侧，轮询任务接口）
    │   ├── offline_download_page.dart # 离线下载 + 目录树选择器
    │   ├── archive_browse_page.dart # 压缩包内浏览（翻目录、单个文件外链下载）
    │   ├── batch_rename_page.dart # 批量重命名（查找替换/前后缀/序号）
    │   └── settings_page.dart    # 账户 / 外观 / 传输(二级) / 诊断 / 关于
    ├── providers/
    │   ├── app_providers.dart    # 偏好、账户、客户端实例
    │   ├── login_providers.dart  # 登录流程
    │   ├── file_providers.dart   # 目录状态机、导航栈、搜索、缩略图
    │   ├── file_action_providers.dart # 移动/复制/解压/离线下载
    │   ├── bookmarks_provider.dart # 文件夹书签（按站点持久化）
    │   ├── server_task_providers.dart # 服务端任务轮询
    │   └── transfer_providers.dart# 传输队列
    ├── settings/
    │   ├── setting_catalog.dart  # 配置项中文目录（key → 名称/分组/说明/控件）
    │   └── storage_catalog.dart  # 存储驱动/字段中文目录
    ├── utils/
    │   ├── app_logger.dart       # 环形日志 + 落盘
    │   ├── preview_kind.dart     # 预览类型判定（类型 + 扩展名）
    │   ├── subtitle.dart         # SRT / VTT / ASS 解析、GBK 识别与时间轴偏移
    │   ├── player_kernel.dart    # 播放内核注册：fvp（FFmpeg）替换系统 ExoPlayer
    │   ├── network_info.dart     # 原生网络/运营商信息（免流判定用）
    │   ├── free_data.dart        # 免流判定：白名单 + 302 落点 + 移动蜂窝
    │   ├── transfer_channel.dart # 传输通知桥（Dart ↔ 原生）
    │   └── generated/
    │       └── gbk_table.dart    # GBK 解码表（生成的常量，勿手改）
    ├── theme/
    │   ├── preferences.dart      # SharedPreferences 持久化
    │   └── openlist_theme.dart   # 偏好 → prism_ui ThemeData
    └── widgets/
        ├── app_feedback.dart     # 全局 banner / 路由封装
        ├── app_text_field.dart   # 应用唯一的输入框（走 prism_ui 的 FilledInputTheme）
        ├── subtitle_style.dart   # 字幕样式模型 + 编辑面板（字号/颜色/位置/长宽）
        ├── free_data_pill.dart   # 免流提示胶囊（播放器 / 传输卡片共用）
        └── file_visuals.dart     # 文件类型图标、进度条、存储环、数字滚动
android/                          # Manifest + Gradle + 传输前台服务 + 网络/传输通道
third_party/prism_ui/             # 锁定的设计系统副本（含一处兼容补丁）
```

状态层分层原则与 FlClash 一致：
**Provider 只存状态、Notifier 只做编排、页面只做呈现**，
请求带序号防止快速切目录时的陈旧响应覆盖新数据。

---

## 五、OpenList API 对接

所有接口都对照后端源码 `AlistGo/alist` 的路由与请求结构实现，不是推测出来的：

| 用途 | 接口 | 请求要点 |
|---|---|---|
| 站点公开信息 | `GET /api/public/settings` | 取 `site_title` / `logo` |
| 连通性 | `GET /ping` | 返回 `pong` |
| 登录 | `POST /api/auth/login/hash` | `password` 字段是**加盐摘要**，见下 |
| LDAP 登录 | `POST /api/auth/login/ldap` | 必须传**明文**（服务端要做 bind），只能用 HTTPS |
| SSO 登录 | `GET /api/auth/sso?redirect=openlist://sso` | 外部浏览器 + `app_links` 收深链；token 可能在 query 或 fragment |
| 媒体列表 | `GET /api/fs/media/list` | **GET + query**（不是 POST）；`media_type`/`page`/`page_size` |
| 播放进度 | `GET|POST /api/fs/media/progress` | 单位秒；`played=true` 表示看完 |
| 服务端转码 | `POST /api/fs/transcode/play` | 返回 `master_url`（HLS）或 `transcode:false`+`reason` |
| 转码管理 | `/api/admin/transcode/{workers,jobs,cancel}` | worker 负载、任务列表、取消 |
| 专辑聚合 | `GET /api/fs/media/{albums,artists,album}` | `album` 返回数组；`album_name`/`album_artist` 不能同时为空 |
| 媒体应用密钥 | `/api/me/appkey/{list,create,delete}` | 明文只在创建时返回一次 |
| 索引维护 | `/api/admin/index/{build,update,stop,clear,progress}` | 搜索报错时的自助入口 |
| 管理用户 | `/api/admin/user/{list,update,cancel_2fa}` | **`role` 2 才是管理员**（GENERAL=0/GUEST=1/ADMIN=2） |
| 当前用户 | `GET /api/me` | `role` 判断管理员 |
| 目录列表 | `POST /api/fs/list` | `path`/`page`/`per_page`（0 = 全部）；响应含 `write` 权限位 |
| 文件详情 | `POST /api/fs/get` | 取 `raw_url` 做下载/播放地址 |
| 目录树 | `POST /api/fs/dirs` | 移动/复制/离线下载的目标选择器 |
| 解压 | `POST /api/fs/archive/decompress` | **字段是 `name`（数组）+ `archive_pass`**，返回 `{"task":[…]}` |
| 归档内浏览 | `POST /api/fs/archive/meta`、`/api/fs/archive/list` | meta 拿 `raw_url`/`sign`/`encrypted`；list 按 `inner_path` 分页列目录 |
| 批量重命名 | `POST /api/fs/batch_rename` | `src_dir` + `rename_objects:[{src_name,new_name}]`，服务端逐条 rename |
| 分片上传 | `/api/fs/multipart/{init,chunk,complete,status,abort}` | init 用 `File-Path`/`X-File-Size`；chunk 用 `X-Upload-Id`/`X-Chunk-Index`；429 窗口满、409 同片在途 |
| 分享管理 | `/api/share/{list,get,create,update,delete,enable,disable}` | 创建/更新共用 `UpdateSharingReq`；`pwd` 是提取码、`expires=null` 为永久 |
| 离线下载工具 | `GET /api/public/offline_download_tools?path=` | 返回字符串数组；`path` 决定原生工具（115/PikPak/迅雷）是否出现 |
| 提交离线下载 | `POST /api/fs/add_offline_download` | `path` / `urls` / `tool` / `delete_policy`；返回 `{"tasks":[…]}` |
| 任务列表 | `GET /api/task/{kind}/undone`、`done`（kind = upload/copy/move/offline_download/offline_download_transfer/decompress/decompress_upload/seed_generate/seed_save） | 9 个管理器分别拉取后合并；1.5s 轮询，有活跃任务时只拉未结束、每约 7.5s 全量补齐，空闲自动降频，切后台停止 |
| 取消/删除/重试任务 | 单条 `POST /api/task/{kind}/{cancel,delete,retry}?tid=`；批量 `{cancel_some,delete_some,retry_some}`（body 为 tid 数组）；清理 `clear_done`/`clear_succeeded` | **必须带分类**；批量操作按分类分组提交，一次一条请求 |
| 新建/改名/删除 | `/api/fs/mkdir`、`rename`、`remove` | 对应 `MkdirOrLinkReq`、`RenameReq`、`RemoveReq` |
| 上传 | `PUT /api/fs/put` | 路径放 `File-Path` 头且需 URL 编码 |
| 搜索 | `POST /api/fs/search` | `parent`/`keywords`/`scope`(0 全部 1 文件夹 2 文件) |

### 关于登录密码

OpenList 的服务端 `model.StaticHash` 不是裸 SHA-256：

```go
func StaticHash(password string) string {
    return hex(sha256(password + "-" + StaticHashSalt))
}
// StaticHashSalt = "https://github.com/alist-org/alist"
```

客户端严格复刻这个算法（`alistStaticHash`），所以：

- 明文密码**从不离开设备**；
- 也不能直接发 `sha256(password)` —— 那样一定登录失败。

本地账号登录成功后，客户端保存的是这个**加盐摘要**（不是明文），
用于 token 过期时自动重新登录。服务端返回 401 `token is invalidated` 时，
`AlistClient` 会触发一次单飞续期、更新 token，并重试原请求；
续期失败（密码被改、两步验证、LDAP 进程重启、SSO 无凭据）才回到登录页。

### 任务状态

`state` 严格对应 `github.com/OpenListTeam/tache` 的 `State`，**从 0 开始**：

| 值 | 含义 | 值 | 含义 |
|---|---|---|---|
| 0 | 等待中 `pending` | 5 | 出错待重试 `errored` |
| 1 | 进行中 `running` | 6 | 正在失败 `failing` |
| 2 | 已完成 `succeeded` | 7 | 已失败 `failed` |
| 3 | 取消中 `canceling` | 8 | 等待重试 `waitingRetry` |
| 4 | 已取消 `canceled` | 9 | 准备重试 `beforeRetry` |

只有 2 / 4 / 7 是终态；其余都应当继续轮询。

### 任务中心接口覆盖

任务中心使用 `/api/task/{kind}`。当前 OpenList 上游注册九类任务，其中种子保存
`seed_save` 省略三个重试路由。旧版管理员路径 `/api/admin/task/{kind}` 复用同一组处理器。

| API | 应用入口 |
|---|---|
| `GET undone`、`GET done` | 列表合并，按类型和状态筛选 |
| `POST info?tid=…` | 任务详情与刷新，显示 TaskInfo 的 11 个字段，任务名称中的解压密码和链接凭据按已识别格式遮蔽 |
| `POST cancel?tid=…`、`retry?tid=…`、`delete?tid=…` | 单项菜单及详情操作 |
| `POST cancel_some`、`retry_some`、`delete_some` | 多选，按分类提交 ID 数组，显示服务端逐项失败原因 |
| `POST clear_done`、`clear_succeeded` | 管理菜单，按当前类型或全部类型清理 |
| `POST retry_failed` | 管理菜单，由服务端选出当前分类的全部失败任务。响应只确认请求，界面按成功提交的类型计数 |

[OpenList 任务路由与 TaskInfo](https://github.com/OpenListTeam/OpenList/blob/main/server/handles/task.go)

### 鉴权头

```
Authorization: <token>
```

注意 **没有 `Bearer ` 前缀**，这是 OpenList 与常见 JWT 用法的差异。

---

## 六、后台传输与通知

传输队列跑在 Dart 侧，但进程需要被钉住，否则退到后台随时会被系统回收。
这部分由原生层承担：

```
android/app/src/main/kotlin/app/openlist/client/
├── TransferService.kt   # dataSync 前台服务 + 通知构建
├── TransferChannel.kt   # MethodChannel 桥（app.openlist.client/transfers）
└── MainActivity.kt      # configureFlutterEngine 里 attach 通道
```

| 方向 | 方法 | 说明 |
|---|---|---|
| Dart → 原生 | `startFront` | 拉起前台服务（需 App 在前台，否则 Android 12+ 会拒绝） |
| | `update` | 刷新标题/文本/进度；服务不在时返回 `false` |
| | `stop` | 退出前台并清掉常驻通知 |
| | `finished` | 推一条「传输完成/失败」通知（不依赖服务存活） |
| | `notificationsEnabled` / `requestNotificationPermission` | 通知权限探测与申请 |
| 原生 → Dart | `cancelAll` | 通知栏「全部取消」按钮，回抛给队列真正取消 |

设计取舍：

- **服务不传文件**。传输状态以 Dart 的 `TransferNotifier` 为唯一真值，
  原生只做「让进程活着 + 画通知」，通知偶尔丢一帧不影响数据。
- **`stopWithTask=false`**：用户划掉最近任务也继续传，这才是后台传输的意义。
- **`START_NOT_STICKY`**：被系统杀掉后不自动复活，避免留下「服务活着但没任务」的幽灵通知；
  重新入队时由 Dart 再拉起。
- **前台化时机在入队时**，不是真正进后台时 —— 后者在 Android 12+ 会直接抛
  `ForegroundServiceStartNotAllowedException`。
- 进度推送**节流 700ms**，并保留一次「补发」，保证最后一帧不被吞掉。
- `startForeground` 用 `_foregroundPending` 去重：连点两次入队不会重复拉起服务。

权限：`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_DATA_SYNC`、`POST_NOTIFICATIONS`、`WAKE_LOCK`。

## 七、构建

```bash
flutter pub get

# 调试运行
flutter run

# 打 Release APK（推荐：自动升版本 + 只编 arm64 + 归档到 dist/）
scripts/release_apk.sh
```

Android 调试文件页侧滑时，可用系统手势导航检查预测性返回（拉满时预览行程封顶约 56% 屏宽、
高刷跟手无抖动、松手确认干脆滑出且不锁死点击），也可从文件页左侧边缘拖动；
并分别核对松手确认、拖拽取消、返回键触发与系统减弱动态效果下的目录切换。

调试传输界面时，可核对下载只显示一条进度条，以及完成后「打开文件」和「分享文件」能调起系统面板。

### 发布规矩

- **只出 arm64-v8a 一个分片**，不打 `armeabi-v7a` / `x86_64`。
- **每次更新版本号 patch 位 +1**：1.0.6 → 1.0.7 → 1.0.8 ……，`+` 后面的
  build 号同步 +1（`1.0.6+7` → `1.0.7+8`），保证能覆盖安装。
- **打 tag 发版时不升版本**：包版本 = tag 版本（`v1.0.2` 的包就是 `1.0.2+42`），
  不再差一个 patch。发版前先确认 tag 名和 `pubspec.yaml` 的版本一致。
- 保留 `--split-per-abi`：它把 ABI 编码进 versionCode（arm64 = `2000 + build`），
  和已发出的包同一套编号；直出单 APK 会让 versionCode 掉回两位数，
  装过 2007 的设备会判成降级装不上。
- 脚本会同时改 `pubspec.yaml` 和 `lib/src/widgets/app_feedback.dart`
  （设置页显示的版本号），别只改一处。
- 手工构建等价命令：

```bash
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

### 环境要求

| 项 | 版本 |
|---|---|
| Flutter | 3.47.9（已验证编译通过） |
| Dart | 3.13.x（pubspec 要求 `>=3.10.0`） |
| Android | minSdk 24 / compileSdk 跟随 Flutter |

### 关于 `third_party/prism_ui`

上游 prism_ui 的 `main` 分支比 Flutter 3.47.9 更新，`lib/liquid_glass.dart`
调用 `SceneBuilder.pushClipRSuperellipse` 时漏了当前 SDK 要求必填的
`clipBehavior`。这里用本地副本补上该参数（`Clip.antiAlias`），
细节见 `third_party/prism_ui/README-PATCH.md`。
上游发布兼容版本后可以改回 git 依赖并删除该目录。

### 签名

`android/app/build.gradle` 的 release 默认用 debug 签名以便直接跑通。
正式发布前请替换为自己的 keystore。

---

### 角色与权限位

`model.Role` 从 0 开始：`GENERAL=0`、`GUEST=1`、`ADMIN=2`。
**管理员是 2，不是 0** —— 凭直觉写「0 = 管理员」会让权限判断整个反过来，
项目里用测试钉死了这三个值。

`permission` 是**禁止位**（某位为 1 表示该操作被禁止），不是允许位。

### 断点续传的实现细节

**上传（服务端会话）**

超过 8MB 走 `/api/fs/multipart/*`：`status?path=&size=` 找回会话 → 只补 `missingChunks`。
429（窗口满）/ 409（同片在途）退避重发。进度按分片索引记账，避免并发累加互相覆盖。

**下载（HTTP Range）**

```
<文件名>.part        已下载的数据
<文件名>.part.meta   {url, etag, total} —— 判断能不能接上
```

重试时三个条件全满足才续传，否则宁可重下：

1. `.part` 存在且非空
2. `.meta` 里的 `url` 与本次地址一致（直链带签名，签名变了就是另一次授权）
3. 本地长度 ≤ `total`

请求带 `Range: bytes=<offset>-` 与 `If-Range: <etag>`；
服务端返回 **200 而非 206** 说明它不认 Range，此时清空重下，否则 append 会拼出坏文件。
完成后校验 `content-length + offset == 本地大小`，不一致就报错而不是把坏文件改名成正式文件。

**失败时保留 `.part`** —— 这是续传能成立的前提。早先的实现失败即删，等于每次重试都从零开始。

## 八、已知边界

- 整目录打包下载会先递归列目录再逐个下载写 ZIP，超大目录耗时较长且中途失败需重来
- 只能管理自己创建的分享，不能作为游客打开别人的分享链接
- 搜索引擎依赖服务端 `/api/fs/search`，站点未建索引时搜索会报错并给出提示
- 视频/音频播放走 `video_player` + **fvp 内核**（FFmpeg）。常见容器与音频都能放；
  x265/HEVC 10bit、DTS 这类会先试硬解、失败自动落软解重试（软解更吃 CPU，
  低端机 4K 可能掉帧）；站点没配 ffmpeg 时服务端转码不可用，但客户端已不再受
  系统解码器限制
- fvp 走 FFI 直调原生库，首次出画比 ExoPlayer 略慢（多一次解封装初始化），换来的是格式覆盖
- 免流提示是启发式：只判定「302 落点是否移动云域名 + 当前是否移动蜂窝」，读不到真实计费，以运营商账单为准；
  点开胶囊可看到这次实际连接的直链地址，便于核对；若服务端改成代理转发（不再 302 到移动云域名），提示会自动显示「通用流量」
- Office / 压缩包 / 种子等仍没有内置预览，走「打开方式」交给外部应用
- 加密目录的密码只记在内存里，重启 App 需要重新输入（与网页端一致）
- 「最近访问」独立页签已下线，位置让给任务中心；它现在简化为文件页的「书签」（不再自动记录访问历史）
- 媒体库未接 EXIF、阅读器批注、文件夹浏览模式、扫描路径筛选；
  字幕只支持外挂 SRT / VTT / ASS（SSA 同语法），换行与基本样式会被压成纯文本，
  不做 ASS 的位置 / 字体 / 特效渲染（需要额外渲染库或服务端转码）
- 云端字幕是一次性读进内存的（上限 4MB），不支持超大体积的字幕包
- Emby / Subsonic 网关本身跑在服务端；本 App 只提供密钥签发与挂载地址，不消费这些协议
- WebAuthn 未接（需要 Android Credential Manager / FIDO2 原生集成）
- 管理后台未接元信息、消息、媒体库管理端
- 种子链路只有 API 层（parse/generate/rapid_upload），没有 UI
- 完整缺口清单见 [docs/gap-vs-upstream.md](docs/gap-vs-upstream.md)

## 九、许可

prism_ui 为 GPL-3.0，本项目的 `third_party/prism_ui` 保留其原始许可与 NOTICE。
