import SwiftUI

struct WorkspaceManagementSection: View {
    let store: AppStore
    let onNoWorkspaces: () -> Void

    @State private var showConfirmation = false
    @State private var selectedWorkspace: Workspace?
    @State private var deletionError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("工作区管理").font(.headline)
            if store.workspaces.isEmpty {
                Text("还没有工作区。可在引导中创建。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(store.workspaces) { workspace in
                    HStack {
                        Label(workspace.name, systemImage: workspace.isLocalFolder ? "folder" : "arrow.triangle.branch")
                            .lineLimit(1)
                        Text(workspace.isLocalFolder ? "本地目录" : "Git")
                            .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .foregroundStyle(.secondary)
                        if store.activeWorkspaceID == workspace.id {
                            Text("当前工作区").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.deletingWorkspaceID == workspace.id {
                            ProgressView().controlSize(.small).accessibilityLabel("正在删除 \(workspace.name)")
                        } else {
                            Button("删除…") {
                                deletionError = nil
                                selectedWorkspace = workspace
                                showConfirmation = true
                            }
                            .accessibilityLabel("删除工作区 \(workspace.name)")
                            .disabled(store.deletingWorkspaceID != nil)
                        }
                    }
                }
            }
            if let deletionError {
                Text(deletionError).font(.caption).foregroundStyle(.red)
            }
        }
        .alert("删除工作区？", isPresented: $showConfirmation, presenting: selectedWorkspace) { workspace in
            Button("删除工作区", role: .destructive) {
                Task {
                    do {
                        try await store.deleteWorkspace(workspace.id)
                        if store.workspaces.isEmpty { onNoWorkspaces() }
                    } catch {
                        deletionError = "无法删除「\(workspace.name)」：\(error.localizedDescription)"
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { workspace in
            let next = store.workspaces.count == 1 ? "删除后将回到第 1 步引导。" : ""
            if workspace.isLocalFolder {
                Text("「\(workspace.name)」的聊天记录、Agent 配置及 SFMule 托管附件将永久删除；你本机目录（\(workspace.workingDirectoryPath ?? "")）中的原有文件不会被删除或改动。\(next)")
            } else {
                Text("「\(workspace.name)」的聊天记录和 Agent 配置将永久删除，SFMule 管理的克隆、Worktree 和本地文件将移到废纸篓。原始仓库及远端分支与 PR 不受影响。\(next)")
            }
        }
    }
}
