#!/bin/bash
# 中转站钱包保镖（RelaySentinel）构建脚本
# 用法：bash scripts/build_app.sh
# 可选环境变量：
#   RELAY_SWIFTC=/path/to/swiftc  指定编译器（默认使用 xcrun swiftc）
#   RELAY_SDK=/path/to/MacOSX.sdk 指定 SDK（默认使用 xcrun --show-sdk-path）
#   RELAY_CONFIG=debug|release    编译配置（默认 release）

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG="${RELAY_CONFIG:-release}"
APP_NAME="中转站钱包保镖"
EXEC_NAME="RelaySentinel"
BUNDLE_ID="com.wzzz.relaysentinel"
BUILD_DIR="$ROOT/build"
DIST_DIR="$ROOT/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"

SWIFTC_BIN="${RELAY_SWIFTC:-$(xcrun --find swiftc)}"
SDK_PATH="${RELAY_SDK:-$(xcrun --show-sdk-path)}"
if [ ! -x "$SWIFTC_BIN" ]; then
  echo "找不到 swiftc：$SWIFTC_BIN" >&2
  exit 1
fi
if [ ! -d "$SDK_PATH" ]; then
  echo "找不到 SDK：$SDK_PATH" >&2
  exit 1
fi

echo "==> 编译器：$SWIFTC_BIN"
echo "==> SDK：$SDK_PATH"
echo "==> 配置：$CONFIG"

mkdir -p "$BUILD_DIR" "$DIST_DIR"
rm -rf "$APP_DIR" "$BUILD_DIR/$APP_NAME.app"

# 1. 图标：如果还没有 .icns，则由 Resources/AppIcon-1024.png 生成。
ICON_SRC="$ROOT/Resources/AppIcon-1024.png"
ICON_ICNS="$ROOT/Resources/AppIcon.icns"
if [ ! -f "$ICON_ICNS" ] && [ -f "$ICON_SRC" ]; then
  echo "==> 生成应用图标"
  ICONSET="$BUILD_DIR/AppIcon.iconset"
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  MASTER="$BUILD_DIR/icon_master.png"
  sips -z 1024 1024 "$ICON_SRC" --out "$MASTER" >/dev/null
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$MASTER" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$MASTER" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  cp "$MASTER" "$ICONSET/icon_512x512@2x.png"
  iconutil -c icns "$ICONSET" -o "$ICON_ICNS"
fi

# 2. 编译 Swift 源码（零第三方依赖，直接调用 swiftc）。
SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find "$ROOT/Sources/RelaySentinel" -name '*.swift' | sort)

if [ "$CONFIG" = "debug" ]; then
  OPT_FLAGS=(-Onone)
else
  OPT_FLAGS=(-O -whole-module-optimization)
fi

echo "==> 编译源码（${#SOURCES[@]} 个文件）"
"$SWIFTC_BIN" \
  -swift-version 5 \
  -parse-as-library \
  "${OPT_FLAGS[@]}" \
  -target arm64-apple-macos14.0 \
  -sdk "$SDK_PATH" \
  -module-cache-path "$BUILD_DIR/module-cache" \
  -o "$BUILD_DIR/$EXEC_NAME" \
  "${SOURCES[@]}"

# 3. 组装 .app。
echo "==> 组装 $APP_NAME.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD_DIR/$EXEC_NAME" "$APP_DIR/Contents/MacOS/$EXEC_NAME"
cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -f "$ICON_ICNS" ]; then
  cp "$ICON_ICNS" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
if [ -f "$ROOT/Resources/BrandMark.png" ]; then
  cp "$ROOT/Resources/BrandMark.png" "$APP_DIR/Contents/Resources/BrandMark.png"
fi
cp "$ROOT/Resources/Portrait.png" "$APP_DIR/Contents/Resources/Portrait.png"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

# 4. Ad-hoc 签名，使通知与网页登录在本地运行时行为稳定。
echo "==> Ad-hoc 签名"
xattr -cr "$APP_DIR" 2>/dev/null || true
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_DIR" >/dev/null 2>&1 || {
  echo "codesign 失败，但 .app 已生成，可手动执行：" >&2
  echo "  codesign --force --deep --sign - \"$APP_DIR\"" >&2
}

# 5. 生成 zip 便于分发（用 Python zipfile 写入标准 UTF-8 文件名标记，避免中文 .app 名乱码）。
ZIP_PATH="$DIST_DIR/$APP_NAME-macOS-arm64.zip"
rm -f "$ZIP_PATH"
if command -v python3 >/dev/null 2>&1; then
  python3 - "$APP_DIR" "$ZIP_PATH" <<'PY'
import os
import sys
import zipfile

app_dir, zip_path = sys.argv[1], sys.argv[2]
parent = os.path.dirname(os.path.abspath(app_dir))
base = os.path.basename(os.path.abspath(app_dir))
with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for root, dirs, files in os.walk(os.path.abspath(app_dir)):
        dirs.sort()
        files = [f for f in sorted(files) if f != ".DS_Store"]
        rel_root = os.path.relpath(root, parent)
        zf.write(root, rel_root + "/")
        for name in files:
            full = os.path.join(root, name)
            arc = rel_root + "/" + name
            zf.write(full, arc)
PY
else
  ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
fi

echo "==> 完成"
echo "    App: $APP_DIR"
echo "    Zip: $ZIP_PATH"