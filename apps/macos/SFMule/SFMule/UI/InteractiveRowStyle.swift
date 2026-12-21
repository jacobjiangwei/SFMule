import SwiftUI

struct InteractiveRowStyle: ButtonStyle {
    var selected = false
    var baseOpacity: Double = 0
    var selectedColor: Color = .white
    var selectedOpacity: Double = 0.14
    var cornerRadius: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, style: self)
    }

    private struct Row: View {
        let configuration: Configuration
        let style: InteractiveRowStyle
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: style.cornerRadius)
                        .fill(style.selected ? style.selectedColor.opacity(style.selectedOpacity) : Color.white.opacity(style.baseOpacity))
                        .overlay {
                            RoundedRectangle(cornerRadius: style.cornerRadius)
                                .fill(Color.white.opacity(isEnabled && configuration.isPressed ? 0.14 : isEnabled && hovered ? 0.08 : 0))
                        }
                }
                .onHover { hovered = $0 }
                .accessibilityAddTraits(style.selected ? .isSelected : [])
        }
    }
}
