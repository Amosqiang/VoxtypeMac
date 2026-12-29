#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

TMP_BIN="/tmp/voxtype_unit_tests_$$"
trap 'rm -f "$TMP_BIN"' EXIT

echo "=== Compiling and running Voxtype unit tests ==="
swiftc \
  -O \
  -o "$TMP_BIN" \
  Sources/Logger.swift \
  Sources/DictionaryStore.swift \
  Sources/TextCleaner.swift \
  Sources/AudioProcessor.swift \
  Sources/HistoryStore.swift \
  Sources/AudioCacheStore.swift \
  Sources/LLMCorrector.swift \
  Tests/main.swift

"$TMP_BIN"
