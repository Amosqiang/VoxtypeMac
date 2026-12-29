#!/usr/bin/env bash
set -euo pipefail

VARIANT="${MODEL_VARIANT:-8bit}"
case "$VARIANT" in
  8bit|qwen3-1.7b-8bit)
    MODEL_REPO="mlx-community/Qwen3-ASR-1.7B-8bit"
    MODEL_DIR="$HOME/Library/Application Support/Voxtype/Models/Qwen3-ASR-1.7B-8bit"
    MIN_SAFETENSORS_BYTES=2400000000
    ;;
  4bit|qwen3-1.7b-4bit)
    MODEL_REPO="mlx-community/Qwen3-ASR-1.7B-4bit"
    MODEL_DIR="$HOME/Library/Application Support/Voxtype/Models/Qwen3-ASR-1.7B-4bit"
    MIN_SAFETENSORS_BYTES=1500000000
    ;;
  *)
    echo "❌ 不支持的 MODEL_VARIANT: $VARIANT（可选: 8bit | 4bit）" >&2
    exit 1
    ;;
esac

FILES=(
  "config.json"
  "generation_config.json"
  "preprocessor_config.json"
  "tokenizer_config.json"
  "chat_template.json"
  "vocab.json"
  "merges.txt"
  "model.safetensors"
)

OPTIONAL_FILES=(
  "model.safetensors.index.json"
)

mkdir -p "$MODEL_DIR"

PRIMARY_ENDPOINT="${HF_ENDPOINT:-https://huggingface.co}"
FALLBACK_ENDPOINT="https://hf-mirror.com"

ENDPOINT="$PRIMARY_ENDPOINT"
echo "=== 1. Checking endpoint: $ENDPOINT ($MODEL_REPO) ==="
if ! curl -fsSL --connect-timeout 10 --max-time 15 "$ENDPOINT/$MODEL_REPO/raw/main/config.json" >/dev/null 2>&1; then
  if [[ "$ENDPOINT" != "$FALLBACK_ENDPOINT" ]]; then
    echo "⚠️  无法连接 $ENDPOINT，自动切换镜像: $FALLBACK_ENDPOINT"
    ENDPOINT="$FALLBACK_ENDPOINT"
  fi
fi

echo "=== 2. Downloading $MODEL_REPO to $MODEL_DIR ==="
for file in "${FILES[@]}"; do
  dest="$MODEL_DIR/$file"
  url="$ENDPOINT/$MODEL_REPO/resolve/main/$file"
  if [[ -f "$dest" && "$file" != "model.safetensors" && -s "$dest" ]]; then
    echo "✅ 已存在: $file"
    continue
  fi
  if [[ "$file" == "model.safetensors" && -f "$dest" ]]; then
    existing_size=$(stat -f%z "$dest" 2>/dev/null || echo 0)
    if [[ "$existing_size" -ge "$MIN_SAFETENSORS_BYTES" ]]; then
      echo "✅ 已存在且大小完整: $file ($existing_size bytes)"
      continue
    fi
    echo "↻ 检测到未完成的 $file ($existing_size bytes)，继续断点续传..."
  else
    echo "↓ 下载: $file"
  fi

  if ! curl -fL -C - --retry 3 --connect-timeout 15 "$url" -o "$dest"; then
    if [[ "$ENDPOINT" != "$FALLBACK_ENDPOINT" ]]; then
      echo "⚠️  主站下载失败，尝试镜像: $FALLBACK_ENDPOINT"
      ENDPOINT="$FALLBACK_ENDPOINT"
      url="$ENDPOINT/$MODEL_REPO/resolve/main/$file"
      curl -fL -C - --retry 3 --connect-timeout 15 "$url" -o "$dest"
    else
      echo "❌ 下载失败: $file" >&2
      exit 1
    fi
  fi
done

for file in "${OPTIONAL_FILES[@]}"; do
  dest="$MODEL_DIR/$file"
  url="$ENDPOINT/$MODEL_REPO/resolve/main/$file"
  if [[ ! -s "$dest" ]]; then
    curl -fsSL --connect-timeout 10 --max-time 30 "$url" -o "$dest" 2>/dev/null || true
  fi
done

echo "=== 3. Verifying model integrity ==="
SAFETENSORS_PATH="$MODEL_DIR/model.safetensors"
if [[ ! -f "$SAFETENSORS_PATH" ]]; then
  echo "❌ 缺少 model.safetensors" >&2
  exit 1
fi

ACTUAL_SIZE=$(stat -f%z "$SAFETENSORS_PATH")
if [[ "$ACTUAL_SIZE" -lt "$MIN_SAFETENSORS_BYTES" ]]; then
  echo "❌ model.safetensors 文件大小异常 ($ACTUAL_SIZE bytes < $MIN_SAFETENSORS_BYTES bytes)，请重试下载" >&2
  exit 1
fi

for file in "${FILES[@]}"; do
  if [[ ! -s "$MODEL_DIR/$file" ]]; then
    echo "❌ 文件缺失或为空: $MODEL_DIR/$file" >&2
    exit 1
  fi
done

# swift-transformers 1.4+ requires tokenizer.json; synthesize it from the model's own
# vocab.json + merges.txt + tokenizer_config.json so all Qwen3-ASR special token IDs match 100%.
if [[ ! -s "$MODEL_DIR/tokenizer.json" ]]; then
  echo "=== 4. Generating tokenizer.json for swift-transformers ==="
  python3 - "$MODEL_DIR" << 'PY'
import json, os, sys
model_dir = sys.argv[1]
with open(os.path.join(model_dir, "vocab.json"), "r", encoding="utf-8") as f:
    vocab = json.load(f)
with open(os.path.join(model_dir, "merges.txt"), "r", encoding="utf-8") as f:
    merges = [line.rstrip("\n") for line in f if line.strip() and not line.startswith("#version:")]
with open(os.path.join(model_dir, "tokenizer_config.json"), "r", encoding="utf-8") as f:
    tcfg = json.load(f)
added_tokens = [
    {
        "id": int(k),
        "content": v["content"],
        "single_word": v.get("single_word", False),
        "lstrip": v.get("lstrip", False),
        "rstrip": v.get("rstrip", False),
        "normalized": v.get("normalized", False),
        "special": v.get("special", False),
    }
    for k, v in sorted(tcfg.get("added_tokens_decoder", {}).items(), key=lambda x: int(x[0]))
]
tok = {
    "version": "1.0",
    "truncation": None,
    "padding": None,
    "added_tokens": added_tokens,
    "normalizer": {"type": "NFC"},
    "pre_tokenizer": {
        "type": "Sequence",
        "pretokenizers": [
            {
                "type": "Split",
                "pattern": {"Regex": "(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\\r\\n\\p{L}\\p{N}]?\\p{L}+|\\p{N}| ?[^\\s\\p{L}\\p{N}]+[\\r\\n]*|\\s*[\\r\\n]+|\\s+(?!\\S)|\\s+"},
                "behavior": "Isolated",
                "invert": False,
            },
            {"type": "ByteLevel", "add_prefix_space": False, "trim_offsets": False, "use_regex": False},
        ],
    },
    "post_processor": {"type": "ByteLevel", "add_prefix_space": False, "trim_offsets": False, "use_regex": False},
    "decoder": {"type": "ByteLevel", "add_prefix_space": False, "trim_offsets": False, "use_regex": False},
    "model": {
        "type": "BPE",
        "dropout": None,
        "unk_token": None,
        "continuing_subword_prefix": "",
        "end_of_word_suffix": "",
        "fuse_unk": False,
        "byte_fallback": False,
        "vocab": vocab,
        "merges": merges,
    },
}
out_path = os.path.join(model_dir, "tokenizer.json")
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(tok, f, ensure_ascii=False)
print(f"Generated {out_path} ({os.path.getsize(out_path)} bytes)")
PY
fi

echo "✅ 模型准备完成 ($MODEL_DIR)"
du -sh "$MODEL_DIR"
echo "现在可以运行：bash scripts/build_app.sh"
