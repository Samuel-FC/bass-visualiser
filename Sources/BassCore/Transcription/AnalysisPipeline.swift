import Foundation

public struct AnalysisSettings: Sendable, Hashable, Codable {
    /// Bass low-pass cutoff in Hz (applied before pitch analysis).
    public var lowPassCutoff: Double = 350
    public var constantQ = ConstantQConfiguration()
    public var salience = HarmonicSalience.Parameters()
    public var tracker = NoteTracker.Parameters()
    /// Analyse an AI-separated bass stem (HTDemucs) instead of the full mix, when the model is installed.
    public var separateBass = true
    /// How the tab places notes on the neck (re-fingering doesn't need a new analysis).
    public var fingering: FingeringStyle = .thickStrings
    /// Detect chords (Chordino-style) to label the tab and guide the bass notes.
    public var detectChords = true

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
    /// Separated stems the analysis used (nil when the full mix was analysed).
    public var stems: StemFiles?
    /// Detected chords (empty when chord detection is off).
    public var chords: [ChordLabel] = []
    /// Estimated tuning of the bass (offset from A440).
    public var tuning: TuningEstimator.Estimate?
}

/// End-to-end analysis: decode → (optional HTDemucs bass/drums separation) → low-pass/decimate →
/// CQT → NNLS salience → onsets → tempo → note tracking → fret assignment.
/// Synchronous and CPU-bound; call it from a background task. Checks `Task.isCancelled` between stages.
public enum AnalysisPipeline {
    public typealias ProgressHandler = @Sendable (AnalysisProgress) -> Void

    public static func analyze(
        url: URL,
        settings: AnalysisSettings = .init(),
        tuning: Tuning = .standardBass,
        separation: SeparationService? = nil,
        progress: @escaping ProgressHandler = { _ in }
    ) throws -> AnalysisResult {
        progress(.init(0.0, "Decoding audio"))
        let mix = try AudioLoader.loadMono(url: url)
        try Task.checkCancellation()

        guard settings.separateBass, let separation, separation.isModelInstalled else {
            return try analyze(audio: mix, settings: settings, tuning: tuning, progress: progress)
        }
        progress(.init(0.02, "Separating the bass"))
        let stems = try separation.stems(for: url) { fraction in
            progress(.init(0.02 + 0.5 * fraction, "Separating the bass"))
        }
        let bass = try AudioLoader.loadMono(url: stems.bass)
        let drums = try AudioLoader.loadMono(url: stems.drums)
        let harmony = settings.detectChords ? try AudioLoader.loadMono(url: stems.withoutBass) : nil
        try Task.checkCancellation()
        var result = try analyze(
            bass: bass, rhythm: drums, rhythmIsDrums: true, harmony: harmony, duration: mix.duration, settings: settings, tuning: tuning,
            progress: { progress(.init(0.52 + 0.48 * $0.fraction, $0.stage)) }
        )
        result.stems = stems
        return result
    }

    public static func analyze(
        audio: MonoAudio,
        settings: AnalysisSettings = .init(),
        tuning: Tuning = .standardBass,
        progress: @escaping ProgressHandler = { _ in }
    ) throws -> AnalysisResult {
        try analyze(
            bass: audio, rhythm: audio, harmony: settings.detectChords ? audio : nil,
            duration: audio.duration, settings: settings, tuning: tuning, progress: progress
        )
    }

    /// - Parameters:
    ///   - bass: the signal to transcribe (full mix or bass stem).
    ///   - rhythm: the signal for tempo/beats (full mix or drums stem).
    static func analyze(
        bass source: MonoAudio,
        rhythm: MonoAudio,
        rhythmIsDrums: Bool = false,
        harmony: MonoAudio? = nil,
        duration: Double,
        settings: AnalysisSettings,
        tuning: Tuning,
        progress: @escaping ProgressHandler
    ) throws -> AnalysisResult {
        progress(.init(0.08, "Isolating the bass"))
        let bass = BassPreprocessor.extract(source, cutoff: settings.lowPassCutoff)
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
        let fullBandWindow = Int(0.046 * rhythm.sampleRate)
        let rhythmEnvelope = OnsetDetector.spectralFlux(rhythm.samples, sampleRate: rhythm.sampleRate, windowSize: fullBandWindow)
        let tempo = TempoEstimator.estimate(rhythmEnvelope)
        try Task.checkCancellation()

        // Provisional grid (beat phase) for beat-synchronous chords.
        var grid = TempoGrid.suggested(
            from: tempo, accents: bassEnvelope, firstEventTime: bassOnsets.first, duration: duration,
            trustBeatPhase: rhythmIsDrums
        )
        var chords: [ChordLabel] = []
        if let harmony, tempo != nil {
            progress(.init(0.8, "Chords"))
            var chroma = ChordEstimator.chroma(of: harmony)
            chroma.bass = ChordEstimator.bassChroma(from: salience, frames: chroma.treble.count, hop: chroma.hop)
            let beats = grid.beatTimes(in: 0...duration)
            // 8th-note segments so anticipated changes ("4+") are seen where they happen.
            let eighths = beats.flatMap { [$0, $0 + grid.secondsPerBeat / 2] }.filter { $0 < duration }
            var chordParameters = ChordEstimator.Parameters()
            chordParameters.selfTransition = 0.97
            chords = ChordEstimator(parameters: chordParameters).estimate(chroma: chroma, beats: eighths, duration: duration)
            // Chord changes mark bar lines far more reliably than (often syncopated) bass attacks.
            if let downbeat = ChordEstimator.downbeatPhase(chords: chords, beats: beats, beatsPerBar: grid.beatsPerBar),
               downbeat.margin >= 1.2 {
                grid.downbeat = beats[downbeat.phase]
            }
            try Task.checkCancellation()
        }

        progress(.init(0.88, "Tracking notes"))
        let tracked = NoteTracker(parameters: settings.tracker).track(salience: salience, onsets: bassOnsets, chords: chords, spectrogram: spectrogram)
        let notes = FretAssigner(tuning: tuning, style: settings.fingering).assign(tracked)
        grid = grid.withBarOneBefore(notes.first?.start ?? bassOnsets.first)

        progress(.init(1.0, "Done"))
        return AnalysisResult(
            duration: duration,
            spectrogram: spectrogram,
            salience: salience,
            bassOnsets: bassOnsets,
            bassOnsetEnvelope: bassEnvelope,
            tempo: tempo,
            grid: grid,
            notes: notes,
            settings: settings,
            stems: nil,
            chords: chords,
            tuning: TuningEstimator.estimate(bass.samples, sampleRate: bass.sampleRate)
        )
    }
}

extension TempoGrid {
    /// Beat times inside `range`.
    public func beatTimes(in range: ClosedRange<Double>) -> [Double] {
        let first = Int(ceil((range.lowerBound - downbeat) / secondsPerBeat))
        let last = Int(floor((range.upperBound - downbeat) / secondsPerBeat))
        guard last >= first else { return [] }
        return (first...last).map { downbeat + Double($0) * secondsPerBeat }
    }

    /// The same bar phase with bar 1 moved to the bar line at (or just before) `firstEvent`.
    public func withBarOneBefore(_ firstEvent: Double?) -> TempoGrid {
        guard let firstEvent else { return self }
        var grid = self
        let shift = floor((firstEvent - downbeat + 0.25 * secondsPerBeat) / secondsPerBar)
        grid.downbeat += shift * secondsPerBar
        if grid.downbeat < -0.25 * secondsPerBeat { grid.downbeat += secondsPerBar }
        grid.downbeat = max(0, grid.downbeat)
        return grid
    }

    /// A grid from a tempo estimate. The bar phase is chosen where the bass accents are strongest
    /// and bar 1 is placed at (or just before) the first event.
    public static func suggested(
        from tempo: TempoEstimate?,
        accents: OnsetEnvelope?,
        firstEventTime: Double?,
        duration: Double,
        trustBeatPhase: Bool = false,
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
        //    the off-beats; the bass accents decide which half-beat phase carries the beat — unless the
        //    beat phase came from an isolated drums stem (`trustBeatPhase`), which is far more reliable
        //    than a (possibly syncopated) bass line.
        if !trustBeatPhase, accentSum(from: first + beat / 2, step: beat) > accentSum(from: first, step: beat) * 1.1 {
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
