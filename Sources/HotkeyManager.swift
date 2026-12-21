import AppKit
import Carbon.HIToolbox
import Foundation

enum HotkeyScheme: String {
    case dualOption = "dual_option"
    case rightOptionHold = "right_option_hold"
    case rightOptionToggle = "right_option_toggle"

    var displayName: String {
        switch self {
        case .dualOption: return "双 Option：左 ⌥ 按住说 / 右 ⌥ 开关（默认）"
        case .rightOptionHold: return "仅右 ⌥：按住说话"
        case .rightOptionToggle: return "仅右 ⌥：单击开关"
        }
    }

    var shortHint: String {
        switch self {
        case .dualOption: return "左 ⌥ 按住说话 · 右 ⌥ 单击开关 · ESC 取消"
        case .rightOptionHold: return "按住右 ⌥ 说话，松开上屏 · ESC 取消"
        case .rightOptionToggle: return "按右 ⌥ 开始/结束录音 · ESC 取消"
        }
    }
}

enum RecordingTriggerKind {
    case pushToTalk
    case toggle
}

final class HotkeyManager {
    var scheme: HotkeyScheme = .dualOption

    var onStartRecording: ((RecordingTriggerKind) -> Void)?
    var onStopRecording: (() -> Void)?
    var onCancelRecording: ((Bool) -> Void)? // silent: Bool

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var localKeyDownMonitor: Any?

    private var leftOptionHeld = false
    private var leftChordUsed = false
    private var rightOptionHeld = false
    private var rightChordUsed = false

    private var activeKind: RecordingTriggerKind? = nil

    func start() {
        stop()

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
        }
        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
            return event
        }
    }

    func stop() {
        for monitor in [globalFlagsMonitor, localFlagsMonitor, globalKeyDownMonitor, localKeyDownMonitor] {
            if let m = monitor {
                NSEvent.removeMonitor(m)
            }
        }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalKeyDownMonitor = nil
        localKeyDownMonitor = nil
        resetState()
    }

    func syncRecordingStopped() {
        activeKind = nil
    }

    private func resetState() {
        leftOptionHeld = false
        leftChordUsed = false
        rightOptionHeld = false
        rightChordUsed = false
        activeKind = nil
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let code = event.keyCode
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let otherModifiersPresent = flags.contains(.command) || flags.contains(.control) || flags.contains(.shift)

        // If another modifier is pressed while holding either Option, treat as chord and cancel silently
        if otherModifiersPresent {
            if leftOptionHeld {
                leftChordUsed = true
                if activeKind == .pushToTalk {
                    activeKind = nil
                    DispatchQueue.main.async { self.onCancelRecording?(true) }
                }
            }
            if rightOptionHeld {
                rightChordUsed = true
                if activeKind == .pushToTalk {
                    activeKind = nil
                    DispatchQueue.main.async { self.onCancelRecording?(true) }
                }
            }
            return
        }

        let optionDown = flags.contains(.option)

        // Left Option (keyCode 58)
        if code == UInt16(kVK_Option) {
            guard scheme == .dualOption else { return }

            if optionDown && !leftOptionHeld {
                leftOptionHeld = true
                leftChordUsed = false
                // Only start push-to-talk if not already recording
                if activeKind == nil {
                    activeKind = .pushToTalk
                    DispatchQueue.main.async { self.onStartRecording?(.pushToTalk) }
                }
            } else if !optionDown && leftOptionHeld {
                leftOptionHeld = false
                if leftChordUsed {
                    leftChordUsed = false
                    return
                }
                if activeKind == .pushToTalk {
                    activeKind = nil
                    DispatchQueue.main.async { self.onStopRecording?() }
                }
            }
            return
        }

        // Right Option (keyCode 61)
        if code == UInt16(kVK_RightOption) {
            if optionDown && !rightOptionHeld {
                rightOptionHeld = true
                rightChordUsed = false

                if scheme == .rightOptionHold {
                    if activeKind == nil {
                        activeKind = .pushToTalk
                        DispatchQueue.main.async { self.onStartRecording?(.pushToTalk) }
                    }
                }
            } else if !optionDown && rightOptionHeld {
                rightOptionHeld = false
                if rightChordUsed {
                    rightChordUsed = false
                    return
                }

                switch scheme {
                case .dualOption, .rightOptionToggle:
                    if activeKind == .toggle {
                        activeKind = nil
                        DispatchQueue.main.async { self.onStopRecording?() }
                    } else if activeKind == nil {
                        activeKind = .toggle
                        DispatchQueue.main.async { self.onStartRecording?(.toggle) }
                    }
                case .rightOptionHold:
                    if activeKind == .pushToTalk {
                        activeKind = nil
                        DispatchQueue.main.async { self.onStopRecording?() }
                    }
                }
            }
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        // ESC cancels any active recording
        if event.keyCode == UInt16(kVK_Escape) && activeKind != nil {
            activeKind = nil
            leftOptionHeld = false
            rightOptionHeld = false
            DispatchQueue.main.async { self.onCancelRecording?(false) }
            return
        }

        // Pressing any regular key while holding Left/Right Option means it's a normal shortcut
        if leftOptionHeld {
            leftChordUsed = true
            if activeKind == .pushToTalk {
                activeKind = nil
                DispatchQueue.main.async { self.onCancelRecording?(true) }
            }
        }
        if rightOptionHeld {
            rightChordUsed = true
            if activeKind == .pushToTalk {
                activeKind = nil
                DispatchQueue.main.async { self.onCancelRecording?(true) }
            }
        }
    }
}
