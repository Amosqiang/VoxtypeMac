import AppKit
import Foundation

enum HudState {
    case hidden
    case loading
    case listening(locked: Bool)
    case transcribing
    case done
    case notice(String)
}

/// High-contrast Dynamic Island / Notch-style voice-reactive spectrum visualizer.
/// - Pure jet-black capsule fused seamlessly into the top notch/menu bar edge (never blocks bottom chat/editor input!)
/// - Vivid color gradient spectrum bars:
///   - Push-to-Talk (Left Option): Electric Coral -> Rose -> Warm Amber
///   - Toggle Locked (Right Option): Neon Emerald -> Cyan -> Electric Blue
/// - Completely flat dim dots when silent so you instantly know if mic/headset isn't picking up audio.
private final class DynamicWaveView: NSView {
    enum Mode {
        case idle
        case waveform(locked: Bool)
        case thinking
        case checkmark
    }

    var mode: Mode = .idle {
        didSet { needsDisplay = true }
    }

    private let barCount = 13
    private var history: [CGFloat] = Array(repeating: 0.0, count: 13)
    private var currentLevel: CGFloat = 0.0
    private var phase: CGFloat = 0

    func pushLevel(_ level: Float) {
        let clamped = CGFloat(min(1.0, max(0.0, level)))
        currentLevel = clamped
        history.removeFirst()
        history.append(clamped)
        needsDisplay = true
    }

    func tickPhase() {
        phase += 0.24
        currentLevel *= 0.88
        needsDisplay = true
    }

    func resetLevels() {
        history = Array(repeating: 0.0, count: barCount)
        currentLevel = 0.0
        phase = 0
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        switch mode {
        case .idle:
            return

        case .waveform(let locked):
            // Vibrant mode status indicator dot on left
            let dotSize: CGFloat = 6.5
            let dotX: CGFloat = 14.0
            let dotY = (bounds.height - dotSize) / 2.0
            let pulse = 0.72 + 0.28 * (0.5 + 0.5 * sin(phase * 1.1))

            let primaryAccent = locked
                ? NSColor(srgbRed: 0.05, green: 0.88, blue: 0.68, alpha: pulse)   // Neon Emerald-Cyan (Toggle)
                : NSColor(srgbRed: 1.00, green: 0.28, blue: 0.40, alpha: pulse)   // Electric Coral-Red (Hold)

            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 6.0, color: primaryAccent.withAlphaComponent(0.75).cgColor)
            primaryAccent.setFill()
            NSBezierPath(ovalIn: NSRect(x: dotX, y: dotY, width: dotSize, height: dotSize)).fill()
            ctx.restoreGState()

            // 13 high-contrast vibrant gradient spectrum bars
            let barW: CGFloat = 3.0
            let gap: CGFloat = 3.2
            let totalWaveW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
            let startX = 28.0 + ((bounds.width - 38.0) - totalWaveW) / 2.0
            let minH: CGFloat = 3.5
            let maxH: CGFloat = bounds.height - 9.0
            let midIdx = CGFloat(barCount - 1) / 2.0

            for i in 0..<barCount {
                let normPos = CGFloat(i) / CGFloat(barCount - 1) // 0.0 ... 1.0
                let distFromCenter = abs(CGFloat(i) - midIdx) / midIdx
                let bellEnvelope = 1.0 - 0.55 * distFromCenter * distFromCenter

                let mirrorIdx = barCount - 1 - abs(i - Int(midIdx)) * 2
                let histSample = history[max(0, min(barCount - 1, mirrorIdx))]
                let amp = max(histSample, currentLevel * 0.78)

                let active = amp > 0.035
                let ripple: CGFloat = active
                    ? (0.80 + 0.20 * sin(phase * 2.1 + CGFloat(i) * 1.1))
                    : 1.0

                let boostedAmp = min(1.0, pow(amp, 0.82) * 1.12)
                let h = minH + (maxH - minH) * min(1.0, boostedAmp * bellEnvelope * ripple)
                let x = startX + CGFloat(i) * (barW + gap)
                let y = (bounds.height - h) / 2.0

                let barColor = spectrumColor(t: normPos, locked: locked, active: active, energy: boostedAmp)

                ctx.saveGState()
                if active && boostedAmp > 0.22 {
                    ctx.setShadow(offset: .zero, blur: 5.0 * boostedAmp, color: barColor.withAlphaComponent(0.55).cgColor)
                }
                barColor.setFill()
                let barPath = NSBezierPath(
                    roundedRect: NSRect(x: x, y: y, width: barW, height: h),
                    xRadius: barW / 2.0,
                    yRadius: barW / 2.0
                )
                barPath.fill()
                ctx.restoreGState()
            }

        case .thinking:
            let dotSize: CGFloat = 5.5
            let gap: CGFloat = 7.0
            let totalW = 3 * dotSize + 2 * gap
            let startX = (bounds.width - totalW) / 2.0
            let baseY = (bounds.height - dotSize) / 2.0

            let colors = [
                NSColor(srgbRed: 0.25, green: 0.78, blue: 1.00, alpha: 1.0),
                NSColor(srgbRed: 0.52, green: 0.60, blue: 1.00, alpha: 1.0),
                NSColor(srgbRed: 0.80, green: 0.45, blue: 1.00, alpha: 1.0)
            ]

            for i in 0..<3 {
                let wave = 0.5 + 0.5 * sin(phase * 1.5 - CGFloat(i) * 0.95)
                let alpha = 0.35 + 0.65 * wave
                let dy = (wave - 0.5) * 4.0
                let c = colors[i].withAlphaComponent(alpha)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 4.0, color: c.cgColor)
                c.setFill()
                let x = startX + CGFloat(i) * (dotSize + gap)
                NSBezierPath(ovalIn: NSRect(x: x, y: baseY + dy, width: dotSize, height: dotSize)).fill()
                ctx.restoreGState()
            }

        case .checkmark:
            let path = NSBezierPath()
            let cx = bounds.width / 2.0
            let cy = bounds.height / 2.0
            path.move(to: NSPoint(x: cx - 5.5, y: cy - 0.5))
            path.line(to: NSPoint(x: cx - 1.5, y: cy - 4.5))
            path.line(to: NSPoint(x: cx + 6.0, y: cy + 4.5))
            path.lineWidth = 2.4
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            let green = NSColor(srgbRed: 0.18, green: 0.92, blue: 0.55, alpha: 1.0)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 5.0, color: green.withAlphaComponent(0.6).cgColor)
            green.setStroke()
            path.stroke()
            ctx.restoreGState()
        }
    }

    private func spectrumColor(t: CGFloat, locked: Bool, active: Bool, energy: CGFloat) -> NSColor {
        if !active {
            // Subtle cool slate dots when silent so absence of sound is unmistakable
            return NSColor(srgbRed: 0.52, green: 0.56, blue: 0.66, alpha: 0.42)
        }

        if locked {
            // Right Option (Toggle): Emerald (#00E5A0) -> Cyan (#00D2FF) -> Electric Blue (#4F8BFF)
            let r = 0.02 + 0.28 * t
            let g = 0.90 - 0.28 * t
            let b = 0.64 + 0.36 * t
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 0.85 + 0.15 * energy)
        } else {
            // Left Option (Hold): Electric Coral (#FF3358) -> Orange-Red (#FF6A3D) -> Warm Gold (#FFB830)
            let r: CGFloat = 1.0
            let g = 0.22 + 0.52 * t
            let b = 0.36 - 0.18 * t
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 0.86 + 0.14 * energy)
        }
    }
}

final class HudOverlay {
    private let panel: NSPanel
    private let bgView: NSView
    private let waveView: DynamicWaveView
    private let noticeLabel: NSTextField

    var position: HudPosition = .topNotch

    private var hideWorkItem: DispatchWorkItem?
    private var showWorkItem: DispatchWorkItem?
    private var animTimer: Timer?
    private var displayToken: UInt64 = 0

    init() {
        let rect = NSRect(x: 0, y: 0, width: 126, height: 32)
        panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Above the menu bar so the Notch Dynamic Island fuses cleanly into the top edge
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        bgView = NSView(frame: rect)
        bgView.autoresizingMask = [.width, .height]
        bgView.wantsLayer = true
        bgView.layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.04, blue: 0.06, alpha: 0.96).cgColor
        bgView.layer?.borderWidth = 0.8
        bgView.layer?.borderColor = NSColor(white: 1.0, alpha: 0.14).cgColor
        bgView.layer?.masksToBounds = true

        waveView = DynamicWaveView(frame: rect)
        waveView.autoresizingMask = [.width, .height]

        noticeLabel = NSTextField(labelWithString: "")
        noticeLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        noticeLabel.textColor = NSColor(white: 0.95, alpha: 1.0)
        noticeLabel.alignment = .center
        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.isHidden = true

        bgView.addSubview(waveView)
        bgView.addSubview(noticeLabel)
        panel.contentView = bgView
    }

    func updateAudioLevel(_ level: Float) {
        if Thread.isMainThread {
            waveView.pushLevel(level)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.waveView.pushLevel(level)
            }
        }
    }

    func show(_ state: HudState, delay: TimeInterval = 0, noticeDuration: TimeInterval = 1.7) {
        let runOnMain: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.showWorkItem?.cancel()
            self.showWorkItem = nil
            self.hideWorkItem?.cancel()
            self.hideWorkItem = nil
            self.displayToken &+= 1

            if self.position == .hidden {
                if case .notice = state {
                    // Still allow critical notices briefly
                } else {
                    self.fadeOut()
                    return
                }
            }

            let apply: () -> Void = { [weak self] in
                self?.applyState(state, noticeDuration: noticeDuration)
            }

            if delay > 0 {
                let item = DispatchWorkItem(block: apply)
                self.showWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            } else {
                apply()
            }
        }

        if Thread.isMainThread {
            runOnMain()
        } else {
            DispatchQueue.main.async(execute: runOnMain)
        }
    }

    private func applyState(_ state: HudState, noticeDuration: TimeInterval = 1.7) {
        stopAnim()

        switch state {
        case .hidden:
            fadeOut()

        case .loading:
            noticeLabel.isHidden = true
            waveView.isHidden = false
            waveView.resetLevels()
            waveView.mode = .thinking
            layoutPill(width: 64, height: 28)
            startAnim()
            present()

        case .listening(let locked):
            noticeLabel.isHidden = true
            waveView.isHidden = false
            waveView.resetLevels()
            waveView.mode = .waveform(locked: locked)
            layoutPill(width: 126, height: 32)
            startAnim()
            present()

        case .transcribing:
            noticeLabel.isHidden = true
            waveView.isHidden = false
            waveView.mode = .thinking
            layoutPill(width: 64, height: 28)
            startAnim()
            present()

        case .done:
            noticeLabel.isHidden = true
            waveView.isHidden = false
            waveView.mode = .checkmark
            layoutPill(width: 44, height: 28)
            present()
            scheduleHide(after: 0.42)

        case .notice(let msg):
            waveView.isHidden = true
            noticeLabel.isHidden = false
            noticeLabel.stringValue = msg
            let textW = (msg as NSString).size(withAttributes: [.font: noticeLabel.font!]).width
            let w = min(250, max(108, ceil(textW) + 28))
            layoutPill(width: w, height: 28)
            noticeLabel.frame = NSRect(x: 12, y: 6, width: w - 24, height: 16)
            present()
            scheduleHide(after: noticeDuration)
        }
    }

    private func layoutPill(width: CGFloat, height: CGFloat) {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouseLoc) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = screen else { return }

        if position == .bottom {
            bgView.layer?.cornerRadius = height / 2.0
            bgView.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            let visible = screen.visibleFrame
            let x = visible.origin.x + (visible.width - width) / 2.0
            let y = visible.origin.y + 8.0
            panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        } else {
            // Top Dynamic Island / Notch-fused capsule:
            // Sits in the top menu bar / notch zone so it NEVER blocks editors, terminals, or chat input boxes!
            let hasNotch = screen.safeAreaInsets.top > 0
            let x = screen.frame.origin.x + (screen.frame.width - width) / 2.0

            if hasNotch {
                // Fuse directly underneath the hardware notch with smooth bottom rounded corners
                let notchBottomY = screen.frame.maxY - screen.safeAreaInsets.top
                let y = notchBottomY - height + 4.0
                bgView.layer?.cornerRadius = 13.0
                bgView.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
            } else {
                // Non-notch display: sleek floating island inside/just below menu bar center
                bgView.layer?.cornerRadius = height / 2.0
                bgView.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                let y = screen.frame.maxY - height - 4.0
                panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
            }
        }

        let boundsRect = NSRect(x: 0, y: 0, width: width, height: height)
        bgView.frame = boundsRect
        waveView.frame = boundsRect
        waveView.needsDisplay = true
    }

    private func present() {
        displayToken &+= 1
        // Explicitly cancel any in-flight fade-out animation so alphaValue never gets pulled back to 0!
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().alphaValue = 1.0
        }
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
    }

    private func scheduleHide(after seconds: TimeInterval) {
        let token = displayToken
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.displayToken == token else { return }
            self.fadeOut()
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func fadeOut() {
        stopAnim()
        displayToken &+= 1
        let token = displayToken
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            guard let self = self, self.displayToken == token else { return }
            self.panel.orderOut(nil)
        })
    }

    private func startAnim() {
        let timer = Timer(timeInterval: 0.035, repeats: true) { [weak self] _ in
            self?.waveView.tickPhase()
        }
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    private func stopAnim() {
        animTimer?.invalidate()
        animTimer = nil
    }
}
