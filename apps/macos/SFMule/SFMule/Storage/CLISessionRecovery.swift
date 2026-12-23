import Darwin
import Foundation

nonisolated struct CLIHistorySource: Sendable {
    let directory: URL
    let runtimeID: String
    let threadID: Int64
    let startedAt: Date
    let eventBytes: UInt64
    let modifiedAt: Date
}

nonisolated enum CLISessionRecovery {
    static func inspect(
        directory: URL, workspaceName: String, username: String,
        workspaceRoot: URL, workingDirectory: URL? = nil
    ) throws -> CLIHistorySource {
        let runtimeID = directory.lastPathComponent
        guard UUID(uuidString: runtimeID) != nil else { throw StoreError.invalid("请选择以 Session UUID 命名的 CLI 会话目录") }
        let before = try fileVersion(directory)
        for file in try FileManager.default.contentsOfDirectory(atPath: directory.path)
            where file.hasPrefix("inuse.") || file.hasPrefix(".inuse.") {
            if let pid = Int32(file.split(separator: ".").dropFirst().first ?? ""), Darwin.kill(pid, 0) == 0 {
                throw StoreError.invalid("此 CLI Session 仍在使用中，请结束后再恢复日志")
            }
        }
        var startedAt: Date?, threadID: Int64?
        var verifiedDirectory = false
        var checkedPrompt = false
        try forEachEvent(directory: directory) { event, _ in
            let type = event["type"] as? String
            let data = event["data"] as? [String: Any] ?? [:]
            if type == "session.start" {
                guard data["sessionId"] as? String == runtimeID,
                      let context = data["context"] as? [String: Any], let cwd = context["cwd"] as? String else {
                    throw StoreError.invalid("CLI 会话身份或工作目录不完整")
                }
                let path = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL.path
                let root = workspaceRoot.resolvingSymlinksInPath().standardizedFileURL.path
                let workRoot = workingDirectory?.resolvingSymlinksInPath().standardizedFileURL.path
                verifiedDirectory = path.hasPrefix(root + "/")
                    || (workRoot.map { path == $0 || path.hasPrefix($0 + "/") } ?? false)
                startedAt = try timestamp(event)
            } else if type == "user.message" {
                let prompt = data["content"] as? String ?? ""
                let isBootstrap = prompt.hasPrefix("你是 SFMule") || prompt.hasPrefix("[SFMule · ")
                guard !checkedPrompt || isBootstrap else { return }
                checkedPrompt = true
                let parsedThread: Int64?
                if prompt.hasPrefix("[SFMule · \(workspaceName) · @\(username) · Thread #"),
                   let match = prompt.range(of: #"Thread #([0-9]+)\]"#, options: .regularExpression) {
                    parsedThread = Int64(prompt[match].filter(\.isNumber))
                } else if (prompt.hasPrefix("你是 SFMule 本地 Slack 工作区「\(workspaceName)」中的 @\(username)（")
                           || prompt.hasPrefix("你是 SFMule 工作区「\(workspaceName)」中的 @\(username)（")),
                          let match = prompt.range(of: #"(?m)^(?:当前 Thread #([0-9]+) 近期对话：|邮件信封 · Thread #([0-9]+))"#, options: .regularExpression) {
                    parsedThread = Int64(prompt[match].filter(\.isNumber))
                } else {
                    throw StoreError.invalid("首条指令不属于当前工作区的 @\(username)，拒绝混入日志")
                }
                guard let parsedThread else {
                    throw StoreError.invalid("首条指令不属于当前工作区的 @\(username)，拒绝混入日志")
                }
                if let threadID, threadID != parsedThread {
                    throw StoreError.invalid("此 CLI Session 混有不同 Thread 的指令，不能归入单一话题")
                }
                threadID = parsedThread
            }
        }
        guard verifiedDirectory, let startedAt, let threadID else {
            throw StoreError.invalid("无法核实此 Session 的工作区、Agent 和 Thread 归属")
        }
        let after = try fileVersion(directory)
        guard before == after else { throw StoreError.invalid("CLI 历史仍在变化，请结束会话后再恢复") }
        return CLIHistorySource(directory: directory, runtimeID: runtimeID, threadID: threadID,
                                startedAt: startedAt, eventBytes: after.bytes, modifiedAt: after.modifiedAt)
    }

    static func forEachEvent(directory: URL, consume: ([String: Any], String) throws -> Void) throws {
        let file = try FileHandle(forReadingFrom: directory.appendingPathComponent("events.jsonl"))
        defer { try? file.close() }
        var buffer = Data()
        func consumeLine(_ data: Data) throws {
            guard !data.isEmpty else { return }
            guard let line = String(data: data, encoding: .utf8),
                  let event = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw StoreError.invalid("CLI 历史含无效事件，恢复已取消")
            }
            try consume(event, line)
        }
        while let chunk = try file.read(upToCount: 65_536), !chunk.isEmpty {
            try Task.checkCancellation()
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 0x0A) {
                try consumeLine(Data(buffer[..<end]))
                buffer.removeSubrange(...end)
            }
        }
        try consumeLine(buffer)
    }

    static func timestamp(_ event: [String: Any]) throws -> Date {
        let formatter = ISO8601DateFormatter()
        let value = event["timestamp"] as? String ?? ""
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: value) else { throw StoreError.invalid("CLI 历史事件缺少有效时间") }
        return date
    }

    static func fileVersion(_ directory: URL) throws -> (bytes: UInt64, modifiedAt: Date) {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("events.jsonl").path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, let date = attributes[.modificationDate] as? Date else {
            throw StoreError.invalid("CLI 历史不是有效的普通日志文件")
        }
        return (size.uint64Value, date)
    }

    static func verifyUnchanged(_ source: CLIHistorySource) throws {
        let current = try fileVersion(source.directory)
        guard current.bytes == source.eventBytes, current.modifiedAt == source.modifiedAt else {
            throw StoreError.invalid("CLI 历史在检查后发生变化，恢复已取消；请结束会话后重新选择")
        }
    }
}

extension AgentLogFileStore {
    func readHistoricalUsage(_ source: CLIHistorySource) throws -> [CopilotUsageSample] {
        try CLISessionRecovery.verifyUnchanged(source)
        var samples: [CopilotUsageSample] = []
        try CLISessionRecovery.forEachEvent(directory: source.directory) { event, _ in
            if let sample = try CopilotUsageJournal.sample(event, sessionID: source.runtimeID) { samples.append(sample) }
        }
        try CLISessionRecovery.verifyUnchanged(source)
        return samples
    }

    func inspectCLIHistory(
        directory: URL, workspaceName: String, username: String,
        workspaceID: String, workingDirectory: URL? = nil
    ) throws -> CLIHistorySource {
        try CLISessionRecovery.inspect(
            directory: directory, workspaceName: workspaceName, username: username,
            workspaceRoot: paths.workspaceRoot(workspaceID), workingDirectory: workingDirectory
        )
    }

    func importCLIHistory(_ source: CLIHistorySource, workspaceID: String, agentID: String,
                          channelID: String, title: String) throws -> AgentSession {
        var sessions = try readSessions(workspaceID: workspaceID, agentID: agentID)
        guard !sessions.contains(where: { $0.runtimeSessionID == source.runtimeID }) else {
            throw StoreError.invalid("此 Session 已有本地记录；为避免覆盖日志，不会重复恢复")
        }
        try CLISessionRecovery.verifyUnchanged(source)
        let id = UUID().uuidString
        let target = try logFileURL(workspaceID: workspaceID, agentID: agentID, sessionID: id)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = target.appendingPathExtension("importing")
        try Data().write(to: staging, options: .atomic)
        defer { if FileManager.default.fileExists(atPath: staging.path) { try? FileManager.default.removeItem(at: staging) } }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        var updatedAt = source.startedAt
        var turnID = UUID().uuidString
        var failed = false
        var hasTurn = false
        func write(_ type: String, _ date: Date, _ summary: String, _ detail: String?, turn: String, level: String = "info") throws {
            let record = AgentLogRecord(id: UUID().uuidString, timestamp: date, level: level,
                category: level == "error" ? "error" : "history", eventType: type, threadID: source.threadID,
                summary: summary, detail: detail, sessionID: id, turnID: turn)
            var data = try encoder.encode(record)
            data.append(0x0A)
            try output.write(contentsOf: data)
        }
        try CLISessionRecovery.forEachEvent(directory: source.directory) { event, line in
            let date = try CLISessionRecovery.timestamp(event)
            updatedAt = max(updatedAt, date)
            let type = event["type"] as? String ?? ""
            let data = event["data"] as? [String: Any] ?? [:]
            if type == "user.message" {
                if hasTurn { try write(failed ? "turn.error" : "turn.interrupted", date, "历史回合结束（未核实成功）", nil, turn: turnID) }
                turnID = UUID().uuidString
                hasTurn = true
                failed = false
                try write("turn.started", date, "历史触发消息", data["content"] as? String, turn: turnID)
            } else if ["assistant.message", "assistant.reasoning"].contains(type) {
                try write(type, date, "恢复：\(type)", data["content"] as? String, turn: turnID)
            } else {
                if type == "session.error" { failed = true }
                try write(type, date, (data["message"] as? String) ?? "恢复：\(type)", line, turn: turnID,
                          level: type == "session.error" ? "error" : "info")
            }
        }
        try write(failed ? "turn.error" : "turn.interrupted", updatedAt,
                  failed ? "历史会话失败" : "历史日志已恢复；未核实回合成功", nil, turn: turnID, level: failed ? "error" : "info")
        try output.synchronize()
        try CLISessionRecovery.verifyUnchanged(source)
        try FileManager.default.moveItem(at: staging, to: target)
        let session = AgentSession(id: id, channelID: channelID, threadID: source.threadID, title: title,
            runtimeSessionID: source.runtimeID, createdAt: source.startedAt, updatedAt: updatedAt,
            status: .imported, lastError: nil)
        sessions.append(session)
        do { try writeSessions(sessions, workspaceID: workspaceID, agentID: agentID) }
        catch {
            try FileManager.default.removeItem(at: target)
            throw error
        }
        return session
    }
}
