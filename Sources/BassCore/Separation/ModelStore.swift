import CoreML
import CryptoKit
import Foundation

/// A downloadable, pinned Core ML model.
public struct SeparationModelInfo: Sendable {
    public var name: String
    public var downloadURL: URL
    public var sha256: String
    public var byteCount: Int64

    /// HTDemucs (Meta, MIT) converted to Core ML (slaughters85j/htdemucs-coreml, MIT), pinned revision.
    public static let htdemucs = SeparationModelInfo(
        name: "htdemucs",
        downloadURL: URL(string: "https://huggingface.co/slaughters85j/htdemucs-coreml/resolve/a914c0702e346a969b1099991f93b3fceb1d38fd/htdemucs.mlpackage.zip")!,
        sha256: "753276a6bfe2013cf3b03ab33fd038cb6138e0d933ce985724d7cf385df66a98",
        byteCount: 287_214_824
    )
}

public enum ModelStoreError: Error, LocalizedError {
    case checksumMismatch
    case unzipFailed
    case packageMissing

    public var errorDescription: String? {
        switch self {
        case .checksumMismatch: "The downloaded model is damaged (checksum mismatch). Please try again."
        case .unzipFailed: "The downloaded model couldn’t be unpacked."
        case .packageMissing: "The download didn’t contain a Core ML model."
        }
    }
}

/// Downloads (once), verifies, unpacks and compiles separation models into Application Support.
public struct ModelStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent("Bass visualiser/Models", isDirectory: true)
        }
    }

    public func compiledURL(for model: SeparationModelInfo) -> URL {
        directory.appendingPathComponent("\(model.name).mlmodelc", isDirectory: true)
    }

    public func isInstalled(_ model: SeparationModelInfo) -> Bool {
        FileManager.default.fileExists(atPath: compiledURL(for: model).appendingPathComponent("coremldata.bin").path)
            || FileManager.default.fileExists(atPath: compiledURL(for: model).path)
    }

    /// Downloads, checks the SHA-256, unzips and compiles the model. `progress` reports 0…1 for the
    /// download; compilation follows (a few seconds).
    @discardableResult
    public func install(_ model: SeparationModelInfo, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let work = directory.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1. Download with progress.
        let delegate = DownloadProgressDelegate(expected: model.byteCount, progress: progress)
        let (downloaded, _) = try await URLSession.shared.download(from: model.downloadURL, delegate: delegate)
        let zip = work.appendingPathComponent("model.zip")
        try fm.moveItem(at: downloaded, to: zip)

        // 2. Verify.
        guard try Self.sha256(of: zip) == model.sha256.lowercased() else { throw ModelStoreError.checksumMismatch }

        // 3. Unzip with ditto (always present on macOS).
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw ModelStoreError.unzipFailed }
        guard let package = fm.enumerator(at: unpacked, includingPropertiesForKeys: nil)?
            .compactMap({ $0 as? URL })
            .first(where: { $0.pathExtension == "mlpackage" })
        else { throw ModelStoreError.packageMissing }

        // 4. Compile and move into place.
        let compiled = try await MLModel.compileModel(at: package)
        let destination = compiledURL(for: model)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: compiled, to: destination)
        progress(1)
        return destination
    }

    public func remove(_ model: SeparationModelInfo) throws {
        let url = compiledURL(for: model)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 8 << 20), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let expected: Int64
    let progress: @Sendable (Double) -> Void

    init(expected: Int64, progress: @escaping @Sendable (Double) -> Void) {
        self.expected = expected
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expected
        progress(min(0.99, Double(totalBytesWritten) / Double(max(total, 1))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Handled by the async `download(from:delegate:)` call.
    }
}
