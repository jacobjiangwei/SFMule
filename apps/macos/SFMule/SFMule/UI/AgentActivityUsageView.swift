import SwiftUI

struct AgentActivityUsageView: View {
    private enum SubTab: String, CaseIterable, Identifiable {
        case logs, usage

        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .logs: "Live Logs"
            case .usage: "Token Usage"
            }
        }
    }

    let store: AppStore
    let workspaceID: String
    let agentID: String
    @State private var subTab: SubTab = .logs

    var body: some View {
        let usage = store.agentUsages[agentID] ?? AgentUsageSummary()
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Activity view", selection: $subTab) {
                    ForEach(SubTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)

                Spacer()

                Text(usage.recordCount == 0
                     ? "No usage reported yet"
                     : "In \(UsageFormat.tokens(usage.inputTokens)) / Out \(UsageFormat.tokens(usage.outputTokens)) · Credits \(UsageFormat.reportedCredits(usage))")
                    .font(InterfaceTypography.metadata.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if subTab == .logs {
                AgentFileLogView(store: store, workspaceID: workspaceID, agentID: agentID)
                    .id("\(workspaceID):\(agentID)")
            } else {
                AgentUsagePanelView(store: store, workspaceID: workspaceID, agentID: agentID)
                    .id(agentID)
            }
        }
    }
}
