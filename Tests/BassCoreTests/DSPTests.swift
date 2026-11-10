import Foundation
import Testing
@testable import BassCore

@Suite("Low-pass & preprocessing")
struct LowPassTests {
    @Test func butterworthResponse() {
        let filter = ButterworthLowPass(order: 8, cutoff: 350, sampleRate: 11_025)
        let db = { (f: Double) in 20 * log10(filter.magnitude(at: f)) }
        #expect(abs(db(100)) < 0.1)
        #expect(abs(db(350) + 3.01) < 0.1)
        #expect(db(1000) < -40)
    }

    @Test func filteringAttenuatesHighTones() {
        let rate = 44_100.0
        let low = Synth.sine(frequency: 82.4, duration: 2, sampleRate: rate)
        let high = Synth.sine(frequency: 1_500, duration: 2, sampleRate: rate)
        let lowOut = BassPreprocessor.extract(MonoAudio(samples: low, sampleRate: rate))
        let highOut = BassPreprocessor.extract(MonoAudio(samples: high, sampleRate: rate))
        #expect(abs(lowOut.sampleRate - 2756.25) < 0.01)
        // Skip the filter warm-up, compare RMS.
        let rms = { (x: [Float]) -> Float in
            let tail = x.dropFirst(x.count / 4)
            return (tail.reduce(0) { $0 + $1 * $1 } / Float(tail.count)).squareRoot()
        }
        #expect(abs(rms(lowOut.samples) - Float(0.5 / 2.0.squareRoot())) < 0.02)
        #expect(rms(highOut.samples) < 0.001)
    }

    @Test func otherSampleRates() {
        for rate in [48_000.0, 22_050.0, 96_000.0] {
            let out = BassPreprocessor.extract(MonoAudio(samples: [Float](repeating: 0, count: Int(rate)), sampleRate: rate))
            #expect(out.sampleRate >= 2_400 && out.sampleRate <= 3_100, "rate \(rate) → \(out.sampleRate)")
        }
    }
}

@Suite("Constant-Q transform")
struct ConstantQTests {
    let rate = 2756.25
    let config = ConstantQConfiguration()

    @Test func binLayout() {
        #expect(config.binCount == 111)
        #expect(config.midi(ofBin: 1) == 28)
        #expect(config.centreBin(ofMidi: 40) == 37)
        #expect(abs(config.midi(ofBin: 110) - 64.333) < 0.001)
    }

    @Test(arguments: [28, 33, 40, 52, 64])
    func sinePeaksAtItsBin(midi: Int) {
        let cqt = ConstantQTransform(configuration: config, sampleRate: rate)
        let signal = Synth.sine(frequency: Pitch.frequency(midi: midi), amplitude: 0.8, duration: 2, sampleRate: rate)
        let spec = cqt.transform(signal)
        let frame = spec.frame(spec.frameCount / 2)
        let peak = frame.indices.max { frame[$0] < frame[$1] }! - frame.startIndex
        #expect(peak == config.centreBin(ofMidi: midi))
        // Amplitude calibration: A/2 on-centre.
        #expect(abs(frame[frame.startIndex + peak] - 0.4) < 0.03)
        // Matches the analytic response used for the salience dictionary.
        #expect(abs(cqt.response(bin: peak, frequency: Pitch.frequency(midi: midi)) - 0.5) < 1e-6)
    }

    @Test func frameTiming() {
        let cqt = ConstantQTransform(configuration: config, sampleRate: rate)
        #expect(abs(cqt.hopDuration - 0.0116) < 0.0005)
        #expect(cqt.fftSize == 2048)
        // A tone that starts at 1.0 s should be near-silent before ~0.8 s and strong after 1.2 s.
        var signal = [Float](repeating: 0, count: Int(rate))
        signal += Synth.sine(frequency: Pitch.frequency(midi: 45), duration: 1, sampleRate: rate)
        let spec = cqt.transform(signal)
        let bin = config.centreBin(ofMidi: 45)
        #expect(spec.value(frame: spec.frameIndex(at: 0.6), bin: bin) < 0.01)
        #expect(spec.value(frame: spec.frameIndex(at: 1.3), bin: bin) > 0.2)
    }
}

@Suite("Harmonic salience")
struct SalienceTests {
    let rate = 2756.25

    @Test(arguments: [28, 31, 33, 38])
    func lowNoteWithStrongSecondHarmonicHasNoOctaveError(midi: Int) {
        let config = ConstantQConfiguration()
        let cqt = ConstantQTransform(configuration: config, sampleRate: rate)
        let lowPass = ButterworthLowPass(order: 8, cutoff: 350, sampleRate: 11_025)
        let salience = HarmonicSalience(transform: cqt, lowPass: lowPass)
        // 2nd partial stronger than the fundamental, as on a real bass E string.
        let tone = Synth.harmonicTone(midi: midi, partials: [0.5, 0.8, 0.4, 0.25, 0.15], duration: 1.5, sampleRate: rate)
        let notes = salience.salience(of: cqt.transform(tone))
        let frame = notes.frame(notes.frameCount / 2)
        let best = frame.indices.max { frame[$0] < frame[$1] }! - frame.startIndex
        #expect(Int(notes.binMidi[best]) == midi)
    }
}

@Suite("Onsets & tempo")
struct OnsetTempoTests {
    /// A bare click track is metrically ambiguous above ~160 BPM (half tempo fits equally well);
    /// the estimator may then return either, and the UI offers ×2 / ÷2.
    @Test(arguments: [84.0, 100.0, 128.0, 150.0, 172.0])
    func clickTrackTempo(bpm: Double) throws {
        let rate = 22_050.0
        let clicks = Synth.clickTrack(bpm: bpm, duration: 20, sampleRate: rate, offset: 0.25)
        let envelope = OnsetDetector.spectralFlux(clicks, sampleRate: rate, windowSize: 1024)
        let estimate = try #require(TempoEstimator.estimate(envelope))
        let candidates = bpm > 160 ? [bpm, bpm / 2] : [bpm]
        #expect(candidates.contains { abs(estimate.bpm - $0) <= 1 }, "estimated \(estimate.bpm)")
        // Phase: beats at 0.25 + k·period.
        let period = 60 / bpm
        let phaseError = abs(remainder(estimate.beatOffset - 0.25, period))
        #expect(phaseError < 0.03)
    }

    @Test func bassOnsets() {
        let rate = 2756.25
        let line = Synth.pluckedBassline(Synth.testLine, sampleRate: rate)
        let envelope = OnsetDetector.spectralFlux(line, sampleRate: rate, windowSize: 128, maxFrequency: 400, lag: 2)
        let onsets = OnsetDetector.peaks(in: envelope)
        let truth = Synth.testLine.map(\.start)
        let matched = truth.filter { t in onsets.contains { abs($0 - t) < 0.035 } }
        #expect(matched.count >= truth.count - 1, "onsets \(onsets)")
        #expect(onsets.count <= truth.count + 1)
    }
}

@Suite("Audio loading")
struct AudioLoaderTests {
    @Test func wavRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let signal = Synth.sine(frequency: 110, amplitude: 0.5, duration: 1, sampleRate: 44_100)
        try AudioLoader.writeWAV(MonoAudio(samples: signal, sampleRate: 44_100), to: url)
        let loaded = try AudioLoader.loadMono(url: url)
        #expect(loaded.sampleRate == 44_100)
        #expect(loaded.samples.count == signal.count)
        #expect(abs(loaded.samples[1000] - signal[1000]) < 0.001)
    }
}
