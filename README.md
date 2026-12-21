# Voxtype for macOS

参考 **Omarchy（Voxtype）** 极简交互设计的 macOS 原生纯本地离线语音输入应用（Apple Silicon `arm64`），基于 **Swift / AppKit / SwiftUI** + **sherpa-onnx** + **SenseVoice-Small (int8)**，无需联网、不依赖 Python 环境，5 秒语音本地推理约 53ms（RTF ≈ 0.0095）。

## 核心特性

- **双 Option 快捷交互（默认）**
  - **左 `Option (⌥)`**：按住说话（Push-to-Talk）—— 按住录音，松开立即识别并自动粘贴；组合键（如 `⌥+Backspace`）自动静默忽略。
  - **右 `Option (⌥)`**：单击开关（Toggle）—— 轻按一次开始持续录音，再按一次结束并识别上屏。
  - 录音中按 `ESC` 随时静默取消。
- **顶部灵动岛微胶囊声波（不挡屏幕内容）**
  - 纯黑灵动岛胶囊（`126 × 32 pt`，零文字遮挡），13 条高对比度实时渐变声波柱：左 `⌥` 珊瑚红→琥珀金、右 `⌥` 翡翠绿→青蓝；静音时自动贴平，一眼确认麦克风/耳机收音状态。
- **硬件麦克风选择（`AVCaptureSession`）**
  - 原生枚举并绑定真实麦克风（MacBook Pro 内置麦克风、外接 USB/蓝牙耳机麦克风、iPhone 连续互通麦克风），菜单栏实时显示当前收音设备。
- **普通话语气词过滤 + 个人词典**
  - 自动清理常见口语填充词与口吃重复词；内置可编辑个人词典（支持带词边界保护的英文/中英术语替换）。
- **语音识别历史记录**
  - 独立历史窗口（`⌘H`），支持关键词搜索、一键复制、删除，以及导出为 `.md` / `.txt` / `.json`。
- **闲置自动释放内存 + 开机自启动**
  - 默认闲置 10 分钟自动卸载 ONNX 模型（常驻内存从 ~880 MB 回落至 ~30 MB），再次按下热键录音时后台并行热加载；支持 `SMAppService` 登录自启动。

## 从源码构建

> 仓库不包含 `vendor/` 中的动态库与 228 MB ONNX 模型文件，首次构建请先拉取依赖。

```bash
# 1. 下载 sherpa-onnx 与 SenseVoice-Small (int8) 模型
bash scripts/setup_deps.sh

# 2. 编译并打包 arm64 精简版 dist/Voxtype.app
bash scripts/build_app.sh

# 3. （推荐）生成本机固定签名证书并自动安装到 /Applications/Voxtype.app
#    使用固定证书后，后续升级覆盖不再重置 macOS 辅助功能 / 粘贴权限
bash scripts/setup_dev_cert.sh
```

## 系统要求

- Apple Silicon Mac（`arm64`）
- macOS 14+（已针对 macOS 27.3 权限机制适配）
- Xcode Command Line Tools（`swiftc`、`clang`、`lipo`）
