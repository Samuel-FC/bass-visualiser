import AVFoundation
import Foundation
import Testing
@testable import BassCore
@testable import BassVisualiser

/// Renders the playback graph offline (no audio device needed) and checks that playback speed matches
/// the rate setting whatever the file's sample rate. Regression test for 48 kHz files playing at ~92 %
/// (and ~1.5 semitones flat) because the time-pitch unit's output stayed at 44.1 kHz.
@Suite("Playback speed")
struct PlaybackSpeedTests {
    /// Seconds of the file consumed per second of rendered output.
    static func measuredSpeed(fileRate: Double, outputRate: Double, rate: Float) throws -> Double {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-speed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tone.wav")
        let samples = (0..<Int(fileRate * 4)).map { Float(0.2 * sin(2 * Double.pi * 110 * Double($0) / fileRate)) }
        try AudioLoader.writeWAV(MonoAudio(samples: samples, sampleRate: fileRate), to: url)
        let file = try AVAudioFile(forReading: url)

        let engine = AVAudioEngine()
        let output = try #require(AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: output, maximumFrameCount: 4096)
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        let eq = AVAudioUnitEQ(numberOfBands: 2)
        [player, timePitch, eq].forEach(engine.attach)
        eq.bypass = true
        timePitch.rate = rate
        PlaybackController.connectGraph(engine: engine, player: player, timePitch: timePitch, eq: eq, format: file.processingFormat)
        player.scheduleFile(file, at: nil)
        try engine.start()
        player.play()

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
        let warmUp = Int(outputRate * 0.25) // time-pitch latency
        let measured = Int(outputRate * 1.5)
        var rendered = 0
        var startFrame: AVAudioFramePosition = 0
        while rendered < warmUp + measured {
            _ = try engine.renderOffline(4096, to: buffer)
            rendered += Int(buffer.frameLength)
            if rendered >= warmUp, startFrame == 0 {
                startFrame = try position(of: player)
            }
        }
        let endFrame = try position(of: player)
        engine.stop()
        let consumedSeconds = Double(endFrame - startFrame) / fileRate
        let outputSeconds = Double(rendered - warmUp) / outputRate
        return consumedSeconds / outputSeconds
    }

    /// Frames of the file the player has handed on so far.
    static func position(of player: AVAudioPlayerNode) throws -> AVAudioFramePosition {
        let renderTime = try #require(player.lastRenderTime)
        return try #require(player.playerTime(forNodeTime: renderTime)).sampleTime
    }

    @Test(arguments: [44_100.0, 48_000.0, 96_000.0])
    func normalSpeedIsRealTime(fileRate: Double) throws {
        let speed = try Self.measuredSpeed(fileRate: fileRate, outputRate: 44_100, rate: 1)
        #expect(abs(speed - 1) < 0.02, "a \(Int(fileRate)) Hz file plays at \(Int((speed * 100).rounded()))%")
    }

    @Test func speedControlScalesTheTempo() throws {
        let half = try Self.measuredSpeed(fileRate: 48_000, outputRate: 44_100, rate: 0.5)
        let fast = try Self.measuredSpeed(fileRate: 48_000, outputRate: 48_000, rate: 1.5)
        #expect(abs(half - 0.5) < 0.02, "50% plays at \(Int((half * 100).rounded()))%")
        #expect(abs(fast - 1.5) < 0.03, "150% plays at \(Int((fast * 100).rounded()))%")
    }
}

/// Renders the playback graph offline and checks the time-pitch unit transposes the audio by the
/// requested cents, at normal and slowed-down speed.
@Suite("Playback transposition")
struct PlaybackPitchTests {
    /// Dominant frequency of the rendered output, from zero crossings after the time-pitch latency.
    static func renderedFrequency(of toneHz: Double, cents: Float, rate: Float = 1, fileRate: Double = 48_000) throws -> Double {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bassvis-pitch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tone.wav")
        let samples = (0..<Int(fileRate * 4)).map { Float(0.3 * sin(2 * Double.pi * toneHz * Double($0) / fileRate)) }
        try AudioLoader.writeWAV(MonoAudio(samples: samples, sampleRate: fileRate), to: url)
        let file = try AVAudioFile(forReading: url)

        let outputRate = 44_100.0
        let engine = AVAudioEngine()
        let output = try #require(AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: output, maximumFrameCount: 4096)
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        let eq = AVAudioUnitEQ(numberOfBands: 2)
        [player, timePitch, eq].forEach(engine.attach)
        eq.bypass = true
        timePitch.rate = rate
        timePitch.pitch = cents
        PlaybackController.connectGraph(engine: engine, player: player, timePitch: timePitch, eq: eq, format: file.processingFormat)
        player.scheduleFile(file, at: nil)
        try engine.start()
        player.play()

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
        var rendered: [Float] = []
        while rendered.count < Int(outputRate * 1.5) {
            _ = try engine.renderOffline(4096, to: buffer)
            let channel = try #require(buffer.floatChannelData?[0])
            rendered.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        engine.stop()
        let measured = Array(rendered[Int(outputRate * 0.4)...])
        var crossings = 0
        for i in 1..<measured.count where measured[i - 1] < 0 && measured[i] >= 0 { crossings += 1 }
        return Double(crossings) / (Double(measured.count) / outputRate)
    }

    @Test(arguments: [(Float(0), 1.0), (-200, 0.890899), (300, 1.189207), (1200, 2.0)])
    func transposesTheAudio(cents: Float, ratio: Double) throws {
        let frequency = try Self.renderedFrequency(of: 110, cents: cents)
        let cents = 1200 * log2(frequency / (110 * ratio))
        #expect(abs(cents) < 15, "rendered \(String(format: "%.1f", frequency)) Hz, \(String(format: "%.0f", cents)) cents off")
    }

    @Test func transposingWorksWhileSlowedDown() throws {
        let frequency = try Self.renderedFrequency(of: 110, cents: -200, rate: 0.5)
        #expect(abs(1200 * log2(frequency / (110 * 0.890899))) < 15, "rendered \(frequency) Hz")
    }
}
