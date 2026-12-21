import Foundation

nonisolated final class ACPWire: @unchecked Sendable {
    let lines: AsyncStream<String>
    private let input: FileHandle
    private let output: FileHandle
    private let continuation: AsyncStream<String>.Continuation
    private let lock = NSLock()
    private var buffer = Data()
    private var errorBuffer = Data()
    private var closed = false

    init(input: FileHandle, output: FileHandle) {
        self.input = input
        self.output = output
        (lines, continuation) = AsyncStream.makeStream()
        output.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let chunk = handle.availableData
            if chunk.isEmpty { self.finish() }
            else { self.append(chunk) }
        }
    }

    func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object) + Data([0x0A])
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw StoreError.invalid("ACP 连接已关闭") }
        try input.write(contentsOf: data)
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        output.readabilityHandler = nil
        buffer.append(output.readDataToEndOfFile())
        while let end = buffer.firstIndex(of: 0x0A) {
            let data = buffer[..<end]
            buffer.removeSubrange(...end)
            if let line = String(data: data, encoding: .utf8) { continuation.yield(line) }
        }
        if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) { continuation.yield(line) }
        continuation.finish()
    }

    func appendError(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        errorBuffer.append(chunk)
        if errorBuffer.count > 6_000 { errorBuffer.removeFirst(errorBuffer.count - 6_000) }
    }

    var errorText: String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: errorBuffer, encoding: .utf8) ?? ""
    }

    private func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        buffer.append(chunk)
        while let end = buffer.firstIndex(of: 0x0A) {
            let data = buffer[..<end]
            buffer.removeSubrange(...end)
            if let line = String(data: data, encoding: .utf8) { continuation.yield(line) }
        }
    }
}
