import AppKit
import UniformTypeIdentifiers

@MainActor
final class FeedbackController: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    let window: NSPanel
    private let kind: NSSegmentedControl
    private let prompt = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextView()
    private let reply = NSTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let save = NSButton(), share = NSButton()
    private var picker: NSSharingServicePicker?

    override init() {
        let s = BiscuitLocalization.string
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 340), styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        kind = NSSegmentedControl(labels: [s("Idea"), s("Bug Report")], trackingMode: .selectOne, target: nil, action: nil)
        super.init()
        window.title = s("Send Feedback"); window.isReleasedWhenClosed = false; window.hidesOnDeactivate = false
        kind.target = self; kind.action = #selector(changeKind); kind.selectedSegment = 0; kind.identifier = .init("feedback.kind")
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 9; root.alignment = .leading; root.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        message.identifier = .init("feedback.message"); message.delegate = self; message.isRichText = false; message.allowsUndo = true; message.textContainerInset = NSSize(width: 6, height: 6); message.font = .systemFont(ofSize: 13); message.isVerticallyResizable = true; message.autoresizingMask = [.width]; message.textContainer?.widthTracksTextView = true; scroll.documentView = message
        reply.identifier = .init("feedback.reply"); reply.placeholderString = s("Reply email (optional)"); reply.delegate = self
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        for (button, label, id, action) in [(save, "Save Draft…", "feedback.save", #selector(saveDraft)), (share, "Share Draft…", "feedback.share", #selector(shareDraft(_:)))] {
            button.title = s(label); button.identifier = .init(id); button.bezelStyle = .rounded; button.target = self; button.action = action
        }
        let buttons = NSStackView(views: [save, share]); buttons.spacing = 8
        for v in [kind, prompt, scroll, reply, status, buttons] as [NSView] { root.addArrangedSubview(v) }
        guard let content = window.contentView else { return }; content.addSubview(root)
        NSLayoutConstraint.activate([root.topAnchor.constraint(equalTo: content.topAnchor, constant: 16), root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18), root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18), root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -12), scroll.widthAnchor.constraint(equalTo: root.widthAnchor), scroll.heightAnchor.constraint(equalToConstant: 136), reply.widthAnchor.constraint(equalTo: root.widthAnchor), status.widthAnchor.constraint(equalTo: root.widthAnchor)])
        changeKind(); BiscuitLocalization.applyInterfaceDirection(to: window)
    }

    func show() {
        status.stringValue = BiscuitLocalization.string("Save a text file or choose a sharing destination. Nothing is sent automatically.")
        BiscuitPresentation.center(window)
        if BiscuitPresentation.show(window) { window.makeFirstResponder(message) }
    }
    @objc private func changeKind() {
        prompt.stringValue = BiscuitLocalization.string(kind.selectedSegment == 0 ? "What would make Biscuit better?" : "What happened, and what did you expect?")
        updateButtons()
    }
    func textDidChange(_ notification: Notification) { updateButtons() }
    func controlTextDidChange(_ notification: Notification) { updateButtons() }
    private var draft: String? {
        let text = message.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = reply.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 32768, email.utf8.count <= 320, email.isEmpty || (email.contains("@") && email.rangeOfCharacter(from: .whitespacesAndNewlines) == nil) else { return nil }
        let type = kind.label(forSegment: kind.selectedSegment) ?? ""
        let replyLabel = BiscuitLocalization.string("Reply to")
        return "Biscuit · \(type)\n\n\(text)\n" + (email.isEmpty ? "" : "\n\(replyLabel): \(email)\n")
    }
    private func updateButtons() {
        let ready = draft != nil
        save.isEnabled = ready; share.isEnabled = ready
        if !message.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ready { status.stringValue = BiscuitLocalization.string("Check the reply address and keep the draft under 32 KB.") }
        else { status.stringValue = BiscuitLocalization.string("Save a text file or choose a sharing destination. Nothing is sent automatically.") }
    }
    @objc private func saveDraft() {
        guard let draft, window.attachedSheet == nil else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.plainText]; panel.nameFieldStringValue = "biscuit-feedback.txt"
#if BISCUIT_SMOKE
        ParityFixtureApplication.prepareFilePanel(panel)
#endif
        BiscuitPresentation.beginSheet(panel, for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do { try draft.write(to: url, atomically: true, encoding: .utf8); self.status.stringValue = BiscuitLocalization.string("Draft saved. No feedback was sent.") }
            catch { self.status.stringValue = error.localizedDescription }
        }
    }
    @objc private func shareDraft(_ sender: NSButton) {
        guard let draft else { return }
        let picker = NSSharingServicePicker(items: [draft]); self.picker = picker
        picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }
}
