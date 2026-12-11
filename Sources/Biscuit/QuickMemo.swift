import AppKit
import ImageIO
import UniformTypeIdentifiers

final class EdgeImageTextView: NSTextView {
    var acceptImages: ((NSPasteboard) -> Bool)?
    var submit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 && !event.modifierFlags.contains(.shift), let submit {
            submit()
            return
        }
        super.keyDown(with: event)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if acceptImages?(pboard) == true { return true }
        return super.readSelection(from: pboard, type: type)
    }

    override func paste(_ sender: Any?) {
        if acceptImages?(NSPasteboard.general) == true { return }
        super.paste(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        if board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ||
            board.data(forType: .png) != nil || board.data(forType: .tiff) != nil { return .copy }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if acceptImages?(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }
}

final class EdgeImageDropScrollView: NSScrollView {
    var acceptImages: ((NSPasteboard) -> Bool)?
    private var lastLayoutSize = NSSize.zero

    override func layout() {
        super.layout()
        guard contentSize != lastLayoutSize else { return }
        lastLayoutSize = contentSize
        DispatchQueue.main.async { [weak self] in self?.showNewest() }
    }

    func showNewest() {
        guard let document = documentView else { return }
        layoutSubtreeIfNeeded()
        document.layoutSubtreeIfNeeded()
        let clip = contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - clip.bounds.height)))
        reflectScrolledClipView(clip)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        if board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ||
            board.data(forType: .png) != nil || board.data(forType: .tiff) != nil { return .copy }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if acceptImages?(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }
}

enum EdgeImageIngress {
    static func read(_ board: NSPasteboard, consume: (Data, String) throws -> Void) throws -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for url in urls {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, (1...(25 * 1024 * 1024)).contains(size) else { throw QuickMemoStore.Failure.unsuitableImage }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: 25 * 1024 * 1024 + 1) else { throw QuickMemoStore.Failure.unsuitableImage }
                try consume(data, url.lastPathComponent)
            }
            return true
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = board.data(forType: type) { try consume(data, "Pasted image"); return true }
        }
        return false
    }
}


@MainActor
final class QuickMemoStore {
    struct Memo: Codable, Identifiable {
        let id: UUID
        var text: String
        var attachments: [Attachment]

        var title: String {
            text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(90)) }
                ?? attachments.first?.name ?? BiscuitLocalization.string("Untitled Memo")
        }
    }

    struct Attachment: Codable, Identifiable {
        let id: UUID
        let name: String
    }

    enum Failure: LocalizedError {
        case invalidStore, unsuitableImage
        var errorDescription: String? {
            BiscuitLocalization.string(self == .invalidStore
                ? "Quick Memo could not read its saved data. The existing file was left untouched."
                : "Choose an image no larger than 25 MB and 40 megapixels.")
        }
    }

    private let directory: URL
    private let manifest: URL
    private(set) var memos: [Memo] = []

    init(directory: URL) throws {
        self.directory = directory
        manifest = directory.appendingPathComponent("memos.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard FileManager.default.fileExists(atPath: manifest.path) else { return }
        guard let decoded = try? JSONDecoder().decode([Memo].self, from: Data(contentsOf: manifest)),
              Set(decoded.map(\.id)).count == decoded.count else { throw Failure.invalidStore }
        memos = decoded
    }

    func search(_ query: String) -> [Memo] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return memos }
        return memos.filter {
            $0.text.localizedStandardContains(query) || $0.attachments.contains { $0.name.localizedStandardContains(query) }
        }
    }

    func add() throws -> UUID {
        let id = UUID()
        var updated = memos
        updated.insert(Memo(id: id, text: "", attachments: []), at: 0)
        try save(updated)
        return id
    }

    func update(_ id: UUID, text: String) throws {
        guard let index = memos.firstIndex(where: { $0.id == id }), memos[index].text != text else { return }
        var updated = memos
        updated[index].text = text
        try save(updated)
    }

    func attach(_ file: URL, to id: UUID) throws {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let limit = 25 * 1024 * 1024
        guard values.isRegularFile == true, let count = values.fileSize, (1...limit).contains(count) else {
            throw Failure.unsuitableImage
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1) else { throw Failure.unsuitableImage }
        try attach(data, name: file.lastPathComponent, to: id)
    }

    func attach(_ data: Data, name: String, to id: UUID) throws {
        guard let index = memos.firstIndex(where: { $0.id == id }) else { return }
        try Self.validateImage(data)
        let attachment = Attachment(id: UUID(), name: name)
        let destination = url(for: attachment)
        try data.write(to: destination, options: .atomic)
        var updated = memos
        updated[index].attachments.append(attachment)
        do { try save(updated) }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
    }

    static func validateImage(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 25 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= 40_000_000 / height,
              CGImageSourceCreateThumbnailAtIndex(source, 0, Self.thumbnailOptions(64)) != nil else {
            throw Failure.unsuitableImage
        }
    }

    func removeAttachment(_ attachment: Attachment, from id: UUID) throws {
        guard let index = memos.firstIndex(where: { $0.id == id && $0.attachments.contains { $0.id == attachment.id } }) else { return }
        var updated = memos
        updated[index].attachments.removeAll { $0.id == attachment.id }
        try save(updated)
        try FileManager.default.removeItem(at: url(for: attachment))
    }

    func remove(_ id: UUID) throws {
        guard let memo = memos.first(where: { $0.id == id }) else { return }
        try save(memos.filter { $0.id != id })
        for attachment in memo.attachments { try? FileManager.default.removeItem(at: url(for: attachment)) }
    }

    func preview(_ attachment: Attachment, pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url(for: attachment) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, Self.thumbnailOptions(pixels)) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    private func url(for attachment: Attachment) -> URL {
        directory.appendingPathComponent(attachment.id.uuidString)
    }

    private static func thumbnailOptions(_ pixels: Int) -> CFDictionary {
        [kCGImageSourceCreateThumbnailFromImageAlways: true,
         kCGImageSourceCreateThumbnailWithTransform: true,
         kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary
    }

    private func save(_ updated: [Memo]) throws {
        try JSONEncoder().encode(updated).write(to: manifest, options: .atomic)
        memos = updated
    }
}

private final class MemoCardButton: NSButton {
    var memoID: UUID?
}

private final class MemoDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class MemoSurfaceStackView: NSStackView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
final class QuickMemoController: NSObject, NSTextViewDelegate {
    private let directory: URL
    private var store: QuickMemoStore?
    private var storeOpened = false
    private weak var panel: NSPanel?
    private var search = ""
    private let cards = TopStackView()
    private var cardsScroll: NSScrollView?
    private let editor = EdgeImageTextView()
    private let images = NSPopUpButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var attachButton: NSButton?
    private var previewButton: NSButton?
    private var removeImageButton: NSButton?
    private var removeMemoButton: NSButton?
    private var attachmentControls: NSStackView?
    private var rows: [QuickMemoStore.Memo] = []
    private var cardTexts: [UUID: NSTextField] = [:]
    private var cardTodoButtons: [UUID: NSButton] = [:]
    private var selected: UUID?
    private var draftURL: URL { directory.appendingPathComponent("draft.txt") }
    private var selectionURL: URL { directory.appendingPathComponent("editing.txt") }
    private var pendingSave: Task<Void, Never>?
    private var imageWindow: NSWindow?
    private var imageIngressSucceeded = false

    init(directory: URL? = nil) {
        self.directory = directory ?? TodoStore.defaultFileURL().deletingLastPathComponent().appendingPathComponent("quick-memo")
    }

    var todoStore: TodoStore?

    func embedded(in panel: NSPanel) -> NSView {
        self.panel = panel
        if !storeOpened {
            storeOpened = true
            do { store = try QuickMemoStore(directory: directory) }
            catch { status.stringValue = error.localizedDescription }
        }
        let view = buildContent()
        let editing = (try? String(contentsOf: selectionURL, encoding: .utf8)).flatMap(UUID.init(uuidString:))
        reload(select: editing)
        return view
    }

    func setSearch(_ value: String) {
        guard flush() else { return }
        search = value
        reload(select: selected)
    }


    @discardableResult func flush() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        guard let store else { return !storeOpened }
        do {
            if let selected {
                try store.update(selected, text: editor.string)
                refreshEditedCard(selected)
            } else {
                try Data(editor.string.utf8).write(to: draftURL, options: .atomic)
            }
            status.stringValue = ""
            return true
        } catch {
            status.stringValue = BiscuitLocalization.string("Could not save the memo. Leave it open and try again.")
            return false
        }
    }

    func textDidChange(_ notification: Notification) {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            _ = self?.flush()
        }
    }


    private func refreshTitles() {
        rows = store?.search(search) ?? []
        refreshList()
    }

    private func refreshEditedCard(_ id: UUID) {
        let updated = store?.search(search) ?? []
        guard updated.map(\.id) == rows.map(\.id) else {
            rows = updated
            refreshList()
            return
        }
        rows = updated
        guard let memo = updated.first(where: { $0.id == id }) else { return }
        cardTexts[id]?.stringValue = memo.text
        cardTexts[id]?.isHidden = memo.text.isEmpty
        cardTodoButtons[id]?.isEnabled = !memo.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        cards.needsLayout = true
    }

    private func refreshList() {
        cardTexts.removeAll()
        cardTodoButtons.removeAll()
        for view in cards.arrangedSubviews {
            cards.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if rows.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: BiscuitLocalization.string("Jot down anything on your mind. Paste or drop photos to add them."))
            empty.textColor = .secondaryLabelColor
            cards.addArrangedSubview(empty)
        }
        for memo in rows.reversed() {
            let body = MemoSurfaceStackView()
            body.identifier = NSUserInterfaceItemIdentifier("memo.card")
            body.orientation = .vertical
            body.alignment = .leading
            body.spacing = 5
            body.edgeInsets = NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
            let text = NSTextField(wrappingLabelWithString: memo.text)
            text.maximumNumberOfLines = 8
            text.isHidden = memo.text.isEmpty
            body.addArrangedSubview(text)
            text.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -20).isActive = true
            cardTexts[memo.id] = text
            if let first = memo.attachments.first, let image = store?.preview(first, pixels: 400) {
                let thumbnail = NSImageView(image: image)
                thumbnail.imageScaling = .scaleProportionallyUpOrDown
                thumbnail.widthAnchor.constraint(equalToConstant: 132).isActive = true
                thumbnail.heightAnchor.constraint(equalToConstant: 88).isActive = true
                body.addArrangedSubview(thumbnail)
            }
            let edit = MemoCardButton(title: "", target: self, action: #selector(editCard(_:)))
            edit.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: BiscuitLocalization.string("Edit"))
            edit.setAccessibilityLabel(BiscuitLocalization.string("Edit"))
            edit.toolTip = BiscuitLocalization.string("Edit")
            edit.identifier = NSUserInterfaceItemIdentifier("memo.card.edit")
            edit.isBordered = false
            edit.memoID = memo.id
            let todo = MemoCardButton(title: "", target: self, action: #selector(todoCard(_:)))
            todo.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: BiscuitLocalization.string("Make a Todo"))
            todo.setAccessibilityLabel(BiscuitLocalization.string("Make a Todo"))
            todo.toolTip = BiscuitLocalization.string("Make a Todo")
            todo.identifier = NSUserInterfaceItemIdentifier("memo.card.todo")
            todo.isBordered = false
            todo.memoID = memo.id
            todo.isEnabled = !memo.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            cardTodoButtons[memo.id] = todo
            body.addArrangedSubview(NSStackView(views: [edit, todo]))
            cards.addArrangedSubview(body)
        }
        DispatchQueue.main.async { [weak self] in
            (self?.cardsScroll as? EdgeImageDropScrollView)?.showNewest()
        }
    }

    @objc private func editCard(_ sender: MemoCardButton) {
        guard flush(), let id = sender.memoID, let memo = store?.memos.first(where: { $0.id == id }) else { return }
        do { try saveSelection(id) }
        catch { status.stringValue = error.localizedDescription; return }
        load(memo)
        panel?.makeFirstResponder(editor)
    }

    @objc private func todoCard(_ sender: MemoCardButton) {
        guard flush(), let id = sender.memoID, let memo = store?.memos.first(where: { $0.id == id }), let todoStore else { return }
        do { try todoStore.add(text: memo.text); status.stringValue = BiscuitLocalization.string("Added to todos.") }
        catch { status.stringValue = error.localizedDescription }
    }

    @objc private func sendMemo() {
        guard let store, flush() else { return }
        do {
            if selected == nil {
                guard !editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let id = try store.add()
                try store.update(id, text: editor.string)
                try Data().write(to: draftURL, options: .atomic)
            }
            try saveSelection(nil)
            load(nil)
            refreshTitles()
            panel?.makeFirstResponder(editor)
        } catch { status.stringValue = error.localizedDescription }
    }

    func focusComposer() { panel?.makeFirstResponder(editor) }

    private func reload(select id: UUID?) {
        rows = store?.search(search) ?? []
        load(id.flatMap { wanted in store?.memos.first(where: { $0.id == wanted }) })
        refreshList()
    }

    private func load(_ memo: QuickMemoStore.Memo?) {
        selected = memo?.id
        editor.undoManager?.removeAllActions()
        editor.string = memo?.text ?? ((try? String(contentsOf: draftURL, encoding: .utf8)) ?? "")
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.isEditable = true
        images.removeAllItems()
        for attachment in memo?.attachments ?? [] {
            let item = NSMenuItem(title: attachment.name, action: nil, keyEquivalent: "")
            images.menu?.addItem(item)
        }
        if images.numberOfItems > 0 { images.selectItem(at: 0) }
        refreshButtons()
    }

    private func refreshButtons() {
        let hasImages = images.numberOfItems > 0
        images.isEnabled = hasImages
        previewButton?.isEnabled = hasImages
        removeImageButton?.isEnabled = hasImages
        removeMemoButton?.isEnabled = selected != nil
        images.isHidden = !hasImages
        previewButton?.isHidden = !hasImages
        removeImageButton?.isHidden = !hasImages
        removeMemoButton?.isHidden = selected == nil
        attachmentControls?.isHidden = selected == nil
        attachButton?.isEnabled = store != nil
    }


    private func saveSelection(_ id: UUID?) throws {
        try Data((id?.uuidString ?? "").utf8).write(to: selectionURL, options: .atomic)
    }

    private func ensureSelected() throws -> UUID {
        if let selected { return selected }
        guard let store else { throw QuickMemoStore.Failure.invalidStore }
        let id = try store.add()
        try store.update(id, text: editor.string)
        try saveSelection(id)
        selected = id
        try Data().write(to: draftURL, options: .atomic)
        return id
    }

    @objc private func attach() {
        guard flush(), let panel, panel.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        BiscuitPresentation.beginSheet(picker, for: panel) { [weak self] response in
            guard response == .OK, let self, let url = picker.url else { return }
            do {
                let board = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
                defer { board.releaseGlobally() }
                board.writeObjects([url as NSURL])
                _ = try EdgeImageIngress.read(board) { data, name in
                    try QuickMemoStore.validateImage(data)
                    let id = try self.ensureSelected()
                    try self.store?.attach(data, name: name, to: id)
                }
                self.reload(select: self.selected)
            } catch { self.status.stringValue = error.localizedDescription }
        }
    }

    private var currentAttachment: QuickMemoStore.Attachment? {
        guard let memo = store?.memos.first(where: { $0.id == selected }),
              memo.attachments.indices.contains(images.indexOfSelectedItem) else { return nil }
        return memo.attachments[images.indexOfSelectedItem]
    }

    @objc private func preview() {
        guard let attachment = currentAttachment, let image = store?.preview(attachment, pixels: 1800) else {
            status.stringValue = BiscuitLocalization.string("This attachment could not be opened.")
            return
        }
        imageWindow?.close()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 460),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.title = attachment.name
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        window.contentView = view
        imageWindow = window
        BiscuitPresentation.center(window)
        _ = BiscuitPresentation.show(window)
    }

    @objc private func removeImage() {
        guard flush(), let selected, let attachment = currentAttachment else { return }
        confirm("Remove this attachment?") { [weak self] in
            guard let self else { return }
            do { try self.store?.removeAttachment(attachment, from: selected); self.reload(select: selected) }
            catch { self.reload(select: selected); self.status.stringValue = error.localizedDescription }
        }
    }

    @objc private func removeMemo() {
        guard flush(), let selected else { return }
        confirm("Delete this memo and its attachments?") { [weak self] in
            guard let self else { return }
            do { try self.store?.remove(selected); try self.saveSelection(nil); self.reload(select: nil) }
            catch { self.status.stringValue = error.localizedDescription }
        }
    }

    private func confirm(_ title: String, perform: @escaping () -> Void) {
        guard let panel, panel.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = BiscuitLocalization.string(title)
        alert.addButton(withTitle: BiscuitLocalization.string("Cancel"))
        alert.addButton(withTitle: BiscuitLocalization.string("Delete"))
        BiscuitLocalization.applyInterfaceDirection(to: alert)
        BiscuitPresentation.beginSheet(alert, for: panel) { response in
            if response == .alertSecondButtonReturn { perform() }
        }
    }

    private func buildContent() -> NSView {
        let delete = NSButton(title: "", target: self, action: #selector(removeMemo))
        delete.image = NSImage(systemSymbolName: "trash", accessibilityDescription: BiscuitLocalization.string("Delete Memo"))
        delete.setAccessibilityLabel(BiscuitLocalization.string("Delete Memo"))
        delete.toolTip = BiscuitLocalization.string("Delete Memo")
        delete.isBordered = false
        removeMemoButton = delete
        cards.orientation = .vertical
        cards.alignment = .width
        cards.spacing = 8
        cards.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 8, right: 6)
        cards.translatesAutoresizingMaskIntoConstraints = false
        cards.setContentHuggingPriority(.required, for: .vertical)
        cards.setContentCompressionResistancePriority(.required, for: .vertical)
        let listScroll = EdgeImageDropScrollView()
        listScroll.identifier = NSUserInterfaceItemIdentifier("memo.cards")
        listScroll.registerForDraggedTypes([.fileURL, .png, .tiff])
        let document = MemoDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        listScroll.documentView = document
        document.addSubview(cards)
        let top = cards.topAnchor.constraint(equalTo: document.topAnchor)
        top.priority = .defaultLow
        let minimumHeight = document.heightAnchor.constraint(equalTo: listScroll.contentView.heightAnchor)
        minimumHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: listScroll.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: listScroll.contentView.heightAnchor),
            cards.topAnchor.constraint(greaterThanOrEqualTo: document.topAnchor),
            cards.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            cards.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            cards.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            top, minimumHeight
        ])
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false
        listScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        listScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        cardsScroll = listScroll
        let editorScroll = NSScrollView()
        editorScroll.documentView = editor
        editorScroll.hasVerticalScroller = true
        editorScroll.borderType = .noBorder
        editorScroll.drawsBackground = false
        editorScroll.heightAnchor.constraint(equalToConstant: 44).isActive = true
        editor.isRichText = false
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: 14)
        editor.textContainerInset = NSSize(width: 5, height: 7)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = .width
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = self
        editor.identifier = NSUserInterfaceItemIdentifier("memo.composer")
        editor.submit = { [weak self] in self?.sendMemo() }
        editor.registerForDraggedTypes([.fileURL, .png, .tiff])
        editor.acceptImages = { [weak self] board in
            guard let self, let store = self.store, self.flush() else { return false }
            self.imageIngressSucceeded = false
            do {
                let accepted = try EdgeImageIngress.read(board) { data, name in
                    try QuickMemoStore.validateImage(data)
                    let id = try self.ensureSelected()
                    try store.attach(data, name: name, to: id)
                }
                self.imageIngressSucceeded = accepted
                if accepted { self.reload(select: self.selected) }
                return accepted
            } catch { self.status.stringValue = error.localizedDescription; return true }
        }
        listScroll.acceptImages = { [weak self] board in
            guard let self, self.editor.acceptImages?(board) == true else { return false }
            if self.imageIngressSucceeded { self.sendMemo() }
            return true
        }
        editor.setAccessibilityLabel(BiscuitLocalization.string("Memo text"))
        let add = NSButton(title: "", target: self, action: #selector(attach))
        add.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: BiscuitLocalization.string("Attach Image…"))
        add.toolTip = BiscuitLocalization.string("Attach Image…")
        add.setAccessibilityLabel(BiscuitLocalization.string("Attach Image…"))
        add.isBordered = false
        let send = NSButton(title: "", target: self, action: #selector(sendMemo))
        send.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: BiscuitLocalization.string("Send Memo"))
        send.toolTip = BiscuitLocalization.string("Send Memo")
        send.setAccessibilityLabel(BiscuitLocalization.string("Send Memo"))
        send.identifier = NSUserInterfaceItemIdentifier("memo.send")
        send.isBordered = false
        let composer = MemoSurfaceStackView(views: [add, editorScroll, send])
        composer.alignment = .centerY
        composer.spacing = 8
        composer.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
        let view = NSButton(title: "", target: self, action: #selector(preview))
        view.image = NSImage(systemSymbolName: "eye", accessibilityDescription: BiscuitLocalization.string("Preview"))
        view.setAccessibilityLabel(BiscuitLocalization.string("Preview"))
        view.toolTip = BiscuitLocalization.string("Preview")
        view.isBordered = false
        let remove = NSButton(title: "", target: self, action: #selector(removeImage))
        remove.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: BiscuitLocalization.string("Remove"))
        remove.setAccessibilityLabel(BiscuitLocalization.string("Remove"))
        remove.toolTip = BiscuitLocalization.string("Remove")
        remove.identifier = NSUserInterfaceItemIdentifier("memo.attachment.remove")
        remove.isBordered = false
        attachButton = add; previewButton = view; removeImageButton = remove
        images.setAccessibilityLabel(BiscuitLocalization.string("Image attachments"))
        images.identifier = NSUserInterfaceItemIdentifier("memo.attachments")
        images.setContentHuggingPriority(.defaultLow, for: .horizontal)
        images.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let attachments = NSStackView(views: [images, view, remove, delete])
        attachmentControls = attachments
        status.textColor = .secondaryLabelColor
        let root = NSStackView(views: [listScroll, attachments, status, composer])
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        return root
    }
}
