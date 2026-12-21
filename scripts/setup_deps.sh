#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/vendor"
mkdir -p "$VENDOR_DIR"

SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.23/sherpa-onnx-v1.12.23-osx-universal2-shared.tar.bz2"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2"

if [ ! -d "$VENDOR_DIR/sherpa-onnx" ]; then
  echo "=== 正在下载 sherpa-onnx v1.12.23 ==="
  curl -fL "$SHERPA_URL" -o "$VENDOR_DIR/sherpa-onnx.tar.bz2"
  mkdir -p "$VENDOR_DIR/sherpa-onnx"
  tar -xjf "$VENDOR_DIR/sherpa-onnx.tar.bz2" -C "$VENDOR_DIR/sherpa-onnx" --strip-components=1
  rm -f "$VENDOR_DIR/sherpa-onnx.tar.bz2"
else
  echo "✅ vendor/sherpa-onnx 已存在，跳过下载。"
fi

if [ ! -d "$VENDOR_DIR/sensevoice-model" ]; then
  echo "=== 正在下载 SenseVoice-Small (int8) 模型 (~228 MB) ==="
  curl -fL "$MODEL_URL" -o "$VENDOR_DIR/sensevoice-model.tar.bz2"
  mkdir -p "$VENDOR_DIR/sensevoice-model"
  tar -xjf "$VENDOR_DIR/sensevoice-model.tar.bz2" -C "$VENDOR_DIR/sensevoice-model" --strip-components=1
  rm -f "$VENDOR_DIR/sensevoice-model.tar.bz2"
else
  echo "✅ vendor/sensevoice-model 已存在，跳过下载。"
fi

echo "✅ 依赖准备完成，现在可以运行：bash scripts/build_app.sh"
