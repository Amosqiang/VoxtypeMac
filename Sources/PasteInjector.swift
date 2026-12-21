import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum PasteOutcome {
    case pasted
    case copiedOnly
}

final class PasteInjector {
    static func canAutoPaste() -> Bool {
        // On macOS 27.3, check both CGPreflightPostEventAccess and AXIsProcessTrusted
        return CGPreflightPostEventAccess() || AXIsProcessTrusted()
    }

    static func requestAutoPastePermission() {
        // Trigger system registration in Privacy & Security -> System & App Protection Override / Accessibility
        CGRequestPostEventAccess()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func injectText(_ text: String, keepInClipboard: Bool) -> PasteOutcome {
        let pasteboard = NSPasteboard.general
        let previousString = keepInClipboard ? nil : pasteboard.string(forType: .string)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard canAutoPaste() else {
            return .copiedOnly
        }

        // Small delay so clipboard update settles before Cmd+V arrives at target app
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
            postCmdV()

            if !keepInClipboard, let prev = previousString {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                    if pasteboard.string(forType: .string) == text {
                        pasteboard.clearContents()
                        pasteboard.setString(prev, forType: .string)
                    }
                }
            }
        }

        return .pasted
    }

    private static func postCmdV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let vKeyCode = CGKeyCode(kVK_ANSI_V)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
