import Foundation

/// User-edited transcription saved next to (but not inside) the audio file's identity.
public struct SavedTranscript: Codable, Sendable {
    public var version = 1
    public var notes: [Note]
    public var grid: TempoGrid
    public var settings: AnalysisSettings
    /// Semitones the song was transposed when saved; `notes` are written in that key.
    public var transposition: Int
    public var savedAt: Date

    public init(notes: [Note], grid: TempoGrid, settings: AnalysisSettings, transposition: Int = 0, savedAt: Date = Date()) {
        self.notes = notes
        self.grid = grid
        self.settings = settings
        self.transposition = transposition
        self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey { case version, notes, grid, settings, transposition, savedAt }

    /// Notes and grid are required; analysis settings evolve between versions, so a transcript saved
    /// by an older build still loads (with default settings) instead of being silently dropped.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? 1
        notes = try container.decode([Note].self, forKey: .notes)
        grid = try container.decode(TempoGrid.self, forKey: .grid)
        settings = (try? container.decode(AnalysisSettings.self, forKey: .settings)) ?? AnalysisSettings()
        transposition = (try? container.decode(Int.self, forKey: .transposition)) ?? 0
        savedAt = (try? container.decode(Date.self, forKey: .savedAt)) ?? Date()
    }
}

/// Autosaves edited transcriptions as JSON in Application Support, keyed by the audio file's
/// path, size and modification date (so a changed file starts fresh).
public struct TranscriptStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent("Bass visualiser/Transcriptions", isDirectory: true)
        }
    }

    public static func key(for audioURL: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: audioURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let identity = "\(audioURL.standardizedFileURL.path)|\(size)|\(Int(modified))"
        // FNV-1a 64-bit: stable across launches (unlike Hasher).
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in identity.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }

    private func fileURL(for audioURL: URL) -> URL {
        directory.appendingPathComponent(Self.key(for: audioURL)).appendingPathExtension("json")
    }

    public func load(for audioURL: URL) -> SavedTranscript? {
        guard let data = try? Data(contentsOf: fileURL(for: audioURL)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SavedTranscript.self, from: data)
    }

    public func save(_ transcript: SavedTranscript, for audioURL: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(transcript).write(to: fileURL(for: audioURL), options: .atomic)
    }

    public func remove(for audioURL: URL) {
        try? FileManager.default.removeItem(at: fileURL(for: audioURL))
    }
}
