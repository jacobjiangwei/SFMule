import Foundation

nonisolated struct AgentLogPage: Sendable {
    let entries: [AgentLogRecord]
    let nextEndOffset: UInt64
    let hasMore: Bool
    let totalBytes: UInt64
}

actor AgentLogFileStore {
    let paths: WorkspacePaths
    let encoder: JSONEncoder
    let decoder: JSONDecoder
    var activeSessions: Set<String> = []
    private var streams: [String: [UUID: AsyncStream<AgentLogRecord>.Continuation]] = [:]

    init(paths: WorkspacePaths) {
        self.paths = paths
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        decoder = dec
    }

    func logFileURL(workspaceID: String, agentID: String, sessionID: String? = nil) throws -> URL {
        let root = paths.agentLogsDir(workspaceID, agentID: agentID)
        guard let sessionID else { return root.appendingPathComponent("agent.jsonl") }
        guard UUID(uuidString: sessionID) != nil else { throw StoreError.invalid("Session 日志编号无效") }
        return root.appendingPathComponent("sessions", isDirectory: true).appendingPathComponent("\(sessionID).jsonl")
    }

    func append(workspaceID: String, agentID: String, record: AgentLogRecord) throws {
        let url = try logFileURL(workspaceID: workspaceID, agentID: agentID, sessionID: record.sessionID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try encoder.encode(record)
        data.append(0x0A)
        var stored = record
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
        else {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            stored.fileOffset = try file.seekToEnd()
            try file.write(contentsOf: data)
        }
        if stored.fileOffset == nil { stored.fileOffset = 0 }
        for continuation in streams[scope(workspaceID, agentID)]?.values ?? [:].values {
            continuation.yield(stored)
        }
    }

    func readTail(workspaceID: String, agentID: String, sessionID: String? = nil,
                  beforeOffset: UInt64? = nil, limit: Int = 120) throws -> AgentLogPage {
        guard limit > 0 else { throw StoreError.invalid("日志分页条数必须大于 0") }
        let url = try logFileURL(workspaceID: workspaceID, agentID: agentID, sessionID: sessionID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentLogPage(entries: [], nextEndOffset: 0, hasMore: false, totalBytes: 0)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let bytes = (attributes[.size] as? NSNumber)?.uint64Value else {
            throw StoreError.invalid("无法读取日志文件大小")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var start = min(beforeOffset ?? bytes, bytes)
        var data = Data()
        var newlines = 0
        while start > 0 && newlines <= limit + 1 {
            let offset = start > 65_536 ? start - 65_536 : 0
            try file.seek(toOffset: offset)
            guard let chunk = try file.read(upToCount: Int(start - offset)), !chunk.isEmpty else { break }
            newlines += chunk.filter { $0 == 0x0A }.count
            data.insert(contentsOf: chunk, at: 0)
            start = offset
        }
        if start > 0, let newline = data.firstIndex(of: 0x0A) {
            let skipped = data.distance(from: data.startIndex, to: newline) + 1
            data = Data(data.dropFirst(skipped))
            start += UInt64(skipped)
        }
        let lines = data.split(separator: 0x0A).suffix(limit)
        let next = lines.first.map { start + UInt64($0.startIndex - data.startIndex) } ?? 0
        let entries = try lines.map { line in
            var record = try decoder.decode(AgentLogRecord.self, from: Data(line))
            record.fileOffset = start + UInt64(line.startIndex - data.startIndex)
            return record
        }
        return AgentLogPage(entries: entries, nextEndOffset: next, hasMore: next > 0, totalBytes: bytes)
    }

    func clear(workspaceID: String, agentID: String, sessionID: String? = nil) throws {
        if let sessionID, activeSessions.contains(sessionID) { throw StoreError.invalid("运行中的 Session 日志不可清空") }
        let url = try logFileURL(workspaceID: workspaceID, agentID: agentID, sessionID: sessionID)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    func observe(workspaceID: String, agentID: String, sessionID: String?, limit: Int)
        throws -> (AgentLogPage, AsyncStream<AgentLogRecord>) {
        let page = try readTail(workspaceID: workspaceID, agentID: agentID, sessionID: sessionID, limit: limit)
        return (page, subscribe(workspaceID: workspaceID, agentID: agentID))
    }

    func subscribe(workspaceID: String, agentID: String) -> AsyncStream<AgentLogRecord> {
        let id = UUID(), key = scope(workspaceID, agentID)
        return AsyncStream { continuation in
            streams[key, default: [:]][id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(key: key, id: id) }
            }
        }
    }

    func scope(_ workspaceID: String, _ agentID: String) -> String { "\(workspaceID):\(agentID)" }

    private func removeSubscriber(key: String, id: UUID) {
        streams[key]?.removeValue(forKey: id)
        if streams[key]?.isEmpty == true { streams.removeValue(forKey: key) }
    }
}
