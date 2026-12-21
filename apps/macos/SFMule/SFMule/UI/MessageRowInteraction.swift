import AppKit

@MainActor final class MessageRowInteraction {
    private var handledEvent: NSEvent?

    func openThread(event: NSEvent? = NSApp.currentEvent, _ action: @escaping @MainActor () -> Void) {
        // Descendant controls must finish handling this mouse event before the row opens.
        DispatchQueue.main.async { [weak self] in
            guard let self, event == nil || self.handledEvent !== event else { return }
            action()
        }
    }

    func handleControl(event: NSEvent? = NSApp.currentEvent, _ action: () -> Void = {}) {
        handledEvent = event
        action()
    }
}
