import Foundation

/// Which output stream of a child process a line came from.
public enum ProcessStream: Sendable {
    case stdout
    case stderr
}

public struct ProcessResult: Sendable {
    public var status: Int32
    /// The last lines written to each stream (for version strings and error messages).
    public var stdoutTail: [String]
    public var stderrTail: [String]
}

/// Runs an external command and streams its output line by line (`\n` and `\r` both end a line).
/// Cancelling the calling task terminates the process and throws `CancellationError`.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        tailLength: Int = 40,
        onLine: @escaping @Sendable (ProcessStream, String) -> Void = { _, _ in }
    ) async throws -> ProcessResult {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let run = RunState(process: process, tailLength: tailLength, onLine: onLine)

        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                run.start(stdout: stdout.fileHandleForReading, stderr: stderr.fileHandleForReading, continuation: continuation)
            }
        } onCancel: {
            run.cancel()
        }
        try Task.checkCancellation()
        return result
    }
}

/// Lock-protected bookkeeping for one run. It finishes once the process has exited and both pipes
/// reached EOF, or 2 s after exit if a lingering grandchild keeps a pipe open.
private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private let tailLength: Int
    private let onLine: @Sendable (ProcessStream, String) -> Void
    private var buffers: [ProcessStream: Data] = [.stdout: Data(), .stderr: Data()]
    private var tails: [ProcessStream: [String]] = [.stdout: [], .stderr: []]
    private var handles: [FileHandle] = []
    private var openStreams = 2
    private var launched = false
    private var exited = false
    private var cancelled = false
    private var continuation: CheckedContinuation<ProcessResult, Error>?

    init(process: Process, tailLength: Int, onLine: @escaping @Sendable (ProcessStream, String) -> Void) {
        self.process = process
        self.tailLength = tailLength
        self.onLine = onLine
    }

    func start(stdout: FileHandle, stderr: FileHandle, continuation: CheckedContinuation<ProcessResult, Error>) {
        for (handle, stream) in [(stdout, ProcessStream.stdout), (stderr, ProcessStream.stderr)] {
            handle.readabilityHandler = { [self] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    streamClosed(stream)
                } else {
                    receive(data, on: stream)
                }
            }
        }
        process.terminationHandler = { [self] _ in processExited() }

        lock.lock()
        handles = [stdout, stderr]
        guard !cancelled else {
            lock.unlock()
            clearHandlers()
            continuation.resume(throwing: CancellationError())
            return
        }
        do {
            try process.run()
            launched = true
            self.continuation = continuation
            lock.unlock()
        } catch {
            lock.unlock()
            clearHandlers()
            continuation.resume(throwing: error)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = launched && !exited
        lock.unlock()
        if running { process.terminate() }
    }

    private func clearHandlers() {
        for handle in handles { handle.readabilityHandler = nil }
    }

    private func receive(_ data: Data, on stream: ProcessStream) {
        lock.lock()
        defer { lock.unlock() }
        buffers[stream, default: Data()].append(data)
        emitLines(stream, flush: false)
    }

    private func streamClosed(_ stream: ProcessStream) {
        lock.lock()
        defer { lock.unlock() }
        emitLines(stream, flush: true)
        openStreams -= 1
        finishIfDone(force: false)
    }

    private func processExited() {
        lock.lock()
        exited = true
        finishIfDone(force: false)
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock()
            defer { lock.unlock() }
            finishIfDone(force: true)
        }
    }

    /// Called with the lock held.
    private func finishIfDone(force: Bool) {
        guard exited, let continuation, force || openStreams <= 0 else { return }
        if force {
            clearHandlers()
            emitLines(.stdout, flush: true)
            emitLines(.stderr, flush: true)
        }
        self.continuation = nil
        continuation.resume(returning: ProcessResult(
            status: process.terminationStatus,
            stdoutTail: tails[.stdout] ?? [],
            stderrTail: tails[.stderr] ?? []
        ))
    }

    /// Called with the lock held.
    private func emitLines(_ stream: ProcessStream, flush: Bool) {
        guard var buffer = buffers[stream] else { return }
        while let end = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            emit(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self), on: stream)
            buffer.removeSubrange(buffer.startIndex...end)
        }
        if flush, !buffer.isEmpty {
            emit(String(decoding: buffer, as: UTF8.self), on: stream)
            buffer.removeAll()
        }
        buffers[stream] = buffer
    }

    private func emit(_ line: String, on stream: ProcessStream) {
        guard !line.isEmpty else { return }
        var tail = tails[stream] ?? []
        tail.append(line)
        if tail.count > tailLength { tail.removeFirst(tail.count - tailLength) }
        tails[stream] = tail
        onLine(stream, line)
    }
}
