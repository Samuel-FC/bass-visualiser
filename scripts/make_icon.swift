// Renders the app icon with Core Graphics and writes a macOS .iconset folder.
// Usage: make icon   (compiles this file, runs it, then calls iconutil)
//
// Motif: a dark rounded square with a pitch heatmap whose bright cells trace a bassline,
// above four tab strings with fret markers.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

/// Same colour scale as the in-app heatmap.
func heat(_ v: CGFloat) -> CGColor {
    let stops: [(CGFloat, (CGFloat, CGFloat, CGFloat))] = [
        (0.00, (0.000, 0.000, 0.000)),
        (0.25, (0.035, 0.165, 0.071)),
        (0.50, (0.122, 0.478, 0.180)),
        (0.75, (0.561, 0.820, 0.235)),
        (1.00, (0.965, 1.000, 0.353)),
    ]
    let x = min(max(v, 0), 1)
    for i in 1..<stops.count where x <= stops[i].0 {
        let (p0, c0) = stops[i - 1]
        let (p1, c1) = stops[i]
        let t = (x - p0) / (p1 - p0)
        return rgb(c0.0 + (c1.0 - c0.0) * t, c0.1 + (c1.1 - c0.1) * t, c0.2 + (c1.2 - c0.2) * t)
    }
    return rgb(stops.last!.1.0, stops.last!.1.1, stops.last!.1.2)
}

func renderIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    ctx.interpolationQuality = .high

    // macOS icon grid: 824×824 body centred in 1024, corner radius ≈ 185.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0, 0, 0, 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(0.03, 0.05, 0.035))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    let gradient = CGGradient(
        colorsSpace: space,
        colors: [rgb(0.07, 0.12, 0.08), rgb(0.015, 0.025, 0.018)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Heatmap area (upper part of the body).
    let cols = 14, rows = 9
    let area = CGRect(x: 160, y: 430, width: 704, height: 430)
    let cw = area.width / CGFloat(cols), ch = area.height / CGFloat(rows)
    // A walking bassline: row index per column (0 = bottom).
    let line = [1, 1, 3, 3, 5, 4, 2, 2, 6, 6, 7, 5, 3, 1]
    for c in 0..<cols {
        for r in 0..<rows {
            let d = CGFloat(abs(r - line[c]))
            var v: CGFloat = d == 0 ? 1.0 : (d == 1 ? 0.48 : max(0, 0.22 - d * 0.04))
            // Faint octave harmonic like a real bass spectrum.
            if r == line[c] + 4 || r == line[c] - 4 { v = max(v, 0.38) }
            v += CGFloat((c * 7 + r * 13) % 5) * 0.012
            let cell = CGRect(
                x: area.minX + CGFloat(c) * cw + 3,
                y: area.minY + CGFloat(r) * ch + 3,
                width: cw - 6, height: ch - 6
            )
            ctx.setFillColor(heat(v))
            ctx.addPath(CGPath(roundedRect: cell, cornerWidth: 7, cornerHeight: 7, transform: nil))
            ctx.fillPath()
        }
    }

    // Four tab strings with fret markers.
    let stringYs: [CGFloat] = [190, 245, 300, 355]
    for (i, y) in stringYs.enumerated() {
        ctx.setStrokeColor(rgb(0.80, 0.84, 0.80, 0.85))
        ctx.setLineWidth(CGFloat(9 - i * 2))
        ctx.move(to: CGPoint(x: 130, y: y))
        ctx.addLine(to: CGPoint(x: 894, y: y))
        ctx.strokePath()
    }
    let markers: [(x: CGFloat, string: Int)] = [(250, 0), (390, 1), (530, 2), (670, 1), (790, 3)]
    for marker in markers {
        let centre = CGPoint(x: marker.x, y: stringYs[marker.string])
        ctx.setFillColor(heat(0.97))
        ctx.fillEllipse(in: CGRect(x: centre.x - 24, y: centre.y - 24, width: 48, height: 48))
        ctx.setStrokeColor(rgb(0.02, 0.04, 0.02))
        ctx.setLineWidth(5)
        ctx.strokeEllipse(in: CGRect(x: centre.x - 24, y: centre.y - 24, width: 48, height: 48))
    }

    // Subtle top highlight.
    let shine = CGGradient(
        colorsSpace: space,
        colors: [rgb(1, 1, 1, 0.10), rgb(1, 1, 1, 0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(shine, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 700), options: [])
    ctx.restoreGState()

    // Hairline border.
    ctx.addPath(shape)
    ctx.setStrokeColor(rgb(1, 1, 1, 0.12))
    ctx.setLineWidth(3)
    ctx.strokePath()

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("Failed to write \(url.path)") }
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "packaging/AppIcon.iconset")
try? FileManager.default.removeItem(at: outDir)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    writePNG(renderIcon(size: base), to: outDir.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(renderIcon(size: base * 2), to: outDir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print("Wrote \(outDir.path)")
