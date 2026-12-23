import SwiftUI

struct ThreadInlineActivityView: View {
    let store: AppStore
    let threadID: Int64
    let onInspectAgent: (String) -> Void

    private struct ActiveAgentIndicator: Identifiable {
        let id: String
        let agent: Member
        let activityText: String
    }

    @State private var activeAgents: [ActiveAgentIndicator] = []

    private var visibleAutoRoute: IntentRouteDecision? {
        guard store.threadReplies.isEmpty else { return nil }
        return store.autoRouteByThread[threadID]
    }

    var body: some View {
        if !activeAgents.isEmpty || visibleAutoRoute != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let route = visibleAutoRoute {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                            .foregroundStyle(.cyan)
                        Text("Auto-routed to @\(route.targetUsername) · \(route.reason)")
                            .font(InterfaceTypography.metadata)
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                        Spacer()
                    }
                }
                ForEach(activeAgents) { item in
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text("\(item.agent.displayName) is working…")
                            .font(InterfaceTypography.metadata.weight(.semibold))
                            .foregroundStyle(.primary.opacity(0.9))
                        Text(item.activityText)
                            .font(InterfaceTypography.metadata)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Details") { onInspectAgent(item.agent.id) }
                            .buttonStyle(.borderless)
                            .font(InterfaceTypography.metadata)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color(red: 0.11, green: 0.12, blue: 0.15))
            .task(id: refreshKey) { await reload() }
        } else {
            Color.clear.frame(height: 0).task(id: refreshKey) { await reload() }
        }
    }

    private var refreshKey: String {
        let stateKey = store.agents.map { agent in
            let st = store.agentStates[agent.id]
            return "\(agent.id):\(st?.status.rawValue ?? ""):\(st?.activity ?? "")"
        }.joined(separator: "|")
        return "\(store.activeWorkspaceID ?? "")-\(threadID)-\(store.threadReplies.count)-\(stateKey)"
    }

    private func reload() async {
        guard let wsID = store.activeWorkspaceID else {
            activeAgents = []
            return
        }
        var working: [ActiveAgentIndicator] = []
        for agent in store.agents {
            let live = store.agentStates[agent.id]
            let liveWorkingHere = live?.status == .working && live?.activity.contains("#\(threadID)") == true
            var sessionRunningHere = false
            if !liveWorkingHere && live?.status == .working {
                let sessions = (try? await store.logStore.sessions(workspaceID: wsID, agentID: agent.id)) ?? []
                sessionRunningHere = sessions.contains(where: { $0.threadID == threadID && $0.status == .running })
            }
            guard liveWorkingHere || sessionRunningHere else { continue }
            let text = (live?.activity.isEmpty == false ? live!.activity : String(localized: "Thinking…"))
            working.append(ActiveAgentIndicator(id: agent.id, agent: agent, activityText: text))
        }
        activeAgents = working
    }
}
