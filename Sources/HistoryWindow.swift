import AppKit
import SwiftUI

struct HistoryWindowView: View {
    @ObservedObject var state: AppState
    var onExport: ([TranscriptEntry]) -> Void

    @State private var editingEntry: TranscriptEntry? = nil
    @State private var correctionDraft: String = ""

    private var filteredEntries: [TranscriptEntry] {
        let q = state.historySearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return state.entries }
        return state.entries.filter {
            $0.text.localizedCaseInsensitiveContains(q)
                || ($0.correctedText?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("搜索历史语音内容…", text: $state.historySearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !state.historySearchText.isEmpty {
                        Button(action: { state.historySearchText = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text("共 \(filteredEntries.count) 条")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button(action: { onExport(filteredEntries) }) {
                    Label("导出", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .medium))
                }
                .controlSize(.regular)
                .disabled(filteredEntries.isEmpty)

                Button(role: .destructive, action: confirmClearAll) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .controlSize(.regular)
                .disabled(state.entries.isEmpty)
                .help("清空全部历史记录")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if filteredEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(state.entries.isEmpty ? "暂无语音识别历史记录" : "未找到匹配的记录")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredEntries) { entry in
                            historyRow(entry)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .sheet(item: $editingEntry) { entry in
            correctionSheet(for: entry)
        }
    }

    private func historyRow(_ entry: TranscriptEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(formatTime(entry.timestamp))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Text("\(String(format: "%.1fs", entry.durationSec)) · \(entry.inferMs)ms")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(Capsule())

                if let appName = entry.frontmostApp, !appName.isEmpty {
                    Text(appName)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(Capsule())
                        .lineLimit(1)
                }

                if let rmsDb = entry.rmsDb {
                    Text(String(format: "%.0fdB", rmsDb))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }

                if entry.postCorrected == true && entry.llmText != nil {
                    Text("AI纠错")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.blue)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.10))
                        .clipShape(Capsule())
                }

                if entry.correctedText != nil {
                    Text("已标记")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.12))
                        .clipShape(Capsule())
                }

                Spacer()

                Button(action: {
                    correctionDraft = entry.correctedText ?? entry.text
                    editingEntry = entry
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: "pencil")
                        Text("修正")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("修正并标记样本（同步归档本地音频以便后续 A/B 基准测试）")

                Button(action: { copyEntry(entry) }) {
                    HStack(spacing: 3) {
                        Image(systemName: state.copiedEntryId == entry.id ? "checkmark" : "doc.on.doc")
                        Text(state.copiedEntryId == entry.id ? "已复制" : "复制")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(state.copiedEntryId == entry.id ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)

                Button(action: { HistoryStore.shared.delete(id: entry.id) }) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }

            Text(entry.text)
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let corrected = entry.correctedText, !corrected.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.green)
                        .padding(.top, 2)
                    Text(corrected)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func correctionSheet(for entry: TranscriptEntry) -> some View {
        let hasAudio = AudioCacheStore.shared.hasCachedAudio(for: entry.id)
        return VStack(alignment: .leading, spacing: 12) {
            Text("修正并标记样本")
                .font(.system(size: 15, weight: .semibold))

            Text(hasAudio
                 ? "将保存参考真值并将对应本地音频归档至 AudioCache/flagged/，用于后续准确率 A/B 基准。"
                 : "该记录暂无本地缓存音频（旧记录或已轮转），仍会保存参考真值 correctedText。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            Text("原识别结果：\(entry.text)")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .lineLimit(3)

            TextEditor(text: $correctionDraft)
                .font(.system(size: 13))
                .frame(minHeight: 90, maxHeight: 160)
                .padding(4)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                )

            HStack {
                Spacer()
                Button("取消") {
                    editingEntry = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("保存并标记") {
                    let trimmed = correctionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let updated = HistoryStore.shared.updateCorrection(id: entry.id, correctedText: trimmed),
                       !trimmed.isEmpty {
                        AudioCacheStore.shared.flagCorrectedEntry(updated, correctedText: trimmed)
                    }
                    editingEntry = nil
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 440)
    }

    private func formatTime(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = Calendar.current.isDateInToday(date) ? "今天 HH:mm:ss" : "MM-dd HH:mm:ss"
        return df.string(from: date)
    }

    private func copyEntry(_ entry: TranscriptEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.correctedText ?? entry.text, forType: .string)
        state.copiedEntryId = entry.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if state.copiedEntryId == entry.id { state.copiedEntryId = nil }
        }
    }

    private func confirmClearAll() {
        let alert = NSAlert()
        alert.messageText = "确认清空所有语音历史记录？"
        alert.informativeText = "此操作不可恢复，如需备份请先点击「导出」。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            HistoryStore.shared.clearAll()
        }
    }
}

final class HistoryWindowController: NSObject {
    private var window: NSWindow?

    func showWindow() {
        if window == nil {
            let view = HistoryWindowView(state: AppState.shared) { [weak self] items in
                self?.exportItems(items)
            }
            let hosting = NSHostingController(rootView: view)
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 480),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = "Voxtype 语音历史记录"
            win.contentViewController = hosting
            win.minSize = NSSize(width: 500, height: 360)
            win.isReleasedWhenClosed = false
            win.center()
            self.window = win
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func exportItems(_ items: [TranscriptEntry]) {
        guard !items.isEmpty, let win = self.window else { return }

        let panel = NSSavePanel()
        panel.title = "导出语音识别历史记录"
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmm"
        panel.nameFieldStringValue = "Voxtype_历史记录_\(df.string(from: Date())).md"

        let popup = NSPopUpButton(frame: NSRect(x: 74, y: 5, width: 210, height: 26), pullsDown: false)
        popup.addItems(withTitles: ["Markdown (.md)", "纯文本 (.txt)", "JSON (.json)"])
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        let label = NSTextField(labelWithString: "导出格式：")
        label.frame = NSRect(x: 0, y: 8, width: 70, height: 20)
        acc.addSubview(label)
        acc.addSubview(popup)
        panel.accessoryView = acc

        panel.beginSheetModal(for: win) { response in
            guard response == .OK, var url = panel.url else { return }
            let ext: String
            let data: Data?
            switch popup.indexOfSelectedItem {
            case 1:
                ext = "txt"
                data = HistoryStore.shared.exportPlainText(items: items).data(using: .utf8)
            case 2:
                ext = "json"
                data = HistoryStore.shared.exportJSON(items: items)
            default:
                ext = "md"
                data = HistoryStore.shared.exportMarkdown(items: items).data(using: .utf8)
            }
            if url.pathExtension.lowercased() != ext {
                url = url.deletingPathExtension().appendingPathExtension(ext)
            }
            if let data = data {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
