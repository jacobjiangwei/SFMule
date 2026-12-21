import SwiftUI

enum UsageFormat {
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000.0) }
        return "\(n)"
    }

    static func credits(_ n: Double) -> String {
        if n == floor(n) { return "\(Int(n))" }
        return String(format: "%.2f", n)
    }

    static func reportedTokens(_ amount: Int, _ usage: AgentUsageSummary) -> String {
        usage.recordCount == 0 ? "—" : tokens(amount)
    }

    static func reportedCredits(_ amount: Double, records: Int, unknown: Int) -> String {
        guard records > 0 else { return "—" }
        if unknown == 0 { return credits(amount) }
        return amount > 0 ? "≥\(credits(amount))" : "—"
    }

    static func reportedCredits(_ usage: AgentUsageSummary) -> String {
        reportedCredits(usage.credits, records: usage.recordCount, unknown: usage.unknownCreditRecords)
    }

    static func reportedCalls(_ usage: AgentUsageSummary) -> String {
        guard usage.recordCount > 0 else { return "—" }
        if usage.uncountedRecords == 0 { return "\(usage.callCount)" }
        return usage.callCount > 0 ? "≥\(usage.callCount)" : "—"
    }
}

struct AgentUsagePanelView: View {
    let store: AppStore
    let workspaceID: String
    let agentID: String
    @State private var records: [AgentUsageRecord] = []
    @State private var loadingError: String?
    @State private var restoring = false
    @State private var restoreMessage: String?
    @State private var restoreFailed = false

    private var summary: AgentUsageSummary {
        store.agentUsages[agentID] ?? AgentUsageSummary()
    }

    private var cacheHitRate: String {
        guard summary.inputTokens > 0 else { return "—" }
        return "\(Int(round(Double(summary.cacheReadTokens) / Double(summary.inputTokens) * 100)))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                statCard("Input Tokens", UsageFormat.reportedTokens(summary.inputTokens, summary), nil, .cyan)
                statCard("Output Tokens", UsageFormat.reportedTokens(summary.outputTokens, summary), nil, .purple)
                statCard("Cache Read", UsageFormat.reportedTokens(summary.cacheReadTokens, summary), "命中率 \(cacheHitRate)", .mint)
                statCard("AI Credits", UsageFormat.reportedCredits(summary), "调用 \(UsageFormat.reportedCalls(summary)) 次", .orange)
            }

            Text("— 表示未上报，≥ 表示仅含已知用量。AI Credits 不等于 Premium Requests。")
                .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("补录 CLI 用量…") { chooseHistory() }.disabled(restoring)
                if restoring { ProgressView().controlSize(.small) }
            }
            if let restoreMessage {
                Text(restoreMessage).font(InterfaceTypography.secondary).foregroundStyle(restoreFailed ? .red : .secondary)
            }
            if let loadingError { Text(loadingError).font(InterfaceTypography.secondary).foregroundStyle(.red) }

            if records.isEmpty && loadingError == nil {
                Text("尚未收到模型用量。使用工具不代表 CLI 已上报用量。旧会话可单独补录。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 24)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(spacing: 4) {
                        HStack {
                            Text("时间").frame(width: 130, alignment: .leading)
                            Text("模型").frame(width: 160, alignment: .leading)
                            Text("Thread").frame(width: 65, alignment: .leading)
                            Text("Input").frame(width: 72, alignment: .trailing)
                            Text("Output").frame(width: 72, alignment: .trailing)
                            Text("Cache").frame(width: 72, alignment: .trailing)
                            Text("Credits").frame(width: 80, alignment: .trailing)
                            Text("耗时").frame(width: 56, alignment: .trailing)
                        }
                        .font(InterfaceTypography.metadata.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)

                        ForEach(records) { r in
                            HStack {
                                Text(r.createdAt, format: .dateTime.month().day().hour().minute().second())
                                    .frame(width: 130, alignment: .leading)
                                Text(r.model.isEmpty ? "-" : r.model).lineLimit(1).frame(width: 160, alignment: .leading)
                                Text(r.threadID.map { "#\($0)" } ?? "-").frame(width: 65, alignment: .leading)
                                Text(r.inputTokens.formatted()).frame(width: 72, alignment: .trailing)
                                Text(r.outputTokens.formatted()).frame(width: 72, alignment: .trailing)
                                Text(r.cacheReadTokens.formatted()).frame(width: 72, alignment: .trailing)
                                Text(UsageFormat.reportedCredits(r.credits, records: 1, unknown: r.creditsReported ? 0 : 1))
                                    .bold().foregroundStyle(.orange).frame(width: 80, alignment: .trailing)
                                Text(r.durationMs > 0 ? String(format: "%.1fs", Double(r.durationMs) / 1000.0) : "-")
                                    .frame(width: 56, alignment: .trailing)
                            }
                            .font(InterfaceTypography.code)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
        .task(id: summary.recordCount) {
            do {
                let loaded = try await store.db.listUsageRecords(agentID: agentID, limit: 200)
                guard !Task.isCancelled else { return }
                records = loaded
                loadingError = nil
            } catch {
                if !Task.isCancelled { loadingError = "读取用量明细失败：\(error.localizedDescription)" }
            }
        }
    }

    private func chooseHistory() {
        guard let directory = CLIHistoryPicker.choose(message: "选择已结束的 CLI Session 目录，仅补录当前 Agent 的用量；不会导入聊天或运行会话。") else { return }
        restoring = true
        restoreMessage = nil
        Task {
            defer { restoring = false }
            do {
                let (source, root) = try await CLIHistoryPicker.verify(directory, store: store, workspaceID: workspaceID, agentID: agentID)
                let samples = try await store.logStore.readHistoricalUsage(source)
                let count = try await store.db.recordUsage(workspaceID: workspaceID, agentID: agentID,
                                                           threadID: root.id, samples: samples, restoring: true)
                restoreFailed = false
                restoreMessage = samples.isEmpty ? "这个 Session 没有可补录的逐次调用用量。"
                    : count == 0 ? "这个 Session 的已上报用量已记录。" : "已补录 \(count) 次模型调用。"
            } catch {
                restoreFailed = true
                restoreMessage = "补录失败：\(error.localizedDescription)"
            }
        }
    }

    private func statCard(_ title: String, _ value: String, _ sub: String?, _ accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).foregroundStyle(accent)
            if let sub { Text(sub).font(InterfaceTypography.metadata).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
    }
}
