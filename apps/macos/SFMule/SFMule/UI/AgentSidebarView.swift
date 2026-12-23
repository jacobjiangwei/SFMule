import SwiftUI

struct AgentSidebarView: View {
    @Bindable var store: AppStore
    @State private var searchText = ""

    private var filteredAgents: [Member] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.agents }
        return store.agents.filter {
            $0.displayName.localizedCaseInsensitiveContains(q)
                || $0.username.localizedCaseInsensitiveContains(q)
                || $0.role.localizedCaseInsensitiveContains(q)
        }
    }

    private var groupedAgents: [(category: AgentRoleCategory, agents: [Member])] {
        AgentRoleCategory.grouped(agents: filteredAgents, configs: store.agentConfigs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agents").font(.headline).foregroundStyle(.white)
                    Text("\(store.agents.count) configured · \(store.agentConfigs.filter(\.enabled).count) enabled")
                        .font(InterfaceTypography.metadata)
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                Button { store.showAddAgent = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("Add Agent")
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            Divider().overlay(Color.white.opacity(0.08))

            TextField("Filter agents by name or role", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12).padding(.vertical, 8)

            Button {
                store.selectedAgentID = nil
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("All Agents Overview")
                        .font(InterfaceTypography.secondary.weight(.medium))
                    Spacer()
                    Text("\(store.agents.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .foregroundStyle(.white.opacity(0.92))
            }
            .buttonStyle(InteractiveRowStyle(
                selected: store.selectedAgentID == nil,
                selectedColor: Color(red: 0.25, green: 0.44, blue: 0.72),
                selectedOpacity: 0.48
            ))
            .padding(.horizontal, 8).padding(.bottom, 6)

            Divider().overlay(Color.white.opacity(0.08))

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if groupedAgents.isEmpty {
                        Text(store.agents.isEmpty ? "No agents yet." : "No agents match this search.")
                            .font(InterfaceTypography.metadata)
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.horizontal, 14).padding(.vertical, 12)
                    } else {
                        ForEach(groupedAgents, id: \.category.id) { group in
                            categorySection(group.category, agents: group.agents)
                        }
                    }
                }
                .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.13, green: 0.08, blue: 0.15))
    }

    private func categorySection(_ category: AgentRoleCategory, agents: [Member]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: category.systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(category.accentColor)
                Text(category.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.66))
                Spacer()
                Text("\(agents.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 14)

            ForEach(agents) { agent in
                agentRow(agent, category: category)
            }
        }
    }

    private func agentRow(_ agent: Member, category: AgentRoleCategory) -> some View {
        let cfg = store.agentConfigs.first(where: { $0.memberID == agent.id })
        let live = store.agentStates[agent.id] ?? AgentLiveState()
        let selected = store.selectedAgentID == agent.id
        let isEnabled = cfg?.enabled ?? true

        return Button {
            store.openAgentConfiguration(agent.id, section: store.selectedAgentSection)
        } label: {
            HStack(spacing: 9) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(category.accentColor.opacity(isEnabled ? 0.35 : 0.15))
                        .frame(width: 28, height: 28)
                        .overlay(
                            Text(String(agent.displayName.prefix(1)).uppercased())
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white.opacity(isEnabled ? 0.95 : 0.45))
                        )
                    Circle()
                        .fill(statusColor(live.status, enabled: isEnabled))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color(red: 0.13, green: 0.08, blue: 0.15), lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(agent.displayName)
                            .font(InterfaceTypography.secondary.weight(selected ? .semibold : .medium))
                            .foregroundStyle(.white.opacity(isEnabled ? 0.95 : 0.5))
                            .lineLimit(1)
                        Text("@\(agent.username)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    HStack(spacing: 5) {
                        if !isEnabled {
                            Text("Disabled")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange.opacity(0.85))
                        } else if live.status == .working {
                            Text(live.activity)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        } else if let cfg {
                            Text(cfg.model)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.58))
                                .lineLimit(1)
                            Text("· \(cfg.provider.rawValue)")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.42))
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .buttonStyle(InteractiveRowStyle(
            selected: selected,
            selectedColor: Color(red: 0.25, green: 0.44, blue: 0.72),
            selectedOpacity: 0.48
        ))
        .padding(.horizontal, 8)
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
