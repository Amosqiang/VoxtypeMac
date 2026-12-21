#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

SHERPA_INC="$ROOT_DIR/vendor/sherpa-onnx/include"
SHERPA_LIB="$ROOT_DIR/vendor/sherpa-onnx/lib"
MODEL_DIR="$ROOT_DIR/vendor/sensevoice-model"

BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$ROOT_DIR/dist/Voxtype.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"
RESOURCES_DIR="$CONTENTS/Resources"

mkdir -p "$BUILD_DIR" "$ROOT_DIR/dist"

echo "=== 1. Compiling C & Obj-C helpers ==="
clang -O2 -arch arm64 -mmacosx-version-min=14.0 \
  -I"$SHERPA_INC" \
  -I"$ROOT_DIR/Sources" \
  -c "$ROOT_DIR/Sources/sherpa_wrapper.c" \
  -o "$BUILD_DIR/sherpa_wrapper.o"

clang -O2 -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc \
  -I"$ROOT_DIR/Sources" \
  -c "$ROOT_DIR/Sources/objc_try.m" \
  -o "$BUILD_DIR/objc_try.o"

echo "=== 2. Compiling Swift app (Voxtype) ==="
swiftc -O -target arm64-apple-macosx14.0 \
  -import-objc-header "$ROOT_DIR/Sources/VoxtypeBridge.h" \
  -I"$ROOT_DIR/Sources" \
  "$BUILD_DIR/sherpa_wrapper.o" \
  "$BUILD_DIR/objc_try.o" \
  "$ROOT_DIR/Sources/Logger.swift" \
  "$ROOT_DIR/Sources/AudioDeviceManager.swift" \
  "$ROOT_DIR/Sources/DictionaryStore.swift" \
  "$ROOT_DIR/Sources/TextCleaner.swift" \
  "$ROOT_DIR/Sources/AudioRecorder.swift" \
  "$ROOT_DIR/Sources/SenseVoiceEngine.swift" \
  "$ROOT_DIR/Sources/HudOverlay.swift" \
  "$ROOT_DIR/Sources/HotkeyManager.swift" \
  "$ROOT_DIR/Sources/PasteInjector.swift" \
  "$ROOT_DIR/Sources/HistoryStore.swift" \
  "$ROOT_DIR/Sources/AppState.swift" \
  "$ROOT_DIR/Sources/SettingsWindow.swift" \
  "$ROOT_DIR/Sources/HistoryWindow.swift" \
  "$ROOT_DIR/Sources/main.swift" \
  -L"$SHERPA_LIB" \
  -lsherpa-onnx-c-api \
  -framework AppKit \
  -framework SwiftUI \
  -framework Combine \
  -framework AVFoundation \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework ServiceManagement \
  -framework Carbon \
  -framework ApplicationServices \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$BUILD_DIR/Voxtype"

echo "=== 3. Assembling Voxtype.app bundle (arm64 thinned) ==="
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR/model"

cp "$BUILD_DIR/Voxtype" "$MACOS_DIR/Voxtype"
chmod +x "$MACOS_DIR/Voxtype"

# Thin universal2 dylibs to arm64 only (saves ~40 MB on Apple Silicon)
lipo -thin arm64 "$SHERPA_LIB/libsherpa-onnx-c-api.dylib" -output "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib"
lipo -thin arm64 "$SHERPA_LIB/libonnxruntime.1.23.2.dylib" -output "$FRAMEWORKS_DIR/libonnxruntime.1.23.2.dylib"

cp "$MODEL_DIR/model.int8.onnx" "$RESOURCES_DIR/model/model.int8.onnx"
cp "$MODEL_DIR/tokens.txt" "$RESOURCES_DIR/model/tokens.txt"

echo "=== 4. Generating AppIcon.icns ==="
swift "$ROOT_DIR/scripts/make_icon.swift" "$RESOURCES_DIR/AppIcon.icns"

echo "=== 5. Writing Info.plist ==="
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
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Voxtype 需要访问麦克风以进行纯本地离线普通话语音识别。</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>Voxtype 需要权限以监听全局快捷键并在识别后自动粘贴文字。</string>
</dict>
</plist>
EOF

echo "=== 6. Code signing Voxtype.app ==="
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
