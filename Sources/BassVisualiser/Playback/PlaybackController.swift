import AVFoundation
import Observation

/// Audio playback: PlayerNode → TimePitch (speed and transposition) → low-pass EQ ("bass solo") → main mixer.
///
/// `currentTime` is refreshed ~30×/s while playing (for readouts / auto-scroll). Views that need
/// a smooth cursor should call `liveTime()` from inside a `TimelineView(.animation)`.
@MainActor
@Observable
final class PlaybackController {
    private(set) var isPlaying = false
    private(set) var isLoaded = false
    private(set) var duration: TimeInterval = 0
    private(set) var currentTime: TimeInterval = 0
    /// False when there's no audio output device (e.g. headless CI): files still load, playback is a no-op.
    private(set) var hasOutputDevice = true

    /// Playback speed, 0.25…1.5. Pitch is preserved.
    var rate: Float = 1 {
        didSet { timePitch.rate = rate }
    }

    /// Pitch shift in cents (±2400), independent of the speed. Used to transpose the song.
    var pitchCents: Float = 0 {
        didSet { timePitch.pitch = pitchCents }
    }

    /// Low-pass the monitored signal so the bass stands out.
    var bassSolo = false {
        didSet { eq.bypass = !bassSolo }
    }

    static let rateRange: ClosedRange<Float> = 0.25...1.5

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private let timePitch = AVAudioUnitTimePitch()
    @ObservationIgnored private let eq = AVAudioUnitEQ(numberOfBands: 2)
    @ObservationIgnored private var file: AVAudioFile?
    @ObservationIgnored private var sampleRate: Double = 44_100
    @ObservationIgnored private var segmentStartFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var scheduleGeneration = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var rangeStopTask: Task<Void, Never>?

    init() {
        engine.attach(player)
        engine.attach(timePitch)
        engine.attach(eq)
        // Two cascaded 2-pole low-passes ≈ 24 dB/oct around the bass region.
        for band in eq.bands {
            band.filterType = .lowPass
            band.frequency = 400
            band.bandwidth = 0.5
            band.bypass = false
        }
        eq.bypass = true
    }

    func load(url: URL) throws {
        stop()
        let file = try AVAudioFile(forReading: url)
        self.file = file
        sampleRate = file.processingFormat.sampleRate
        duration = Double(file.length) / sampleRate

        // Connecting to the output with no device raises an Objective-C exception, so check first.
        hasOutputDevice = engine.outputNode.outputFormat(forBus: 0).channelCount > 0
        if hasOutputDevice {
            Self.connectGraph(engine: engine, player: player, timePitch: timePitch, eq: eq, format: file.processingFormat)
            engine.prepare()
        }

        isLoaded = true
        seek(to: 0)
    }

    /// Swaps the audio (e.g. mix ↔ bass stem) keeping the position and play state.
    func replaceSource(url: URL) throws {
        let time = liveTime()
        let wasPlaying = isPlaying
        try load(url: url)
        seek(to: time)
        if wasPlaying { play() }
    }

    func unload() {
        stop()
        file = nil
        isLoaded = false
        duration = 0
        currentTime = 0
    }

    func togglePlayPause() {
        rangeStopTask?.cancel()
        isPlaying ? pause() : play()
    }

    func play() {
        guard isLoaded, !isPlaying, hasOutputDevice else { return }
        if currentTime >= duration - 0.01 { seek(to: 0) }
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            NSLog("Bass visualiser: audio engine failed to start: \(error)")
            return
        }
        player.play()
        isPlaying = true
        startTicker()
    }

    func pause() {
        guard isPlaying else { return }
        let time = liveTime()
        isPlaying = false
        stopTicker()
        seek(to: time)
    }

    func stop() {
        isPlaying = false
        stopTicker()
        scheduleGeneration += 1
        player.stop()
    }

    /// Jump to `time` seconds, keeping the play/pause state.
    func seek(to time: TimeInterval) {
        guard let file else { return }
        let clamped = min(max(time, 0), duration)
        segmentStartFrame = min(AVAudioFramePosition(clamped * sampleRate), file.length)
        currentTime = clamped
        guard hasOutputDevice else { return }

        let wasPlaying = isPlaying
        scheduleGeneration += 1
        player.stop()
        scheduleFromCurrentFrame()

        if wasPlaying {
            player.play()
        }
    }

    /// Plays `start…end` once (used to audition a single note), then pauses.
    func playRange(_ start: TimeInterval, _ end: TimeInterval) {
        rangeStopTask?.cancel()
        seek(to: start)
        play()
        let duration = max(0.05, (end - start) / Double(max(rate, 0.1)))
        rangeStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled, self.isPlaying else { return }
            self.pause()
        }
    }

    func skip(by seconds: TimeInterval) {
        seek(to: liveTime() + seconds)
    }

    /// Precise current playback position, computed from the render clock.
    func liveTime() -> TimeInterval {
        guard isPlaying,
              let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime)
        else { return currentTime }
        let frame = segmentStartFrame + playerTime.sampleTime
        return min(max(Double(frame) / sampleRate, 0), duration)
    }

    /// Wires player → time-pitch → EQ → main mixer with every link at the file's own format; only the
    /// main mixer converts to the output device's rate.
    ///
    /// Don't pass `format: nil` for the time-pitch output: the unit then keeps its default 44.1 kHz
    /// output while reading the file's rate, and it doesn't resample. A 48 kHz file played ~8 % slow
    /// and ~1.5 semitones flat (44.1 / 48), with the playhead slowed down to match.
    nonisolated static func connectGraph(
        engine: AVAudioEngine,
        player: AVAudioPlayerNode,
        timePitch: AVAudioUnitTimePitch,
        eq: AVAudioUnitEQ,
        format: AVAudioFormat
    ) {
        engine.disconnectNodeOutput(player)
        engine.disconnectNodeOutput(timePitch)
        engine.disconnectNodeOutput(eq)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
    }

    // MARK: - Private

    private func scheduleFromCurrentFrame() {
        guard let file else { return }
        let remaining = file.length - segmentStartFrame
        guard remaining > 0 else { return }
        let generation = scheduleGeneration
        player.scheduleSegment(
            file,
            startingFrame: segmentStartFrame,
            frameCount: AVAudioFrameCount(remaining),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                self?.segmentFinished(generation: generation)
            }
        }
    }

    private func segmentFinished(generation: Int) {
        // Ignore callbacks from segments that were cancelled by a seek/stop.
        guard generation == scheduleGeneration, isPlaying else { return }
        isPlaying = false
        stopTicker()
        currentTime = duration
        scheduleGeneration += 1
        player.stop()
        segmentStartFrame = file?.length ?? 0
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPlaying else { return }
                self.currentTime = self.liveTime()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }
}
