import SwiftUI

struct ThreadPlanInspectorView: View {
    @Bindable var store: AppStore
    let root: ChatMessage
    let workingDirectory: String?

    private struct PlanFileCandidate: Identifiable, Hashable {
        let id: String
        let label: String
        let path: String
        let isThreadPlan: Bool
    }

    @State private var planFiles: [PlanFileCandidate] = []
    @State private var selectedPlanPath: String?
    @State private var planContent = ""
    @State private var editingPlan = false
    @State private var planDraft = ""
    @State private var addingSubThread = false
    @State private var newSubTitle = ""
    @State private var newSubDetail = ""

    private var ownerRoot: ChatMessage {
        store.parentThread(of: root.id)?.root ?? root
    }

    private var subThreads: [ThreadInboxItem] {
        store.subThreads(of: ownerRoot.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                subThreadsSection
                planDocumentSection
            }
            .padding(12)
        }
        .task(id: "\(ownerRoot.id)-\(workingDirectory ?? "")-\(store.inboxItem(for: ownerRoot.id)?.planFilePath ?? "")") {
            reloadPlanFiles()
        }
    }

    private var subThreadsSection: some View {
        let doneCount = subThreads.filter(\.isCompleted).count
        let total = subThreads.count
        let progress = total > 0 ? Double(doneCount) / Double(total) : 0

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: total > 0 && doneCount == total ? "checkmark.circle.fill" : "checklist")
                    .font(.callout)
                    .foregroundStyle(total > 0 && doneCount == total ? .green : .cyan)
                Text("Sub-threads")
                    .font(.callout.weight(.semibold))
                if total > 0 {
                    Text("\(doneCount)/\(total)")
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background((doneCount == total ? Color.green : Color.white).opacity(0.14), in: Capsule())
                        .foregroundStyle(doneCount == total ? .green : .secondary)
                }
                Spacer()
                Button {
                    addingSubThread.toggle()
                } label: {
                    Label(addingSubThread ? "Cancel" : "Add", systemImage: addingSubThread ? "xmark" : "plus")
                }
                .buttonStyle(.bordered).controlSize(.mini)
            }

            if total > 0 {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(doneCount == total ? .green : .accentColor)
            }

            if addingSubThread {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Sub-thread title (e.g. Build login API)", text: $newSubTitle)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    TextField("Task details / @mention (optional)", text: $newSubDetail, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    HStack {
                        Spacer()
                        Button("Create sub-thread") {
                            let title = newSubTitle
                            let detail = newSubDetail
                            newSubTitle = ""; newSubDetail = ""; addingSubThread = false
                            Task {
                                _ = await store.createSubThread(parentThreadID: ownerRoot.id, title: title, detail: detail)
                            }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(newSubTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }

            if subThreads.isEmpty {
                Text("No sub-threads yet. When an agent breaks down a task or you add one here, each sub-thread appears as a trackable item with green checkmark status.")
                    .font(InterfaceTypography.metadata)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 5) {
                    ForEach(subThreads) { item in
                        let isCurrent = item.id == root.id
                        HStack(spacing: 8) {
                            Button {
                                Task { await store.toggleThreadCompleted(item.id) }
                            } label: {
                                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .font(.callout)
                                    .foregroundStyle(item.isCompleted ? .green : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help(item.isCompleted ? "Completed — click to reopen" : "Mark completed")

                            Button {
                                Task { await store.openThread(item.root) }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(firstLine(item.root.body))
                                        .font(InterfaceTypography.secondary.weight(isCurrent ? .semibold : .regular))
                                        .foregroundStyle(item.isCompleted ? .secondary : .primary)
                                        .strikethrough(item.isCompleted, color: .secondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let pr = item.root.worktree?.prNumber {
                                        Text("PR #\(pr)")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.cyan)
                                    }
                                    Text("#\(item.id)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(
                            isCurrent ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(isCurrent ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.06))
                        )
                    }
                }
            }
        }
        .padding(11)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
    }

    private var planDocumentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.richtext")
                    .font(.callout)
                    .foregroundStyle(.purple)
                Text("Plan")
                    .font(.callout.weight(.semibold))
                Spacer()
                if let path = selectedPlanPath {
                    Button("Finder") { store.revealInFinder(path) }
                        .buttonStyle(.borderless)
                        .font(InterfaceTypography.metadata)
                }
                Button(editingPlan ? "Cancel" : (planContent.isEmpty ? "Write plan" : "Edit")) {
                    if editingPlan {
                        editingPlan = false
                    } else {
                        planDraft = planContent.isEmpty ? "# Plan · Thread #\(ownerRoot.id)\n\n- [ ] " : planContent
                        editingPlan = true
                    }
                }
                .buttonStyle(.bordered).controlSize(.mini)
            }

            if planFiles.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(planFiles) { file in
                            let selected = file.path == selectedPlanPath
                            Button {
                                selectedPlanPath = file.path
                                loadPlanContent(from: file.path)
                            } label: {
                                Text(file.label)
                                    .font(InterfaceTypography.metadata.monospaced())
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(selected ? Color.purple.opacity(0.28) : Color.white.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if editingPlan {
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $planDraft)
                        .font(InterfaceTypography.code)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 8))
                        .frame(minHeight: 220)
                    HStack {
                        Spacer()
                        Button("Save plan") {
                            let text = planDraft
                            editingPlan = false
                            Task {
                                if let url = await store.saveThreadPlan(threadID: ownerRoot.id, markdown: text) {
                                    selectedPlanPath = url.path
                                    reloadPlanFiles()
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
            } else if !planContent.isEmpty {
                MarkdownBodyView(text: planContent)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("No plan document yet. Agents can publish one with `thread_save_plan`, or you can write a plan here or place `plan.md` / `docs/roadmap.md` in the repo.")
                    .font(InterfaceTypography.metadata)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
    }

    private func reloadPlanFiles() {
        let fm = FileManager.default
        var found: [PlanFileCandidate] = []
        var seen = Set<String>()

        func appendIfExists(_ path: String, label: String, isThreadPlan: Bool) {
            guard !path.isEmpty, seen.insert(path).inserted, fm.fileExists(atPath: path) else { return }
            found.append(PlanFileCandidate(id: path, label: label, path: path, isThreadPlan: isThreadPlan))
        }

        if let explicit = store.inboxItem(for: ownerRoot.id)?.planFilePath {
            appendIfExists(explicit, label: "T-\(ownerRoot.id)-plan.md", isThreadPlan: true)
        }
        if let wsID = store.activeWorkspaceID {
            let defaultPlan = store.paths.threadPlanURL(wsID, threadID: ownerRoot.id).path
            appendIfExists(defaultPlan, label: "T-\(ownerRoot.id)-plan.md", isThreadPlan: true)
        }
        if let dir = workingDirectory, !dir.isEmpty {
            let base = URL(fileURLWithPath: dir, isDirectory: true)
            for rel in ["plan.md", "PLAN.md", "docs/plan.md", "docs/roadmap.md", "ROADMAP.md"] {
                appendIfExists(base.appendingPathComponent(rel).path, label: rel, isThreadPlan: false)
            }
        }

        planFiles = found
        if let sel = selectedPlanPath, found.contains(where: { $0.path == sel }) {
            loadPlanContent(from: sel)
        } else if let first = found.first {
            selectedPlanPath = first.path
            loadPlanContent(from: first.path)
        } else {
            selectedPlanPath = nil
            planContent = ""
        }
    }

    private func loadPlanContent(from path: String) {
        planContent = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    private func firstLine(_ body: String) -> String {
        body.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? body
    }
}
