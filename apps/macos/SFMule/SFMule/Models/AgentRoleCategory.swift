import SwiftUI

nonisolated enum AgentRoleCategory: String, CaseIterable, Identifiable, Sendable {
    case planning
    case building
    case quality
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .planning: return String(localized: "Planning & Architecture")
        case .building: return String(localized: "Design & Engineering")
        case .quality: return String(localized: "Quality & Review")
        case .custom: return String(localized: "Custom Roles")
        }
    }

    var systemImage: String {
        switch self {
        case .planning: return "map"
        case .building: return "hammer"
        case .quality: return "checkmark.shield"
        case .custom: return "sparkles"
        }
    }

    var accentColor: Color {
        switch self {
        case .planning: return .indigo
        case .building: return .purple
        case .quality: return .mint
        case .custom: return .orange
        }
    }

    static func category(for member: Member, config: AgentConfig?) -> AgentRoleCategory {
        switch ThreadIntentRouter.canonicalRoleKey(for: member, config: config) {
        case "pm", "architect", "researcher":
            return .planning
        case "engineer", "ux":
            return .building
        case "qa", "reviewer":
            return .quality
        default:
            return .custom
        }
    }

    static func grouped(
        agents: [Member],
        configs: [AgentConfig]
    ) -> [(category: AgentRoleCategory, agents: [Member])] {
        let configByID = Dictionary(uniqueKeysWithValues: configs.map { ($0.memberID, $0) })
        var buckets: [AgentRoleCategory: [Member]] = [:]
        for agent in agents {
            let cat = category(for: agent, config: configByID[agent.id])
            buckets[cat, default: []].append(agent)
        }
        return allCases.compactMap { cat in
            guard let list = buckets[cat], !list.isEmpty else { return nil }
            return (cat, list)
        }
    }
}

nonisolated enum AgentWorkbenchSection: String, CaseIterable, Identifiable, Sendable {
    case activity
    case runtime
    case instructions
    case extensions
    case tools

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .activity: "Activity"
        case .runtime: "Model & Runtime"
        case .instructions: "Prompt & Role"
        case .extensions: "Skills & Plugins"
        case .tools: "Tools & MCP"
        }
    }

    var systemImage: String {
        switch self {
        case .activity: return "waveform.path.ecg"
        case .runtime: return "cpu"
        case .instructions: return "text.alignleft"
        case .extensions: return "puzzlepiece.extension"
        case .tools: return "wrench.and.screwdriver"
        }
    }
}
