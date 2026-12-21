#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_DIR="$ROOT_DIR/build"
DERIVED_DIR="$BUILD_DIR/DerivedData"
APP_DIR="$ROOT_DIR/dist/Voxtype.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"
RESOURCES_DIR="$CONTENTS/Resources"

mkdir -p "$BUILD_DIR" "$ROOT_DIR/dist"

# Auto-detect full Xcode DEVELOPER_DIR when active developer dir is CommandLineTools (missing metal compiler)
if ! xcrun -find metal >/dev/null 2>&1; then
  XCODE_DEV="$(ls -d /Applications/Xcode*.app/Contents/Developer 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -n "$XCODE_DEV" && -d "$XCODE_DEV" ]]; then
    export DEVELOPER_DIR="$XCODE_DEV"
    echo "Using DEVELOPER_DIR=$DEVELOPER_DIR"
  else
    echo "❌ 未找到完整 Xcode（缺少 metal 编译器），请安装 Xcode.app" >&2
    exit 1
  fi
fi

echo "=== 1. Building Voxtype (Release, arm64) with xcodebuild + MLX Metal ==="
xcodebuild \
  -scheme Voxtype \
  -configuration Release \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED_DIR" \
  build

PRODUCTS_DIR="$DERIVED_DIR/Build/Products/Release"
if [[ ! -f "$PRODUCTS_DIR/Voxtype" ]]; then
  echo "❌ 编译产物缺失: $PRODUCTS_DIR/Voxtype" >&2
  exit 1
fi

echo "=== 2. Assembling Voxtype.app bundle ==="
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"

cp "$PRODUCTS_DIR/Voxtype" "$MACOS_DIR/Voxtype"
chmod +x "$MACOS_DIR/Voxtype"

# Copy all SwiftPM resource bundles (including mlx-swift_Cmlx.bundle with default.metallib)
BUNDLE_COUNT=0
for bundle in "$PRODUCTS_DIR"/*.bundle; do
  if [[ -d "$bundle" ]]; then
    cp -R "$bundle" "$RESOURCES_DIR/"
    echo "Bundled resource: $(basename "$bundle")"
    BUNDLE_COUNT=$((BUNDLE_COUNT + 1))
  fi
done
if [[ "$BUNDLE_COUNT" -eq 0 ]]; then
  echo "⚠️  警告：未在 $PRODUCTS_DIR 找到任何 *.bundle（请确认 mlx-swift_Cmlx.bundle 是否存在）" >&2
fi

# Copy PackageFrameworks if any dynamic frameworks were emitted
if [[ -d "$PRODUCTS_DIR/PackageFrameworks" ]]; then
  for fw in "$PRODUCTS_DIR/PackageFrameworks"/*.framework; do
    if [[ -d "$fw" ]]; then
      cp -R "$fw" "$FRAMEWORKS_DIR/"
      echo "Bundled framework: $(basename "$fw")"
    fi
  done
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/Voxtype" 2>/dev/null || true
fi

echo "=== 3. Generating AppIcon.icns ==="
swift "$ROOT_DIR/scripts/make_icon.swift" "$RESOURCES_DIR/AppIcon.icns"

echo "=== 4. Writing Info.plist ==="
cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Voxtype</string>
    <key>CFBundleExecutable</key>
    <string>Voxtype</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.amos.voxtype</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Voxtype</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Voxtype 需要访问麦克风以进行纯本地离线中英语音识别。</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>Voxtype 需要权限以监听全局快捷键并在识别后自动粘贴文字。</string>
</dict>
</plist>
EOF

echo "=== 5. Code signing Voxtype.app ==="
SIGN_ID="${CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  for cand in "Voxtype Local Dev" "Spacemux Local Dev" "Spacemux Dev"; do
    if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$cand\""; then
      SIGN_ID="$cand"
      break
    fi
  done
fi
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="-"
fi
echo "Signing with identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"

echo "=== Done! Built: $APP_DIR ==="
du -sh "$APP_DIR"
