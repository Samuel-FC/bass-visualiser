import Foundation

/// Produces (and caches) bass / drums / without-bass stems for audio files using HTDemucs.
/// Thread-safe; the Core ML model is loaded lazily on first use and kept in memory.
public final class SeparationService: @unchecked Sendable {
    public let modelInfo: SeparationModelInfo
    public let store: ModelStore
    public let cache: StemCache
    private let lock = NSLock()
    private var model: CoreMLStemModel?

    public init(modelInfo: SeparationModelInfo = .htdemucs, store: ModelStore = ModelStore(), cache: StemCache = StemCache()) {
        self.modelInfo = modelInfo
        self.store = store
        self.cache = cache
    }

    public var isModelInstalled: Bool { store.isInstalled(modelInfo) }

    public func installModel(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try await store.install(modelInfo, progress: progress)
    }

    /// Cached stems if available, otherwise separates now (CPU/GPU heavy: ~10–60 s per song).
    public func stems(for url: URL, progress: (@Sendable (Double) -> Void)? = nil) throws -> StemFiles {
        if let cached = cache.cached(for: url) {
            progress?(1)
            return cached
        }
        let model = try loadModel()
        let stereo = try AudioLoader.loadStereo(url: url, sampleRate: 44_100)
        try Task.checkCancellation()
        let separated = try StemSeparator.separate(stereo: stereo.channels, sampleRate: stereo.sampleRate, model: model, progress: progress)
        try Task.checkCancellation()
        return try cache.store(separated, for: url)
    }

    private func loadModel() throws -> CoreMLStemModel {
        lock.lock()
        defer { lock.unlock() }
        if let model { return model }
        let loaded = try CoreMLStemModel(compiledModelURL: store.compiledURL(for: modelInfo))
        model = loaded
        return loaded
    }
}
