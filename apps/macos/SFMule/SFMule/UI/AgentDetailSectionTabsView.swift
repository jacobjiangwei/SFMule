import SwiftUI

struct AgentDetailSectionTabsView: View {
    @Binding var selection: AgentWorkbenchSection
    let dirtySections: Set<AgentWorkbenchSection>

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(AgentWorkbenchSection.allCases) { section in
                    let isSelected = selection == section
                    let isDirty = dirtySections.contains(section)
                    Button {
                        selection = section
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: section.systemImage)
                                .font(.system(size: 12, weight: .semibold))
                            Text(section.title)
                                .font(InterfaceTypography.secondary.weight(isSelected ? .semibold : .medium))
                            if isDirty {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSelected ? Color.accentColor.opacity(0.65) : Color.white.opacity(0.07))
                        )
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.76))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
    }
}
