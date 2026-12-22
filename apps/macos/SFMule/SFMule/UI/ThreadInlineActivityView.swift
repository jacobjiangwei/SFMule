import SwiftUI

struct ThreadInlineActivityView: View {
    let store: AppStore
    let threadID: Int64
    let onInspectAgent: (String) -> Void

    private struct AgentRunSummary: Identifiable {
        let id: String
        let agent: Member
        let session: AgentSession
        let isWorking: Bool
        let activityText: String
        let recentTools: [String]
        let reasoningPreview: String?
        let stepCount: Int
    }

    @State private var summaries: [AgentRunSummary] = []
    @State private var expandedIDs: Set<String> = []

    var body: some View {
        if !summaries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(summaries) { item in
                    let isExpanded = expandedIDs.contains(item.id)
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            if isExpanded { expandedIDs.remove(item.id) } else { expandedIDs.insert(item.id) }
                        } label: {
                            HStack(spacing: 8) {
                                if item.isWorking {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: item.session.status == .failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(item.session.status == .failed ? .orange : .green)
                                }
                                Text(item.agent.displayName)
                                    .font(InterfaceTypography.secondary.weight(.semibold))
                                let liveText = store.agentStates[item.agent.id]?.activity
                                let statusLine = item.isWorking
                                    ? (liveText?.isEmpty == false ? liveText! : item.activityText)
                                    : String(localized: "Steps: \(item.stepCount) · Tool calls: \(item.recentTools.count)")
                                Text(statusLine)
                                    .font(InterfaceTypography.metadata)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("Show details") { onInspectAgent(item.agent.id) }
                                    .buttonStyle(.borderless)
                                    .font(InterfaceTypography.metadata)
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            VStack(alignment: .leading, spacing: 4) {
                                if let reasoning = item.reasoningPreview, !reasoning.isEmpty {
                                    Text("Reasoning: \(reasoning)")
                                        .font(InterfaceTypography.metadata)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                                ForEach(Array(item.recentTools.prefix(6).enumerated()), id: \.offset) { _, tool in
                                    HStack(spacing: 6) {
                                        Image(systemName: "wrench.and.screwdriver")
                                            .font(.caption2).foregroundStyle(.cyan)
                                        Text(tool)
                                            .font(InterfaceTypography.metadata.monospaced())
                                            .foregroundStyle(.primary.opacity(0.9))
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(.leading, 20)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.08)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(red: 0.11, green: 0.12, blue: 0.15))
            .task(id: refreshKey) { await reload() }
        } else {
            Color.clear.frame(height: 0).task(id: refreshKey) { await reload() }
        }
    }

    private var refreshKey: String {
        let stateKey = store.agents.map { agent in
            "\(agent.id):\(store.agentStates[agent.id]?.status.rawValue ?? "")"
        }.joined(separator: "|")
        return "\(store.activeWorkspaceID ?? "")-\(threadID)-\(store.threadReplies.count)-\(stateKey)"
    }

    private func reload() async {
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, let wsID = store.activeWorkspaceID else { return }
        var built: [AgentRunSummary] = []
        for agent in store.agents {
            let sessions = (try? await store.logStore.sessions(workspaceID: wsID, agentID: agent.id)) ?? []
            guard let session = sessions.first(where: { $0.threadID == threadID }) else { continue }
            let live = store.agentStates[agent.id]
            let isWorking = session.status == .running || (live?.status == .working && live?.activity.contains("#\(threadID)") == true)
            let page = try? await store.logStore.readTail(workspaceID: wsID, agentID: agent.id, sessionID: session.id, limit: 40)
            let entries = page?.entries ?? []
            let tools = entries.filter { $0.category == "tool" || $0.eventType.contains("tool") }
                .map(\.summary).filter { !$0.isEmpty }
            let reasoning = entries.last(where: { $0.eventType.contains("reasoning") || $0.category == "thinking" })?.summary
            built.append(AgentRunSummary(
                id: "\(agent.id):\(session.id)",
                agent: agent,
                session: session,
                isWorking: isWorking,
                activityText: live?.activity.isEmpty == false ? live!.activity : String(localized: "Working…"),
                recentTools: Array(tools.suffix(6)),
                reasoningPreview: reasoning,
                stepCount: entries.count
            ))
        }
        summaries = built.sorted { ($0.isWorking ? 0 : 1, $1.session.updatedAt) < ($1.isWorking ? 0 : 1, $0.session.updatedAt) }
    }
}
