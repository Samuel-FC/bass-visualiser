import Foundation

public struct AnalysisSettings: Sendable, Hashable, Codable {
    /// Bass low-pass cutoff in Hz (applied before pitch analysis).
    public var lowPassCutoff: Double = 350
    public var constantQ = ConstantQConfiguration()
    public var salience = HarmonicSalience.Parameters()
    public var tracker = NoteTracker.Parameters()

    public init() {}
}

public struct AnalysisProgress: Sendable {
    public var fraction: Double
    public var stage: String

    public init(_ fraction: Double, _ stage: String) {
        self.fraction = fraction
        self.stage = stage
    }
}

public struct AnalysisResult: Sendable {
    public var duration: Double
    /// Log-frequency magnitude spectrogram of the low-passed bass signal (3 bins / semitone).
    public var spectrogram: PitchSpectrogram
    /// Harmonic-aware per-note salience (1 bin / semitone).
    public var salience: PitchSpectrogram
    public var bassOnsets: [Double]
    public var bassOnsetEnvelope: OnsetEnvelope
    public var tempo: TempoEstimate?
    public var grid: TempoGrid
    /// Detected notes with fret positions assigned.
    public var notes: [Note]
    public var settings: AnalysisSettings
}

/// End-to-end analysis: decode → low-pass/decimate → CQT → NNLS salience → onsets → tempo →
/// note tracking → fret assignment. Synchronous and CPU-bound; call it from a background task.
/// Checks `Task.isCancelled` between stages.
public enum AnalysisPipeline {
    public typealias ProgressHandler = @Sendable (AnalysisProgress) -> Void

    public static func analyze(
        url: URL,
        settings: AnalysisSettings = .init(),
        tuning: Tuning = .standardBass,
        progress: @escaping ProgressHandler = { _ in }
    ) throws -> AnalysisResult {
        progress(.init(0.0, "Decoding audio"))
        let audio = try AudioLoader.loadMono(url: url)
        try Task.checkCancellation()
        return try analyze(audio: audio, settings: settings, tuning: tuning, progress: progress)
    }

    public static func analyze(
        audio: MonoAudio,
        settings: AnalysisSettings = .init(),
        tuning: Tuning = .standardBass,
        progress: @escaping ProgressHandler = { _ in }
    ) throws -> AnalysisResult {
        progress(.init(0.08, "Isolating the bass"))
        let bass = BassPreprocessor.extract(audio, cutoff: settings.lowPassCutoff)
        try Task.checkCancellation()

        progress(.init(0.15, "Constant-Q transform"))
        let cqt = ConstantQTransform(configuration: settings.constantQ, sampleRate: bass.sampleRate)
        let spectrogram = cqt.transform(bass.samples) { fraction in
            progress(.init(0.15 + 0.45 * fraction, "Constant-Q transform"))
        }
        try Task.checkCancellation()

        progress(.init(0.62, "Note salience"))
        let lowPass = ButterworthLowPass(order: 8, cutoff: settings.lowPassCutoff, sampleRate: bass.filterSampleRate)
        let salienceModel = HarmonicSalience(transform: cqt, lowPass: lowPass, parameters: settings.salience)
        let salience = salienceModel.salience(of: spectrogram)
        try Task.checkCancellation()

        progress(.init(0.75, "Onsets & tempo"))
        let bassEnvelope = OnsetDetector.spectralFlux(
            bass.samples, sampleRate: bass.sampleRate, windowSize: 128,
            maxFrequency: settings.lowPassCutoff + 50, lag: 2
        )
        let bassOnsets = OnsetDetector.peaks(in: bassEnvelope)
        let fullBandWindow = Int(0.046 * audio.sampleRate)
        let fullEnvelope = OnsetDetector.spectralFlux(audio.samples, sampleRate: audio.sampleRate, windowSize: fullBandWindow)
        let tempo = TempoEstimator.estimate(fullEnvelope)
        try Task.checkCancellation()

        progress(.init(0.88, "Tracking notes"))
        let tracked = NoteTracker(parameters: settings.tracker).track(salience: salience, onsets: bassOnsets)
        let notes = FretAssigner(tuning: tuning).assign(tracked)
        let grid = TempoGrid.suggested(
            from: tempo, accents: bassEnvelope, firstEventTime: notes.first?.start ?? bassOnsets.first, duration: audio.duration
        )

        progress(.init(1.0, "Done"))
        return AnalysisResult(
            duration: audio.duration,
            spectrogram: spectrogram,
            salience: salience,
            bassOnsets: bassOnsets,
            bassOnsetEnvelope: bassEnvelope,
            tempo: tempo,
            grid: grid,
            notes: notes,
            settings: settings
        )
    }
}

extension TempoGrid {
    /// A grid from a tempo estimate. The bar phase is chosen where the bass accents are strongest
    /// and bar 1 is placed at (or just before) the first event.
    public static func suggested(
        from tempo: TempoEstimate?,
        accents: OnsetEnvelope?,
        firstEventTime: Double?,
        duration: Double,
        beatsPerBar: Int = 4,
        beatUnit: Int = 4
    ) -> TempoGrid {
        guard let tempo else {
            return TempoGrid(bpm: 120, beatsPerBar: beatsPerBar, beatUnit: beatUnit, downbeat: firstEventTime ?? 0)
        }
        let beat = 60 / tempo.bpm
        let bar = beat * Double(beatsPerBar)
        var first = tempo.beatOffset.truncatingRemainder(dividingBy: beat)
        if first < 0 { first += beat }

        func accentSum(from start: Double, step: Double) -> Double {
            guard let accents else { return 0 }
            var score = 0.0
            var t = start
            while t < duration {
                score += Double(accents.value(at: t))
                t += step
            }
            return score
        }

        // 1. On-beat vs off-beat: with steady 8th-note hats the full-band tempo comb can lock onto
        //    the off-beats; the bass accents decide which half-beat phase carries the beat.
        if accentSum(from: first + beat / 2, step: beat) > accentSum(from: first, step: beat) * 1.1 {
            first = (first + beat / 2).truncatingRemainder(dividingBy: beat)
        }

        // 2. Which beat is beat 1 of the bar: the strongest bass accents.
        var bestPhase = 0
        var bestScore = -Double.infinity
        for phase in 0..<beatsPerBar {
            let score = accentSum(from: first + Double(phase) * beat, step: bar)
            if score > bestScore {
                bestScore = score
                bestPhase = phase
            }
        }
        var downbeat = first + Double(bestPhase) * beat
        if let firstEventTime {
            let shift = floor((firstEventTime - downbeat + 0.25 * beat) / bar)
            downbeat += shift * bar
        }
        // A bar line a few ms before 0 is just estimation jitter: clamp it. Only push the downbeat a
        // whole bar later when it's clearly before the start of the audio.
        if downbeat < -0.25 * beat { downbeat += bar }
        return TempoGrid(bpm: tempo.bpm, beatsPerBar: beatsPerBar, beatUnit: beatUnit, downbeat: max(0, downbeat))
    }
}
