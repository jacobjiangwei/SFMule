import SwiftUI

struct SettingsView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var myDisplayName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image("MuleMascot")
                        .resizable().scaledToFill().frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .accessibilityLabel("SFMule mascot")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SFMule").font(.headline)
                        Text("A steady little mule for working with coding agents.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CLI and sign-in").font(.headline)
                        Text("Configure the local CLI for each agent. Sign-in uses the provider’s OAuth flow; SFMule does not store credentials.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(checking ? "Checking…" : "Check again") {
                        checking = true
                        Task { await store.refreshCLIStatuses(); checking = false }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(checking)
                }

                ForEach(store.cliStatuses) { status in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: status.isInstalled ? (status.isAuthenticated ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "xmark.circle.fill")
                            .foregroundStyle(status.isInstalled ? (status.isAuthenticated ? .green : .orange) : .red)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(status.provider.displayName).font(.callout.weight(.semibold))
                                if let ver = status.version {
                                    Text(ver).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let bin = status.binaryPath {
                                Text(bin).font(InterfaceTypography.code).foregroundStyle(.secondary)
                            }
                            Text(status.authDetail).font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open CLI sign-in") {
                            Task { await store.launchCLILogin(status.provider) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!status.isInstalled)
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }

                Divider()

                WorkspaceManagementSection(store: store) { dismiss() }

                Divider()

                HStack {
                    Text("My display name").font(.headline)
                    TextField("Display name", text: $myDisplayName).textFieldStyle(.roundedBorder)
                    Button("Save") { Task { await store.updateMyDisplayName(myDisplayName) } }
                        .disabled(myDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Default permission policy").font(.headline)
                    Picker("Permission policy", selection: $store.permissionMode) {
                        ForEach(PermissionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    Text("Ask mode uses Copilot ACP to show a confirmation for each action. Allow all passes --allow-all to the CLI without prompting.")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Default model and setup").font(.headline)
                    Picker("Preferred model", selection: $store.defaultModel) {
                        ForEach(AgentModelCatalog.copilotOptions) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                    HStack {
                        Text("Run setup again to check the CLI, choose a model, and create a workspace. Existing workspaces are kept.")
                            .font(InterfaceTypography.secondary).foregroundStyle(.secondary)
                        Spacer()
                        Button("Run setup again") {
                            store.relaunchFullOnboarding()
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Local service and data folder").font(.headline)
                    Text("MCP bridge: http://127.0.0.1:\(store.serverPort)/mcp").font(InterfaceTypography.code)
                    Text("Shared read-only transcripts: threads/T-<id>.md in each workspace").font(InterfaceTypography.metadata).foregroundStyle(.secondary)
                    HStack {
                        Text("Data folder: \(store.paths.baseURL.path)").font(InterfaceTypography.code).lineLimit(1)
                        Spacer()
                        Button("Open in Finder") { store.revealInFinder(store.paths.baseURL.path) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 600, height: 470)
        .task {
            myDisplayName = store.members.first(where: { $0.id == ChatDatabase.localHumanID })?.displayName ?? ""
            await store.refreshCLIStatuses()
        }
    }
}
