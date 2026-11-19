# 本 App 相对原版 OpenList 的功能缺口清单

基准：`github.com/OpenListTeam/OpenList`（`server/router.go` 全量路由 + 官方 Web 前端能力）
对比对象：本仓库 `lib/`

> **本版更新（P0–P4 已落地）**：加密目录、移动/复制、解压、**压缩包内浏览**、
> 服务端任务中心（9 类）、离线下载、readme/header、缩略图鉴权、**分享编辑（整页表单）**、
> **批量重命名**、管理端**重置签名令牌**、媒体库 + 播放进度、服务端转码播放、后台传输 已补齐。
> 下面带 ✅ 的条目为已实现，其余仍是缺口。

## 0. 已实现（基准线，不算缺口）

| 能力 | 调用 |
|---|---|
| 站点公开信息 | `GET /api/public/settings` |
| 连通性 | `GET /ping` |
| 登录 | `POST /api/auth/login/hash`（+ `login` 明文降级、402 两步验证码） |
| 当前用户 | `GET /api/me` |
| 退出 | `GET /api/auth/logout` |
| 列目录 / 详情 / 目录树 | `POST /api/fs/list`、`fs/get`、`fs/dirs` |
| 建目录 / 改名 / 移动复制 / 删除 | `fs/mkdir`、`fs/rename`、`fs/move|copy`、`fs/remove` |
| 流式上传 | `PUT /api/fs/put` |
| 搜索 | `POST /api/fs/search` |
| 下载 | `/d/{path}` 或 `raw_url` |
| 解压 | `POST /api/fs/archive/decompress` ✅ |
| 移动 / 复制（有 UI） | `fs/move`、`fs/copy` + `fs/dirs` ✅ |
| 目录横幅 / 说明 | `list` 响应的 `header`、`readme` ✅ |
| 加密目录密码 | `list`/`get`/`search` 的 `password` ✅ |
| 服务端任务中心 | `/api/task/{kind}/{undone,done,cancel,delete,retry,clear_done}`（kind 含 upload/copy/move/offline_download/offline_download_transfer/decompress/decompress_upload/seed_generate/seed_save） ✅ |
| 离线下载 | `/api/public/offline_download_tools?path=`、`fs/add_offline_download` ✅ |
| 压缩包内浏览 | `POST /api/fs/archive/meta`、`/api/fs/archive/list` ✅ |
| 批量重命名 | `POST /api/fs/batch_rename` ✅ |
| 分享管理（含编辑） | `/api/share/{list,create,update,delete,enable,disable}` ✅ |
| 账户自助 | `/api/me`、`/api/me/update`、`/api/me/appkey/*`、`/api/me/sshkey/*`、`/api/auth/2fa/*` ✅ |
| 媒体库 + 播放进度 | `/api/fs/media/{list,item,album,albums,artists,stream_url,progress,favorite,favorites,resume,userdata}`、`/api/public/media_status` ✅ |
| 服务端转码 | `POST /api/fs/transcode/play` + `/tc/...`；管理端 `/api/admin/transcode/{workers,jobs,cancel}` ✅ |
| 管理后台核心 | `admin/{index,scan,storage,user,driver(list/info),setting(list/save/reset_token),transcode}` ✅ |

**覆盖率（脚本按上游 `server/router.go` 比对）**
- **路由级**：**97 / 187 ≈ 51.9%**（客户端可调用端点，不含 task 分类子路由与协议端点）；把 task 9 类批量/核心操作合并计（88 / 105），综合 **185 / 292 ≈ 63.4%**。
- **功能级**：**47 项能力 → 39 完成 / 8 未做，≈ 83.0%**。
- **高价值功能**：**39 项核心/高频能力 → 39 / 39 = 100%**。
- 未做的多为低频/管理端：WebAuthn 通行密钥、`fs/link` 直链分享、`fs/form`/直传存储、递归移动/删空目录、媒体 EXIF/文件夹模式/阅读器批注、`admin/meta`、`admin/message`、`admin/media/*` 管理端、`fs/seed|torrent` 全链路。

---

## 1. 认证 / 账户（✅ 已补 LDAP + SSO + 个人资料，WebAuthn 未做）

| 缺失 | 上游路由 | 说明 |
|---|---|---|
| LDAP 登录 | ✅ `POST /api/auth/login/ldap` | 明文密码交服务端 bind，界面提示须用 HTTPS |
| SSO 登录 | ✅ `GET /api/auth/sso?redirect=` + `openlist://` 深链回跳 | 外部浏览器 + app_links，token 从 query/fragment 两种位置取 |
| WebAuthn / 通行密钥 | `GET /api/authn/webauthn_begin_login`、`POST .../webauthn_finish_login` | 指纹/面容登录缺失 |
| 两步验证自助绑定 | ✅ `POST /api/auth/2fa/generate`、`2fa/verify` | 设置 → 个人资料 → 开启：出二维码 + 密钥，输 6 位码确认 |
| 修改个人资料 | ✅ `POST /api/me/update` | 改用户名 / 密码（两次确认），改完同步本地账号与登录摘要 |
| 媒体应用密钥 | ✅ `/api/me/appkey/{list,create,delete}` | 设置 → 外部连接 → 媒体应用密钥 |
| SSH 公钥 | ✅ `/api/me/sshkey/{list,add,delete}` | 个人资料里自助添加/删除；管理员可在用户编辑页查看与删除 |
| 多账户切换 | ✅ — | 设置 → 账户 → 切换站点；面板底部「添加站点」复用登录页（`LoginPage(addingSite: true)`），登录成功即写入列表并切过去 |
| 游客模式 | — | 未处理 `role: guest`，无只读降级 |
| Token 自动续期/失效提示 | ✅ 401 时用本地账号的加盐摘要重新登录并重试；失败回登录页 | 不保存明文；LDAP 明文仅内存保留，SSO 无凭据 |

## 2. 文件系统（原版 40+ 路由，缺失 33 项）

### 2.1 UI 完全没接入的（API 层写了但页面无入口）
| 缺失 | 上游路由 | 现状 |
|---|---|---|
| 移动 / 复制 | `fs/move`、`fs/copy` | ✅ 文件长按菜单 + 目录树选择器 |
| 解压 | `fs/archive/decompress` | ✅ 压缩包菜单，支持密码 |
| 归档内浏览 | `fs/archive/meta`、`fs/archive/list` | ✅ 压缩包菜单「浏览内容」：目录可翻，单文件经 `/ad` 签名链交浏览器下载 |
| 文本预览 | — | `readText()` 已实现，详情页仍走「外部应用打开」 |

### 2.2 连 API 层都没有的（部分已补）

| 分组 | 状态 |
|---|---|
| 种子上传链路 | 未做（Phase 0 已移除空封装的 torrent/seed API，按低价值暂不接） |
| 重命名增强 | `fs/batch_rename` ✅（多选批量：查找替换/前后缀/序号）；`fs/regex_rename` 未接 |
| 移动增强 | `fs/recursive_move`、`fs/remove_empty_directory` |
| 分片上传 | ✅ 已接入 `fs/multipart/{init,chunk,complete,status,abort}`，>8MB 自动走分片 |
| 直传存储 | `fs/get_direct_upload_info`（客户端直传 S3/OneDrive，绕过服务器） |
| 表单上传 | `PUT /api/fs/form` |
| 离线下载 | `fs/add_offline_download`（Aria2/qBittorrent/Transmission/PikPak/115/迅雷…） |
| 种子其余路由 | `torrent/upload_parse`、`seed/{parse,upload_parse,generate,convert,diagnose,update,quick_save,update_channels}` 仍未接（UI 未做，仅 API 层有 parse/generate/rapid_upload） |
| 直链分享 | `fs/link` |
| 其他元信息 | `fs/other`（驱动能力位） |

### 2.3 浏览体验缺口
- ✅ 目录 `readme` 已作为列表顶部条带渲染
- ✅ `header`（目录横幅）已渲染
- ✅ 加密目录：新增 `unlock()` + 锁形空态，密码只存内存（与网页端一致）
- ✅ 缩略图：`thumbnailUrlOf` / `thumbnailHeadersOf` 统一拼站点根 + 裸 token，
  第三方签名直链保持匿名（避免 `400 InvalidAuthType`）
- 分页浏览：✅ 首屏只拉第 1 页（每页 200）立即出内容，滚动到底再按需补下一页（`loadMore`）。
  OpenList 的 `/api/fs/list` 是「先整目录枚举再切片」，一次请求≈枚举一遍目录，所以不再为了本地全量排序把几千项拆成 N 次请求顺序打完；排序对已加载内容本地做，默认「名称升序」下跨页顺序与后端一致。

## 3. 分享（✅ 已补齐管理侧）

`/api/share/{list,get,create,update,delete,enable,disable}` 全部接入，
新增「我的分享」页：列表、新建 / 编辑分享（整页表单：提取码 / 有效期 /
次数上限 / 备注）、启停、删除、复制链接、浏览器打开。

实现要点：
- 创建与更新共用 `UpdateSharingReq`，`files` 是**虚拟路径数组**；
  `pwd` 是提取码，`max_accessed=0` 表示不限次数，`expires=null` 表示永久。
- 启停两个路由的语义在服务端是反的（`SetEnableSharing(false)` 挂在 `/disable` 上），
  客户端按直觉命名、内部翻转。
- 分享链接形如 `{站点}/s/{id}`，带密码时附 `?pwd=` —— 由客户端拼，服务端不返回。

匿名消费：✅「打开分享」粘贴 `{站点}/s/{id}?pwd=` 链接后，以游客身份走 `/api/fs/list` 的 `/@s/<sid>` 前缀只读浏览目录，文件经 `/sd/<sid>/<path>?pwd=` 交浏览器下载；不内置游客预览。

## 4. 任务中心（✅ 已补齐）

✅ 已接入，做成独立「任务」页签，1.5s 轮询（有活跃任务时），全部结束自动降频，切后台停止。

批量操作走服务端批量端点、按分类分组提交：取消全部 → `cancel_some`、重试失败 → `retry_some`、
清理成功 → `clear_succeeded`、删除已完成记录 → `delete_some`、清理全部完成 → `clear_done`。

**实现时对照上游源码纠正的三个坑**（凭印象写会直接跑不通）：

1. **没有 `/api/task/list`**。服务端按任务来源拆成多个管理器，
   路由是 `/api/task/{kind}/…` 多套并列（upload/copy/move/offline_download/
   offline_download_transfer/decompress/decompress_upload/seed_generate/seed_save），
   客户端必须自己多路并发再合并。取消/删除/重试都要带上分类，
   否则会打到不存在或错误的路由。有活跃任务时快节拍只拉 `undone`，
   每约 7.5s 做一次全量（补 `done`），兼顾实时性与请求量。
2. **`tache.State` 从 0 开始**（`StatePending = iota`）。
   把 0 当「未知」会让整张表偏移一位：取消中显示成等待中、成功显示成进行中。
   现已按真实枚举 0~9 一一对齐，并补上 `failing/waitingRetry/beforeRetry`。
3. **`/api/public/offline_download_tools` 返回字符串数组**（`["aria2",…]`），
   不是 `{name,label}` 对象；且要吃 `?path=` —— 目标存储的原生工具
   （115 / PikPak / 迅雷）只有 path 命中对应存储时才会被列出。
   同理 `add_offline_download` 返回 `{"tasks":[…]}`，不是数组。
App 自带一套**客户端侧**传输队列，但服务端任务（尤其「As-Task」上传、离线下载、复制移动）在后台跑、
App 关掉就看不到、也无从取消 —— 这是最影响体验的缺口之一。

## 5. 管理后台（✅ 核心已补齐）

新增「管理后台」页（设置页入口，仅 `role == 2` 的管理员可见），四块内容：

| 分组 | 已接 | 说明 |
|---|---|---|
| 索引 | `build` / `update` / `stop` / `clear` / `progress` | 2s 轮询进度；搜索报错时用户可自助重建 |
| 扫描 | `scan/start` / `scan/stop` / `scan/progress` | 全站重扫 |
| 存储 | `storage/list` / `get` / `create` / `update` / `delete` / `enable` / `disable` / `load_all` | 挂载点健康状态、启停、新增/编辑/删除；驱动字段由 `driver/list` 动态生成 |
| 用户 | `user/list` / `get` / `create` / `update` / `delete` / `cancel_2fa` / `del_cache` / `sshkey/list` / `sshkey/delete` | 全量用户管理：新建、编辑（用户名/密码/基础目录/16 个权限位/停用/LDAP）、删除、取消 2FA、清缓存、查看与删除公钥 |
| 设置 | `setting/list` / `save` / `reset_token` | 布尔项可直接开关，私有项打码；「重置签名令牌」为危险操作（二次确认，旧直链失效、登录不受影响） |
| 转码 | `transcode/workers` / `jobs` / `cancel` | worker 负载、任务列表、取消；3s 轮询 |

**角色枚举的坑**：`model.Role` 是 `GENERAL = iota` 开始的，
所以 **ADMIN 是 2 不是 0**。按直觉写「0 = 管理员」会让权限判断整个反过来。
已用测试钉死 0/1/2 三个值。

仍未做：元信息 `/admin/meta/*`、消息 `/admin/message/*`、媒体库管理端（`admin/media/*`，50+ 路由）。

用户管理已按网页版 `manage/users` 对齐，两个坑写在代码注释与测试里：

- **权限位是「允许位」**：`model.User.Permission` 注释写明某位为 1 表示允许
  （查看隐藏文件 / 免密访问 / 离线下载 / 写入 / 重命名 / 移动 / 复制 / 删除 /
  WebDAV 读 / WebDAV 管理 / FTP 读 / FTP 管理 / 读压缩包 / 解压 / 分享 /
  自定义分享 ID）。早先按「禁止位」理解，语义整个反了。
- **更新是整行覆盖**（`db.Save`），且**角色创建后不可改**：更新时必须带齐
  `role`、`base_path`、`permission`、`disabled`、`allow_ldap`、`sso_id`，
  少传一个就会被清零；删除 / 取消 2FA / 清缓存 / 删公钥的参数只从 **query** 读。

存储管理已补齐：`storage/get|create|update|delete` + `driver/list|info`。
编辑时按驱动描述动态生成字段，`addition` 以 JSON 对象编辑并完整回传；
`enable|disable|delete` 的 `id` 走 query（不是 JSON body）。

## 6. 媒体库（✅ 浏览与播放进度已补齐）

新增「媒体」页签 + 详情页：

| 能力 | 接口 |
|---|---|
| 状态探测 | `GET /api/public/media_status`（未开启时整页提示） |
| 列表 | `GET /api/fs/media/list`（**GET + query**，不是 POST） |
| 详情 | `GET /api/fs/media/item/{id}` |
| 播放地址 | `GET /api/fs/media/stream_url?path=` |
| **服务端转码** | ✅ `POST /api/fs/transcode/play` → `/tc/{job}/{token}/master.m3u8` |
| 播放进度 | `GET|POST /api/fs/media/progress`（单位秒，服务端内部转 ticks） |
| 继续观看 | `GET /api/fs/media/resume` |
| 收藏 | `POST /api/fs/media/favorite`、`GET /api/fs/media/favorites` |

实现要点：
- 播放中每 10s 存一次进度，退出时再存一次；看完（≥95%）标记 `played`，
  自动从「继续观看」里移出。
- 续播：打开时按上次位置 `seekTo`。**本地也按「路径#集号」记一份进度**
  （`PreferencesStore.readResumePosition` / `writeResumePosition`），所以从「文件」页
  直接打开、没有媒体库 `itemId` 的片子同样能续播；媒体库条目再叠加服务端进度，取较大者。
  看到 ≥95% 视为看完并清除，不会续到片尾。
- 字幕记忆：选过某条字幕后按影片路径记住来源（云盘路径 / 本地文件），
  下次进入自动重载（`readSubtitlePick` / `writeSubtitlePick`），不用再选一次。
- 选集：`episodes` 字段是 **JSON 字符串**（不是数组），必须二次解析，
  否则永远拿到空列表 —— 已用测试覆盖。
- 直链是签名地址不带鉴权头；只有走代理时才附 `Authorization`。

### 转码（已接）

播放前先问一次 `POST /api/fs/transcode/play`，由服务端 `transcode.Decide`
（按文件名/大小）决定直出还是转码：

- `transcode: true` → 播 `master_url`（HLS，ExoPlayer 原生支持，token 在路径里不用额外头）
- `transcode: false` → 走直链；`reason` 区分 `disabled`（站点没开）与 `no_need`（本来就兼容）

失败时按 `reason` 给出不同提示，不再是笼统的「格式不支持」。
播放器右上角会标「转码 720p」，便于判断画质问题的来源。
管理后台新增「转码」分页：worker 节点负载 + 在跑任务 + 取消。

**注意**：客户端播放内核已换成 **fvp**（`video_player` 的 FFmpeg/libmdk 实现，
见 `lib/src/utils/player_kernel.dart`），不再走系统 ExoPlayer：

| 场景 | 换内核前 | 换内核后 |
|---|---|---|
| MKV + DTS / EAC3 / TrueHD | 有画面没声音，或直接黑屏 | FFmpeg 软解出声 |
| RMVB / WMV / TS / FLV | 多数机型不支持 | 能放 |
| APE / FLAC / TAK / WMA 音频 | 打不开 | 能放 |
| HLS（服务端转码） | ExoPlayer 原生支持 | fvp 走 FFmpeg 的 HLS 解封装，同样支持，token 在路径里不用额外头 |
| OpenList 自身路由（`/p/`、`/d/`） | ExoPlayer 带 `Authorization` 头 | **token 塞进 URL 的 `?token=`**，不依赖播放器转发自定义头 —— ffmpeg 的 http 数据源对自定义头透传并不可靠，这是「能播但 401」的根因 |
| S3/R2/OneDrive 签名直链 | ExoPlayer 带 `Authorization` | 保留签名原样、匿名请求，**不会**给第三方签名链贴裸 token（否则 `400 InvalidAuthType`） |

解码与取流是两级兜底：

1. **换解码**：`AMediaCodec` 起不来（x265/HEVC 10bit、部分 DTS 片源常见「创建成功
   但首帧报错」）→ `PlayerKernel.preferSoftwareDecode()` 切纯 FFmpeg 同地址再试。
2. **换链路**：软解也不行，多半不是解码而是取流（代理鉴权 / Range / 签名）→ 改用
   通用直链 `/p/?token=` 再试一次，它和媒体库 `stream_url` 是两条独立链路。

仍失败才报错，错误文案区分「系统内核不支持」与「FFmpeg 内核也没起播」，
并把原始异常（codec 名 / HTTP 状态）折行显示在错误卡片、同时写进日志。

服务端没配 ffmpeg / 没开转码时，界面仍会说明「站点未开启转码」，
但现在这只影响服务端要不要转，不再决定客户端能不能解。

### 免流提示（已接，仅提示）

中国移动云盘的 OpenList 是 **302 直连**：`/p/?token=` 会跳转到移动云 EOS 的预签名直链，
形如 `https://...cmecloud.cn/....?X-Amz-Signature=...`。手机直连这个域名走移动免流定向流量
（网页版实测免流，App 走同一条直链同理）。

判定三要素：`移动蜂窝` × `中国移动` × `302 落点 ∈ 免流域名`：

- 免流域名：`*.cmecloud.cn`（移动云 EOS）、`*.139.com`（移动云盘 web/CDN），按根域后缀匹配，防仿冒。
- 网络/运营商：原生 `NetworkChannel`（`app.openlist.client/network`）读 `ConnectivityManager` +
  `TelephonyManager.networkOperatorName`，**不新增危险权限**。
- 播放页：开播后后台探一次 `/p/?token=` 的 302（`followRedirects:false` 只读 `Location`，不下载正文），
  落点命中且移动蜂窝 → 绿色「移动免流」，否则灰色「通用流量」，WiFi/未知不显示。
- 传输页：下载走 Dio `download`，`response.realUri` 已是跟随 302 后的落点，完成时同理挂胶囊。
- 胶囊可点：弹出 prism_ui 说明框，列出「当前网络 / 实际连接的直链落点（完整地址，可选中复制）/ 为什么判成这个状态」，
  方便核对到底连的是哪个域名。

**局限**：读不到运营商账单，只能证明「落点在移动云域名 + 移动蜂窝」，最终以账单为准；
探针不用 HEAD（预签名按 GET 方法签，HEAD 会 403），也不会给预签名链加任何头/参数。

### 云端字幕（已接）

播放器字幕面板不再只有「选本地文件」。云端走的是普通文件接口，没有专用 API：

| 用途 | 接口 |
|---|---|
| 同名字幕 / 目录浏览 | `POST /api/fs/list`（复用 `list`，只挑 `srt`/`vtt`/`ass`/`ssa`） |
| 读取内容 | `fs/get` 取 `raw_url` → 带鉴权下载（`readBytes`，上限 4MB） |

匹配顺序：同名字幕 → 同前缀（`E01.chs.srt`）→ 带中文标记 → 目录第一条。
解析支持 SRT / VTT / ASS，编码识别 UTF-8 / UTF-16 / GBK。

**字幕对齐（两级校准）**：沿用业界播放器（mpv）的通用做法，不自己发明：

| 问题 | 现象 | 解法 |
|---|---|---|
| 固定偏移 | 从头到晚都差同样几秒 | `SubtitleTrack.textAt` 的 `offset`（字幕延迟/提前 ±0.5s） |
| 帧率错位 | 越往后差得越多 | `scale`（时间轴缩放），等价 mpv `--sub-speed` |

mpv 手册对 `--sub-speed` 的定义：「Multiply the subtitle event timestamps with the given value.
Can be used to fix the playback speed for frame-based subtitle formats.」示例 `--sub-speed=25/23.976`
即「按 23.976 排的帧字幕放到 25fps 视频」。播放器面板给出 23.976↔25、24↔25、23.976↔24 等档位。
（参考：https://mpv.io/manual/master/ 的 `--sub-speed` / `--sub-delay`。）

### 专辑聚合（已接）

音乐页新增「专辑 / 全部曲目」切换，专辑页按 `track_number` 排序展示曲目。

| 接口 | 说明 |
|---|---|
| `GET /api/fs/media/albums` | 专辑聚合（`album_name`/`album_artist`/`cover`/`track_count`） |
| `GET /api/fs/media/artists` | 艺术家聚合（`album_count`/`track_count`） |
| `GET /api/fs/media/album` | 某张专辑的曲目，返回**数组**（非分页对象）；`album_name` 与 `album_artist` 不能同时为空 |

仍未做：EXIF、阅读器批注、文件夹浏览模式（`media/folders`）、
扫描路径筛选（`media/scan_paths`）、转码远程 worker 注册协议。

### Emby / Subsonic 网关：客户端侧的真实落点

`/@emby/*`、`/@rest/*` 是**服务端**对外提供的协议，供 Infuse、Symfonium、
Sonos 这类客户端消费。OpenList 客户端本身不消费它们（它已经有原生 API）。

客户端能做的是「签发与撤销凭据」—— 新增「外部连接」页：

| 能力 | 接口 |
|---|---|
| 媒体应用密钥列表 | `GET /api/me/appkey/list` |
| 签发密钥 | `POST /api/me/appkey/create`（明文只返回一次） |
| 删除密钥 | `POST /api/me/appkey/delete` |
| 挂载地址 | 客户端本地拼：`{站点}/dav`、`{站点}/s3`、`{站点}`（Emby） |

明文密钥只在创建那一刻可见，界面强制提示「关闭后无法再次查看」。

## 7. 其他协议入口（缺失）

`/dav/*`（WebDAV）、`/s3/*`（S3 网关）、`/i/:link_name`（iOS 安装链路）、`/manifest.json`、`/robots.txt`、`/favicon.ico`。
App 侧多为不适用，但 `/dav` 可作为「挂载到系统文件管理器」的卖点，`/i/` 可做包内升级提示。

## 8. 客户端体验缺口（非 API）

| 项 | 现状 |
|---|---|
| 整目录下载/打包 | ✅ 客户端递归下载 + 本地流式写 ZIP（上游无目录直出 zip 的接口） |
| 断点续传 | ✅ 上传侧：服务端会话 + `(path,size)` 找回，只补缺片；下载侧仍从头重试 |
| 后台/通知栏传输 | ✅ 已做：`TransferService`（dataSync 前台服务）+ 通知栏进度 + 完成提醒 + 「全部取消」 |
| 多站点切换 UI | ✅ 设置页「切换站点」，切换即整站重算 |
| 书签 | ✅ 文件页右上角「书签」面板＋根目录顶部书签胶囊，点一下直达；按站点分桶存本地，长按文件夹也可加入/移出书签（不自动记录访问历史） |
| 上传进度总览/限速 | ✅ 设置 → 传输可调「同时下载(1–4) / 同时上传(1–3) / 上下行限速 / 仅 WiFi」；下载目录可改为系统 `Download` 或任意目录（按系统版本申请存储权限） |
| 文本/代码预览、PDF | ✅ 文本/代码就地等宽预览（前 256KB），PDF 用 `pdfx` 翻页；视频/音频改为复用媒体库播放器；其余格式走「下载到缓存 → FileProvider `content://` → `ACTION_VIEW`」 |
| 图片原图查看 | ✅ 详情页图片预览直接取**原图**（`playbackUrl`，不再用低清 `thumb`），可双指放大；视频封面走系统 `MediaMetadataRetriever` 在代表性时间点抽帧并缓存（非「渲染首帧」） |
| 深链接 / 分享接收 | 无 `intent-filter`，无法从外部「打开方式」进 App |
| 缓存清理 | ✅ 设置 → 诊断 → 存储与缓存：分别统计图片缓存 / 视频封面 /「打开方式」临时文件并一键清理；只删可重建的派生物，不动 `.part`、已下载与离线固定内容 |
| 自动更新 | `package_info_plus`、`device_info_plus` 已引入但未用于版本检查 |

---

## 9. 建议补齐顺序

1. ~~**P0（补齐「能用」）**：加密目录密码输入、移动/复制入口、服务端任务中心、readme/header 渲染、缩略图鉴权~~ ✅ 已完成
2. ~~**P1（补齐「好用」）**：分片上传与断点续传、整目录打包下载、分享创建/管理、多账户切换、后台传输~~ ✅ 全部完成
3. ~~**P2（补齐「完整」）**：管理后台、媒体库+播放进度、SSO/WebAuthn/LDAP、种子链路~~ 部分完成
   （LDAP / SSO / 管理后台 / 媒体库+播放进度 / 种子解析与生成 ✅；WebAuthn 未做，见下方说明）
4. **P3（对齐生态）**：~~WebDAV 挂载引导~~ ✅、~~Emby/Subsonic 凭据~~ ✅、自动更新（未做）
