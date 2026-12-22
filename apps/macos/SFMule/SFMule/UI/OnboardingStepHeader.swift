import AppKit
import SwiftUI

struct OnboardingStepHeader: View {
    let currentStep: Int
    private let labels = [String(localized: "1. CLI check"), String(localized: "2. Model"), String(localized: "3. Workspace"), String(localized: "4. Agents")]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(labels.enumerated()), id: \.offset) { idx, title in
                let num = idx + 1
                let active = num == currentStep
                let done = num < currentStep
                HStack(spacing: 5) {
                    Image(systemName: done ? "checkmark.circle.fill" : "\(num).circle.fill")
                        .foregroundStyle(done ? .green : (active ? .accentColor : .secondary))
                    Text(title)
                        .font(.caption.weight(active ? .bold : .medium))
                        .foregroundStyle(active ? .white : (done ? .green : .secondary))
                }
                if num < labels.count {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary.opacity(0.6))
                }
            }
        }
    }
}
