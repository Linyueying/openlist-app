# AGENTS.md — 协作约定

面向所有接手这个仓库的 agent / 协作者。这里写的是**硬约定**，不是建议。

## 构建与测试分工（务必遵守）

- **构建 / 出包在用户自己的环境完成。** agent 不执行 `flutter build` /
  `scripts/release_apk.sh`，也不需要为此向用户确认。
- **测试由用户环境负责**（`flutter test` 等）。agent 无需运行测试，也不要因为
  本地跑不了测试就停下，或反复提醒用户去测。
- **回复里不要反复声明**「本环境无法构建 / 无法测试 / 没有 Flutter SDK」这类话。
  只讲清楚改了什么、怎么用；构建与测试的分工默认已按本节执行。
- agent 侧只做**静态自查**：读改动、核对引用与语法结构（括号/导入一致性等）；
  本地若有 `dart format` 就把改过的文件格式化一下。

## 打包发布

**别抢跑构建。** 没人明确说「构建 / 出包」就不要跑 `release_apk.sh`，
也不要在每次小改动后单独打一版——改动攒够一批再统一构建验证，
省掉反复的 Gradle 编译时间。构建与测试都交给用户环境（见上「构建与测试分工」）。


**只出 arm64-v8a（v8a）一个分片。** 不打 `armeabi-v7a`，也不打 `x86_64`。

**每次更新，版本号 patch 位 +1。** 1.0.6 → 1.0.7 → 1.0.8 → …依次类推；
`+` 后面的 build 号同步 +1（1.0.6+7 → 1.0.7+8），保证设备上能覆盖安装。

一条命令搞定，别手敲 `flutter build`：

```bash
scripts/release_apk.sh            # 升版本 → 只编 arm64 → 归档到 dist/ 并出 sha256
scripts/release_apk.sh --dry-run  # 只看它打算干什么
scripts/release_apk.sh --no-bump  # 不升版本，用当前版本重打
```

脚本会同时改三处，必须一起动，否则设置页显示的版本会和安装包对不上：

| 文件 | 字段 |
|---|---|
| `pubspec.yaml` | `version: 1.0.7+8` |
| `lib/src/widgets/app_feedback.dart` | `appVersion` / `appVersionCode` |
| `dist/OpenList-<版本>-arm64.apk` | 归档名 |

`--split-per-abi` 要保留：它把 ABI 编码进 versionCode（arm64 = `2000 + build`），
和已经发出去的包是同一套编号。改成单 APK 直出会让 versionCode 掉回两位数，
已经装过 2007 的设备会判成降级、装不上。

发出去的包用 debug keystore 签名（`android/app/build.gradle` 里 release 直接
`signingConfigs.debug`），指纹固定，所以能直接 `adb install -r` 覆盖升级。
换正式 keystore 之前，别换签名，否则老用户必须卸载重装。

## 改代码前后

> 下列命令在**用户自己的构建环境**执行，agent 不跑、也不因跑不了而声明：
>
> ```bash
> export PATH=/opt/flutter-sdk/bin:$PATH
> flutter pub get
> flutter analyze          # lib/ 必须零 error；存量 info/warning 不算新账
> flutter test             # 全绿才提交
> ```
>
> agent 侧只做静态自查；本地有 `dart format` 就把改过的文件格式化，别手排版。

- 动效相关的改动，改完要顺手更新 README「二、动效」和「七、构建」里对应的描述，
  以及受影响的 widget test（`test/files_back_test.dart` 这类会断言动画行为的）。
- 目录是页面内的栈（`navigationStackProvider`），不是路由。返回键、侧滑、头部
  返回键都要先退一级目录，别用 `Navigator.pop` 顶掉整个页面。
- `third_party/prism_ui` 是打了补丁的本地副本（见其 `README-PATCH.md`），
  不要换成 git 依赖。

## 代码风格

- 注释写「为什么」，不写「做了什么」；中文，一句话说清取舍。
- 动效克制：能一次位移解决的，不要叠视差 / 缩放 / 遮罩 / 投影。
  尊重系统「减弱动态效果」（`context.motionDuration` / `context.disableAnimations`）。

## 签名（2026-11-19 起）

正式 keystore（openlist 专属，4096 位 RSA，有效期 30 年）通过 GitHub Secrets 提供：
`OPENLIST_KEYSTORE_B64` / `OPENLIST_KEYSTORE_PASS` / `OPENLIST_KEYSTORE_ALIAS`。
CI 构建 release 时自动签名；本地构建需自备 android/key.properties（已在 .gitignore）。

⚠️ 2026-11-19 之前发出的包是 debug 签名，换正式签名后老用户必须卸载重装一次。
此后签名固定为该 keystore（指纹 24:91:87:C9…31:CC），别再换。
