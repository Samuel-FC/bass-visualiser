import Accelerate
import AVFoundation

/// Mono Float32 audio at the file's native sample rate.
public struct MonoAudio: Sendable {
    public var samples: [Float]
    public var sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: Double { Double(samples.count) / sampleRate }
}

public enum AudioLoaderError: Error, LocalizedError {
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "The audio file couldn’t be decoded (\(reason))."
        }
    }
}

/// Decodes any Core Audio-supported file (mp3, wav, m4a/aac/alac, flac, aiff) to mono.
public enum AudioLoader {
    public static func loadMono(url: URL) throws -> MonoAudio {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat // Float32, de-interleaved
        let channels = Int(format.channelCount)
        guard channels > 0 else { throw AudioLoaderError.unreadable("no channels") }

        let chunk: AVAudioFrameCount = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw AudioLoaderError.unreadable("couldn’t allocate buffer")
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(file.length))
        var mix = [Float](repeating: 0, count: Int(chunk))
        let scale = 1 / Float(channels)

        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            let count = Int(buffer.frameLength)
            guard count > 0, let data = buffer.floatChannelData else { break }
            if channels == 1 {
                samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: count))
            } else {
                mix.withUnsafeMutableBufferPointer { out in
                    guard let dst = out.baseAddress else { return }
                    let n = vDSP_Length(count)
                    var zero: Float = 0
                    var gain = scale
                    vDSP_vfill(&zero, dst, 1, n)
                    for channel in 0..<channels {
                        vDSP_vadd(dst, 1, data[channel], 1, dst, 1, n)
                    }
                    vDSP_vsmul(dst, 1, &gain, dst, 1, n)
                }
                samples.append(contentsOf: mix[0..<count])
            }
        }
        return MonoAudio(samples: samples, sampleRate: format.sampleRate)
    }

    /// Decodes and resamples to stereo Float32 at `sampleRate` (mono files are duplicated).
    /// Returns planar channels [left, right].
    public static func loadStereo(url: URL, sampleRate: Double = 44_100) throws -> (channels: [[Float]], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target)
        else { throw AudioLoaderError.unreadable("couldn’t create a converter") }
        if source.channelCount == 1 {
            converter.channelMap = [0, 0]
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

        let chunk: AVAudioFrameCount = 1 << 15
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: chunk) else {
            throw AudioLoaderError.unreadable("couldn’t allocate buffer")
        }
        let ratio = sampleRate / source.sampleRate
        let outCapacity = AVAudioFrameCount(Double(chunk) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCapacity) else {
            throw AudioLoaderError.unreadable("couldn’t allocate buffer")
        }
        var left: [Float] = [], right: [Float] = []
        let expected = Int(Double(file.length) * ratio) + 4096
        left.reserveCapacity(expected)
        right.reserveCapacity(expected)

        // The converter's input block is @Sendable but is called synchronously inside `convert`;
        // a small reference type holds the read state.
        let feed = ConverterFeed(file: file, buffer: input, chunk: chunk)
        while true {
            output.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                feed.next(inputStatus)
            }
            if let conversionError { throw conversionError }
            if let readError = feed.error { throw readError }
            let count = Int(output.frameLength)
            if count > 0, let data = output.floatChannelData {
                left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: count))
                right.append(contentsOf: UnsafeBufferPointer(start: data[1], count: count))
            }
            if status == .endOfStream || status == .error || (count == 0 && feed.finished) { break }
        }
        return ([left, right], sampleRate)
    }

    /// Writes planar stereo (or mono) Float32 channels as a 16-bit WAV.
    public static func writeWAV(channels: [[Float]], sampleRate: Double, to url: URL) throws {
        let channelCount = channels.count
        let frames = channels.first?.count ?? 0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channelCount)) else {
            throw AudioLoaderError.unreadable("bad format")
        }
        let block = 1 << 16
        var offset = 0
        while offset < frames {
            let count = min(block, frames - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let data = buffer.floatChannelData
            else { throw AudioLoaderError.unreadable("couldn’t allocate buffer") }
            buffer.frameLength = AVAudioFrameCount(count)
            for c in 0..<channelCount {
                channels[c].withUnsafeBufferPointer { src in
                    data[c].update(from: src.baseAddress! + offset, count: count)
                }
            }
            try file.write(from: buffer)
            offset += count
        }
    }

    /// Writes mono Float32 samples as a 16-bit WAV (used by tests and tooling).
    public static func writeWAV(_ audio: MonoAudio, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: audio.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { throw AudioLoaderError.unreadable("couldn’t allocate buffer") }
        buffer.frameLength = AVAudioFrameCount(audio.samples.count)
        audio.samples.withUnsafeBufferPointer { src in
            channel.update(from: src.baseAddress!, count: src.count)
        }
        try file.write(from: buffer)
    }
}

/// Feeds file buffers to an `AVAudioConverter` (used synchronously inside `convert`).
private final class ConverterFeed: @unchecked Sendable {
    let file: AVAudioFile
    let buffer: AVAudioPCMBuffer
    let chunk: AVAudioFrameCount
    private(set) var finished = false
    private(set) var error: Error?

    init(file: AVAudioFile, buffer: AVAudioPCMBuffer, chunk: AVAudioFrameCount) {
        self.file = file
        self.buffer = buffer
        self.chunk = chunk
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        // Reading at end-of-file throws a bare Objective-C error, so stop before it.
        if finished || file.framePosition >= file.length {
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        do {
            try file.read(into: buffer, frameCount: chunk)
        } catch {
            self.error = error
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        if buffer.frameLength == 0 {
            finished = true
            status.pointee = .endOfStream
            return nil
        }
        status.pointee = .haveData
        return buffer
    }
}
