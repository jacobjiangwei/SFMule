import Foundation
@testable import SFMule

enum AgentUsageRegression {
    static let runtimeID = "967578f8-fbec-4d81-8c11-bb51f4be9e72"

    static func usageLine(_ id: String, sessionID: String = runtimeID, input: Int = 125,
                          nanoCredits: Int? = 1_250_000_000) throws -> Data {
        var usage: [String: Any] = [
            "accounting": ["sourceSessionId": sessionID, "usageId": id],
            "model": "fixture-model", "initiator": "user", "inputTokens": input, "outputTokens": 15,
            "cacheReadTokens": 80, "cacheWriteTokens": 3, "reasoningTokens": 6, "duration": 120,
            "cost": 1.0, "aiCreditsStatus": nanoCredits == nil ? "unavailable" : "complete",
        ]
        if let nanoCredits { usage["copilotUsage"] = ["totalNanoAiu": nanoCredits] }
        return try JSONSerialization.data(withJSONObject: [
            "type": "session.usage_record", "timestamp": "2026-12-18T07:00:00.123Z", "data": ["usage": usage],
        ]) + Data([0x0A])
    }

    static func journal(_ paths: WorkspacePaths) throws {
        let directory = paths.baseURL.appendingPathComponent("journal-fixture")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("events.jsonl")
        let complete = try usageLine("complete")
        let split = try usageLine("split", nanoCredits: nil)
        let invalid = Data("{\"type\":\"session.usage_record\",\"data\":{}}\n".utf8)
        let foreign = try usageLine("foreign", sessionID: UUID().uuidString)
        try (complete + invalid + foreign + split.prefix(100)).write(to: file)
        let page1 = try CopilotUsageJournal.read(directory: directory, sessionID: runtimeID, from: 0)
        precondition(page1.samples.count == 1 && page1.invalidRecords == 1)
        precondition(page1.samples[0].usage.credits == 1.25 && page1.samples[0].usage.creditsReported)
        let output = try FileHandle(forWritingTo: file)
        _ = try output.seekToEnd()
        try output.write(contentsOf: split.dropFirst(100))
        try output.close()
        let page2 = try CopilotUsageJournal.read(directory: directory, sessionID: runtimeID, from: page1.nextOffset)
        precondition(page2.samples.count == 1 && page2.samples[0].usage.credits == 0
                     && !page2.samples[0].usage.creditsReported, "Premium cost was mistaken for AI Credits")
        precondition(page2.samples[0].usage.cacheReadTokens == 80 && page2.samples[0].usage.calls == 1)
        precondition(page2.nextOffset == UInt64(complete.count + invalid.count + foreign.count + split.count))
    }

    static func waitForUsage(db: ChatDatabase, workspaceID: String, agentID: String, calls: Int) async throws -> AgentUsageSummary {
        for _ in 0..<200 {
            if let summary = try await db.usageSummaries(workspaceID: workspaceID)[agentID], summary.callCount == calls { return summary }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw StoreError.invalid("Expected \(calls) persisted calls during supervisor run")
    }
}
