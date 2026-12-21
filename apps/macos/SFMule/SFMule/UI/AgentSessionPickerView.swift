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
            throw StoreError.invalid("当前工作区或 Agent 不存在")
        }
        let source = try await store.logStore.inspectCLIHistory(
            directory: directory, workspaceName: workspace.name, username: agent.username,
            workspaceID: workspaceID,
            workingDirectory: workspace.workingDirectoryPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
        let root = try await store.db.getMessage(id: source.threadID)
        guard root.threadID == nil, try await store.db.channelWorkspaceID(root.channelID) == workspaceID else {
            throw StoreError.invalid("CLI 历史引用的 Thread 不属于当前工作区")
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
                    if hasLegacyLog || sessions.isEmpty { Text(hasLegacyLog ? "旧版混合日志" : "尚无 Session").tag(String?.none) }
                    ForEach(sessions) { session in
                        Text("Thread #\(session.threadID) · \(session.runtimeSessionID.map { String($0.prefix(8)) } ?? "未建立 CLI 会话") · \(session.status.label)")
                            .tag(Optional(session.id))
                    }
                }
                .frame(maxWidth: .infinity)
                Button("刷新") { Task { await refresh() } }.fixedSize()
            }
            HStack {
                Button("恢复 CLI 历史…") { chooseHistory() }.disabled(recovering)
                if recovering { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
            if let selectedSession {
                Text(selectedSession.title).font(InterfaceTypography.secondary.weight(.medium)).lineLimit(2)
                    .help(selectedSession.title)
                Text("Session：\(selectedSession.runtimeSessionID ?? "尚未取得 CLI 会话 ID")")
                    .font(InterfaceTypography.code).foregroundStyle(.secondary).textSelection(.enabled)
                Text("\(selectedSession.createdAt.formatted(date: .abbreviated, time: .standard)) → \(selectedSession.updatedAt.formatted(date: .abbreviated, time: .standard)) · \(selectedSession.status.label)")
                    .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                if let error = selectedSession.lastError {
                    Text(error).font(InterfaceTypography.secondary).foregroundStyle(.red).lineLimit(3).help(error)
                }
            } else {
                Text(hasLegacyLog ? "旧版日志未记录 Session 归属，单独保留，不与新 Session 混合。" : "Agent 开始处理话题后，会在此记录独立的 Session 和日志。")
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
        } catch { errorMessage = "Session 列表读取失败：\(error.localizedDescription)" }
    }

    private func chooseHistory() {
        guard let directory = CLIHistoryPicker.choose(message: "选择 Session 目录。将核实工作区、Agent 和 Thread，只复制日志，不修改或运行原会话。") else { return }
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
            } catch { errorMessage = "恢复失败：\(error.localizedDescription)" }
        }
    }
}
