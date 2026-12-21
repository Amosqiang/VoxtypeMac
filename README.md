# Voxtype for macOS

参考 **Omarchy（Voxtype）** 极简交互设计的 macOS 原生纯本地离线语音输入应用（Apple Silicon `arm64`），基于 **Swift / AppKit / SwiftUI** + **MLX Swift (`mlx-swift-asr`)** + **`Qwen3-ASR-1.7B` (4-bit Metal GPU)**，无需联网、不依赖 Python 环境，原生支持句内中英混输与个人词典热词注入。

## 核心特性

- **双 Option 快捷交互（默认）**
  - **左 `Option (⌥)`**：按住说话（Push-to-Talk）—— 按住录音，松开延迟 110ms 防吞英文尾音后立即识别并自动粘贴；组合键（如 `⌥+Backspace`）自动静默忽略。
  - **右 `Option (⌥)`**：单击开关（Toggle）—— 轻按一次开始持续录音，再按一次结束并识别上屏。
  - 录音中按 `ESC` 随时静默取消。
- **`Qwen3-ASR-1.7B` (4-bit MLX Metal GPU)**
  - 原生支持中文 / 英文 / 句内中英自动混输（`auto` / `zh` / `en` 秒切，无需重载模型）。
  - 自动将个人词典转换为 `Technical terms: ...` 上下文提示词注入解码器，显著提升 `Claude`、`Anthropic`、`MCP`、`Cursor` 等科技与开发专有名词识别率。
  - 音频管线内置轻量 AGC 自动增益、25 秒静音智能切分与首尾 200ms 静音 Padding。
- **顶部灵动岛微胶囊声波（不挡屏幕内容）**
  - 纯黑灵动岛胶囊（`126 × 32 pt`，零文字遮挡），13 条高对比度实时渐变声波柱：左 `⌥` 珊瑚红→琥珀金、右 `⌥` 翡翠绿→青蓝。
- **硬件麦克风选择（`AVCaptureSession`）**
  - 原生枚举并绑定真实麦克风（MacBook Pro 内置麦克风、外接 USB/蓝牙耳机麦克风、iPhone 连续互通麦克风）。
- **个人词典 + 发音模糊纠错 + 完整剪贴板保护**
  - 内置 AI / 开发高频术语包，支持音标骨架模糊匹配非标准英文错词（如 `asropic` → `Anthropic`）与上下文 `cloud` → `Claude` 纠错；非保留剪贴板模式下完整备份并恢复 `NSPasteboardItem`（保护截图与文件）。
- **闲置自动释放显存 + 开机自启动**
  - 默认闲置 10 分钟自动卸载模型并调用 `Qwen3ASRSTT.flushMemoryPool()` 归还 ~1.6 GB 统一内存，再次按键录音时后台并行热加载。

## 从源码构建

> 模型权重（~1.5 GB）独立存放在 `~/Library/Application Support/Voxtype/Models/Qwen3-ASR-1.7B-4bit/`，不打入 `.app` 包体，方便快速编译与升级。

```bash
# 1. 下载 Qwen3-ASR-1.7B-4bit 模型权重（支持断点续传与 HF 镜像自动回退）
bash scripts/setup_deps.sh

# 2. 使用 xcodebuild (Metal GPU) 编译并打包精简版 dist/Voxtype.app
bash scripts/build_app.sh

# 3. （推荐）使用固定签名证书重签并安装到 /Applications/Voxtype.app
bash scripts/setup_dev_cert.sh
```

## 系统要求

- Apple Silicon Mac（`arm64`）
- macOS 15+（Sequoia 及以上）
- 完整 `Xcode.app`（用于编译 MLX Metal Shaders；`build_app.sh` 会自动探测 `/Applications/Xcode*.app`）
