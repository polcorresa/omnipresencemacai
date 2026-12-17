import Foundation

/// Captured result of a finished subprocess.
struct ProcessOutput: Sendable, Equatable {
    var exitCode: Int32
    var stdout: Data
    var stderr: Data

    var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

enum ProcessRunnerError: Error, Equatable {
    case launchFailed(String)
    case cancelled
}

/// Runs one subprocess with:
/// - stdout/stderr drained concurrently through `readabilityHandler` (no full-pipe deadlock),
/// - optional stdin data written on a background queue (SIGPIPE disabled on that fd),
/// - Swift Task cancellation → SIGTERM, then SIGKILL after `killGrace` seconds, then
///   `ProcessRunnerError.cancelled` is thrown once the process has exited.
enum ProcessRunner {
    static func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        stdin: Data? = nil,
        killGrace: TimeInterval = 2
    ) async throws -> ProcessOutput {
        let job = ProcessJob(killGrace: killGrace)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessOutput, Error>) in
                job.start(
                    executableURL: executableURL,
                    arguments: arguments,
                    environment: environment,
                    currentDirectoryURL: currentDirectoryURL,
                    stdin: stdin,
                    continuation: cont
                )
            }
        } onCancel: {
            job.cancel()
        }
    }
}

/// Mutable state for one run, guarded by `lock`.
private final class ProcessJob: @unchecked Sendable {
    private let lock = NSLock()
    private let killGrace: TimeInterval
    private var process: Process?
    private var cancelled = false
    private var continuation: CheckedContinuation<ProcessOutput, Error>?
    private var stdoutData = Data()
    private var stderrData = Data()
    private let drained = DispatchGroup()

    init(killGrace: TimeInterval) { self.killGrace = killGrace }

    func start(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]?,
        currentDirectoryURL: URL?,
        stdin: Data?,
        continuation: CheckedContinuation<ProcessOutput, Error>
    ) {
        lock.lock()
        if cancelled {
            lock.unlock()
            continuation.resume(throwing: ProcessRunnerError.cancelled)
            return
        }
        self.continuation = continuation

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectoryURL { process.currentDirectoryURL = currentDirectoryURL }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let inPipe: Pipe? = stdin != nil ? Pipe() : nil
        if let inPipe {
            process.standardInput = inPipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        drain(outPipe.fileHandleForReading) { chunk in self.stdoutData.append(chunk) }
        drain(errPipe.fileHandleForReading) { chunk in self.stderrData.append(chunk) }

        process.terminationHandler = { [self] proc in
            self.finish(exitCode: proc.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            self.continuation = nil
            lock.unlock()
            continuation.resume(throwing: ProcessRunnerError.launchFailed(error.localizedDescription))
            return
        }
        self.process = process
        lock.unlock()

        // Process closes the parent's copies of the child-side pipe ends after launch.
        if let inPipe, let stdin {
            let handle = inPipe.fileHandleForWriting
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                try? handle.write(contentsOf: stdin)
                try? handle.close()
            }
        }
    }

    private func drain(_ handle: FileHandle, append: @escaping (Data) -> Void) {
        drained.enter()
        var done = false
        handle.readabilityHandler = { [lock, drained] h in
            let chunk = h.availableData
            lock.lock()
            if chunk.isEmpty {
                h.readabilityHandler = nil
                if !done { done = true; lock.unlock(); drained.leave(); return }
            } else {
                append(chunk)
            }
            lock.unlock()
        }
    }

    private func finish(exitCode: Int32) {
        // Wait (bounded) for both pipes to reach EOF; a grandchild holding the pipe open
        // must not hang us forever.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            _ = drained.wait(timeout: .now() + 1)
            lock.lock()
            let cont = continuation
            continuation = nil
            let wasCancelled = cancelled
            let output = ProcessOutput(exitCode: exitCode, stdout: stdoutData, stderr: stderrData)
            lock.unlock()
            guard let cont else { return }
            if wasCancelled {
                cont.resume(throwing: ProcessRunnerError.cancelled)
            } else {
                cont.resume(returning: output)
            }
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let process = self.process
        lock.unlock()
        guard let process, process.isRunning else { return }
        process.terminate() // SIGTERM
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}
