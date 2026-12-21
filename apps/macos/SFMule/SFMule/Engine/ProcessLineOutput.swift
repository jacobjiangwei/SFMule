import Foundation

nonisolated final class ProcessLineOutput: @unchecked Sendable {
    let lines: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    private let output: FileHandle
    private let errors: FileHandle
    private let lock = NSLock()
    private var buffer = Data()
    private var errorBuffer = Data()
    private var status: Int32?

    init(output: FileHandle, errors: FileHandle) {
        self.output = output
        self.errors = errors
        (lines, continuation) = AsyncStream.makeStream()
        output.readabilityHandler = { [weak self] handle in self?.read(handle, isError: false) }
        errors.readabilityHandler = { [weak self] handle in self?.read(handle, isError: true) }
    }

    func finish(exitCode: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard status == nil else { return }
        output.readabilityHandler = nil
        errors.readabilityHandler = nil
        buffer.append(output.readDataToEndOfFile())
        errorBuffer.append(errors.readDataToEndOfFile())
        trimErrors()
        emitLines()
        if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) { continuation.yield(line) }
        buffer.removeAll()
        status = exitCode
        continuation.finish()
    }

    func result() -> (exitCode: Int32?, stderr: String) {
        lock.lock()
        defer { lock.unlock() }
        return (status, String(data: errorBuffer, encoding: .utf8) ?? "")
    }

    private func read(_ handle: FileHandle, isError: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard status == nil else { return }
        let chunk = handle.availableData
        if chunk.isEmpty { handle.readabilityHandler = nil; return }
        if isError { errorBuffer.append(chunk); trimErrors() }
        else { buffer.append(chunk); emitLines() }
    }

    private func emitLines() {
        while let end = buffer.firstIndex(of: 0x0A) {
            let data = buffer[..<end]
            buffer.removeSubrange(...end)
            if let line = String(data: data, encoding: .utf8), !line.isEmpty { continuation.yield(line) }
        }
    }

    private func trimErrors() {
        if errorBuffer.count > 6_000 { errorBuffer.removeFirst(errorBuffer.count - 6_000) }
    }
}
