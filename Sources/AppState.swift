import AppKit
import AVFoundation
import Combine
import Foundation
import ServiceManagement

enum HudPosition: String, CaseIterable {
    case topNotch = "top_notch"
    case bottom = "bottom"
    case hidden = "hidden"

    var label: String {
        switch self {
        case .topNotch: return "顶部灵动岛"
        case .bottom: return "屏幕底部"
        case .hidden: return "关闭"
        }
    }
}

enum EngineStatus: Equatable {
    case loading
    case ready
    case standby // Model unloaded while idle (~30 MB RAM), reloads automatically on keypress
    case recordingHold
    case recordingToggle
    case transcribing
    case error(String)
}

final class AppState: ObservableObject {
    static let shared = AppState()

    private let defaults = UserDefaults.standard

    @Published var engineStatus: EngineStatus = .loading
    @Published var entries: [TranscriptEntry] = []
    @Published var dictionaryRules: [DictionaryRule] = []
    @Published var availableMics: [AudioInputDevice] = []
    @Published var micAuthorized: Bool = false
    @Published var pasteAuthorized: Bool = false
    @Published var copiedEntryId: UUID? = nil
    @Published var historySearchText: String = ""
    @Published var newRuleAliases: String = ""
    @Published var newRuleTarget: String = ""

    @Published var hotkeyScheme: HotkeyScheme {
        didSet {
            defaults.set(hotkeyScheme.rawValue, forKey: "hotkeyScheme")
            onHotkeySchemeChanged?(hotkeyScheme)
        }
    }

    @Published var hudPosition: HudPosition {
        didSet {
            defaults.set(hudPosition.rawValue, forKey: "hudPosition")
            onHudPositionChanged?(hudPosition)
        }
    }

    @Published var language: String {
        didSet {
            defaults.set(language, forKey: "language")
            if oldValue != language {
                onLanguageChanged?(language)
            }
        }
    }

    /// Empty string means follow macOS system default input device
    @Published var selectedMicUID: String {
        didSet {
            defaults.set(selectedMicUID, forKey: "selectedMicUID")
        }
    }

    /// Minutes of inactivity before unloading ONNX model (0 = keep loaded forever)
    @Published var idleUnloadMinutes: Int {
        didSet {
            defaults.set(idleUnloadMinutes, forKey: "idleUnloadMinutes")
            onIdleUnloadChanged?(idleUnloadMinutes)
        }
    }

    @Published var removeFillers: Bool {
        didSet { defaults.set(removeFillers, forKey: "removeFillers") }
    }

    @Published var keepInClipboard: Bool {
        didSet { defaults.set(keepInClipboard, forKey: "keepInClipboard") }
    }

    @Published var preferredModelVariant: ASRModelVariant {
        didSet {
            defaults.set(preferredModelVariant.rawValue, forKey: "preferredModelVariant")
            if oldValue != preferredModelVariant {
                onModelVariantChanged?(preferredModelVariant)
            }
        }
    }

    @Published var llmCorrectionEnabled: Bool {
        didSet { defaults.set(llmCorrectionEnabled, forKey: "llmCorrectionEnabled") }
    }

    @Published var llmModel: String {
        didSet { defaults.set(llmModel, forKey: "llmModel") }
    }

    @Published var launchAtLogin: Bool = false

    var onHotkeySchemeChanged: ((HotkeyScheme) -> Void)?
    var onHudPositionChanged: ((HudPosition) -> Void)?
    var onLanguageChanged: ((String) -> Void)?
    var onModelVariantChanged: ((ASRModelVariant) -> Void)?
    var onIdleUnloadChanged: ((Int) -> Void)?
    var onOpenHistory: (() -> Void)?
    var onRequestMicPermission: (() -> Void)?
    var onRequestPastePermission: (() -> Void)?
    var onQuit: (() -> Void)?

    private init() {
        self.hotkeyScheme = HotkeyScheme(rawValue: defaults.string(forKey: "hotkeyScheme") ?? "") ?? .dualOption
        self.hudPosition = HudPosition(rawValue: defaults.string(forKey: "hudPosition") ?? "") ?? .topNotch
        if defaults.integer(forKey: "qwen3MigratedVersion") < 1 {
            let storedLang = defaults.string(forKey: "language")
            if storedLang == nil || storedLang == "zh" {
                self.language = "auto"
                defaults.set("auto", forKey: "language")
            } else {
                self.language = storedLang!
            }
            defaults.set(1, forKey: "qwen3MigratedVersion")
        } else {
            self.language = defaults.string(forKey: "language") ?? "auto"
        }
        self.selectedMicUID = defaults.string(forKey: "selectedMicUID") ?? ""
        self.idleUnloadMinutes = defaults.object(forKey: "idleUnloadMinutes") == nil ? 10 : defaults.integer(forKey: "idleUnloadMinutes")
        self.removeFillers = defaults.object(forKey: "removeFillers") == nil ? true : defaults.bool(forKey: "removeFillers")
        self.keepInClipboard = defaults.object(forKey: "keepInClipboard") == nil ? true : defaults.bool(forKey: "keepInClipboard")
        self.preferredModelVariant = ASRModelVariant(rawValue: defaults.string(forKey: "preferredModelVariant") ?? "") ?? .qwen3_8bit
        self.llmCorrectionEnabled = defaults.object(forKey: "llmCorrectionEnabled") == nil ? true : defaults.bool(forKey: "llmCorrectionEnabled")
        self.llmModel = defaults.string(forKey: "llmModel") ?? "deepseek-flash"
        self.entries = HistoryStore.shared.entries
        self.dictionaryRules = DictionaryStore.shared.rules
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        refreshMicrophones()
        refreshPermissions()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            VoxtypeLogger.shared.log("SMAppService launchAtLogin error: \(error.localizedDescription)")
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func refreshMicrophones() {
        availableMics = AudioDeviceManager.listInputDevices()
    }

    var activeMicName: String {
        AudioDeviceManager.activeDeviceDisplayName(preferredUID: selectedMicUID)
    }

    func refreshPermissions() {
        micAuthorized = AudioRecorder.authorizationStatus() == .authorized
        pasteAuthorized = PasteInjector.canAutoPaste()
    }

    func syncHistory() {
        entries = HistoryStore.shared.entries
    }

    func syncDictionary() {
        dictionaryRules = DictionaryStore.shared.rules
    }
}
