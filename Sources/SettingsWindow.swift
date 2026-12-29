import AppKit
import SwiftUI

struct SettingsWindowView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.16, green: 0.18, blue: 0.24), Color(red: 0.07, green: 0.08, blue: 0.12)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 38, height: 38)
                        Image(systemName: "waveform")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.42))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Voxtype 设置")
                            .font(.system(size: 15, weight: .semibold))
                        Text("本地离线中英混输 · Qwen3-ASR-1.7B (MLX Metal)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.bottom, 2)

                // Section 1: Microphone Input Device
                settingsSection(title: "麦克风输入设备", icon: "mic") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Picker("录音麦克风", selection: $state.selectedMicUID) {
                                Text("跟随系统默认").tag("")
                                ForEach(state.availableMics) { dev in
                                    Text(dev.name).tag(dev.uid)
                                }
                            }
                            .labelsHidden()

                            Button(action: { state.refreshMicrophones() }) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5))
                            }
                            .help("刷新麦克风设备列表")
                        }

                        Text("当前生效：\(state.activeMicName)。固定为「MacBook Pro 麦克风」可避免戴蓝牙耳机时音质降级。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                // Section 2: Personal Dictionary
                settingsSection(title: "个人专有名词词典（自动纠错）", icon: "character.book.closed") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            TextField("错词（逗号分隔，如: 拉斯特,ru,ra）", text: $state.newRuleAliases)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            TextField("正确词（如: Rust）", text: $state.newRuleTarget)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                                .frame(width: 115)
                            Button("添加") {
                                DictionaryStore.shared.add(aliases: state.newRuleAliases, target: state.newRuleTarget)
                                state.newRuleAliases = ""
                                state.newRuleTarget = ""
                            }
                            .controlSize(.small)
                            .disabled(state.newRuleAliases.trimmingCharacters(in: .whitespaces).isEmpty ||
                                      state.newRuleTarget.trimmingCharacters(in: .whitespaces).isEmpty)
                        }

                        if state.dictionaryRules.isEmpty {
                            Text("暂无词条，添加后每次识别会自动替换。")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 4)
                        } else {
                            VStack(spacing: 5) {
                                ForEach(state.dictionaryRules) { rule in
                                    HStack(spacing: 8) {
                                        Button(action: { DictionaryStore.shared.toggle(id: rule.id) }) {
                                            Image(systemName: rule.enabled ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(rule.enabled ? Color.accentColor : Color.secondary)
                                        }
                                        .buttonStyle(.plain)

                                        Text(rule.aliases.isEmpty ? "仅热词" : rule.aliases)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(rule.enabled ? (rule.aliases.isEmpty ? .tertiary : .primary) : .tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)

                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.tertiary)

                                        Text(rule.target)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(rule.enabled ? .primary : .tertiary)

                                        Spacer()

                                        Button(action: { DictionaryStore.shared.delete(id: rule.id) }) {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.035))
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                        }
                    }
                }

                // Section 3: Hotkeys & HUD
                settingsSection(title: "快捷键与悬浮声波", icon: "keyboard") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("快捷键方案")
                                .font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: $state.hotkeyScheme) {
                                Text("双 ⌥").tag(HotkeyScheme.dualOption)
                                Text("右 ⌥ 按住").tag(HotkeyScheme.rightOptionHold)
                                Text("右 ⌥ 开关").tag(HotkeyScheme.rightOptionToggle)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                        }

                        HStack {
                            Text("悬浮声波位置")
                                .font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: $state.hudPosition) {
                                Text("顶部灵动岛").tag(HudPosition.topNotch)
                                Text("屏幕底部").tag(HudPosition.bottom)
                                Text("关闭").tag(HudPosition.hidden)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                        }

                        HStack {
                            Text("识别语言")
                                .font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: $state.language) {
                                Text("中英自动").tag("auto")
                                Text("中文").tag("zh")
                                Text("英文").tag("en")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                        }

                        Divider().opacity(0.5)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("ASR 量化模型")
                                    .font(.system(size: 12.5))
                                Text("8-bit 缺失时自动回退 4-bit")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: $state.preferredModelVariant) {
                                ForEach(ASRModelVariant.allCases, id: \.self) { variant in
                                    Text(variant.shortLabel).tag(variant)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 150)
                        }
                    }
                }

                // Section 4: Performance, Memory & Behavior
                settingsSection(title: "性能与行为", icon: "bolt") {
                    VStack(spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("空闲自动释放内存")
                                    .font(.system(size: 12.5))
                                Text("空闲超时后卸载模型（内存降至 ~30 MB），按键时后台零感重载")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: $state.idleUnloadMinutes) {
                                Text("关闭").tag(0)
                                Text("5 分钟").tag(5)
                                Text("10 分钟").tag(10)
                                Text("30 分钟").tag(30)
                            }
                            .labelsHidden()
                            .frame(width: 96)
                        }

                        Divider().opacity(0.5)

                        Toggle(isOn: Binding(
                            get: { state.launchAtLogin },
                            set: { state.setLaunchAtLogin($0) }
                        )) {
                            Text("开机自动启动 Voxtype")
                                .font(.system(size: 12.5))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Toggle(isOn: $state.removeFillers) {
                            Text("过滤口语语气词（呃/嗯/啊/那个/就是）")
                                .font(.system(size: 12.5))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Toggle(isOn: $state.keepInClipboard) {
                            Text("识别后保留在剪贴板")
                                .font(.system(size: 12.5))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Divider().opacity(0.5)

                        Toggle(isOn: $state.llmCorrectionEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("DeepSeek LLM 轻纠错（云端纯文本）")
                                    .font(.system(size: 12.5))
                                Text("自动跳过密码框与敏感 App；读取 ~/.config/voxtype/secrets.json，1.5s 超时自动回退")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        if state.llmCorrectionEnabled {
                            HStack {
                                Text("DeepSeek 模型")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: $state.llmModel) {
                                    Text("deepseek-flash (推荐)").tag("deepseek-flash")
                                    Text("deepseek-chat").tag("deepseek-chat")
                                    Text("deepseek-v4-pro").tag("deepseek-v4-pro")
                                }
                                .labelsHidden()
                                .frame(width: 185)
                            }
                        }
                    }
                }

                // Section 5: Permissions
                settingsSection(title: "系统权限", icon: "lock.shield") {
                    VStack(spacing: 8) {
                        permissionRow(
                            title: "麦克风权限",
                            subtitle: "用于本地采集语音输入",
                            authorized: state.micAuthorized,
                            actionTitle: "去开启",
                            action: { state.onRequestMicPermission?() }
                        )
                        Divider().opacity(0.5)
                        permissionRow(
                            title: "自动粘贴权限",
                            subtitle: "macOS 27.3 请在 System & App Protection Override 中勾选",
                            authorized: state.pasteAuthorized,
                            actionTitle: "打开设置",
                            action: { state.onRequestPastePermission?() }
                        )
                    }
                }
            }
            .padding(18)
        }
        .frame(width: 490, height: 610)
    }

    private func settingsSection<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 0.75)
                )
        }
    }

    private func permissionRow(title: String, subtitle: String, authorized: Bool, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if authorized {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                    Text("已授权")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
    }
}

final class SettingsWindowController: NSObject {
    private var window: NSWindow?

    func showWindow() {
        AppState.shared.refreshPermissions()
        AppState.shared.refreshMicrophones()
        AppState.shared.syncDictionary()
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsWindowView(state: AppState.shared))
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 490, height: 610),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = "Voxtype 设置"
            win.contentViewController = hosting
            win.isReleasedWhenClosed = false
            win.center()
            self.window = win
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
