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
