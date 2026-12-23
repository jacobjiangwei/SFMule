import SwiftUI

struct AgentOverviewRosterView: View {
    @Bindable var store: AppStore

    private var groupedAgents: [(category: AgentRoleCategory, agents: [Member])] {
        AgentRoleCategory.grouped(agents: store.agents, configs: store.agentConfigs)
    }

    var body: some View {
        let totalTokens = store.agentUsages.values.reduce(0) { $0 + $1.totalTokens }
        let records = store.agentUsages.values.reduce(0) { $0 + $1.recordCount }
        let totalCredits = store.agentUsages.values.reduce(0.0) { $0 + $1.credits }
        let unknownCredits = store.agentUsages.values.reduce(0) { $0 + $1.unknownCreditRecords }

        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agents (\(store.agents.count))").font(.headline)
                    Text(records == 0
                         ? "Select any agent to configure its model, prompt, skills, or tools."
                         : "Recorded: \(UsageFormat.tokens(totalTokens)) tokens · \(UsageFormat.reportedCredits(totalCredits, records: records, unknown: unknownCredits)) credits")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.showAddAgent = true } label: {
                    Label("Add Agent", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            Divider().overlay(Color.white.opacity(0.08))

            if store.agents.isEmpty {
                VStack(spacing: 10) {
                    Text("No agents in this workspace").font(.headline)
                    Button("Add your first agent") { store.showAddAgent = true }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(groupedAgents, id: \.category.id) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 7) {
                                    Image(systemName: group.category.systemImage)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(group.category.accentColor)
                                    Text(group.category.title)
                                        .font(.callout.weight(.semibold))
                                    Text("\(group.agents.count)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 12)], spacing: 12) {
                                    ForEach(group.agents) { agent in
                                        agentCard(agent, category: group.category)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func agentCard(_ agent: Member, category: AgentRoleCategory) -> some View {
        let cfg = store.agentConfigs.first(where: { $0.memberID == agent.id })
        let live = store.agentStates[agent.id] ?? AgentLiveState()
        let isEnabled = cfg?.enabled ?? true

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(category.accentColor.opacity(isEnabled ? 0.42 : 0.16))
                        .frame(width: 36, height: 36)
                        .overlay(
                            Text(String(agent.displayName.prefix(1)).uppercased())
                                .font(.callout.bold()).foregroundStyle(.white)
                        )
                    Circle().fill(statusColor(live.status, enabled: isEnabled))
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color(red: 0.12, green: 0.13, blue: 0.16), lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.displayName).font(InterfaceTypography.primary.weight(.semibold)).lineLimit(1)
                        Text("@\(agent.username)").font(InterfaceTypography.metadata.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let cfg {
                        Text("\(cfg.provider.rawValue) · \(cfg.model) · \(store.customProviderBindingLabel(for: cfg.customProviderID))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if !isEnabled {
                    Text("Disabled")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }

            Text(live.status == .working ? live.activity : agent.bio)
                .font(InterfaceTypography.secondary)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            HStack(spacing: 6) {
                Button {
                    store.openAgentConfiguration(agent.id, section: .runtime)
                } label: {
                    Label("Configure", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.borderedProminent).controlSize(.mini)

                quickPill(icon: "puzzlepiece.extension", title: "Skills") {
                    store.openAgentConfiguration(agent.id, section: .extensions)
                }
                quickPill(icon: "wrench.and.screwdriver", title: "Tools") {
                    store.openAgentConfiguration(agent.id, section: .tools)
                }
                quickPill(icon: "waveform.path.ecg", title: "Activity") {
                    store.openAgentConfiguration(agent.id, section: .activity)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.08)))
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture {
            store.openAgentConfiguration(agent.id, section: .activity)
        }
    }

    private func quickPill(icon: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
        }
        .buttonStyle(.bordered).controlSize(.mini)
    }

    private func statusColor(_ status: AgentRunStatus, enabled: Bool) -> Color {
        guard enabled else { return .gray.opacity(0.45) }
        switch status {
        case .online: return .green
        case .working: return .orange
        case .recovering: return .yellow
        case .error: return .red
        case .offline: return .gray.opacity(0.6)
        }
    }
}
