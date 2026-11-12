import Accelerate
import CoreML
import Foundation

/// A source-separation network that maps one fixed-length stereo chunk to stereo stems.
public protocol StemModel {
    /// Samples per chunk (per channel).
    var segmentLength: Int { get }
    /// Number of output stems (each stereo).
    var stemCount: Int { get }
    /// `chunk`: planar stereo, 2 × segmentLength. Returns planar stems, (2 · stemCount) × segmentLength.
    func predict(_ chunk: [Float]) throws -> [Float]
}

/// HTDemucs stem order.
public enum Stem: Int, CaseIterable, Sendable {
    case drums = 0, bass, other, vocals
}

/// Separated stems at the separator's sample rate, planar stereo.
public struct SeparatedStems: Sendable {
    public var sampleRate: Double
    public var bass: [[Float]]
    public var drums: [[Float]]
    /// Everything except the bass (drums + other + vocals) — for play-along.
    public var withoutBass: [[Float]]

    public var frameCount: Int { bass.first?.count ?? 0 }
}

public enum StemSeparatorError: Error, LocalizedError {
    case modelOutput(String)

    public var errorDescription: String? {
        switch self {
        case .modelOutput(let reason): "Stem separation failed: \(reason)"
        }
    }
}

/// Runs a `StemModel` over a whole track the way Demucs' `apply_model` does: the mix is normalised
/// by its mean/std, split into overlapping segments (25 % overlap), each segment's output is
/// weighted with a triangular window and the overlaps are averaged, then de-normalised.
public enum StemSeparator {
    public static func separate(
        stereo channels: [[Float]],
        sampleRate: Double,
        model: StemModel,
        overlap: Double = 0.25,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> SeparatedStems {
        precondition(channels.count == 2)
        let length = channels[0].count
        let segment = model.segmentLength
        let stride = max(1, Int(Double(segment) * (1 - overlap)))

        // Normalise like demucs.separate: by the mean/std of the mono reference.
        let mono = vDSP.multiply(0.5, vDSP.add(channels[0], channels[1]))
        let mean = vDSP.mean(mono)
        let std = max(Float(sqrt(Double(vDSP.meanSquare(vDSP.add(-mean, mono))))), 1e-5)
        let normalised = channels.map { vDSP.divide(vDSP.add(-mean, $0), std) }

        // Triangular window (transition_power = 1).
        let half = segment / 2
        var window = [Float](repeating: 0, count: segment)
        for i in 0..<segment {
            window[i] = Float(i < half ? i + 1 : segment - i)
        }
        let peak = window.max() ?? 1
        vDSP.divide(window, peak, result: &window)

        // Accumulators: bass, drums, everything-but-bass (each stereo), and the weight sum.
        var bass = [[Float]](repeating: [Float](repeating: 0, count: length), count: 2)
        var drums = bass
        var rest = bass
        var weights = [Float](repeating: 0, count: length)

        let starts = Array(Swift.stride(from: 0, to: max(length, 1), by: stride))
        var chunk = [Float](repeating: 0, count: 2 * segment)
        for (index, start) in starts.enumerated() {
            let count = min(segment, length - start)
            guard count > 0 else { continue }
            vDSP.fill(&chunk, with: 0)
            for c in 0..<2 {
                chunk.withUnsafeMutableBufferPointer { dst in
                    normalised[c].withUnsafeBufferPointer { src in
                        (dst.baseAddress! + c * segment).update(from: src.baseAddress! + start, count: count)
                    }
                }
            }
            let output = try model.predict(chunk)
            guard output.count == 2 * model.stemCount * segment else {
                throw StemSeparatorError.modelOutput("unexpected output size \(output.count)")
            }
            output.withUnsafeBufferPointer { out in
                for c in 0..<2 {
                    for i in 0..<count {
                        let w = window[i]
                        let at = start + i
                        let d = out[(Stem.drums.rawValue * 2 + c) * segment + i]
                        let b = out[(Stem.bass.rawValue * 2 + c) * segment + i]
                        let o = out[(Stem.other.rawValue * 2 + c) * segment + i]
                        let v = out[(Stem.vocals.rawValue * 2 + c) * segment + i]
                        bass[c][at] += w * b
                        drums[c][at] += w * d
                        rest[c][at] += w * (d + o + v)
                    }
                }
                for i in 0..<count { weights[start + i] += window[i] }
            }
            progress?(Double(index + 1) / Double(starts.count))
        }

        // Average overlaps and de-normalise.
        let safeWeights = weights.map { max($0, 1e-8) }
        func finish(_ x: [[Float]]) -> [[Float]] {
            x.map { vDSP.add(mean, vDSP.multiply(std, vDSP.divide($0, safeWeights))) }
        }
        // The mean is a DC offset of the mix; give it to the "without bass" stem only.
        func finishNoOffset(_ x: [[Float]]) -> [[Float]] {
            x.map { vDSP.multiply(std, vDSP.divide($0, safeWeights)) }
        }
        return SeparatedStems(
            sampleRate: sampleRate,
            bass: finishNoOffset(bass),
            drums: finishNoOffset(drums),
            withoutBass: finish(rest)
        )
    }
}

/// HTDemucs compiled Core ML model: input `mix` [1, 2, 343980] → output `sources` [1, 8, 343980].
public final class CoreMLStemModel: StemModel {
    public let segmentLength = 343_980
    public let stemCount = 4
    private let model: MLModel

    public init(compiledModelURL: URL) throws {
        let configuration = MLModelConfiguration()
        // GPU dispatch is verified on macOS 15+; the ANE can't run the unrolled ISTFT graph.
        if #available(macOS 15, *) {
            configuration.computeUnits = .all
        } else {
            configuration.computeUnits = .cpuOnly
        }
        model = try MLModel(contentsOf: compiledModelURL, configuration: configuration)
    }

    public func predict(_ chunk: [Float]) throws -> [Float] {
        let input = try MLMultiArray(shape: [1, 2, NSNumber(value: segmentLength)], dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { pointer, strides in
            // Contiguous [1, 2, N]: channel stride = strides[1].
            for c in 0..<2 {
                chunk.withUnsafeBufferPointer { src in
                    (pointer.baseAddress! + c * strides[1]).update(from: src.baseAddress! + c * segmentLength, count: segmentLength)
                }
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["mix": MLFeatureValue(multiArray: input)])
        let result = try model.prediction(from: provider)
        guard let sources = result.featureValue(for: "sources")?.multiArrayValue else {
            throw StemSeparatorError.modelOutput("missing 'sources'")
        }
        var output = [Float](repeating: 0, count: 2 * stemCount * segmentLength)
        let channels = 2 * stemCount
        let n = segmentLength
        if sources.dataType == .float32 {
            sources.withUnsafeBufferPointer(ofType: Float.self) { pointer in
                let strides = sources.strides.map(\.intValue)
                output.withUnsafeMutableBufferPointer { dst in
                    for c in 0..<channels {
                        for i in 0..<n { dst[c * n + i] = pointer[c * strides[1] + i * strides[2]] }
                    }
                }
            }
        } else {
            for c in 0..<channels {
                for i in 0..<n {
                    output[c * n + i] = sources[[0, NSNumber(value: c), NSNumber(value: i)]].floatValue
                }
            }
        }
        return output
    }
}
