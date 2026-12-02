#!/usr/bin/env bash
#
# 打 OpenList 的 Release APK。
#
# 两条固定规矩（老板定的，别自作主张改）：
#   1. 只出 arm64-v8a 一个分片。不打 armeabi-v7a，也不打 x86_64。
#   2. 每次更新版本号 patch 位 +1：1.0.6 → 1.0.7 → 1.0.8 …
#      `+` 后面的 build 号一起 +1，保证设备上能覆盖安装（不会判成降级）。
#
# 用法：
#   scripts/release_apk.sh             # 升版本 → 构建 → 落到 dist/
#   scripts/release_apk.sh --dry-run   # 只打印将要做的事，不动任何文件
#   scripts/release_apk.sh --no-bump   # 不升版本，用当前版本重打一次
#
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd)

DRY_RUN=0
BUMP=1
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --no-bump) BUMP=0 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

export PATH="/opt/flutter-sdk/bin:$PATH"
if [[ -z "${JAVA_HOME:-}" ]]; then
  export JAVA_HOME=$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")
fi

# ---- 读当前版本 -----------------------------------------------------------
current=$(sed -n 's/^version: *//p' pubspec.yaml | head -1)
name=${current%%+*}
code=${current#*+}
[[ "$code" == "$current" ]] && code=0

IFS=. read -r major minor patch <<<"$name"

if [[ "$BUMP" == 1 ]]; then
  next_name="$major.$minor.$((patch + 1))"
  next_code=$((code + 1))
else
  next_name="$name"
  next_code="$code"
fi

echo "当前版本：$name+$code"
echo "构建版本：$next_name+$next_code（仅 arm64-v8a）"

if [[ "$DRY_RUN" == 1 ]]; then
  if [[ "$BUMP" == 1 ]]; then
    echo "[dry-run] 会改写 pubspec.yaml 与 lib/src/widgets/app_feedback.dart"
  else
    echo "[dry-run] --no-bump：版本号保持不变"
  fi
  echo "[dry-run] flutter build apk --release --target-platform android-arm64 --split-per-abi"
  echo "[dry-run] 产物：dist/OpenList-$next_name-arm64.apk"
  exit 0
fi

# ---- 改版本号 -------------------------------------------------------------
if [[ "$BUMP" == 1 ]]; then
  python3 - "$next_name" "$next_code" <<'PY'
import re, sys

name, code = sys.argv[1], sys.argv[2]

p = 'pubspec.yaml'
s = open(p, encoding='utf-8').read()
s, n = re.subn(r'^version: .*$', f'version: {name}+{code}', s, count=1, flags=re.M)
assert n == 1, 'pubspec.yaml 里没找到 version 行'
open(p, 'w', encoding='utf-8').write(s)

# 设置页 / 启动日志都读这两个常量，必须跟 pubspec 对齐。
p = 'lib/src/widgets/app_feedback.dart'
s = open(p, encoding='utf-8').read()
s, n = re.subn(r"const appVersion = '[^']*';", f"const appVersion = '{name}';", s, count=1)
assert n == 1, 'app_feedback.dart 里没找到 appVersion'
s, n = re.subn(r'const appVersionCode = \d+;', f'const appVersionCode = {code};', s, count=1)
assert n == 1, 'app_feedback.dart 里没找到 appVersionCode'
open(p, 'w', encoding='utf-8').write(s)
PY
fi

# ---- 构建 -----------------------------------------------------------------
# --split-per-abi 保留 ABI 编码进 versionCode 的规则（arm64 = 2000 + build），
# 和已经发出去的包同一套编号，升级判断才不会翻车。
flutter pub get
flutter build apk --release --target-platform android-arm64 --split-per-abi

# ---- 归档 -----------------------------------------------------------------
apk="build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"
[[ -f "$apk" ]] || { echo "构建产物不存在：$apk" >&2; exit 1; }

mkdir -p dist
out="dist/OpenList-$next_name-arm64.apk"
cp "$apk" "$out"
( cd dist && sha256sum "$(basename "$out")" > "$(basename "$out").sha256" )

echo
echo "✓ $out（$(du -h "$out" | cut -f1)）"
cat "dist/OpenList-$next_name-arm64.apk.sha256"
echo
echo "安装：adb install -r $out"
