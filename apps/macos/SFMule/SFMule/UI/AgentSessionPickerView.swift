import AppKit
import SwiftUI

enum CLIHistoryPicker {
    static func choose(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = CopilotUsageJournal.sessionsDirectory
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func verify(_ directory: URL, store: AppStore, workspaceID: String, agentID: String) async throws
        -> (source: CLIHistorySource, root: ChatMessage) {
        guard let workspace = store.workspaces.first(where: { $0.id == workspaceID }),
              let agent = store.agents.first(where: { $0.id == agentID && $0.workspaceID == workspaceID }) else {
            throw StoreError.invalid(String(localized: "Workspace or agent not found"))
        }
        let source = try await store.logStore.inspectCLIHistory(
            directory: directory, workspaceName: workspace.name, username: agent.username,
            workspaceID: workspaceID,
            workingDirectory: workspace.workingDirectoryPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
        let root = try await store.db.getMessage(id: source.threadID)
        guard root.threadID == nil, try await store.db.channelWorkspaceID(root.channelID) == workspaceID else {
            throw StoreError.invalid(String(localized: "The CLI history references a thread outside this workspace."))
        }
        return (source, root)
    }
}

struct AgentFileLogView: View {
    let store: AppStore
    let workspaceID: String
    let agentID: String
    @State private var sessions: [AgentSession] = []
    @State private var selection: String?
    @State private var initialized = false
    @State private var hasLegacyLog = false
    @State private var errorMessage: String?
    @State private var recovering = false

    private var selectedSession: AgentSession? { sessions.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if sessions.isEmpty {
                    Text(hasLegacyLog ? "Legacy log" : "No sessions yet")
                        .font(InterfaceTypography.secondary)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(sessions) { session in
                                let isSelected = selection == session.id
                                Button {
                                    selection = session.id
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(sessionStatusColor(session.status))
                                            .frame(width: 6, height: 6)
                                        Text("#\(session.threadID)")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(isSelected ? .white : .secondary)
                                        Text(shortTitle(session.title))
                                            .font(InterfaceTypography.metadata.weight(isSelected ? .semibold : .regular))
                                            .lineLimit(1)
                                            .frame(maxWidth: 160, alignment: .leading)
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(
                                        isSelected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(isSelected ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.07))
                                    )
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.8))
                                }
                                .buttonStyle(.plain)
                                .help(session.title)
                            }
                            if hasLegacyLog {
                                let isLegacy = selection == nil
                                Button {
                                    selection = nil
                                } label: {
                                    Text("Legacy log")
                                        .font(InterfaceTypography.metadata)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(isLegacy ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if recovering { ProgressView().controlSize(.small) }
                Menu {
                    Button("Refresh sessions") { Task { await refresh() } }
                    Button("Restore CLI history…") { chooseHistory() }.disabled(recovering)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Session actions")
            }

            if let error = selectedSession?.lastError {
                Text(error).font(InterfaceTypography.secondary).foregroundStyle(.red).lineLimit(2).help(error)
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }

            AgentSessionLogView(
                store: store,
                workspaceID: workspaceID,
                agentID: agentID,
                sessionID: selection,
                sessionStatus: selectedSession?.status,
                compact: true
            )
            .id("\(workspaceID):\(agentID):\(selection ?? "legacy")")
        }
        .task(id: "\(workspaceID):\(agentID)") {
            sessions = []; selection = nil; initialized = false
            let stream = await store.logStore.subscribe(workspaceID: workspaceID, agentID: agentID)
            await refresh()
            for await record in stream {
                guard !Task.isCancelled else { return }
                if ["turn.started", "session.start", "turn.completed", "turn.error", "turn.stopped"].contains(record.eventType) {
                    await refresh()
                }
            }
        }
    }

    private func shortTitle(_ raw: String) -> String {
        let first = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? raw
        return first.isEmpty ? String(localized: "Untitled thread") : first
    }

    private func sessionStatusColor(_ status: AgentSessionStatus) -> Color {
        switch status {
        case .running: return .orange
        case .idle: return .green
        case .failed: return .red
        case .stopped, .interrupted, .imported: return .secondary
        }
    }

    private func refresh() async {
        do {
            let loaded = try await store.logStore.sessions(workspaceID: workspaceID, agentID: agentID)
            guard !Task.isCancelled else { return }
            sessions = loaded
            let legacy = try await store.logStore.logFileURL(workspaceID: workspaceID, agentID: agentID)
            hasLegacyLog = FileManager.default.fileExists(atPath: legacy.path)
            if !initialized, let first = sessions.first {
                selection = first.id
                initialized = true
            }
            errorMessage = nil
        } catch { errorMessage = String(localized: "Could not load sessions: \(error.localizedDescription)") }
    }

    private func chooseHistory() {
        guard let directory = CLIHistoryPicker.choose(message: String(localized: "Choose a session folder. SFMule verifies the workspace, agent, and thread and only copies the logs.")) else { return }
        recovering = true
        Task {
            defer { recovering = false }
            do {
                let (source, root) = try await CLIHistoryPicker.verify(directory, store: store, workspaceID: workspaceID, agentID: agentID)
                let recovered = try await store.logStore.importCLIHistory(source, workspaceID: workspaceID,
                    agentID: agentID, channelID: root.channelID, title: root.body)
                await refresh()
                selection = recovered.id
                initialized = true
            } catch { errorMessage = String(localized: "Restore failed: \(error.localizedDescription)") }
        }
    }
}
