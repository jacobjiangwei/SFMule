import Foundation

nonisolated struct CommandOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

nonisolated enum ShellRunner {
    static let searchDirs: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.nvm/current/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
    }()

    static func enrichedEnvironment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for dir in searchDirs + current where !dir.isEmpty && !merged.contains(dir) {
            merged.append(dir)
        }
        env["PATH"] = merged.joined(separator: ":")
        for (k, v) in extra { env[k] = v }
        return env
    }

    static func findBinary(_ name: String) -> String? {
        let fm = FileManager.default
        if name.contains("/"), fm.isExecutableFile(atPath: name) { return name }
        for dir in (enrichedEnvironment()["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func run(
        executable: String,
        arguments: [String],
        cwd: URL? = nil,
        extraEnv: [String: String] = [:],
        timeoutSeconds: TimeInterval = 60
    ) async throws -> CommandOutput {
        let resolved = findBinary(executable) ?? executable
        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: resolved)
            proc.arguments = arguments
            proc.currentDirectoryURL = cwd
            proc.environment = enrichedEnvironment(extra: extraEnv)
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler { if proc.isRunning { proc.terminate() } }

            let ioGroup = DispatchGroup()
            let outBox = PipeDataBox(maxBytes: 8_000_000)
            let errBox = PipeDataBox(maxBytes: 2_000_000)

            func drain(_ handle: FileHandle, into box: PipeDataBox) {
                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { ioGroup.leave() }
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        box.append(chunk)
                    }
                }
            }

            proc.terminationHandler = { p in
                timer.cancel()
                ioGroup.notify(queue: .global(qos: .userInitiated)) {
                    let out = String(data: outBox.take(), encoding: .utf8) ?? ""
                    let err = String(data: errBox.take(), encoding: .utf8) ?? ""
                    cont.resume(returning: CommandOutput(exitCode: p.terminationStatus, stdout: out, stderr: err))
                }
            }
            do {
                try proc.run()
                drain(outPipe.fileHandleForReading, into: outBox)
                drain(errPipe.fileHandleForReading, into: errBox)
                timer.resume()
            } catch {
                timer.cancel()
                cont.resume(throwing: error)
            }
        }
    }

    static func runStreaming(
        executable: String,
        arguments: [String],
        cwd: URL? = nil,
        extraEnv: [String: String] = [:],
        timeoutSeconds: TimeInterval = 300,
        environment: [String: String]? = nil,
        onLine: @escaping @Sendable (String) -> Void
    ) async throws -> CommandOutput {
        let resolved = findBinary(executable) ?? executable
        let collector = StreamLineCollector()
        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: resolved)
            proc.arguments = arguments
            proc.currentDirectoryURL = cwd
            proc.environment = environment ?? enrichedEnvironment(extra: extraEnv)
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler { if proc.isRunning { proc.terminate() } }

            outPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty else { return }
                for line in collector.append(d, isStderr: false) { onLine(line) }
            }
            errPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty else { return }
                for line in collector.append(d, isStderr: true) { onLine(line) }
            }
            proc.terminationHandler = { p in
                timer.cancel()
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                for line in collector.flush(outTail: outPipe.fileHandleForReading.readDataToEndOfFile(), errTail: errPipe.fileHandleForReading.readDataToEndOfFile()) {
                    onLine(line)
                }
                let snap = collector.snapshot()
                cont.resume(returning: CommandOutput(exitCode: p.terminationStatus, stdout: snap.stdout, stderr: snap.stderr))
            }
            do { try proc.run(); timer.resume() } catch { timer.cancel(); cont.resume(throwing: error) }
        }
    }
}

private nonisolated final class StreamLineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var outPending = Data()
    private var errPending = Data()
    private var outFull = Data()
    private var errFull = Data()

    func append(_ data: Data, isStderr: Bool) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if isStderr { errFull.append(data); errPending.append(data); return drain(&errPending, flush: false) }
        outFull.append(data); outPending.append(data); return drain(&outPending, flush: false)
    }

    func flush(outTail: Data, errTail: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if !outTail.isEmpty { outFull.append(outTail); outPending.append(outTail) }
        if !errTail.isEmpty { errFull.append(errTail); errPending.append(errTail) }
        return drain(&outPending, flush: true) + drain(&errPending, flush: true)
    }

    func snapshot() -> (stdout: String, stderr: String) {
        lock.lock(); defer { lock.unlock() }
        return (String(data: outFull, encoding: .utf8) ?? "", String(data: errFull, encoding: .utf8) ?? "")
    }

    private func drain(_ buf: inout Data, flush: Bool) -> [String] {
        var lines: [String] = []
        while let sep = buf.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let chunk = buf[..<sep]
            buf.removeSubrange(...sep)
            if let s = String(data: chunk, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                lines.append(s)
            }
        }
        if flush, !buf.isEmpty {
            if let s = String(data: buf, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { lines.append(s) }
            buf.removeAll()
        }
        return lines
    }
}

private nonisolated final class PipeDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var data = Data()

    init(maxBytes: Int) { self.maxBytes = maxBytes }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        guard data.count < maxBytes else { return }
        let remaining = maxBytes - data.count
        data.append(chunk.prefix(remaining))
    }

    func take() -> Data {
        lock.lock(); defer { lock.unlock() }
        return data
    }
}
