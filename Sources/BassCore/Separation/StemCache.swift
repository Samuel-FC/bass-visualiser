import Foundation

/// Locations of a track's cached stems (16-bit WAV, 44.1 kHz stereo).
public struct StemFiles: Sendable, Hashable {
    public var bass: URL
    public var drums: URL
    public var withoutBass: URL

    public var all: [URL] { [bass, drums, withoutBass] }
}

/// Caches separated stems in Application Support, keyed like `TranscriptStore` (path, size, mtime),
/// so re-analysis and playback-source switching don't separate again.
public struct StemCache: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent("Bass visualiser/Stems", isDirectory: true)
        }
    }

    public func files(for audioURL: URL) -> StemFiles {
        let folder = directory.appendingPathComponent(TranscriptStore.key(for: audioURL), isDirectory: true)
        return StemFiles(
            bass: folder.appendingPathComponent("bass.wav"),
            drums: folder.appendingPathComponent("drums.wav"),
            withoutBass: folder.appendingPathComponent("without-bass.wav")
        )
    }

    public func cached(for audioURL: URL) -> StemFiles? {
        let files = files(for: audioURL)
        return files.all.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } ? files : nil
    }

    @discardableResult
    public func store(_ stems: SeparatedStems, for audioURL: URL) throws -> StemFiles {
        let files = files(for: audioURL)
        try FileManager.default.createDirectory(at: files.bass.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AudioLoader.writeWAV(channels: stems.bass, sampleRate: stems.sampleRate, to: files.bass)
        try AudioLoader.writeWAV(channels: stems.drums, sampleRate: stems.sampleRate, to: files.drums)
        try AudioLoader.writeWAV(channels: stems.withoutBass, sampleRate: stems.sampleRate, to: files.withoutBass)
        return files
    }

    /// Total size of all cached stems in bytes.
    public func diskUsage() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    public func removeAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}
