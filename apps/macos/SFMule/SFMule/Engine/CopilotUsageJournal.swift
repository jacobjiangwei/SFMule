import Foundation

nonisolated struct CopilotUsageSample: Sendable {
    let key: String?
    let date: Date
    let usage: AgentTurnUsage
}

nonisolated enum CopilotUsageJournal {
    static var sessionsDirectory: URL {
        let home = ProcessInfo.processInfo.environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".copilot", isDirectory: true)
        return home.appendingPathComponent("session-state", isDirectory: true)
    }

    static func sample(_ event: [String: Any], sessionID: String) throws -> CopilotUsageSample? {
        guard event["type"] as? String == "session.usage_record" else { return nil }
        guard let data = event["data"] as? [String: Any], let usage = data["usage"] as? [String: Any],
              let accounting = usage["accounting"] as? [String: Any],
              let sourceID = accounting["sourceSessionId"] as? String,
              let usageID = accounting["usageId"] as? String, !usageID.isEmpty else {
            throw StoreError.invalid("Copilot 用量事件缺少计量标识")
        }
        // A fork can carry calls from its parent session; those are not this Agent's new calls.
        guard sourceID.caseInsensitiveCompare(sessionID) == .orderedSame else { return nil }
        func number(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        let copilotUsage = usage["copilotUsage"] as? [String: Any]
        let nano = (copilotUsage?["totalNanoAiu"] as? NSNumber)?.doubleValue
        let credits = nano.flatMap { $0.isFinite && $0 >= 0 ? $0 / 1_000_000_000 : nil }
        let status = usage["aiCreditsStatus"] as? String
        let complete = credits != nil && (status == nil || status == "complete")
        return CopilotUsageSample(key: "\(sourceID.lowercased()):\(usageID)", date: try CLISessionRecovery.timestamp(event),
            usage: AgentTurnUsage(model: (usage["model"] as? String) ?? "",
                inputTokens: number("inputTokens"), outputTokens: number("outputTokens"),
                cacheReadTokens: number("cacheReadTokens"), cacheWriteTokens: number("cacheWriteTokens"),
                reasoningTokens: number("reasoningTokens"), credits: credits ?? 0,
                durationMs: number("duration"), creditsReported: complete, calls: 1))
    }

    static func read(directory: URL, sessionID: String, from offset: UInt64) throws
        -> (samples: [CopilotUsageSample], nextOffset: UInt64, invalidRecords: Int) {
        let file: FileHandle
        do {
            file = try FileHandle(forReadingFrom: directory.appendingPathComponent("events.jsonl"))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ([], offset, 0)
        }
        defer { try? file.close() }
        let end = try file.seekToEnd()
        var next = offset <= end ? offset : 0
        try file.seek(toOffset: next)
        var samples: [CopilotUsageSample] = []
        var invalidRecords = 0
        var buffer = Data()
        var unread = end - next
        let marker = Data("session.usage_record".utf8)
        while unread > 0, let chunk = try file.read(upToCount: Int(min(unread, 65_536))), !chunk.isEmpty {
            unread -= UInt64(chunk.count)
            buffer.append(chunk)
            var start = buffer.startIndex
            while let newline = buffer[start...].firstIndex(of: 0x0A) {
                let line = buffer[start..<newline]
                if line.range(of: marker) != nil {
                    do {
                        if let event = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                           let item = try sample(event, sessionID: sessionID) { samples.append(item) }
                    } catch { invalidRecords += 1 }
                }
                next += UInt64(newline - start + 1)
                start = newline + 1
            }
            buffer.removeSubrange(..<start)
        }
        return (samples, next, invalidRecords)
    }
}

actor CopilotUsageCollector {
    private let directory: URL
    private let db: ChatDatabase
    private let appLog: AppLogStore
    private let workspaceID: String
    private let agentID: String
    private let threadID: Int64
    private var runtimeID: String?
    private var offset: UInt64 = 0
    private var reportedError: String?
    private(set) var hasSamples = false

    init(directory: URL, db: ChatDatabase, appLog: AppLogStore, workspaceID: String, agentID: String, threadID: Int64) {
        self.directory = directory; self.db = db; self.appLog = appLog
        self.workspaceID = workspaceID; self.agentID = agentID; self.threadID = threadID
    }

    func bind(_ id: String, resuming: Bool = false) async {
        guard runtimeID == nil, UUID(uuidString: id) != nil else { return }
        if resuming {
            let file = directory.appendingPathComponent(id).appendingPathComponent("events.jsonl")
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
                guard let size = attrs[.size] as? NSNumber else { throw StoreError.invalid("缺少 CLI 历史大小") }
                offset = size.uint64Value
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // A missing history has no previously written bytes.
            } catch {
                await report(error)
                return
            }
        }
        runtimeID = id
    }

    func follow() async {
        while !Task.isCancelled {
            await collect()
            do { try await Task.sleep(for: .seconds(1)) }
            catch { break }
        }
        await collect()
    }

    private func collect() async {
        guard let runtimeID else { return }
        do {
            let batch = try CopilotUsageJournal.read(directory: directory.appendingPathComponent(runtimeID),
                                                     sessionID: runtimeID, from: offset)
            if !batch.samples.isEmpty {
                hasSamples = true
                _ = try await db.recordUsage(workspaceID: workspaceID, agentID: agentID,
                                             threadID: threadID, samples: batch.samples)
            }
            offset = batch.nextOffset
            reportedError = nil
            if batch.invalidRecords > 0 {
                await appLog.log("warn", scope: "agent.usage", "Thread #\(threadID) 有 \(batch.invalidRecords) 条 CLI 用量格式异常，未计入")
            }
        } catch { await report(error) }
    }

    private func report(_ error: Error) async {
        let message = error.localizedDescription
        guard reportedError != message else { return }
        reportedError = message
        await appLog.log("error", scope: "agent.usage", "Thread #\(threadID) 用量采集失败：\(message)")
    }
}
