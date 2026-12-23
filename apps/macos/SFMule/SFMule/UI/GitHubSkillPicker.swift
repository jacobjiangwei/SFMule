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
            Text("Import skills from a GitHub repository").font(.headline)
            HStack {
                TextField("https://github.com/owner/repo", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .disabled(busy)
                Button("Check repository") { Task { await check() } }
                    .disabled(busy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if busy { ProgressView().controlSize(.small) }
            }
            Text("Checks SKILL.md and importable files without running repository content. Passing this check does not mean scripts are safe or the source is trusted.")
                .font(.caption).foregroundStyle(.secondary)
            if let inspection {
                HStack {
                    Text("Can import: \(inspection.skills.count) · \(inspection.commit.prefix(12))").font(.caption.monospaced())
                    Spacer()
                    if inspection.skills.count > 1 {
                        let allPicked = selectedIDs.count == inspection.skills.count
                        Button(allPicked ? "Deselect all" : "Select all") {
                            selectedIDs = allPicked ? [] : Set(inspection.skills.map(\.id))
                        }
                        .buttonStyle(.bordered).controlSize(.mini).disabled(busy)
                    }
                    Link("View commit", destination: inspection.repository.appendingPathComponent("tree/\(inspection.commit)"))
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
                                    Label("Contains executables or declares tool permissions", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }.toggleStyle(.checkbox)
                    }.frame(height: 220).disabled(busy)
                } else {
                    Text("No skills passed the format check at this commit.").font(.callout)
                }
                if !inspection.rejected.isEmpty {
                    DisclosureGroup("Rejected: \(inspection.rejected.count)") {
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
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(installNow ? "Install selected" : "Use selection") {
                    if installNow { confirmInstall = true } else { Task { await submit() } }
                }.buttonStyle(.borderedProminent).disabled(busy || selected.isEmpty)
            }
        }
        .padding(22).frame(width: 580)
        .onChange(of: address) { _, _ in inspection = nil; selectedIDs = []; error = nil }
        .confirmationDialog("Install the selected external skills?", isPresented: $confirmInstall) {
            Button("Confirm install") { Task { await submit() } }
        } message: {
            Text("Only this agent loads the skills. Verify the source and contents first; the agent may later run scripts according to its permissions.")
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
