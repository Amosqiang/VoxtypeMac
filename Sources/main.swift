import AppKit
import AVFoundation
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    private let state = AppState.shared
    private let recorder = AudioRecorder()
    private let engine = Qwen3ASREngine()
    private let hud = HudOverlay()
    private let hotkeyManager = HotkeyManager()
    private let historyWindow = HistoryWindowController()
    private let settingsWindow = SettingsWindowController()

    private var isTranscribing = false
    private var currentTriggerModeLabel = "push_to_talk"
    private var currentFrontmostApp: String?
    private var currentHotwordSnapshot: HotwordContextSnapshot?
    private var idleUnloadTimer: Timer?
    private var pendingStopWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        VoxtypeLogger.shared.installCrashHandlers()
        VoxtypeLogger.shared.log("Voxtype launched")
        _ = AudioCacheStore.shared

        HistoryStore.shared.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.state.syncHistory()
            }
        }
        DictionaryStore.shared.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.state.syncDictionary()
            }
        }

        setupStatusBar()
        setupCallbacks()
        loadModel()

        if AudioRecorder.authorizationStatus() == .notDetermined {
            AudioRecorder.requestPermission { [weak self] _ in
                self?.state.refreshPermissions()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        idleUnloadTimer?.invalidate()
        VoxtypeLogger.shared.log("Voxtype terminating normally")
    }

    // MARK: - Idle Auto-Unload Timer (Saves ~830 MB RAM when not speaking)

    private func scheduleIdleUnload() {
        idleUnloadTimer?.invalidate()
        idleUnloadTimer = nil

        let mins = state.idleUnloadMinutes
        guard mins > 0 else { return }

        idleUnloadTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(mins * 60), repeats: false) { [weak self] _ in
            guard let self = self, !self.isTranscribing,
                  self.state.engineStatus == .ready else { return }
            self.engine.unload {
                if self.state.engineStatus == .ready {
                    self.state.engineStatus = .standby
                    self.updateStatusBarIcon(state: .standby)
                }
            }
        }
    }

    // MARK: - Native Clean Menu Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusBarIcon(state: .ready)
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        state.refreshPermissions()
        state.refreshMicrophones()
        state.syncHistory()
        rebuildMenu()
    }

    private func sfIcon(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        img?.isTemplate = true
        return img
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        // 1. Clean status header
        let statusTitle: String
        let statusSymbol: String
        switch state.engineStatus {
        case .ready:
            statusTitle = "Voxtype · 本地就绪"
            statusSymbol = "checkmark.circle"
        case .standby:
            statusTitle = "Voxtype · 节能待机（已释放内存）"
            statusSymbol = "moon.zzz"
        case .loading:
            statusTitle = "Voxtype · 正在加载模型…"
            statusSymbol = "hourglass"
        case .recordingHold:
            statusTitle = "正在录音（松开左 ⌥ 结束）"
            statusSymbol = "mic.fill"
        case .recordingToggle:
            statusTitle = "持续录音中（再按右 ⌥ 结束）"
            statusSymbol = "mic.fill"
        case .transcribing:
            statusTitle = "正在本地识别…"
            statusSymbol = "waveform"
        case .error(let msg):
            statusTitle = "状态异常：\(msg)"
            statusSymbol = "exclamationmark.triangle"
        }
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.image = sfIcon(statusSymbol)
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        let micInfoItem = NSMenuItem(title: "麦克风：\(state.activeMicName)", action: nil, keyEquivalent: "")
        micInfoItem.isEnabled = false
        menu.addItem(micInfoItem)

        menu.addItem(.separator())

        // 2. Primary daily actions
        let count = state.entries.count
        let historyTitle = count > 0 ? "查看语音历史… (\(count))" : "查看语音历史…"
        let historyItem = NSMenuItem(title: historyTitle, action: #selector(openHistory), keyEquivalent: "h")
        historyItem.target = self
        historyItem.image = sfIcon("clock.arrow.circlepath")
        menu.addItem(historyItem)

        if let latest = state.entries.first?.text, !latest.isEmpty {
            let preview = latest.count > 20 ? String(latest.prefix(20)) + "…" : latest
            let copyLastItem = NSMenuItem(title: "复制上次：\(preview)", action: #selector(copyLastText), keyEquivalent: "")
            copyLastItem.target = self
            copyLastItem.image = sfIcon("doc.on.doc")
            menu.addItem(copyLastItem)
        }

        menu.addItem(.separator())

        // 3. Compact Quick Preferences submenu
        let quickMenuItem = NSMenuItem(title: "快捷偏好", action: nil, keyEquivalent: "")
        quickMenuItem.image = sfIcon("slider.horizontal.3")
        let quickMenu = NSMenu()

        // Microphone quick picker
        let micParent = NSMenuItem(title: "录音麦克风", action: nil, keyEquivalent: "")
        let micSub = NSMenu()
        let defItem = NSMenuItem(title: "跟随系统默认", action: #selector(selectMic(_:)), keyEquivalent: "")
        defItem.target = self
        defItem.representedObject = ""
        defItem.state = state.selectedMicUID.isEmpty ? .on : .off
        micSub.addItem(defItem)
        if !state.availableMics.isEmpty {
            micSub.addItem(.separator())
            for dev in state.availableMics {
                let item = NSMenuItem(title: dev.name, action: #selector(selectMic(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = dev.uid
                item.state = (dev.uid == state.selectedMicUID) ? .on : .off
                micSub.addItem(item)
            }
        }
        micParent.submenu = micSub
        quickMenu.addItem(micParent)

        // HUD Position submenu
        let hudParent = NSMenuItem(title: "悬浮声波：\(state.hudPosition.label)", action: nil, keyEquivalent: "")
        let hudSub = NSMenu()
        for pos in HudPosition.allCases {
            let item = NSMenuItem(title: pos.label, action: #selector(selectHudPosition(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pos.rawValue
            item.state = (pos == state.hudPosition) ? .on : .off
            hudSub.addItem(item)
        }
        hudParent.submenu = hudSub
        quickMenu.addItem(hudParent)

        // Hotkey Scheme submenu
        let schemeParent = NSMenuItem(title: "快捷键方案", action: nil, keyEquivalent: "")
        let schemeSub = NSMenu()
        for scheme in [HotkeyScheme.dualOption, HotkeyScheme.rightOptionHold, HotkeyScheme.rightOptionToggle] {
            let item = NSMenuItem(title: scheme.displayName, action: #selector(selectScheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = scheme.rawValue
            item.state = (scheme == state.hotkeyScheme) ? .on : .off
            schemeSub.addItem(item)
        }
        schemeParent.submenu = schemeSub
        quickMenu.addItem(schemeParent)

        // Language submenu
        let langLabel: String
        switch state.language {
        case "zh": langLabel = "中文优先"
        case "en": langLabel = "纯英文"
        default: langLabel = "中英自动"
        }
        let langParent = NSMenuItem(title: "识别语言：\(langLabel)", action: nil, keyEquivalent: "")
        let langSub = NSMenu()
        for (code, label) in [
            ("auto", "中英混合自动 (推荐)"),
            ("zh", "中文优先 (Chinese)"),
            ("en", "纯英文 (English)")
        ] {
            let item = NSMenuItem(title: label, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = code
            item.state = (code == state.language) ? .on : .off
            langSub.addItem(item)
        }
        langParent.submenu = langSub
        quickMenu.addItem(langParent)

        quickMenu.addItem(.separator())

        let fillerItem = NSMenuItem(title: "过滤口语语气词", action: #selector(toggleFillers), keyEquivalent: "")
        fillerItem.target = self
        fillerItem.state = state.removeFillers ? .on : .off
        quickMenu.addItem(fillerItem)

        let clipItem = NSMenuItem(title: "识别后保留在剪贴板", action: #selector(toggleKeepClipboard), keyEquivalent: "")
        clipItem.target = self
        clipItem.state = state.keepInClipboard ? .on : .off
        quickMenu.addItem(clipItem)

        quickMenuItem.submenu = quickMenu
        menu.addItem(quickMenuItem)

        // Settings Window (contains Microphone, Personal Dictionary, Idle Unload, Launch at Login)
        let settingsItem = NSMenuItem(title: "设置与词典…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = sfIcon("gearshape")
        menu.addItem(settingsItem)

        if !state.micAuthorized || !state.pasteAuthorized {
            menu.addItem(.separator())
            if !state.micAuthorized {
                let micItem = NSMenuItem(title: "需要授权麦克风…", action: #selector(requestMicPermission), keyEquivalent: "")
                micItem.target = self
                micItem.image = sfIcon("mic.slash")
                menu.addItem(micItem)
            }
            if !state.pasteAuthorized {
                let pasteItem = NSMenuItem(title: "需要授权自动粘贴…", action: #selector(requestPastePermission), keyEquivalent: "")
                pasteItem.target = self
                pasteItem.image = sfIcon("hand.raised")
                menu.addItem(pasteItem)
            }
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Voxtype", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        quitItem.image = sfIcon("power")
        menu.addItem(quitItem)
    }

    private func updateStatusBarIcon(state status: EngineStatus) {
        guard let button = statusItem.button else { return }

        let size = NSSize(width: 18, height: 18)
        let isTemplate: Bool
        let accentColor: NSColor

        switch status {
        case .recordingHold:
            isTemplate = false
            accentColor = NSColor(srgbRed: 1.0, green: 0.28, blue: 0.40, alpha: 1.0)
        case .recordingToggle:
            isTemplate = false
            accentColor = NSColor(srgbRed: 0.05, green: 0.85, blue: 0.68, alpha: 1.0)
        case .transcribing:
            isTemplate = false
            accentColor = NSColor(srgbRed: 0.28, green: 0.78, blue: 1.0, alpha: 1.0)
        default:
            isTemplate = true
            accentColor = NSColor.labelColor
        }

        let image = NSImage(size: size, flipped: false) { rect in
            let heights: [CGFloat] = [5.0, 10.0, 14.0, 9.0, 5.5]
            let barW: CGFloat = 1.85
            let gap: CGFloat = 1.65
            let totalW = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
            let startX = (rect.width - totalW) / 2.0

            accentColor.setFill()
            for (i, h) in heights.enumerated() {
                let x = startX + CGFloat(i) * (barW + gap)
                let y = (rect.height - h) / 2.0
                let path = NSBezierPath(
                    roundedRect: NSRect(x: x, y: y, width: barW, height: h),
                    xRadius: barW / 2.0,
                    yRadius: barW / 2.0
                )
                path.fill()
            }
            return true
        }
        image.isTemplate = isTemplate
        button.image = image
    }

    // MARK: - Wiring & Model Lifecycle

    private func setupCallbacks() {
        hud.position = state.hudPosition
        hotkeyManager.scheme = state.hotkeyScheme

        state.onHotkeySchemeChanged = { [weak self] scheme in
            self?.hotkeyManager.scheme = scheme
        }
        state.onHudPositionChanged = { [weak self] pos in
            self?.hud.position = pos
        }
        state.onLanguageChanged = { [weak self] lang in
            self?.engine.setLanguage(lang)
        }
        state.onIdleUnloadChanged = { [weak self] _ in
            self?.scheduleIdleUnload()
        }
        state.onOpenHistory = { [weak self] in
            self?.historyWindow.showWindow()
        }
        state.onRequestMicPermission = { [weak self] in
            self?.requestMicPermission()
        }
        state.onRequestPastePermission = { [weak self] in
            self?.requestPastePermission()
        }
        state.onQuit = {
            NSApp.terminate(nil)
        }

        recorder.onAudioLevel = { [weak self] level in
            self?.hud.updateAudioLevel(level)
        }

        hotkeyManager.onStartRecording = { [weak self] kind in
            self?.startRecording(kind: kind)
        }
        hotkeyManager.onStopRecording = { [weak self] in
            self?.scheduleStopRecording()
        }
        hotkeyManager.onCancelRecording = { [weak self] silent in
            self?.cancelRecording(silent: silent)
        }
        hotkeyManager.start()
    }

    private func loadModel() {
        guard let modelDir = Qwen3ASREngine.resolveModelDirectory() else {
            state.engineStatus = .error("缺少模型文件")
            hud.show(.notice("请先运行 scripts/setup_deps.sh 下载模型"))
            VoxtypeLogger.shared.log("Qwen3-ASR-1.7B-4bit model not found in Application Support or bundle")
            return
        }

        state.engineStatus = .loading
        hud.show(.loading)
        engine.configureAndLoad(modelDir: modelDir, language: state.language) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.state.engineStatus = .ready
                self.updateStatusBarIcon(state: .ready)
                self.hud.show(.done)
                self.scheduleIdleUnload()
            case .failure(let err):
                self.state.engineStatus = .error("模型加载失败")
                self.hud.show(.notice(err.localizedDescription))
            }
        }
    }

    private func startRecording(kind: RecordingTriggerKind) {
        pendingStopWorkItem?.cancel()
        pendingStopWorkItem = nil

        guard !isTranscribing else {
            hotkeyManager.syncRecordingStopped()
            return
        }
        guard engine.isConfigured else {
            hotkeyManager.syncRecordingStopped()
            hud.show(.notice("模型初始化中…"))
            return
        }

        let micStatus = AudioRecorder.authorizationStatus()
        if micStatus == .notDetermined {
            hotkeyManager.syncRecordingStopped()
            AudioRecorder.requestPermission { [weak self] granted in
                self?.state.refreshPermissions()
                if !granted {
                    self?.hud.show(.notice("请开启麦克风权限"))
                }
            }
            return
        } else if micStatus != .authorized {
            hotkeyManager.syncRecordingStopped()
            hud.show(.notice("麦克风未授权"))
            return
        }

        // Cancel idle unload and pre-warm model in parallel while user speaks (0ms perceived wait!)
        idleUnloadTimer?.invalidate()
        engine.ensureLoadedInBackground()

        // Capture lightweight frontmost app / window context before recording starts
        let ctx = DictionaryStore.captureFrontmostContext()
        currentFrontmostApp = ctx.appName
        currentHotwordSnapshot = DictionaryStore.shared.buildHotwordSnapshot(
            frontmostApp: ctx.appName,
            windowTitle: ctx.windowTitle
        )
        AudioCacheStore.shared.handleRecordingStarted()

        do {
            try recorder.start(preferredDeviceUID: state.selectedMicUID)
            let isLocked = (kind == .toggle)
            currentTriggerModeLabel = isLocked ? "toggle" : "push_to_talk"
            let status: EngineStatus = isLocked ? .recordingToggle : .recordingHold
            state.engineStatus = status
            updateStatusBarIcon(state: status)
            hud.show(.listening(locked: isLocked), delay: isLocked ? 0 : 0.09)
        } catch {
            hotkeyManager.syncRecordingStopped()
            hud.show(.notice("录音启动失败"))
            scheduleIdleUnload()
        }
    }

    private func cancelRecording(silent: Bool) {
        pendingStopWorkItem?.cancel()
        pendingStopWorkItem = nil
        _ = recorder.stop()
        state.engineStatus = engine.isLoaded ? .ready : .standby
        updateStatusBarIcon(state: state.engineStatus)
        hud.show(.hidden)
        scheduleIdleUnload()
    }

    private func scheduleStopRecording() {
        pendingStopWorkItem?.cancel()
        pendingStopWorkItem = nil

        // Give both Push-to-Talk (110ms) and Toggle (100ms) a trailing buffer
        // so quiet trailing syllables and consonants in the audio buffer aren't clipped.
        let tailDelay: TimeInterval = (currentTriggerModeLabel == "push_to_talk") ? 0.11 : 0.10
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingStopWorkItem = nil
            self.stopRecordingAndTranscribe()
        }
        pendingStopWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + tailDelay, execute: item)
    }

    private func stopRecordingAndTranscribe() {
        let (samples, duration) = recorder.stop()
        let appNameUsed = currentFrontmostApp
        let hotwordSnap = currentHotwordSnapshot

        if duration < 0.22 || samples.count < 3000 {
            let shortMetrics = AudioProcessor.analyze(samples, sampleRate: 16000)
            VoxtypeLogger.shared.log(String(
                format: "Speech gate drop: durationSec=%.2f peakDb=%.1f rmsDb=%.1f noiseFloorDb=%.1f dropReason=too_short samples=%d",
                duration, shortMetrics.peakDb, shortMetrics.rmsDb, shortMetrics.noiseFloorDb, samples.count
            ))
            state.engineStatus = engine.isLoaded ? .ready : .standby
            updateStatusBarIcon(state: state.engineStatus)
            hud.show(.hidden)
            scheduleIdleUnload()
            return
        }

        let gate = AudioProcessor.evaluateSpeechGate(samples, sampleRate: 16000)
        guard gate.passed else {
            let m = gate.metrics
            let reason = gate.dropReason ?? "unknown"
            VoxtypeLogger.shared.log(String(
                format: "Speech gate drop: durationSec=%.2f peakDb=%.1f rmsDb=%.1f noiseFloorDb=%.1f dropReason=%@",
                duration, m.peakDb, m.rmsDb, m.noiseFloorDb, reason
            ))
            AudioCacheStore.shared.recordDroppedClip(
                samples: samples,
                sampleRate: 16000,
                metrics: m,
                dropReason: reason,
                frontmostApp: appNameUsed,
                modelVariant: Qwen3ASREngine.modelVariant
            )
            state.engineStatus = engine.isLoaded ? .ready : .standby
            updateStatusBarIcon(state: state.engineStatus)
            hud.show(.notice("未检测到语音"), noticeDuration: 0.9)
            scheduleIdleUnload()
            return
        }

        isTranscribing = true
        state.engineStatus = .transcribing
        updateStatusBarIcon(state: .transcribing)
        hud.show(.transcribing)

        let modeUsed = currentTriggerModeLabel
        let langUsed = state.language

        engine.transcribe(samples: samples, sampleRate: 16000, hotwordSnapshot: hotwordSnap) { [weak self] rawText, elapsed, metrics in
            guard let self = self else { return }
            self.isTranscribing = false
            self.state.engineStatus = .ready
            self.updateStatusBarIcon(state: .ready)
            self.scheduleIdleUnload()

            guard let raw = rawText, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                VoxtypeLogger.shared.log(String(
                    format: "Transcribe returned empty: durationSec=%.2f peakDb=%.1f rmsDb=%.1f noiseFloorDb=%.1f agcGainDb=%.1f",
                    duration, metrics.peakDb, metrics.rmsDb, metrics.noiseFloorDb, metrics.agcGainDb
                ))
                self.hud.show(.hidden)
                return
            }

            let cleaned = TextCleaner.clean(
                raw,
                removeFillers: self.state.removeFillers,
                hotwordContext: hotwordSnap?.prompt,
                dictionaryTargets: hotwordSnap?.terms
            )
            if cleaned.isEmpty {
                self.hud.show(.hidden)
                return
            }

            let inferMs = Int(elapsed * 1000)
            let entryId = UUID()
            HistoryStore.shared.add(
                id: entryId,
                text: cleaned,
                rawText: raw,
                durationSec: duration,
                inferMs: inferMs,
                language: langUsed,
                mode: modeUsed,
                peakDb: metrics.peakDb,
                rmsDb: metrics.rmsDb,
                noiseFloorDb: metrics.noiseFloorDb,
                agcGainDb: metrics.agcGainDb,
                frontmostApp: appNameUsed,
                hotwordSnapshot: hotwordSnap?.terms,
                modelVariant: Qwen3ASREngine.modelVariant
            )
            AudioCacheStore.shared.store(id: entryId, samples: samples, sampleRate: 16000)

            let outcome = PasteInjector.injectText(cleaned, keepInClipboard: self.state.keepInClipboard)

            switch outcome {
            case .pasted:
                self.hud.show(.done)
            case .copiedOnly:
                self.hud.show(.notice("已复制 · ⌘V 粘贴"))
            }
        }
    }

    // MARK: - Menu Actions

    @objc private func openHistory() {
        historyWindow.showWindow()
    }

    @objc private func openSettings() {
        settingsWindow.showWindow()
    }

    @objc private func copyLastText() {
        guard let latest = state.entries.first?.text, !latest.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(latest, forType: .string)
        hud.show(.done)
    }

    @objc private func selectMic(_ sender: NSMenuItem) {
        if let uid = sender.representedObject as? String {
            state.selectedMicUID = uid
        }
    }

    @objc private func selectHudPosition(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let pos = HudPosition(rawValue: raw) {
            state.hudPosition = pos
        }
    }

    @objc private func selectScheme(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let scheme = HotkeyScheme(rawValue: raw) {
            state.hotkeyScheme = scheme
        }
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        if let code = sender.representedObject as? String {
            state.language = code
        }
    }

    @objc private func toggleFillers() {
        state.removeFillers.toggle()
    }

    @objc private func toggleKeepClipboard() {
        state.keepInClipboard.toggle()
    }

    @objc private func requestMicPermission() {
        if AudioRecorder.authorizationStatus() == .notDetermined {
            AudioRecorder.requestPermission { [weak self] _ in
                self?.state.refreshPermissions()
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func requestPastePermission() {
        PasteInjector.requestAutoPastePermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
