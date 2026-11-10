import Accelerate
import Foundation

/// Layout of the log-frequency pitch axis.
public struct ConstantQConfiguration: Sendable, Hashable, Codable {
    public var minMidi: Int
    public var maxMidi: Int
    public var binsPerSemitone: Int
    /// Window length relative to semitone resolution (1 = each window resolves one semitone).
    /// Smaller is sharper in time, blurrier in pitch.
    public var resolution: Double
    /// Target hop between frames, in seconds (rounded to whole samples).
    public var hopSeconds: Double

    public init(
        minMidi: Int = Pitch.bassRange.lowerBound,
        maxMidi: Int = Pitch.bassRange.upperBound,
        binsPerSemitone: Int = 3,
        resolution: Double = 1.0,
        hopSeconds: Double = 0.0116
    ) {
        self.minMidi = minMidi
        self.maxMidi = maxMidi
        self.binsPerSemitone = binsPerSemitone
        self.resolution = resolution
        self.hopSeconds = hopSeconds
    }

    public var semitoneCount: Int { maxMidi - minMidi + 1 }
    public var binCount: Int { semitoneCount * binsPerSemitone }

    /// Centre pitch of bin `k`. With 3 bins/semitone, bin 3·(m − minMidi) + 1 sits exactly on MIDI m.
    public func midi(ofBin bin: Int) -> Double {
        Double(minMidi) + (Double(bin) - Double(binsPerSemitone - 1) / 2) / Double(binsPerSemitone)
    }

    /// Bin whose centre is exactly on MIDI note `midi`.
    public func centreBin(ofMidi midi: Int) -> Int {
        (midi - minMidi) * binsPerSemitone + (binsPerSemitone - 1) / 2
    }

    public var qFactor: Double { resolution / (pow(2, 1.0 / 12.0) - 1) }
}

/// Constant-Q transform using sparse spectral kernels (Brown & Puckette 1992).
///
/// Every bin uses a Hann-windowed complex exponential whose length gives constant Q. All kernels are
/// centred in a common FFT frame, so bin values of a frame refer to the same instant. A sinusoid of
/// amplitude A exactly on a bin's frequency yields a magnitude of ≈ A/2.
public struct ConstantQTransform: Sendable {
    public let configuration: ConstantQConfiguration
    public let sampleRate: Double
    public let fftSize: Int
    public let hop: Int
    public let windowLengths: [Int]
    public let frequencies: [Double]

    struct SparseKernel: Sendable {
        var start: Int
        var real: [Float]
        var imag: [Float]
    }

    let kernels: [SparseKernel]

    public init(configuration: ConstantQConfiguration, sampleRate: Double) {
        self.configuration = configuration
        self.sampleRate = sampleRate
        let q = configuration.qFactor
        let frequencies = (0..<configuration.binCount).map { Pitch.frequency(midi: configuration.midi(ofBin: $0)) }
        let lengths = frequencies.map { max(8, Int(ceil(q * sampleRate / $0))) }
        let maxLength = lengths.max() ?? 8
        var size = 1
        while size < maxLength { size <<= 1 }
        self.frequencies = frequencies
        self.windowLengths = lengths
        self.fftSize = size
        self.hop = max(1, Int((configuration.hopSeconds * sampleRate).rounded()))
        self.kernels = Self.makeKernels(frequencies: frequencies, lengths: lengths, fftSize: size, sampleRate: sampleRate)
    }

    public var hopDuration: Double { Double(hop) / sampleRate }

    private static func makeKernels(frequencies: [Double], lengths: [Int], fftSize: Int, sampleRate: Double) -> [SparseKernel] {
        guard let dft = try? vDSP.DiscreteFourierTransform(
            count: fftSize, direction: .forward, transformType: .complexComplex, ofType: Float.self
        ) else { preconditionFailure("DFT setup failed for size \(fftSize)") }

        var kernels: [SparseKernel] = []
        kernels.reserveCapacity(frequencies.count)
        var timeReal = [Float](repeating: 0, count: fftSize)
        var timeImag = [Float](repeating: 0, count: fftSize)
        var specReal = [Float](repeating: 0, count: fftSize)
        var specImag = [Float](repeating: 0, count: fftSize)

        for (frequency, length) in zip(frequencies, lengths) {
            vDSP.fill(&timeReal, with: 0)
            vDSP.fill(&timeImag, with: 0)
            let start = (fftSize - length) / 2
            var windowSum = 0.0
            for n in 0..<length {
                windowSum += 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(length))
            }
            var timeEnergy = 0.0
            for n in 0..<length {
                let w = (0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(length))) / windowSum
                let phase = 2 * Double.pi * frequency * Double(n - length / 2) / sampleRate
                let re = w * cos(phase)
                let im = w * sin(phase)
                timeReal[start + n] = Float(re)
                timeImag[start + n] = Float(im)
                timeEnergy += re * re + im * im
            }
            dft.transform(inputReal: timeReal, inputImaginary: timeImag, outputReal: &specReal, outputImaginary: &specImag)

            // Parseval: Σ x·conj(k) = scale · Σ X·conj(K). Derive the scale from the kernel itself so
            // the result doesn't depend on the DFT's normalisation convention.
            let magnitudes = zip(specReal, specImag).map { hypotf($0, $1) }
            let spectralEnergy = magnitudes.reduce(0) { $0 + Double($1) * Double($1) }
            let scale = Float(timeEnergy / max(spectralEnergy, .leastNonzeroMagnitude))

            // Keep the significant, contiguous part of the (single-sided, narrow-band) kernel spectrum.
            let peak = magnitudes.max() ?? 0
            let threshold = peak * 0.0054
            let significant = magnitudes.indices.filter { magnitudes[$0] > threshold }
            let lo = significant.first ?? 0
            let hi = significant.last ?? 0
            kernels.append(SparseKernel(
                start: lo,
                real: specReal[lo...hi].map { $0 * scale },
                imag: specImag[lo...hi].map { $0 * scale }
            ))
        }
        return kernels
    }

    /// Magnitude CQT of `signal` (at `sampleRate`). Frame t is centred at sample t·hop.
    public func transform(_ signal: [Float], progress: (@Sendable (Double) -> Void)? = nil) -> PitchSpectrogram {
        let binCount = configuration.binCount
        let frameCount = max(1, Int(ceil(Double(signal.count) / Double(hop))))
        let half = fftSize / 2
        var padded = [Float](repeating: 0, count: half + signal.count + fftSize)
        padded.replaceSubrange(half..<(half + signal.count), with: signal)

        var output = [Float](repeating: 0, count: frameCount * binCount)
        let chunkSize = 256
        let chunkCount = (frameCount + chunkSize - 1) / chunkSize
        let fftSize = self.fftSize
        let hop = self.hop
        let kernels = self.kernels
        let completed = ProgressCounter(total: chunkCount, report: progress)

        padded.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                // Workers write disjoint frame ranges, so sharing the raw pointers is safe.
                let input = SendablePointer(inputBuffer.baseAddress!)
                let out = SendablePointer(outputBuffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
                    guard let dft = try? vDSP.DiscreteFourierTransform(
                        count: fftSize, direction: .forward, transformType: .complexComplex, ofType: Float.self
                    ) else { return }
                    let zeros = [Float](repeating: 0, count: fftSize)
                    var frameReal = [Float](repeating: 0, count: fftSize)
                    var specReal = [Float](repeating: 0, count: fftSize)
                    var specImag = [Float](repeating: 0, count: fftSize)
                    let first = chunk * chunkSize
                    let last = min(frameCount, first + chunkSize)
                    for frame in first..<last {
                        let offset = frame * hop
                        frameReal.withUnsafeMutableBufferPointer { dst in
                            dst.baseAddress!.update(from: input.pointer + offset, count: fftSize)
                        }
                        dft.transform(inputReal: frameReal, inputImaginary: zeros, outputReal: &specReal, outputImaginary: &specImag)
                        let rowBase = frame * binCount
                        specReal.withUnsafeBufferPointer { xr in
                            specImag.withUnsafeBufferPointer { xi in
                                for (bin, kernel) in kernels.enumerated() {
                                    let n = vDSP_Length(kernel.real.count)
                                    let xrp = xr.baseAddress! + kernel.start
                                    let xip = xi.baseAddress! + kernel.start
                                    var rr: Float = 0, ii: Float = 0, ir: Float = 0, ri: Float = 0
                                    kernel.real.withUnsafeBufferPointer { kr in
                                        kernel.imag.withUnsafeBufferPointer { ki in
                                            vDSP_dotpr(xrp, 1, kr.baseAddress!, 1, &rr, n)
                                            vDSP_dotpr(xip, 1, ki.baseAddress!, 1, &ii, n)
                                            vDSP_dotpr(xip, 1, kr.baseAddress!, 1, &ir, n)
                                            vDSP_dotpr(xrp, 1, ki.baseAddress!, 1, &ri, n)
                                        }
                                    }
                                    // X · conj(K)
                                    let re = rr + ii
                                    let im = ir - ri
                                    out.pointer[rowBase + bin] = (re * re + im * im).squareRoot()
                                }
                            }
                        }
                    }
                    completed.increment()
                }
            }
        }

        return PitchSpectrogram(
            frameCount: frameCount,
            binCount: binCount,
            values: output,
            hopDuration: hopDuration,
            binMidi: (0..<binCount).map { configuration.midi(ofBin: $0) }
        )
    }

    /// Theoretical magnitude of bin `bin` for a unit-amplitude sinusoid at `frequency` (≈ 0.5 on-centre).
    /// Used to build the harmonic dictionary for note salience.
    public func response(bin: Int, frequency: Double) -> Double {
        let length = windowLengths[bin]
        let delta = 2 * Double.pi * (frequency - frequencies[bin]) / sampleRate
        // Σ w(n) e^{iΔn} via a rotating phasor.
        var sumRe = 0.0, sumIm = 0.0, windowSum = 0.0
        var cosD = 1.0, sinD = 0.0
        let stepCos = cos(delta), stepSin = sin(delta)
        for n in 0..<length {
            let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(length))
            sumRe += w * cosD
            sumIm += w * sinD
            windowSum += w
            let nextCos = cosD * stepCos - sinD * stepSin
            sinD = sinD * stepCos + cosD * stepSin
            cosD = nextCos
        }
        return 0.5 * (sumRe * sumRe + sumIm * sumIm).squareRoot() / windowSum
    }
}

/// A raw pointer shared with concurrent workers that touch disjoint regions.
struct SendablePointer<Pointee>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Pointee>

    init(_ pointer: UnsafeMutablePointer<Pointee>) { self.pointer = pointer }
    init(_ pointer: UnsafePointer<Pointee>) { self.pointer = UnsafeMutablePointer(mutating: pointer) }
}

/// Thread-safe progress counter for concurrent loops.
final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    private let total: Int
    private let report: (@Sendable (Double) -> Void)?

    init(total: Int, report: (@Sendable (Double) -> Void)?) {
        self.total = max(total, 1)
        self.report = report
    }

    func increment() {
        guard let report else { return }
        lock.lock()
        done += 1
        let value = Double(done) / Double(total)
        lock.unlock()
        report(value)
    }
}
