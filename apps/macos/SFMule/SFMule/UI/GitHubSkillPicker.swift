import SwiftUI

struct GitHubSkillPicker: View {
    let installNow: Bool
    let onSubmit: ([GitHubSkill]) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var inspection: GitHubSkillInspection?
    @State private var selectedIDs: Set<String> = []
    @State private var error: String?
    @State private var busy = false
    @State private var confirmInstall = false

    private var selected: [GitHubSkill] { inspection?.skills.filter { selectedIDs.contains($0.id) } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("从 GitHub 仓库导入 Skill").font(.headline)
            HStack {
                TextField("https://github.com/owner/repo", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .disabled(busy)
                Button("检查仓库") { Task { await check() } }
                    .disabled(busy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if busy { ProgressView().controlSize(.small) }
            }
            Text("检查 SKILL.md 格式和可导入的文件，不执行仓库内容。通过检查不代表来源可信或脚本安全。")
                .font(.caption).foregroundStyle(.secondary)
            if let inspection {
                HStack {
                    Text("\(inspection.skills.count) 个可导入 · \(inspection.commit.prefix(12))").font(.caption.monospaced())
                    Spacer()
                    Link("查看此提交", destination: inspection.repository.appendingPathComponent("tree/\(inspection.commit)"))
                }
                if !inspection.skills.isEmpty {
                    List(inspection.skills) { skill in
                        Toggle(isOn: Binding(
                            get: { selectedIDs.contains(skill.id) },
                            set: { on in
                                if on { selectedIDs.insert(skill.id) } else { selectedIDs.remove(skill.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(skill.name).font(.callout.weight(.semibold))
                                Text(skill.description).font(.caption).lineLimit(3)
                                Text(skill.path).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                if skill.hasScripts || skill.declaresAllowedTools {
                                    Label("包含可执行文件或声明工具权限", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }.toggleStyle(.checkbox)
                    }.frame(height: 220).disabled(busy)
                } else {
                    Text("此提交没有通过格式检查的 Skill。").font(.callout)
                }
                if !inspection.rejected.isEmpty {
                    DisclosureGroup("\(inspection.rejected.count) 个未通过") {
                        ScrollView {
                            Text(inspection.rejected.joined(separator: "\n")).font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 100)
                    }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(installNow ? "安装所选" : "选中并返回") {
                    if installNow { confirmInstall = true } else { Task { await submit() } }
                }.buttonStyle(.borderedProminent).disabled(busy || selected.isEmpty)
            }
        }
        .padding(22).frame(width: 580)
        .onChange(of: address) { _, _ in inspection = nil; selectedIDs = []; error = nil }
        .confirmationDialog("安装选中的外部 Skill？", isPresented: $confirmInstall) {
            Button("确认安装") { Task { await submit() } }
        } message: {
            Text("仅当前 Agent 加载。请先核对来源和内容；Agent 之后可能依据其权限运行 Skill 中的脚本。")
        }
    }

    private func check() async {
        busy = true; error = nil; inspection = nil; selectedIDs = []
        defer { busy = false }
        do {
            let result = try await GitHubSkillRepository().inspect(address)
            inspection = result
            if result.skills.count == 1 { selectedIDs = Set(result.skills.map(\.id)) }
        } catch { self.error = error.localizedDescription }
    }

    private func submit() async {
        busy = true; error = nil
        defer { busy = false }
        do { try await onSubmit(selected); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
