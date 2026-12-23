import AppKit
import SwiftUI

struct MainWindowSplitLayout: Equatable, Sendable {
    static let railWidth: CGFloat = 192
    static let dividerWidth: CGFloat = 1

    static let sidebarMinWidth: CGFloat = 216
    static let sidebarDefaultWidth: CGFloat = 264
    static let sidebarMaxWidth: CGFloat = 460

    static let mainMinWidth: CGFloat = 380

    static let inspectorMinWidth: CGFloat = 300
    static let inspectorDefaultWidth: CGFloat = 410

    static let splitMinimum: CGFloat = railWidth + sidebarMinWidth + mainMinWidth + inspectorMinWidth + dividerWidth * 2

    let sidebarWidth: CGFloat
    let mainWidth: CGFloat
    let inspectorWidth: CGFloat

    static func resolve(
        totalWidth: CGFloat,
        showingInspector: Bool,
        preferredSidebarWidth: CGFloat,
        preferredInspectorWidth: CGFloat
    ) -> MainWindowSplitLayout {
        let dividers = showingInspector ? dividerWidth * 2 : dividerWidth
        let contentWidth = max(0, totalWidth - railWidth - dividers)

        if !showingInspector {
            let maxSidebar = max(sidebarMinWidth, min(sidebarMaxWidth, contentWidth - mainMinWidth))
            let sidebar = clamp(preferredSidebarWidth, min: sidebarMinWidth, max: maxSidebar)
            let main = max(mainMinWidth, contentWidth - sidebar)
            return MainWindowSplitLayout(sidebarWidth: sidebar, mainWidth: main, inspectorWidth: 0)
        }

        let maxSidebar = max(sidebarMinWidth, min(sidebarMaxWidth, contentWidth - mainMinWidth - inspectorMinWidth))
        let sidebar = clamp(preferredSidebarWidth, min: sidebarMinWidth, max: maxSidebar)

        let maxInspector = max(inspectorMinWidth, contentWidth - sidebar - mainMinWidth)
        let inspector = clamp(preferredInspectorWidth, min: inspectorMinWidth, max: maxInspector)

        let main = max(mainMinWidth, contentWidth - sidebar - inspector)
        return MainWindowSplitLayout(sidebarWidth: sidebar, mainWidth: main, inspectorWidth: inspector)
    }

    static func dragSidebar(
        startWidth: CGFloat,
        deltaX: CGFloat,
        totalWidth: CGFloat,
        showingInspector: Bool,
        lockedInspectorWidth: CGFloat
    ) -> CGFloat {
        let dividers = showingInspector ? dividerWidth * 2 : dividerWidth
        let contentWidth = max(0, totalWidth - railWidth - dividers)
        let reservedInspector = showingInspector ? max(inspectorMinWidth, lockedInspectorWidth) : 0
        let maxSidebar = max(sidebarMinWidth, min(sidebarMaxWidth, contentWidth - mainMinWidth - reservedInspector))
        return clamp(startWidth + deltaX, min: sidebarMinWidth, max: maxSidebar)
    }

    static func dragInspector(
        startWidth: CGFloat,
        deltaX: CGFloat,
        totalWidth: CGFloat,
        lockedSidebarWidth: CGFloat
    ) -> CGFloat {
        let contentWidth = max(0, totalWidth - railWidth - dividerWidth * 2)
        let reservedSidebar = max(sidebarMinWidth, lockedSidebarWidth)
        let maxInspector = max(inspectorMinWidth, contentWidth - reservedSidebar - mainMinWidth)
        return clamp(startWidth - deltaX, min: inspectorMinWidth, max: maxInspector)
    }

    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), Swift.max(lower, upper))
    }
}

struct PaneResizeHandle: View {
    let onDragStart: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDoubleClick: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var cursorPushed = false

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: MainWindowSplitLayout.dividerWidth)
            .overlay {
                ZStack {
                    Color.clear
                    if isHovering || isDragging {
                        Rectangle()
                            .fill(Color.accentColor.opacity(isDragging ? 0.85 : 0.55))
                            .frame(width: isDragging ? 3 : 2)
                    }
                }
                .frame(width: 9)
                .contentShape(Rectangle())
                .onHover { hovering in
                    isHovering = hovering
                    syncCursor()
                }
                .onTapGesture(count: 2) {
                    onDoubleClick()
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                syncCursor()
                                onDragStart()
                            }
                            onDragChanged(value.translation.width)
                        }
                        .onEnded { _ in
                            isDragging = false
                            syncCursor()
                            onDragEnded()
                        }
                )
            }
            .zIndex(10)
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
    }

    private func syncCursor() {
        let shouldPush = isHovering || isDragging
        if shouldPush && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !shouldPush && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
