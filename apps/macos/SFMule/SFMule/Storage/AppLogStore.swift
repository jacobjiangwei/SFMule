import Foundation

nonisolated struct AppLogLine: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let timestamp: Date
    let level: String
    let scope: String
    let message: String
}

actor AppLogStore {
    let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var recent: [AppLogLine] = []
    private var streams: [UUID: AsyncStream<AppLogLine>.Continuation] = [:]

    init(paths: WorkspacePaths) {
        let dir = paths.baseURL.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("app.jsonl")
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
        self.recent = Self.loadTail(url: fileURL, decoder: dec, limit: 250)
    }

    func log(_ level: String = "info", scope: String, _ message: String) {
        let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let entry = AppLogLine(id: UUID().uuidString, timestamp: Date(), level: level, scope: scope, message: clean)
        recent.append(entry)
        if recent.count > 500 { recent.removeFirst(recent.count - 500) }
        appendToDisk(entry)
        for cont in streams.values { cont.yield(entry) }
    }

    func snapshot() -> [AppLogLine] { recent }

    func clear() {
        recent.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    func subscribe() -> AsyncStream<AppLogLine> {
        let id = UUID()
        return AsyncStream { cont in
            streams[id] = cont
            cont.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) { streams.removeValue(forKey: id) }

    private func appendToDisk(_ entry: AppLogLine) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try encoder.encode(entry)
            data.append(0x0A)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                try data.write(to: fileURL, options: .atomic)
            } else {
                let fh = try FileHandle(forWritingTo: fileURL)
                defer { try? fh.close() }
                try fh.seekToEnd()
                try fh.write(contentsOf: data)
            }
        } catch { /* best-effort disk log */ }
    }

    private static func loadTail(url: URL, decoder: JSONDecoder, limit: Int) -> [AppLogLine] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value, size > 0,
              let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let readBytes: UInt64 = min(size, 131_072)
        try? fh.seek(toOffset: size - readBytes)
        guard let data = try? fh.read(upToCount: Int(readBytes)) else { return [] }
        return data.split(separator: 0x0A, omittingEmptySubsequences: true)
            .suffix(limit)
            .compactMap { try? decoder.decode(AppLogLine.self, from: Data($0)) }
    }
}
