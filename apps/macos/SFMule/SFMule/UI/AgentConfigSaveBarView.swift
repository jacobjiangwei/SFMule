import SwiftUI

struct AgentConfigSaveBarView: View {
    let hasUnsavedChanges: Bool
    let justSaved: Bool
    let onReset: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if hasUnsavedChanges {
                Label("You have unsaved configuration changes", systemImage: "circle.fill")
                    .font(InterfaceTypography.secondary.weight(.medium))
                    .foregroundStyle(.orange)
            } else if justSaved {
                Label("Configuration saved", systemImage: "checkmark.circle.fill")
                    .font(InterfaceTypography.secondary.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Text("Changes apply on the agent’s next turn.")
                    .font(InterfaceTypography.secondary)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if hasUnsavedChanges {
                Button("Reset", action: onReset)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Button("Save changes", action: onSave)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!hasUnsavedChanges)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.12, green: 0.13, blue: 0.16))
        .overlay(alignment: .top) {
            Divider().overlay(Color.white.opacity(0.08))
        }
    }
}
