# 传输链路调优决策（基于 OpenList 服务端源码）

判定基准：把「字节等价可验证 / 中断可恢复 / 进度=对端确认字节 / 控制面与数据面隔离 / 资源上界 / 凭据最小作用域」六条公理逐项落到代码。凡涉及协议行为的改动，先在上游 `OpenListTeam/OpenList` main 分支定位 handler、middleware 或常量，确认契约后再写客户端；证据全部来自 `raw.githubusercontent.com/OpenListTeam/OpenList/main`。

## 一、服务端契约（判定依据）

| 能力 | 源码位置 | 确定支持的契约 |
| --- | --- | --- |
| 分片路由 | `server/router.go:315-319` | `/api/fs/multipart/{init,chunk,complete,status,abort}` 全在 |
| 分片尺寸 | `server/handles/multipart.go:22-39` | `multipartMinChunkSize = 1MB`；`X-Chunk-Size` 可请求 1MB～`multipart_chunk_size`(默认 10MB) |
| init 指纹 | `server/handles/multipart.go:104-131` | 读 `X-File-Md5` / `X-File-Sha1` / `X-File-Sha256`、`Last-Modified`；响应顶层带 `resumed` |
| 会话身份 | `internal/multipart/session.go:196-212, 301-366` | `hashesQualifyResume` 要求至少一种共享 hash 且值相等；(user,path,size) 相同而内容不同的会话会被 `superseded` |
| 窗口与末片 | `internal/multipart/window.go:117-121`；`window.go:70-80` | `ChunkLen` 末片按 `totalSize - idx*chunkSize`；`Received` 是闭区间 `[start,end]`；`WindowSlots = 8` |
| 状态机 | `internal/multipart/session.go:29-33, 537-576` | `receiving / completed / failed_retriable / failed_permanent / aborted`；`Complete` 等 pipeline 落盘，只有 `completed` 才能算成功；成功后会话被删除 |
| 业务错误码 | `server/common/common.go:79-93`；`server/handles/multipart.go:219-232` | `ErrorWithDataResp` 用 HTTP 200 + JSON `code`；429 窗口满、409 同片在途，错误体 `data` 带会话快照；全仓未设置 `Retry-After` |
| 小文件上传 | `server/handles/fsup.go:28-37, 47-165` | `X-File-Md5/Sha1/Sha256`、`Last-Modified`(毫秒)、`As-Task` 都读；hash 写进 `Object.HashInfo` |
| 文件元数据 | `server/handles/fsread.go:35-46, 256-263, 362-381` | `/api/fs/get` 回传 `size`、`hash_info`、`hashinfo`、`sign`、`modified` |
| 签名下载 | `server/middlewares/down.go:24-45`；`internal/sign/sign.go:15-22`；`internal/bootstrap/data/setting.go:171-172` | `/d/`、`/p/` 只认 query 里的 `sign`；`sign_all` 默认 `true`；`link_expiration` 默认 0 → sign 稳定 |
| 代理 Range | `server/common/proxy.go:20-88`；`server/handles/down.go:78-112` | `net.ServeHTTP` 语义支持 `Range`/`If-Range` → 206 + `Content-Range`；`Etag` 由 `GetEtag` 生成 |
| 凭据作用域 | `server/middlewares/auth.go:17-76` | `Auth` 只读 `Authorization` 头；`/api` 之外的路由与 query `token` 都不作为凭据 |
| 能力探测 | `server/router.go:110-111`；`internal/bootstrap/data/setting.go:375-376` | `/api/public/settings` 可读 `multipart_enabled`、`multipart_chunk_size` |
| 分页 | `internal/model/req.go:13-19`；`server/handles/fsread.go:215-227` | `per_page < 1` 会被规范化成 `MaxInt`（一次返回全量），需显式给 `per_page` |
| 目录打包 | `server/handles/archive.go:306-411` | `/ad/ /ap/ /ae/` 只做「压缩包内条目提取」，没有任意目录打 zip 的接口 |

## 二、决策总表

| 编号 | 原问题 | 决策 | 服务端依据 |
| --- | --- | --- | --- |
| P0-1 | 分片网络异常被记成 `errorCode=0` 成功 | 采纳 | `common.go:79-93` 的 code 在 body；客户端补 `statusCode=-1` 哨兵 + `ok` 加 `error.isEmpty` |
| P0-2 | `state=receiving` 且 error 空被当合并成功 | 采纳 | `session.go:537-576` 只有 `completed` 是终态 |
| P0-3 | 4xx 错误体被 `dio.download` append 进断点文件 | 采纳 | 传输层契约无特殊依赖，改 `ResponseType.stream`，仅 2xx 写盘 |
| P0-4 | 206 起点、ETag、总长与 hash 全不校验 | 采纳 | `proxy.go:20-88` 提供 `Content-Range`/`Etag`；`fsread.go:362-381` 提供 `size`/`hash_info` |
| P0-5 | OpenList JWT 发给第三方直链 | 采纳 | `auth.go:19` 只读头；`down.go:34-42` 只认 `sign` |
| P0-6 | 站点路由只比 host、首段硬编码 | 采纳 | `router.go:27` `e.Group(conf.URL.Path)` 支持子路径部署 |
| P0-7 | 裸 `Dio` 无超时、不复用 adapter | 采纳 | 与服务端无关，属资源上界 |
| P1-8/9/10/11 | 前台服务竞态、`startFront` 无条件成功、引擎重建不重绑、Manifest 声明 `WAKE_LOCK` 却无持锁 | 采纳 | 平台层，服务端无关 |
| P1-13 | 续传身份绑死会变的签名直链 | 采纳并强化 | `sign.go:15-22` sign 稳定，但 `link_expiration` 可配置；改用 `path + size + hash` 作 `contentId` |
| P1-14 | 只按 (path,size) 找会话续传，绕过内容指纹 | 采纳 | `session.go:196-212, 301-366` 服务端已有 `hashesQualifyResume`；客户端改为始终带 sha256 调 init |
| P1-15 | 末片记满 chunkSize、发送进度写进 confirmed | 采纳 | `window.go:117-121` 末片按实际余量 |
| P1-16 | 「已取消」被覆盖成 failed | 采纳 | 平台层 |
| P1-17 | `remove()` 遗留 `.part` | 采纳 | 平台层 |
| P1-18 | 401 续期时流式 body 只能消费一次 | 采纳 | `auth.go:17-76` 换 token 后重放合法；`bodyFactory` 重建流 |
| P2-19 | 每帧复制整张任务表 | 采纳 | 平台层，100ms 合并刷新 |
| P2-21 | `received` 闭区间被展开成 `Set<int>` | 采纳 | `session.go:103-116` 本来就是 `[][2]int` 闭区间，改二分查找 |
| P2-25 | 路径未逐段编码 | 采纳 | `down.go:49-51` 的 `parsePath` 与 `fsup.go` 的 `PathUnescape` 都按段解码 |
| P2-27 | 同名下载覆盖、注释误称公共 Download 目录 | 采纳 | 平台层 |
| P2-22 | 线性退避、读 `Retry-After` | 改造：保留退避，舍弃读头，改 jitter | `common.go` 全仓未设置 `Retry-After`；429/409 语义见 `multipart.go:136-137, 219-232` |
| P2-20 | 目录下载双份落盘、失败从第 0 个重来 | 改造：保留客户端 `ZipFileEncoder`，改 STORE 直写 + 按索引固定临时名复用 + 每页 200 | `archive.go:306-411` 只做包内提取；`req.go:13-19` 分页 |
| P2-24 | 完成通知只有 256 个 id 槽 | 改造：改递增 id 并直接发完成通知，去掉「service 空时退化成 `ACTION_UPDATE`」 | 平台层 |
| #12 | 队列持久化 | 采纳 | 用户要求「停止 app 后记录不丢」；`shared_preferences` 存任务快照 + `.part` 映射，恢复时 running→paused，上传校验 `localPath` 仍存在，真值仍交给服务端会话与 `.part` 长度/哈希 |
| #23 | 暂停 / 优先级 / WiFi-only | 改造：只做暂停 / 继续 | 用户要求上传与下载都有暂停键；`paused` 独立状态、取消 token 保断点、恢复重新入队；优先级与 WiFi-only 仍不做 |
| #26 | `usesCleartextTraffic` 与全局关闭证书校验 | 舍弃 | 属部署选择，改动会波及全站 |
| As-Task | 大文件改走后台任务 | 舍弃 | `fsup.go:60, 143-147` 支持，但返回的是 task 对象，客户端缺可校验的落盘终态；仅保留 `multipart_enabled=false` 时小文件兜底 |
| 直传 | `direct_upload_tools` / `/api/fs/get_direct_upload_info` | 舍弃 | `fsread.go:115`、`router.go:345` 支持，但属于另一条直传链路，改动面与本轮正交 |
| `playbackUrl ?token=` | query 注入凭据 | 舍弃该写法 | `auth.go:19`、`down.go:34-42` 都不读；改用 `/api/fs/get` 的 `sign` 拼到 `/d/` `/p/` |

## 三、落盘实现

客户端 API 层 `lib/src/api/alist_client.dart`：

- `DownloadSession` 带 `size` / `hashes` / `sign`，新增 `contentId`（远端路径 + size + hash）与 `verifiableHash`（sha256→sha1→md5）；`isOpenListRoute` 比 scheme/host/port 并剥掉部署前缀；`authorization` 只对 `/api/` 返回裸 token。
- `newTransferDio()` 统一 connect 15s / receive 10min / send 5min、复用 `httpClientAdapter`。
- `_request` 补 `bodyFactory`（401 续期重建流）与 `receiveTimeout`，`DioException` 带 `statusCode=-1`，错误体 `data` 传出会话快照。
- `multipartCapabilities()` 读 PUBLIC 设置；`multipartInit` 带 hash 头、`Last-Modified`、`X-Chunk-Size` 并返回 `resumed`；`multipartChunk` 用 `bodyFactory`；`multipartComplete` 给 30min 超时；`upload` 带 hash 头。
- `downloadSession` 用 `size`/`hash_info`/`sign`，`/d/` 回退拼 `?sign=`；`downloadToFile` 校验长度与 hash；`playbackUrl` 直返 URL；`readBytes` 用 `newTransferDio`。
- `MultipartSession` 改存闭区间 + `chunkLen()` + `hasChunk()`；`MultipartChunkResult.ok` 加 `error.isEmpty`，`isRetriable` 纳入 -1/408/409/429/5xx。

传输队列 `lib/src/providers/transfer_providers.dart`：

- 进度 100ms 合并刷新；`remove()` 清理 `.part` 与目录临时文件；`_stopForeground` 竞态判据、`_failTask` 取消/移除保护。
- 上传先算 sha256 + `Last-Modified`；分片按 `multipartCapabilities` 取 4MB（受服务端 ceiling 约束），init 带指纹让服务端判定身份，`failed_retriable` 从第 0 片重启，`Complete` 只有 `completed` 才算成功，jitter 退避。
- 下载用 `ResponseType.stream` 手写落盘，错误体绝不进 `.part`；续传要求 206 + `Content-Range` 起点匹配 + ETag 未变；落盘校验 size 与 hash；`contentId` 与易变直链解耦。
- 目录下载 `ZipFileEncoder.STORE` 直写、`await encoder.close()`、按索引复用临时文件、`_collectFiles` 每页 200、`_uniqueTarget` 避免撞名覆盖。
- 队列持久化：`TransferTask.toJson/fromJson` + `_queueKey = 'openlist.transfer_queue.v1'`（250ms 合并写；状态变更、`_flushProgress` 每 5 秒节流、主生命周期 `flushQueue()` 三种触发），`flushQueue()` 先 `await _restored` 再判 `ref.mounted`，防止后台钩子比冷启动恢复更早把空队列盖上去；恢复时把 `queued/running` 统一落为 `paused`，`_artifacts` 让重启后 `remove()` 仍能清掉残留 `.part`；`build()` 返回空表后异步合并，`_drain` 与入队都先 `await queueRestored`，避免恢复前抢跑。硬杀进程时最多退回 5 秒进度，由服务端会话 / `.part` 长度重新校准。
- 暂停 / 继续：`TransferStatus.paused` 独立状态；`pause(id)` 先改状态再取消 `CancelToken`，`_failTask` 与 `_execute` 的异常分支对取消早退，`resume(id)` 重新排队；`pauseAllActive()` / `resumeAllPaused()` 供头部批量入口。
- 4MB 跳变：`_fileRange` 每读 256KB 上报一次 `inFlight`（只进 UI 不进 `done`），`displayDone` / `displayProgress` / `displayPercent` 把「服务端已确认 + 已交给 socket」合并成连续进度；分片回执时 `confirmed += length` 且 `inFlight -= length`，总和单调不回跳。`inFlight` 不落盘，暂停/取消后的残留回调会被 `_patchInFlight` 丢弃。
- `lib/src/pages/transfers_page.dart` 新增暂停 / 继续按钮、头部「全部暂停 / 全部继续」、暂停态进度环与进度条；`lib/main.dart` 在 `AppLifecycleState` 非 resumed 时落盘。

其余：`lib/src/pages/player_page.dart`（`_withSiteSign` 取代 `_withQueryToken`）、5 个测试、`android/app/src/main/kotlin/app/openlist/client/TransferChannel.kt` 与 `TransferService.kt`（重绑、前台结果回传、递增通知 id、WakeLock/WifiLock）。

## 四、预期收益

- 静默坏文件：7 条路径 → 0（错误体不落盘、长度/hash/206 三道校验、只有 `completed` 算成功）。
- 签名直链续传命中率：接近 0 → 仅内容变更时才失效。
- 相同内容重传：由服务端 `hashesQualifyResume` 正确复用会话，不再错认同名同大小文件。
- 目录打包：失败重试复用已下载分片；`STORE` 免去二次压缩；分页降低单次列表响应体积。
- 长队列进度刷新：O(条数 × 帧数) → O(条数 × 10/s)。
- 重启后未完成记录：0 → 全量保留并落为「已暂停」，点「继续」从服务端会话 / `.part` 断点接着传。
- 分片上传进度：4MB 一跳 → 256KB 一帧（每片 16 帧）；`done` 仍只记服务端回执字节，第一性原理不被 UI 平滑破坏。
- 暂停操作：原来只有「取消」（删断点）→ 现在「暂停」保断点、「继续」续传，取消语义保持不变。

## 五、状态

- 静态自查：11 个改动文件括号配对、符号引用、测试断言全部核对通过；本机无 dart/flutter，格式按 2 空格手写保持一致。
- 未创建提交；`pubspec.yaml` 当前版本为 `1.0.30+31`，出包时按 AGENTS.md 由 `scripts/release_apk.sh` 统一升 patch 位与 build 号。
- 构建与测试按仓库分工由用户环境执行。