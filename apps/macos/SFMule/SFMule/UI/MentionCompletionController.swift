import AppKit
import SwiftUI

@MainActor final class MentionCompletionController {
    weak var textView: NSTextView?
    var members: [Member] = []
    private(set) var candidates: [Member] = []
    private(set) var selectedIndex = 0
    private var query: MentionQuery?
    private var dismissedQuery: MentionQuery?
    private var panel: CompletionPanel?
    private var hosting: NSHostingView<MentionSuggestionsView>?
    private var eventMonitor: Any?

    func refresh() {
        guard let textView, !textView.hasMarkedText(),
              textView.window?.firstResponder === textView,
              let current = MentionQuery.atCaret(in: textView.string, selection: textView.selectedRange()) else {
            dismissedQuery = nil
            dismiss()
            return
        }
        guard current != dismissedQuery else { dismiss(); return }
        if current != query { selectedIndex = 0; dismissedQuery = nil }
        query = current
        candidates = current.candidates(in: members)
        guard !candidates.isEmpty else { dismiss(); return }
        selectedIndex = min(selectedIndex, candidates.count - 1)
        show()
    }

    func handle(_ command: Selector, flags: NSEvent.ModifierFlags) -> Bool {
        guard let textView, !textView.hasMarkedText(), panel?.isVisible == true,
              flags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch command {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
            accept(candidates[selectedIndex])
        case #selector(NSResponder.moveDown(_:)):
            selectedIndex = (selectedIndex + 1) % candidates.count
            show()
        case #selector(NSResponder.moveUp(_:)):
            selectedIndex = (selectedIndex + candidates.count - 1) % candidates.count
            show()
        case #selector(NSResponder.cancelOperation(_:)):
            dismissedQuery = query
            dismiss()
        default: return false
        }
        return true
    }

    func dismiss() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        query = nil
        candidates = []
    }

    private func accept(_ member: Member) {
        guard let textView, let query,
              MentionQuery.atCaret(in: textView.string, selection: textView.selectedRange()) == query else { dismiss(); return }
        let completion = query.completion(in: textView.string, username: member.username)
        dismiss()
        textView.insertText(completion.replacement, replacementRange: query.range)
        textView.setSelectedRange(NSRange(location: completion.caret, length: 0))
    }

    private func show() {
        guard let textView, let window = textView.window, let query, !candidates.isEmpty else { return }
        let content = MentionSuggestionsView(members: candidates, selectedID: candidates[selectedIndex].id,
            onSelect: { [weak self] in self?.accept($0) },
            onHover: { [weak self] index in
                guard let self, self.selectedIndex != index else { return }
                self.selectedIndex = index
                self.show()
            })
        if let hosting { hosting.rootView = content }
        else { hosting = NSHostingView(rootView: content) }
        if panel == nil {
            let created = CompletionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: true)
            created.isReleasedWhenClosed = false
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.level = .popUpMenu
            created.hidesOnDeactivate = true
            created.contentView = hosting
            panel = created
        }
        guard let panel else { return }
        panel.appearance = textView.effectiveAppearance
        let caret = textView.firstRect(forCharacterRange: NSRange(location: query.range.location, length: 0), actualRange: nil)
        let screen = window.screen?.visibleFrame ?? window.frame
        let height = CGFloat(min(candidates.count, 6)) * 44 + 66
        let x = min(max(caret.minX, screen.minX + 8), screen.maxX - 348)
        let y = caret.maxY + height + 6 <= screen.maxY ? caret.maxY + 6 : max(screen.minY + 8, caret.minY - height - 6)
        panel.setFrame(NSRect(x: x, y: y, width: 340, height: height), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        if eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let textView = self.textView, let eventWindow = event.window,
                      eventWindow !== self.panel, event.locationInWindow.x.isFinite,
                      event.locationInWindow.y.isFinite else { return event }
                if eventWindow !== textView.window { self.dismiss(); return event }
                let point = textView.convert(event.locationInWindow, from: nil)
                if !textView.visibleRect.contains(point) { self.dismiss() }
                return event
            }
        }
    }

    private final class CompletionPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
