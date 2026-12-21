import AppKit
import SwiftUI

struct ThreadWorktreeBarView: View {
    let store: AppStore
    let root: ChatMessage

    @State private var gitStatus: WorktreeStatusSummary?
    @State private var openingPR = false
    @State private var prTitle = ""
    @State private var commitMessage = ""
    @State private var busy = false
    @State private var errorText = ""
    @State private var confirmingMerge = false

    var body: some View {
        if let ws = store.activeWorkspace, ws.usesWorktrees {
            VStack(alignment: .leading, spacing: 6) {
                if let wt = root.worktree {
                    HStack(spacing: 8) {
                        Label(wt.branch, systemImage: "arrow.triangle.branch")
                            .font(InterfaceTypography.secondary.weight(.medium))
                            .lineLimit(1).truncationMode(.middle).help(wt.branch)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(wt.status == "error" ? Color.red.opacity(0.2) : Color.mint.opacity(0.18), in: Capsule())
                            .foregroundStyle(wt.status == "error" ? .red : .mint)

                        if let url = wt.prURL, let link = URL(string: url) {
                            Link("PR #\(wt.prNumber ?? 0) · \(wt.prState ?? "OPEN")", destination: link)
                                .font(InterfaceTypography.secondary.weight(.semibold)).fixedSize()
                            if wt.prState == "OPEN" {
                                Button("确认合入") { confirmingMerge = true }
                                    .buttonStyle(.bordered).disabled(busy).fixedSize()
                            }
                        } else if wt.status == "ready" {
                            Button(openingPR ? "收起 PR" : "+ 创建 PR") {
                                if prTitle.isEmpty { prTitle = String(root.body.prefix(100)) }
                                openingPR.toggle()
                            }
                            .buttonStyle(.bordered).disabled(busy).fixedSize()
                        } else {
                            Button("重试") { Task { await retryWorktree() } }
                                .buttonStyle(.bordered).disabled(busy).fixedSize()
                        }
                    }
                    HStack(spacing: 8) {
                        if let status = gitStatus {
                            Text(status.clean ? "工作区干净 · 领先 \(status.aheadCount) 提交" : "\(status.changedCount) 处未提交改动 · 领先 \(status.aheadCount) 提交")
                                .font(InterfaceTypography.metadata).foregroundStyle(.secondary).lineLimit(1)
                        } else if let err = wt.error {
                            Text("Worktree 失败：\(err)").font(InterfaceTypography.metadata).foregroundStyle(.red).lineLimit(1).help(err)
                        }
                        Spacer()
                        Button("刷新") { Task { await refreshStatus() } }
                            .buttonStyle(.borderless).font(InterfaceTypography.secondary).disabled(busy).fixedSize()
                        Button("Finder") { store.revealInFinder(wt.worktreePath) }
                            .buttonStyle(.borderless).font(InterfaceTypography.secondary).fixedSize()
                    }

                    if openingPR {
                        VStack(spacing: 6) {
                            TextField("PR 标题", text: $prTitle).textFieldStyle(.roundedBorder).controlSize(.small)
                            TextField("提交信息（有改动时自动 commit）", text: $commitMessage).textFieldStyle(.roundedBorder).controlSize(.small)
                            HStack {
                                Spacer()
                                Button(busy ? "推送并建 PR…" : "推送分支并创建 PR") {
                                    Task { await submitPR(wt) }
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                                .disabled(busy || prTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(.top, 4)
                    }
                } else {
                    HStack {
                        Text("尚无关联 Worktree").font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        Spacer()
                        Button(busy ? "创建中…" : "创建 Worktree") { Task { await retryWorktree() } }
                            .buttonStyle(.bordered).disabled(busy)
                    }
                }

                if !errorText.isEmpty {
                    Text(errorText).font(InterfaceTypography.secondary).foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.white.opacity(0.04))
            .task(id: "\(root.id)-\(root.worktree?.updatedAt.timeIntervalSince1970 ?? 0)") {
                await refreshStatus()
            }
            .confirmationDialog("确认在 QA SIGN-OFF 后 Squash 合入 PR #\(root.worktree?.prNumber ?? 0)？将更新远端主分支。", isPresented: $confirmingMerge) {
                Button("确认合入", role: .destructive) {
                    if let wt = root.worktree { Task { await mergePR(wt) } }
                }
            }
        } else if let ws = store.activeWorkspace, ws.isLocalFolder, let dir = ws.workingDirectoryPath {
            HStack(spacing: 8) {
                Label("本地目录 · 无 Worktree", systemImage: "folder")
                    .font(InterfaceTypography.secondary.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.blue.opacity(0.18), in: Capsule())
                    .foregroundStyle(.cyan)
                Text(dir)
                    .font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(dir)
                Spacer()
                Button("Finder") { store.revealInFinder(dir) }
                    .buttonStyle(.borderless).font(InterfaceTypography.secondary).fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.white.opacity(0.04))
        }
    }

    private func refreshStatus() async {
        guard let wt = root.worktree, wt.status == "ready" else { gitStatus = nil; return }
        gitStatus = await store.git.status(worktreePath: wt.worktreePath, baseBranch: wt.baseBranch)
    }

    private func retryWorktree() async {
        busy = true; errorText = ""
        do { try await store.provisionWorktree(for: root) }
        catch { errorText = error.localizedDescription }
        busy = false
    }

    private func submitPR(_ wt: ThreadWorktree) async {
        busy = true; errorText = ""
        do {
            _ = try await store.git.submitPR(worktree: wt, title: prTitle, commitMessage: commitMessage)
            openingPR = false; commitMessage = ""
            await refreshStatus()
        } catch { errorText = error.localizedDescription }
        busy = false
    }

    private func mergePR(_ wt: ThreadWorktree) async {
        guard let workspace = store.activeWorkspace else { return }
        busy = true; errorText = ""
        do {
            let (_, warning) = try await store.git.mergeSignedOffPR(worktree: wt, workspace: workspace)
            if let warning { errorText = warning }
            else { await refreshStatus() }
        } catch { errorText = error.localizedDescription }
        busy = false
    }
}
