import Foundation

nonisolated struct CopilotToolCard: Identifiable, Sendable {
    let id: String
    let toolCallID: String
    let toolName: String
    let icon: String
    let title: String
    let subtitle: String?
    let startedAt: Date
    var finishedAt: Date?
    var status: String // "running" | "done" | "error"
    var inputText: String?
    var outputText: String?

    var durationMs: Int? {
        guard let fin = finishedAt else { return nil }
        return max(0, Int(fin.timeIntervalSince(startedAt) * 1000))
    }
}

nonisolated enum CopilotTimelineItem: Identifiable, Sendable {
    case thinking(id: String, title: String, text: String, timestamp: Date)
    case prose(id: String, text: String, timestamp: Date, isFinal: Bool)
    case tool(CopilotToolCard)
    case toolGroup(id: String, summary: String, tools: [CopilotToolCard], timestamp: Date)
    case notice(id: String, level: String, icon: String, title: String, detail: String?, timestamp: Date)

    var id: String {
        switch self {
        case .thinking(let id, _, _, _), .prose(let id, _, _, _),
             .toolGroup(let id, _, _, _), .notice(let id, _, _, _, _, _):
            return id
        case .tool(let card):
            return card.id
        }
    }
}

nonisolated struct CopilotTurnSection: Identifiable, Sendable {
    let id: String
    let threadID: Int64?
    let promptTitle: String?
    let promptBody: String?
    let startedAt: Date
    var endedAt: Date
    var items: [CopilotTimelineItem]
    var stepCount: Int
    var totalTokens: Int
    var totalCredits: Double
    var running: Bool
    var failed = false
    var stopped = false
    var interrupted = false
    var sourceTurnID: String? = nil
}

nonisolated struct CopilotTimelineState: Sendable {
    var turns: [CopilotTurnSection] = []
    private var toolLocByCallID: [String: (turnIdx: Int, itemIdx: Int, subIdx: Int?)] = [:]

    mutating func rebuild(from records: [AgentLogRecord]) {
        self = CopilotTimelineState()
        for rec in records { append(rec) }
    }

    mutating func append(_ rec: AgentLogRecord) {
        let differentTurn = rec.turnID != nil && turns.last?.sourceTurnID != rec.turnID
        if rec.eventType == "turn.started" || (rec.eventType == "session.start" && turns.isEmpty) || differentTurn {
            if let last = turns.indices.last {
                if turns[last].running { turns[last].interrupted = true }
                finalizeTurn(at: last)
            }
            let body = rec.eventType == "turn.started" ? (rec.detail ?? rec.summary) : nil
            let title = rec.threadID.map { String(localized: "Thread #\($0) · New turn") } ?? String(localized: "New turn")
            turns.append(CopilotTurnSection(
                id: "turn-\(rec.id)", threadID: rec.threadID,
                promptTitle: title, promptBody: body,
                startedAt: rec.timestamp, endedAt: rec.timestamp,
                items: [], stepCount: 0, totalTokens: 0, totalCredits: 0, running: true, sourceTurnID: rec.turnID
            ))
            if rec.eventType == "turn.started" || rec.eventType == "session.start" { return }
        }

        if turns.isEmpty {
            turns.append(CopilotTurnSection(
                id: "turn-\(rec.id)", threadID: rec.threadID,
                promptTitle: rec.threadID.map { String(localized: "Thread #\($0)") }, promptBody: nil,
                startedAt: rec.timestamp, endedAt: rec.timestamp,
                items: [], stepCount: 0, totalTokens: 0, totalCredits: 0, running: false
            ))
        }
        let ti = turns.count - 1
        turns[ti].endedAt = max(turns[ti].endedAt, rec.timestamp)
        let raw = CopilotTimelineBuilder.parseDetailDict(rec.detail)
        let data = (raw["data"] as? [String: Any]) ?? raw

        switch rec.eventType {
        case "assistant.reasoning":
            let text = ((data["content"] as? String) ?? rec.detail ?? rec.summary).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            turns[ti].items.append(.thinking(id: rec.id, title: CopilotTimelineBuilder.firstHeading(text), text: text, timestamp: rec.timestamp))
            turns[ti].stepCount += 1

        case "tool.execution_start":
            let callID = (data["toolCallId"] as? String) ?? rec.id
            let rawName = (data["mcpToolName"] as? String) ?? (data["toolName"] as? String) ?? CopilotTimelineBuilder.extractToolName(from: rec.summary)
            let cleanName = rawName.replacingOccurrences(of: "^sfmule-", with: "", options: .regularExpression)
            let args = (data["arguments"] as? [String: Any]) ?? [:]
            let desc = CopilotTimelineBuilder.describeTool(name: cleanName, args: args)
            let card = CopilotToolCard(
                id: "tool-\(rec.id)", toolCallID: callID, toolName: cleanName,
                icon: desc.icon, title: desc.title, subtitle: desc.subtitle,
                startedAt: rec.timestamp, finishedAt: nil, status: "running",
                inputText: CopilotTimelineBuilder.prettyJSON(args), outputText: nil
            )
            appendToolCard(card, toTurn: ti)
            turns[ti].stepCount += 1

        case "tool.execution_complete":
            let callID = (data["toolCallId"] as? String) ?? CopilotTimelineBuilder.extractCallIDFallback(rec.detail)
            let ok = (data["success"] as? Bool) ?? !(rec.detail?.contains("\"success\":false") ?? false)
            let output = CopilotTimelineBuilder.extractToolOutput(data: data, rawDetail: rec.detail)
            completeToolCard(callID: callID, fallbackTurn: ti, finishedAt: rec.timestamp, ok: ok, output: output)

        case "assistant.message":
            let text = (rec.detail ?? rec.summary).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            turns[ti].items.append(.prose(id: rec.id, text: text, timestamp: rec.timestamp, isFinal: false))

        case "assistant.usage":
            let inTok = (data["inputTokens"] as? NSNumber)?.intValue ?? 0
            let outTok = (data["outputTokens"] as? NSNumber)?.intValue ?? 0
            let cost = (data["aiCredits"] as? NSNumber)?.doubleValue ?? 0
            turns[ti].totalTokens += (inTok + outTok)
            turns[ti].totalCredits += cost

        case "turn.completed":
            turns[ti].failed = false
            turns[ti].interrupted = false
            finalizeTurn(at: ti)

        case "turn.stopped":
            turns[ti].stopped = true
            finalizeTurn(at: ti)

        case "turn.interrupted":
            turns[ti].interrupted = true
            finalizeTurn(at: ti)

        case "turn.stream_eof_retry", "session.error", "turn.error":
            let icon = rec.level == "error" ? "✕" : "↻"
            turns[ti].items.append(.notice(id: rec.id, level: rec.level, icon: icon, title: rec.summary, detail: rec.detail, timestamp: rec.timestamp))
            if rec.eventType == "session.error" { turns[ti].failed = true }
            if rec.eventType == "turn.error" {
                turns[ti].failed = true
                finalizeTurn(at: ti)
            }

        default:
            break
        }
    }

    mutating func trimOldestTurns(maxTurns: Int) {
        guard turns.count > maxTurns else { return }
        let dropCount = turns.count - maxTurns
        turns.removeFirst(dropCount)
        // Re-index active tool locations after head trim.
        var reindexed: [String: (turnIdx: Int, itemIdx: Int, subIdx: Int?)] = [:]
        for (k, v) in toolLocByCallID where v.turnIdx >= dropCount {
            reindexed[k] = (v.turnIdx - dropCount, v.itemIdx, v.subIdx)
        }

        toolLocByCallID = reindexed
    }

    mutating func reconcile(status: AgentSessionStatus?) {
        guard let last = turns.indices.last, turns[last].running else { return }
        switch status {
        case .failed: turns[last].failed = true
        case .stopped: turns[last].stopped = true
        case .interrupted, .imported: turns[last].interrupted = true
        default: return
        }
        finalizeTurn(at: last)
    }

    mutating func trimOldestContent(maxItems: Int) {
        var remaining = maxItems
        for ti in turns.indices.reversed() {
            var kept: [CopilotTimelineItem] = []
            for item in turns[ti].items.reversed() where remaining > 0 {
                if case .toolGroup(let id, _, let tools, let timestamp) = item {
                    let tail = Array(tools.suffix(remaining))
                    kept.append(.toolGroup(id: id, summary: CopilotTimelineBuilder.summarizeTools(tail),
                                           tools: tail, timestamp: timestamp))
                    remaining -= tail.count
                } else {
                    kept.append(item)
                    remaining -= 1
                }
            }
            turns[ti].items = kept.reversed()
        }
        toolLocByCallID.removeAll(keepingCapacity: true)
        for ti in turns.indices {
            for ii in turns[ti].items.indices {
                switch turns[ti].items[ii] {
                case .tool(let card): toolLocByCallID[card.toolCallID] = (ti, ii, nil)
                case .toolGroup(_, _, let cards, _):
                    for (si, card) in cards.enumerated() { toolLocByCallID[card.toolCallID] = (ti, ii, si) }
                default: break
                }
            }
        }
    }

    private mutating func appendToolCard(_ card: CopilotToolCard, toTurn ti: Int) {
        if let last = turns[ti].items.last {
            switch last {
            case .tool(let prev):
                let group = [prev, card]
                let itemIdx = turns[ti].items.count - 1
                turns[ti].items[itemIdx] = .toolGroup(id: "grp-\(prev.id)", summary: CopilotTimelineBuilder.summarizeTools(group), tools: group, timestamp: prev.startedAt)
                toolLocByCallID[prev.toolCallID] = (ti, itemIdx, 0)
                toolLocByCallID[card.toolCallID] = (ti, itemIdx, 1)
                return
            case .toolGroup(let gid, _, var list, let ts):
                let subIdx = list.count
                list.append(card)
                let itemIdx = turns[ti].items.count - 1
                turns[ti].items[itemIdx] = .toolGroup(id: gid, summary: CopilotTimelineBuilder.summarizeTools(list), tools: list, timestamp: ts)
                toolLocByCallID[card.toolCallID] = (ti, itemIdx, subIdx)
                return
            default: break
            }
        }
        let itemIdx = turns[ti].items.count
        turns[ti].items.append(.tool(card))
        toolLocByCallID[card.toolCallID] = (ti, itemIdx, nil)
    }

    private mutating func completeToolCard(callID: String?, fallbackTurn ti: Int, finishedAt: Date, ok: Bool, output: String?) {
        if let callID, let loc = toolLocByCallID[callID],
           loc.turnIdx < turns.count, loc.itemIdx < turns[loc.turnIdx].items.count {
            switch turns[loc.turnIdx].items[loc.itemIdx] {
            case .tool(var card):
                card.finishedAt = finishedAt; card.status = ok ? "done" : "error"; card.outputText = output
                turns[loc.turnIdx].items[loc.itemIdx] = .tool(card)
                return
            case .toolGroup(let gid, let sum, var list, let ts):
                if let sub = loc.subIdx, sub < list.count {
                    list[sub].finishedAt = finishedAt; list[sub].status = ok ? "done" : "error"; list[sub].outputText = output
                    turns[loc.turnIdx].items[loc.itemIdx] = .toolGroup(id: gid, summary: sum, tools: list, timestamp: ts)
                    return
                }
            default: break
            }
        }
        // Fallback: complete the latest running tool in the current turn.
        guard ti < turns.count else { return }
        for idx in turns[ti].items.indices.reversed() {
            switch turns[ti].items[idx] {
            case .tool(var card) where card.status == "running":
                card.finishedAt = finishedAt; card.status = ok ? "done" : "error"; card.outputText = output
                turns[ti].items[idx] = .tool(card)
                return
            case .toolGroup(let gid, let sum, var list, let ts):
                if let sub = list.lastIndex(where: { $0.status == "running" }) {
                    list[sub].finishedAt = finishedAt; list[sub].status = ok ? "done" : "error"; list[sub].outputText = output
                    turns[ti].items[idx] = .toolGroup(id: gid, summary: sum, tools: list, timestamp: ts)
                    return
                }
            default: continue
            }
        }
    }

    private mutating func finalizeTurn(at ti: Int) {
        turns[ti].running = false
        if let lastProse = turns[ti].items.lastIndex(where: {
            if case .prose = $0 { return true }; return false
        }), case .prose(let id, let text, let ts, _) = turns[ti].items[lastProse] {
            turns[ti].items[lastProse] = .prose(id: id, text: text, timestamp: ts, isFinal: true)
        }
    }
}

nonisolated enum CopilotTimelineBuilder {
    static func build(from records: [AgentLogRecord]) -> [CopilotTurnSection] {
        var state = CopilotTimelineState()
        state.rebuild(from: records)
        return state.turns
    }

    static func summarizeTools(_ tools: [CopilotToolCard]) -> String {
        var reads = 0, edits = 0, cmds = 0, searches = 0, other = 0
        for t in tools {
            switch t.toolName {
            case "view", "workspace_get_context", "chat_pull_thread_messages", "chat_pull_channel_messages": reads += 1
            case "edit", "create": edits += 1
            case "bash": cmds += 1
            case "grep", "glob": searches += 1
            default: other += 1
            }
        }
        var parts: [String] = []
        if reads > 0 { parts.append(String(localized: "Reads: \(reads)")) }
        if edits > 0 { parts.append(String(localized: "Edits: \(edits)")) }
        if cmds > 0 { parts.append(String(localized: "Commands: \(cmds)")) }
        if searches > 0 { parts.append(String(localized: "Searches: \(searches)")) }
        if other > 0 { parts.append(String(localized: "Other tools: \(other)")) }
        return parts.joined(separator: " · ")
    }

    static func formatDuration(_ ms: Int) -> String {
        if ms < 1000 { return "<1s" }
        let s = ms / 1000
        return s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s"
    }

    private static func shortPath(_ raw: Any?) -> String {
        guard let str = raw as? String, !str.isEmpty else { return "" }
        if let range = str.range(of: "/worktrees/") {
            let tail = String(str[range.upperBound...])
            if let slash = tail.firstIndex(of: "/") { return String(tail[tail.index(after: slash)...]) }
            return tail
        }
        let comps = str.split(separator: "/")
        return comps.count > 3 ? "…/\(comps.suffix(3).joined(separator: "/"))" : str
    }

    static func describeTool(name: String, args: [String: Any]) -> (icon: String, title: String, subtitle: String?) {
        switch name {
        case "view":
            let path = shortPath(args["path"])
            let range = (args["view_range"] as? [Any]).map { "L\($0.map { "\($0)" }.joined(separator: "-"))" }
            return ("doc.text", path.isEmpty ? String(localized: "View file") : String(localized: "View \(path)"), range)
        case "edit":
            return ("pencil", String(localized: "Edit \(shortPath(args["path"]))"), nil)
        case "create":
            return ("doc.badge.plus", String(localized: "Create \(shortPath(args["path"]))"), nil)
        case "bash":
            let desc = (args["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cmd = (args["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ("terminal", desc.isEmpty ? String(localized: "Run command: \(cmd.prefix(64))") : desc, desc.isEmpty ? nil : String(cmd.prefix(120)))
        case "grep":
            return ("magnifyingglass", String(localized: "Search code for \(String(describing: args["pattern"] ?? "").prefix(48))"), shortPath(args["path"]).isEmpty ? nil : shortPath(args["path"]))
        case "glob":
            return ("folder.badge.questionmark", String(localized: "Find files matching \(String(describing: args["pattern"] ?? ""))"), nil)
        case "chat_pull_thread_messages":
            return ("bubble.left.and.bubble.right", String(localized: "Read thread #\(String(describing: args["threadId"] ?? "")) history"), nil)
        case "chat_reply_thread":
            return ("arrowshape.turn.up.left", String(localized: "Reply to thread #\(String(describing: args["threadId"] ?? ""))"), nil)
        case "chat_create_thread":
            return ("plus.bubble", String(localized: "Start a thread in #\(String(describing: args["channelId"] ?? "general"))"), (args["body"] as? String).map { String($0.prefix(60)) })
        case "chat_get_team_setup":
            return ("person.2", String(localized: "Look up team members and channels"), nil)
        case "workspace_get_context":
            return ("folder", String(localized: "Read workspace context"), nil)
        default:
            return ("wrench.and.screwdriver", String(localized: "Call \(name)"), nil)
        }
    }

    static func firstHeading(_ text: String) -> String {
        if let range = text.range(of: "\\*\\*([^*\n]{2,72})\\*\\*", options: .regularExpression) {
            return String(text[range]).replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        }
        let first = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return String(first.replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression).prefix(72))
    }

    static func parseDetailDict(_ detail: String?) -> [String: Any] {
        guard let detail, detail.first == "{", let d = detail.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return obj
    }

    static func extractToolName(from summary: String) -> String {
        summary.replacingOccurrences(of: "调用工具：", with: "").trimmingCharacters(in: .whitespaces)
    }

    static func extractCallIDFallback(_ detail: String?) -> String? {
        guard let detail, let r = detail.range(of: "\"toolCallId\"\\s*:\\s*\"([^\"]+)\"", options: .regularExpression) else { return nil }
        return String(detail[r]).split(separator: "\"").last.map(String.init)
    }

    static func extractToolOutput(data: [String: Any], rawDetail: String?) -> String? {
        if let res = data["result"] as? [String: Any] {
            if let det = res["detailedContent"] as? String, !det.isEmpty { return String(det.prefix(5000)) }
            if let content = res["content"] as? String, !content.isEmpty { return String(content.prefix(5000)) }
        }
        if let content = data["content"] as? String, !content.isEmpty { return String(content.prefix(5000)) }
        if let err = data["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
        if let rawDetail, !rawDetail.isEmpty, data.isEmpty { return String(rawDetail.prefix(1500)) }
        return nil
    }

    static func prettyJSON(_ obj: [String: Any]) -> String? {
        guard !obj.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return String(str.prefix(3000))
    }
}
