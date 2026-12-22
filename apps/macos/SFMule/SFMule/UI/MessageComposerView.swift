import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MessageComposerView: View {
    let placeholder: String
    let members: [Member]
    let quote: ChatMessage?
    let onClearQuote: () -> Void
    let onPickFile: (URL) -> MessageAttachment?
    let onSend: (String, [MessageAttachment]) async -> Bool
    var conversationID: Int64? = nil

    @State private var draft = ""
    @State private var attachments: [MessageAttachment] = []
    @State private var sending = false
    @State private var activeConversationID: Int64?
    @State private var savedDrafts: [Int64: ComposerDraft] = [:]

    private struct ComposerDraft {
        var text: String
        var attachments: [MessageAttachment]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote {
                HStack {
                    Text("Quoting #\(quote.id): \(quote.body.prefix(80))")
                        .font(InterfaceTypography.secondary).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button { onClearQuote() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }

            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachments) { att in
                            HStack(spacing: 4) {
                                Image(systemName: "paperclip").font(.caption2)
                                Text(att.name).font(InterfaceTypography.secondary).lineLimit(1)
                                Button { attachments.removeAll { $0.id == att.id } } label: {
                                    Image(systemName: "xmark").font(.caption2)
                                }.buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.white.opacity(0.1), in: Capsule())
                        }
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Button { pickAttachment() } label: {
                    Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Attach an image or file")

                IMEAwareComposerTextView(
                    text: $draft,
                    placeholder: placeholder,
                    members: members,
                    onSubmit: { submit() },
                    onPasteAttachment: { url in appendAttachment(url) }
                )
                .frame(minHeight: 24, maxHeight: 120)
                .help("Enter to send · Shift+Enter for a new line")

                Button { submit() } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.callout)
                        .padding(7)
                        .background(canSend ? Color.accentColor : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
            .padding(10)
            .background(Color(red: 0.14, green: 0.16, blue: 0.19), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.14)))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers.prefix(max(0, 6 - attachments.count)) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in appendAttachment(url) } }
                }
            }
            return !providers.isEmpty
        }
        .onAppear { activeConversationID = conversationID }
        .onChange(of: conversationID) { oldID, newID in
            if let oldID { savedDrafts[oldID] = ComposerDraft(text: draft, attachments: attachments) }
            let saved = newID.flatMap { savedDrafts[$0] }
            draft = saved?.text ?? ""
            attachments = saved?.attachments ?? []
            activeConversationID = newID
        }
    }

    private var canSend: Bool {
        !sending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private func submit() {
        guard canSend else { return }
        let text = draft
        let atts = attachments
        let sentConversationID = activeConversationID
        sending = true
        Task {
            let delivered = await onSend(text, atts)
            if delivered {
                if activeConversationID == sentConversationID {
                    if draft == text { draft = "" }
                    attachments.removeAll { att in atts.contains(where: { $0.id == att.id }) }
                } else if let sentConversationID, var saved = savedDrafts[sentConversationID] {
                    if saved.text == text { saved.text = "" }
                    saved.attachments.removeAll { att in atts.contains(where: { $0.id == att.id }) }
                    savedDrafts[sentConversationID] = saved
                }
            }
            sending = false
        }
    }

    private func pickAttachment() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .pdf, .plainText, .json]
        if panel.runModal() == .OK {
            for url in panel.urls { appendAttachment(url) }
        }
    }

    private func appendAttachment(_ url: URL) {
        guard attachments.count < 6 else { return }
        if let att = onPickFile(url) { attachments.append(att) }
    }
}

struct IMEAwareComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let members: [Member]
    let onSubmit: () -> Void
    let onPasteAttachment: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = ComposerNSTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: InterfaceTypography.messageSize)
        tv.textColor = .labelColor
        tv.insertionPointColor = .controlAccentColor
        tv.textContainerInset = NSSize(width: 0, height: 3)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.placeholderString = placeholder
        tv.onPasteAttachment = { context.coordinator.parent.onPasteAttachment($0) }
        context.coordinator.mentions.textView = tv
        context.coordinator.mentions.members = members

        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? ComposerNSTextView else { return }
        tv.placeholderString = placeholder
        tv.onPasteAttachment = { context.coordinator.parent.onPasteAttachment($0) }
        context.coordinator.mentions.members = members
        // Never overwrite while IME marked text is active.
        if !tv.hasMarkedText(), tv.string != text {
            context.coordinator.mentions.dismiss()
            tv.string = text
            tv.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            tv.needsDisplay = true
        }
        context.coordinator.mentions.refresh()
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.mentions.dismiss()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: IMEAwareComposerTextView
        let mentions = MentionCompletionController()
        init(parent: IMEAwareComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if !tv.hasMarkedText() {
                parent.text = tv.string
            }
            tv.needsDisplay = true
            mentions.refresh()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            mentions.refresh()
        }

        func textDidEndEditing(_ notification: Notification) {
            mentions.dismiss()
        }

        func textDidBeginEditing(_ notification: Notification) {
            mentions.refresh()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if mentions.handle(commandSelector, flags: flags) { return true }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                textView.window?.selectNextKeyView(textView)
                return true
            }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                textView.window?.selectPreviousKeyView(textView)
                return true
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            parent.text = textView.string
            parent.onSubmit()
            return true
        }
    }
}

private final class ComposerNSTextView: NSTextView {
    var placeholderString: String = "" { didSet { needsDisplay = true } }
    var onPasteAttachment: ((URL) -> Void)?

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            urls.prefix(6).forEach { onPasteAttachment?($0) }
            return
        }
        let png = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap {
            NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
        }
        if let png {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("sfmule-paste-\(UUID().uuidString).png")
            do {
                try png.write(to: file)
                onPasteAttachment?(file)
                try FileManager.default.removeItem(at: file)
            } catch { NSSound.beep() }
            return
        }
        super.paste(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !hasMarkedText() && !placeholderString.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? .systemFont(ofSize: InterfaceTypography.messageSize),
                .foregroundColor: NSColor.placeholderTextColor,
            ]
            NSString(string: placeholderString).draw(at: NSPoint(x: 5, y: textContainerInset.height), withAttributes: attrs)
        }
    }
}
