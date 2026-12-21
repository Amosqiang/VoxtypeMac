import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum PasteOutcome {
    case pasted
    case copiedOnly
}

final class PasteInjector {
    private struct PasteboardSnapshot {
        let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

        static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
            let capturedItems: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).compactMap { item in
                var pairs: [(NSPasteboard.PasteboardType, Data)] = []
                for type in item.types {
                    if let data = item.data(forType: type) {
                        pairs.append((type, data))
                    }
                }
                return pairs.isEmpty ? nil : pairs
            }
            return PasteboardSnapshot(items: capturedItems)
        }

        func restore(to pasteboard: NSPasteboard) {
            pasteboard.clearContents()
            guard !items.isEmpty else { return }
            let restoredItems: [NSPasteboardItem] = items.map { pairs in
                let newItem = NSPasteboardItem()
                for (type, data) in pairs {
                    newItem.setData(data, forType: type)
                }
                return newItem
            }
            pasteboard.writeObjects(restoredItems)
        }
    }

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
        let snapshot = keepInClipboard ? nil : PasteboardSnapshot.capture(from: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        guard canAutoPaste() else {
            return .copiedOnly
        }

        // Small delay so clipboard update settles before Cmd+V arrives at target app
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
            postCmdV()

            if !keepInClipboard, let snapshot {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                    if pasteboard.changeCount == injectedChangeCount {
                        snapshot.restore(to: pasteboard)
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
