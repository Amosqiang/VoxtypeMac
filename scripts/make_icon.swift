import AppKit
import Foundation

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: make_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]

func renderPNG(size: Int) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let pad = s * 0.08
    let bgRect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = bgRect.width * 0.22
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.13, green: 0.15, blue: 0.20, alpha: 1.0),
        ending: NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
    )!
    gradient.draw(in: bgPath, angle: -90)

    NSColor(white: 1.0, alpha: 0.12).setStroke()
    bgPath.lineWidth = max(1.0, s * 0.012)
    bgPath.stroke()

    let heights: [CGFloat] = [0.22, 0.42, 0.62, 0.46, 0.26]
    let barCount = heights.count
    let barW = s * 0.075
    let gap = s * 0.052
    let totalW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
    let startX = (s - totalW) / 2.0

    for (i, frac) in heights.enumerated() {
        let h = s * frac
        let x = startX + CGFloat(i) * (barW + gap)
        let y = (s - h) / 2.0
        let barRect = NSRect(x: x, y: y, width: barW, height: h)
        let barPath = NSBezierPath(roundedRect: barRect, xRadius: barW / 2.0, yRadius: barW / 2.0)

        let barGrad: NSGradient
        if i == 2 {
            barGrad = NSGradient(
                starting: NSColor(srgbRed: 1.0, green: 0.42, blue: 0.38, alpha: 1.0),
                ending: NSColor(srgbRed: 0.92, green: 0.24, blue: 0.34, alpha: 1.0)
            )!
        } else {
            barGrad = NSGradient(
                starting: NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 0.96),
                ending: NSColor(srgbRed: 0.72, green: 0.78, blue: 0.88, alpha: 0.92)
            )!
        }
        barGrad.draw(in: barPath, angle: -90)
    }

    NSGraphicsContext.restoreGraphicsState()

    let cgImg = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImg)
    return rep.representation(using: .png, properties: [:])!
}

func appendUInt32BE(_ data: inout Data, _ val: UInt32) {
    var be = val.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard macOS ICNS PNG chunk types
let chunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

var body = Data()
for (fourcc, px) in chunks {
    let png = renderPNG(size: px)
    body.append(fourcc.data(using: .ascii)!)
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data()
icns.append("icns".data(using: .ascii)!)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outputPath))
