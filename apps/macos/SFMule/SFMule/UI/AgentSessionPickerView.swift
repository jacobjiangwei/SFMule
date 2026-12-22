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
            HStack {
                Picker("Session", selection: $selection) {
                    if hasLegacyLog || sessions.isEmpty { Text(hasLegacyLog ? "Legacy shared log" : "No sessions yet").tag(String?.none) }
                    ForEach(sessions) { session in
                        Text("Thread #\(session.threadID) · \(session.runtimeSessionID.map { String($0.prefix(8)) } ?? String(localized: "No CLI session")) · \(session.status.label)")
                            .tag(Optional(session.id))
                    }
                }
                .frame(maxWidth: .infinity)
                Button("Refresh") { Task { await refresh() } }.fixedSize()
            }
            HStack {
                Button("Restore CLI history…") { chooseHistory() }.disabled(recovering)
                if recovering { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
            if let selectedSession {
                Text(selectedSession.title).font(InterfaceTypography.secondary.weight(.medium)).lineLimit(2)
                    .help(selectedSession.title)
                Text("Session: \(selectedSession.runtimeSessionID ?? String(localized: "no CLI session ID yet"))")
                    .font(InterfaceTypography.code).foregroundStyle(.secondary).textSelection(.enabled)
                Text("\(selectedSession.createdAt.formatted(date: .abbreviated, time: .standard)) → \(selectedSession.updatedAt.formatted(date: .abbreviated, time: .standard)) · \(selectedSession.status.label)")
                    .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                if let error = selectedSession.lastError {
                    Text(error).font(InterfaceTypography.secondary).foregroundStyle(.red).lineLimit(3).help(error)
                }
            } else {
                Text(hasLegacyLog ? "Legacy logs do not identify their sessions and are kept separate." : "Agent sessions and logs appear here when the agent starts work on a thread.")
                    .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            AgentSessionLogView(store: store, workspaceID: workspaceID, agentID: agentID,
                                sessionID: selection, sessionStatus: selectedSession?.status)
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
