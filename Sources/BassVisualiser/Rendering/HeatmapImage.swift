import Accelerate
import BassCore
import CoreGraphics

/// Renders a `PitchSpectrogram` as an RGBA image: one column per frame, one row per bin, high pitches
/// at the top, coloured on a dB scale through `Theme.heatmapStops`.
enum HeatmapImage {
    /// 256-entry RGBA lookup table for the heatmap colour scale.
    static let lut: [UInt32] = {
        (0..<256).map { index in
            let x = Double(index) / 255
            let stops = Theme.heatmapStops
            var rgb = stops.last!.rgb
            for i in 1..<stops.count where x <= stops[i].position {
                let (p0, c0) = (stops[i - 1].position, stops[i - 1].rgb)
                let (p1, c1) = (stops[i].position, stops[i].rgb)
                let t = (x - p0) / (p1 - p0)
                rgb = (c0.0 + (c1.0 - c0.0) * t, c0.1 + (c1.1 - c0.1) * t, c0.2 + (c1.2 - c0.2) * t)
                break
            }
            let r = UInt32((rgb.0 * 255).rounded()), g = UInt32((rgb.1 * 255).rounded()), b = UInt32((rgb.2 * 255).rounded())
            // Little-endian RGBA bytes in memory: R, G, B, A.
            return r | (g << 8) | (b << 16) | (255 << 24)
        }
    }()

    /// - Parameters:
    ///   - reference: magnitude that maps to 0 dB (e.g. a high percentile of the data).
    ///   - gainDB: added to every value before mapping.
    ///   - rangeDB: dynamic range shown; values below −rangeDB are black.
    static func make(from spectrogram: PitchSpectrogram, reference: Float, gainDB: Double, rangeDB: Double) -> CGImage? {
        let width = spectrogram.frameCount
        let height = spectrogram.binCount
        guard width > 0, height > 0, reference > 0 else { return nil }

        // dB → 0…255 index, vectorised.
        var scaled = vDSP.multiply(1 / reference, spectrogram.values)
        vDSP.add(1e-7, scaled, result: &scaled)
        var db = [Float](repeating: 0, count: scaled.count)
        vForce.log10(scaled, result: &db)
        let range = Float(max(rangeDB, 1))
        // index = (20·log10(x) + gain + range) / range · 255
        vDSP.multiply(20 * 255 / range, db, result: &db)
        vDSP.add(Float(gainDB + rangeDB) * 255 / range, db, result: &db)
        vDSP.clip(db, to: 0...255, result: &db)

        var pixels = [UInt32](repeating: 0, count: width * height)
        let table = lut
        db.withUnsafeBufferPointer { src in
            pixels.withUnsafeMutableBufferPointer { dst in
                for frame in 0..<width {
                    let rowBase = frame * height
                    for bin in 0..<height {
                        dst[(height - 1 - bin) * width + frame] = table[Int(src[rowBase + bin])]
                    }
                }
            }
        }

        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
