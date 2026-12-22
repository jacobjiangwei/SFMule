import SwiftUI

struct WorkspaceManagementSection: View {
    let store: AppStore
    let onNoWorkspaces: () -> Void

    @State private var showConfirmation = false
    @State private var selectedWorkspace: Workspace?
    @State private var deletionError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Manage workspaces").font(.headline)
            if store.workspaces.isEmpty {
                Text("No workspaces yet. Run setup to create one.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(store.workspaces) { workspace in
                    HStack {
                        Label(workspace.name, systemImage: workspace.isLocalFolder ? "folder" : "arrow.triangle.branch")
                            .lineLimit(1)
                        Text(workspace.isLocalFolder ? "Local folder" : "Git")
                            .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .foregroundStyle(.secondary)
                        if store.activeWorkspaceID == workspace.id {
                            Text("Current workspace").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.deletingWorkspaceID == workspace.id {
                            ProgressView().controlSize(.small).accessibilityLabel("Deleting \(workspace.name)")
                        } else {
                            Button("Reveal in Finder") {
                                store.revealWorkspaceInFinder(workspace)
                            }
                            .accessibilityLabel("Reveal workspace \(workspace.name) in Finder")
                            .disabled(store.deletingWorkspaceID != nil)
                            Button("Delete…") {
                                deletionError = nil
                                selectedWorkspace = workspace
                                showConfirmation = true
                            }
                            .accessibilityLabel("Delete workspace \(workspace.name)")
                            .disabled(store.deletingWorkspaceID != nil)
                        }
                    }
                }
            }
            if let deletionError {
                Text(deletionError).font(.caption).foregroundStyle(.red)
            }
        }
        .alert("Delete workspace?", isPresented: $showConfirmation, presenting: selectedWorkspace) { workspace in
            Button("Delete workspace", role: .destructive) {
                Task {
                    do {
                        try await store.deleteWorkspace(workspace.id)
                        if store.workspaces.isEmpty { onNoWorkspaces() }
                    } catch {
                        deletionError = String(localized: "Could not delete \(workspace.name): \(error.localizedDescription)")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { workspace in
            let next = store.workspaces.count == 1 ? String(localized: "After deletion, setup starts again at step 1.") : ""
            if workspace.isLocalFolder {
                Text("Chats, agent settings, and managed attachments for \(workspace.name) will be permanently deleted. Files already in the local folder (\(workspace.workingDirectoryPath ?? "")) will not change. \(next)")
            } else {
                Text("Chats and agent settings for \(workspace.name) will be permanently deleted. The managed clone, worktrees, and local files will move to the Trash. The original repository, remote branches, and PRs will not change. \(next)")
            }
        }
    }
}
