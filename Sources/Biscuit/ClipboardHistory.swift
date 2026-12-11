import AppKit
import ApplicationServices
import Carbon
import CryptoKit
import Foundation

struct ClipboardHistoryEntry: Codable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case text, image, file }
    let id: UUID
    let kind: Kind
    let label: String
    let date: Date
}

private struct ClipboardHistoryRecord: Codable {
    let id: UUID
    let kind: ClipboardHistoryEntry.Kind
    let data: Data
    let label: String
    let date: Date
    var entry: ClipboardHistoryEntry { ClipboardHistoryEntry(id: id, kind: kind, label: label, date: date) }
}

@MainActor final class ClipboardHistoryStore {
    static let maxPayloadBytes = 8 * 1024 * 1024
    static let maxTextBytes = 1024 * 1024
    private let directory: URL
    private struct PayloadKey: Hashable {
        let kind: String
        let digest: SHA256.Digest
        init(_ kind: ClipboardHistoryEntry.Kind, _ data: Data) {
            self.kind = kind.rawValue
            self.digest = SHA256.hash(data: data)
        }
    }
    private var payloadCounts: [PayloadKey: Int] = [:]
    private var entryKeys: [UUID: PayloadKey] = [:]
    private(set) var entries: [ClipboardHistoryEntry] = []

    init(directory: URL? = nil) throws {
        let root: URL
        if let directory { root = directory }
        else if let override = ProcessInfo.processInfo.environment["BISCUIT_DATA_DIR"], !override.isEmpty {
            root = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true).appendingPathComponent("clipboard-history", isDirectory: true)
        } else {
            root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("biscuit/clipboard-history", isDirectory: true)
        }
        self.directory = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) where url.pathExtension == "json" {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true,
                  let size = values.fileSize, size <= Self.maxPayloadBytes * 2,
                  let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(ClipboardHistoryRecord.self, from: data),
                  Self.valid(record), url.lastPathComponent == record.id.uuidString + ".json" else { continue }
            entries.append(record.entry)
            let key = PayloadKey(record.kind, record.data)
            entryKeys[record.id] = key
            payloadCounts[key, default: 0] += 1
        }
        entries.sort { $0.date > $1.date }
    }

    private static func valid(_ entry: ClipboardHistoryRecord) -> Bool {
        guard !entry.data.isEmpty, entry.data.count <= maxPayloadBytes, entry.label.utf8.count <= maxTextBytes else { return false }
        switch entry.kind {
        case .text: return entry.data.count <= maxTextBytes && String(data: entry.data, encoding: .utf8) != nil
        case .file: return entry.data.count <= maxTextBytes && (try? JSONDecoder().decode([URL].self, from: entry.data))?.allSatisfy(\.isFileURL) == true
        case .image: return true
        }
    }

    func add(kind: ClipboardHistoryEntry.Kind, data: Data, label: String, deferOrdering: Bool = false) throws {
        let record = ClipboardHistoryRecord(id: UUID(), kind: kind, data: data, label: label, date: Date())
        guard Self.valid(record) else { return }
        let key = PayloadKey(kind, data)
        guard payloadCounts[key] == nil else { return }
        let encoded = try JSONEncoder().encode(record)
        guard encoded.count <= Self.maxPayloadBytes * 2 else { return }
        let url = directory.appendingPathComponent(record.id.uuidString + ".json")
        try encoded.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        entryKeys[record.id] = key
        payloadCounts[key, default: 0] += 1
        if deferOrdering { entries.append(record.entry) } else { entries.insert(record.entry, at: 0) }
    }

    func finishBatch() { entries.sort { $0.date > $1.date } }

    func payload(for entry: ClipboardHistoryEntry) -> Data? {
        let url = directory.appendingPathComponent(entry.id.uuidString + ".json")
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= Self.maxPayloadBytes * 2,
              let encoded = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(ClipboardHistoryRecord.self, from: encoded),
              record.id == entry.id, record.kind == entry.kind, Self.valid(record) else { return nil }
        return record.data
    }

    func delete(_ id: UUID) throws {
        guard entries.contains(where: { $0.id == id }) else { return }
        try FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString + ".json"))
        if let key = entryKeys.removeValue(forKey: id), let count = payloadCounts[key] {
            if count == 1 { payloadCounts.removeValue(forKey: key) }
            else { payloadCounts[key] = count - 1 }
        }
        entries.removeAll { $0.id == id }
    }

    func clear() throws {
        for entry in entries { try delete(entry.id) }
    }

    func search(_ query: String, kind: ClipboardHistoryEntry.Kind?) -> [ClipboardHistoryEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { (kind == nil || $0.kind == kind) && (query.isEmpty || $0.label.localizedCaseInsensitiveContains(query)) }
    }
}

@MainActor private final class ClipboardPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor private final class ClipboardCard: NSView {
    var title = "" { didSet { needsDisplay = true } }
    var subtitle = "" { didSet { needsDisplay = true } }
    var kind: ClipboardHistoryEntry.Kind = .text { didSet { needsDisplay = true } }
    var preview: NSImage? { didSet { needsDisplay = true } }
    var selectedCard = false { didSet { needsDisplay = true } }
    private(set) var hovered = false
    var onClick: ((NSEvent.ModifierFlags) -> Void)?
    private var clickModifiers: NSEvent.ModifierFlags?
    private static let body: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor
    ]
    private static let caption: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor
    ]
    private static let pasteHint = ("↩ " + BiscuitLocalization.string("Paste")) as NSString
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick([]); return true
    }
    func resetHover() { hovered = false; clickModifiers = nil }
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { clickModifiers = event.modifierFlags }
    override func mouseUp(with event: NSEvent) {
        defer { clickModifiers = nil }
        guard let clickModifiers, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?(clickModifiers)
    }
    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
        NSColor.controlBackgroundColor.setFill(); path.fill()
        NSColor.quaternaryLabelColor.setFill(); path.fill()
        (selectedCard ? NSColor.controlAccentColor : (hovered ? .secondaryLabelColor : .separatorColor)).setStroke()
        path.lineWidth = selectedCard ? 2 : 1; path.stroke()
        if let preview, preview.size.width > 0, preview.size.height > 0 {
            let area = kind == .file
                ? NSRect(x: 8, y: 8, width: 26, height: 26)
                : NSRect(x: 8, y: 7, width: bounds.width - 16, height: 68)
            let scale = min(area.width / preview.size.width, area.height / preview.size.height)
            let size = NSSize(width: preview.size.width * scale, height: preview.size.height * scale)
            let destination = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                     width: size.width, height: size.height)
            preview.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let showHint = selectedCard || hovered
        let textRect = kind == .file
            ? NSRect(x: 8, y: 38, width: bounds.width - 16, height: 36)
            : NSRect(x: 8, y: 8, width: bounds.width - 16, height: showHint ? 48 : 67)
        if kind != .image {
            (title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Self.body)
        }
        if showHint {
            let hint = Self.pasteHint
            let width = ceil(hint.size(withAttributes: Self.caption).width) + 10
            let badge = NSRect(x: bounds.midX - width / 2, y: 59, width: width, height: 15)
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
            hint.draw(at: NSPoint(x: badge.minX + 5, y: badge.minY + 1), withAttributes: Self.caption)
        }
        (subtitle as NSString).draw(with: NSRect(x: 8, y: 80, width: bounds.width - 16, height: 14),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Self.caption)
    }
}

@MainActor private final class ClipboardCardItem: NSCollectionViewItem {
    override func loadView() { view = ClipboardCard(frame: NSRect(x: 0, y: 0, width: 112, height: 100)) }
    override var isSelected: Bool {
        didSet { (view as? ClipboardCard)?.selectedCard = isSelected }
    }
}

@MainActor final class ClipboardHistoryController: NSObject, NSSearchFieldDelegate, NSWindowDelegate, NSCollectionViewDataSource {

    private static let cardIdentifier = NSUserInterfaceItemIdentifier("ClipboardCard")
    static let enabledKey = "clipboardHistory.enabled"
    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    private var store: ClipboardHistoryStore?
    private let dataDirectory: URL?
    private let secureInput: () -> Bool
    private let sourceBundleID: () -> String?
    private var timer: Timer?
    private var changeCount: Int?
    private var pasteGeneration = 0
    private var targetApp: NSRunningApplication?
    private var targetElement: AXUIElement?
    private var window: NSWindow?
    private let searchField = NSSearchField()
    private let filter = NSSegmentedControl(labels: ["All", "Text", "Images", "Files"].map { BiscuitLocalization.string($0) }, trackingMode: .selectOne, target: nil, action: nil)
    private let cards = NSCollectionView()
    private var selectedIndex = 0
    private let status = NSTextField(wrappingLabelWithString: "")
    private var displayed: [ClipboardHistoryEntry] = []
#if BISCUIT_SMOKE
    var fixtureTrust: (() -> Bool)?
    var fixtureRequestPermission: (() -> Void)?
    var fixturePaste: (() -> Bool)?
    var fixtureWindow: NSWindow? { window }
    var fixtureStatus: String { status.stringValue }
    var fixtureSelection: ClipboardHistoryEntry? { selected }
    var fixtureSearch: NSSearchField { searchField }
    func fixtureCard(_ index: Int) -> NSView? { cards.item(at: IndexPath(item: index, section: 0))?.view }
    func fixtureHovered(_ index: Int) -> Bool { (fixtureCard(index) as? ClipboardCard)?.hovered == true }
    var fixtureVisibleCardCount: Int { cards.visibleItems().count }
    var fixtureEntryCount: Int { displayed.count }
    private(set) var fixtureImageLoads = 0
    var fixtureFilter: Int { filter.selectedSegment }
    func fixtureClear() throws { try store?.clear(); refresh() }
    func fixtureDelete(_ id: UUID) throws { try store?.delete(id); refresh() }
#endif

    // Frontmost-app attribution is best effort: macOS does not identify the pasteboard writer.
    // Privacy markers and secure input are checked separately and conservatively.
    static let blockedSources: Set<String> = ["com.agilebits.onepassword7", "com.1password.1password", "com.1password.1password7", "com.bitwarden.desktop", "com.lastpass.lastpass", "com.dashlane.dashlanephonefinal", "com.keepassxc.keepassxc", "com.apple.keychainaccess"]
    private static let privateTypes: Set<String> = ["org.nspasteboard.concealedtype", "org.nspasteboard.transienttype", "org.nspasteboard.autogeneratedtype", "com.agilebits.onepassword", "com.agilebits.onepassword4", "de.petermaurer.transientpasteboardtype", "com.typeit4me.clipping", "password", "com.lastpass.lastpass.pasteboard"]

    init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general, dataDirectory: URL? = nil,
         secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
         sourceBundleID: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.dataDirectory = dataDirectory
        self.secureInput = secureInput
        self.sourceBundleID = sourceBundleID
        self.changeCount = nil
        super.init()
    }

    func start() {
        guard defaults.bool(forKey: Self.enabledKey), timer == nil else { return }
        changeCount = pasteboard.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
        timer?.invalidate()
        timer = nil
        changeCount = nil
        if enabled { start() }
        refresh()
    }

    func recordCopiedText(_ text: String) {
        guard defaults.bool(forKey: Self.enabledKey), !secureInput(),
              !text.isEmpty, text.utf8.count <= ClipboardHistoryStore.maxTextBytes else { return }
        recordBiscuitCopy(.text, data: Data(text.utf8), label: text)
    }

    func recordCopiedPNG(_ png: Data) {
        guard defaults.bool(forKey: Self.enabledKey), !secureInput(),
              !png.isEmpty, png.count < ClipboardHistoryStore.maxPayloadBytes else { return }
        var typedData = Data(capacity: png.count + 1)
        typedData.append(1)
        typedData.append(png)
        recordBiscuitCopy(.image, data: typedData, label: "Image")
    }

    func importRecent(_ library: LibraryStore) {
        guard defaults.bool(forKey: Self.enabledKey), !secureInput() else { return }
        let key = "clipboardHistory.importedLibraryIDs"
        var imported = Set(defaults.stringArray(forKey: key) ?? [])
        var changed = false
        defer {
            if changed {
                defaults.set(Array(imported), forKey: key)
                store?.finishBatch()
                if window?.isVisible == true { refresh() }
            }
        }
        for item in library.items.reversed() where !imported.contains(item.id.uuidString) {
            guard defaults.bool(forKey: Self.enabledKey), !secureInput() else { return }
            do {
                switch item.kind {
                case .text:
                    guard let text = item.text, !text.isEmpty, text.utf8.count <= ClipboardHistoryStore.maxTextBytes else { continue }
                    try save(.text, data: Data(text.utf8), label: text, deferOrdering: true)
                case .image:
                    guard let url = library.imageURL(for: item),
                          let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                          values.isRegularFile == true, let size = values.fileSize,
                          size > 8, size < ClipboardHistoryStore.maxPayloadBytes,
                          let png = try? Data(contentsOf: url, options: .mappedIfSafe),
                          png.count == size,
                          png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { continue }
                    var data = Data(capacity: png.count + 1); data.append(1); data.append(png)
                    try save(.image, data: data, label: "Image", deferOrdering: true)
                }
                imported.insert(item.id.uuidString)
                changed = true
            } catch {
                status.stringValue = BiscuitLocalization.string("Clipboard history could not be saved.")
                return
            }
        }
    }

    private func recordBiscuitCopy(_ kind: ClipboardHistoryEntry.Kind, data: Data, label: String) {
        changeCount = pasteboard.changeCount
        do { try save(kind, data: data, label: label) }
        catch { status.stringValue = BiscuitLocalization.string("Clipboard history could not be saved.") }
    }

    private func save(_ kind: ClipboardHistoryEntry.Kind, data: Data, label: String, deferOrdering: Bool = false) throws {
        if store == nil { store = try ClipboardHistoryStore(directory: dataDirectory) }
        try store?.add(kind: kind, data: data, label: label, deferOrdering: deferOrdering)
        if !deferOrdering, window?.isVisible == true { refresh() }
    }

    func poll() {
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        let current = pasteboard.changeCount
        guard current != changeCount else { return }
        guard changeCount != nil else { changeCount = current; return }
        changeCount = current
        guard !secureInput(),
              let source = sourceBundleID(), !Self.blockedSources.contains(source.lowercased()),
              source != Bundle.main.bundleIdentifier,
              let items = pasteboard.pasteboardItems, !items.isEmpty else { return }
        // A private marker on any item contaminates the entire pasteboard change.
        guard !items.contains(where: { item in item.types.contains(where: { type in
            let name = type.rawValue.lowercased()
            return Self.privateTypes.contains(name) || name.contains("password") || name.contains("concealed") || name.contains("transient") || name.contains("autogenerated")
        }) }) else { return }
        do {
            let candidate: (ClipboardHistoryEntry.Kind, Data, String)?
            let fileURLs = items.compactMap { item -> URL? in
                guard let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL else { return nil }
                return url
            }
            if !fileURLs.isEmpty {
                guard fileURLs.count == items.count else { return }
                candidate = (.file, try JSONEncoder().encode(fileURLs), fileURLs.map(\.path).joined(separator: "\n"))
            } else if items.count == 1, let image = items[0].data(forType: .png) {
                guard image.count < ClipboardHistoryStore.maxPayloadBytes else { return }
                var data = Data([1]); data.append(image)
                candidate = (.image, data, "Image")
            } else if items.count == 1, let image = items[0].data(forType: .tiff) {
                guard image.count < ClipboardHistoryStore.maxPayloadBytes else { return }
                var data = Data([0]); data.append(image)
                candidate = (.image, data, "Image")
            } else if items.count == 1, let text = items[0].string(forType: .string), let data = text.data(using: .utf8) {
                candidate = (.text, data, text)
            } else { candidate = nil }
            guard let candidate, pasteboard.changeCount == current, !secureInput(),
                  sourceBundleID() == source else { return }
            if store == nil { store = try ClipboardHistoryStore(directory: dataDirectory) }
            guard pasteboard.changeCount == current, !secureInput(), sourceBundleID() == source else { return }
            try save(candidate.0, data: candidate.1, label: candidate.2)
        } catch { status.stringValue = BiscuitLocalization.string("Clipboard history could not be saved.") + " " + error.localizedDescription }
    }

    func show() {
        pasteGeneration += 1
        if store == nil { store = try? ClipboardHistoryStore(directory: dataDirectory) }
        targetApp = nil
        targetElement = nil
#if BISCUIT_SMOKE
        if fixtureTrust == nil { captureTarget() }
#else
        captureTarget()
#endif
#if BISCUIT_SMOKE
        if let fixtureTrust {
            if !fixtureTrust() { fixtureRequestPermission?() }
        } else if !AXIsProcessTrusted() {
            let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(prompt)
        }
#else
        if !AXIsProcessTrusted() {
            let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(prompt)
        }
#endif
        if window == nil { makeWindow() }
        refresh()
        guard BiscuitPresentation.show(window) else { return }
#if BISCUIT_SMOKE
        if fixtureTrust == nil { NSApp.activate(ignoringOtherApps: true) }
#else
        NSApp.activate(ignoringOtherApps: true)
#endif
        window?.makeFirstResponder(searchField)
    }

    private func captureTarget() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated else { return }
        targetApp = app
        if AXIsProcessTrusted() {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() { targetElement = (value as! AXUIElement) }
        }
    }

    private func makeWindow() {
        let window = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 250), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = BiscuitLocalization.string("Clipboard History")
        window.isReleasedWhenClosed = false
#if BISCUIT_SMOKE
        let placementScreen = BiscuitPresentation.qaScreen()
#else
        let placementScreen = NSScreen.main
#endif
        if let frame = placementScreen?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: frame.midX - 360, y: frame.maxY))
        }
        window.delegate = self
        window.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        let root = NSStackView(); root.orientation = .vertical; root.alignment = .width; root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(root)
        if let content = window.contentView { NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo: content.leadingAnchor), root.trailingAnchor.constraint(equalTo: content.trailingAnchor), root.topAnchor.constraint(equalTo: content.topAnchor), root.bottomAnchor.constraint(equalTo: content.bottomAnchor)]) }
        searchField.placeholderString = BiscuitLocalization.string("Search clipboard history"); searchField.delegate = self
        filter.selectedSegment = 0; filter.target = self; filter.action = #selector(filterChanged)
        let top = NSStackView(views: [searchField, filter]); top.orientation = .horizontal; top.spacing = 8
        root.addArrangedSubview(top)
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: 112, height: 100)
        layout.minimumLineSpacing = 8; layout.minimumInteritemSpacing = 0
        cards.collectionViewLayout = layout
        cards.dataSource = self
        cards.isSelectable = true
        cards.register(ClipboardCardItem.self, forItemWithIdentifier: Self.cardIdentifier)
        let scroll = NSScrollView(); scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.documentView = cards
        root.addArrangedSubview(scroll); scroll.heightAnchor.constraint(equalToConstant: 125).isActive = true
        let delete = NSButton(title: BiscuitLocalization.string("Delete"), target: self, action: #selector(deleteSelected))
        let clear = NSButton(title: BiscuitLocalization.string("Clear History"), target: self, action: #selector(clearHistory))
        let bottom = NSStackView(views: [status, delete, clear]); bottom.orientation = .horizontal; bottom.spacing = 8
        root.addArrangedSubview(bottom)
        self.window = window
    }

    private func refresh() {
        let selectedID = selected?.id
        let kind: ClipboardHistoryEntry.Kind? = switch filter.selectedSegment { case 1: .text; case 2: .image; case 3: .file; default: nil }
        displayed = store?.search(searchField.stringValue, kind: kind) ?? []
        selectedIndex = selectedID.flatMap { id in displayed.firstIndex(where: { $0.id == id }) } ?? 0
        cards.reloadData()
        updateSelection()
        status.stringValue = BiscuitLocalization.string(store == nil ? "Clipboard history is unavailable." : (defaults.bool(forKey: Self.enabledKey) ? "← → Select · Return Paste · ⌘Return Copy · Tab Filter" : "Clipboard monitoring is off. Enable it in Settings."))
    }
    private func updateSelection() {
        guard displayed.indices.contains(selectedIndex) else { cards.selectionIndexPaths = []; return }
        let path = IndexPath(item: selectedIndex, section: 0)
        cards.selectionIndexPaths = [path]
        cards.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
    }
    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 123, 124:
            guard !displayed.isEmpty else { return true }
            selectedIndex = max(0, min(displayed.count - 1, selectedIndex + (event.keyCode == 124 ? 1 : -1)))
            updateSelection(); return true
        case 48:
            filter.selectedSegment = (filter.selectedSegment + (event.modifierFlags.contains(.shift) ? 3 : 1)) % 4
            refresh(); return true
        case 36, 76:
            if event.modifierFlags.contains(.command) { copySelected() } else { pasteSelected() }
            return true
        case 53: window?.close(); return true
        default: return false
        }
    }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { displayed.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.cardIdentifier, for: indexPath)
        guard let card = item.view as? ClipboardCard else { return item }
        let entry = displayed[indexPath.item]
        card.kind = entry.kind
        if entry.kind == .file {
            card.title = entry.label.components(separatedBy: "\n").map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        } else { card.title = entry.label }
        let time = DateFormatter.localizedString(from: entry.date, dateStyle: .none, timeStyle: .short)
        card.subtitle = "\(BiscuitLocalization.string(entry.kind.rawValue.capitalized)) · \(time)"
        card.resetHover()
        card.setAccessibilityRole(.button)
        card.setAccessibilityLabel(entry.label)
        if entry.kind == .image, let data = store?.payload(for: entry), data.count > 1 {
#if BISCUIT_SMOKE
            fixtureImageLoads += 1
#endif
            card.preview = NSImage(data: Data(data.dropFirst()))
        } else {
            card.preview = entry.kind == .file ? NSImage(systemSymbolName: "doc", accessibilityDescription: entry.kind.rawValue) : nil
        }
        card.selectedCard = indexPath.item == selectedIndex
        card.onClick = { [weak self] flags in
            guard let self, let index = self.displayed.firstIndex(where: { $0.id == entry.id }) else { return }
            self.selectedIndex = index
            self.updateSelection()
            if flags.contains(.command) { self.copySelected() } else { self.pasteSelected() }
        }
        return item
    }
    func controlTextDidChange(_ obj: Notification) { refresh() }
    @objc private func filterChanged() { refresh() }
    private var selected: ClipboardHistoryEntry? { displayed.indices.contains(selectedIndex) ? displayed[selectedIndex] : nil }

    private func write(_ entry: ClipboardHistoryEntry) -> Bool {
        guard let data = store?.payload(for: entry) else { return false }
        var objects: [NSPasteboardWriting] = []
        switch entry.kind {
        case .text:
            guard let text = String(data: data, encoding: .utf8) else { return false }
            objects = [text as NSString]
        case .file:
            guard let urls = try? JSONDecoder().decode([URL].self, from: data), !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            objects = urls.map { $0 as NSURL }
        case .image:
            guard data.count > 1 else { return false }
            let item = NSPasteboardItem()
            guard item.setData(data.dropFirst(), forType: data.first == 1 ? .png : .tiff) else { return false }
            objects = [item]
        }
        pasteboard.clearContents()
        let success = pasteboard.writeObjects(objects)
        changeCount = pasteboard.changeCount
        return success
    }
    @objc private func copySelected() {
        guard let entry = selected else { return }
        guard write(entry) else { status.stringValue = BiscuitLocalization.string("Could not copy this item."); return }
        status.stringValue = BiscuitLocalization.string("Copied.")
        window?.orderOut(nil)
        targetApp?.activate(options: [])
    }
    func windowWillClose(_ notification: Notification) { pasteGeneration += 1 }

    private func safeTarget(_ element: AXUIElement) -> Bool {
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String, !role.lowercased().contains("secure") else { return false }
        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        if result == .success, let subrole = subrole as? String, subrole.lowercased().contains("secure") { return false }
        return true
    }
    @objc private func pasteSelected() {
        pasteGeneration += 1
        let generation = pasteGeneration
        guard let entry = selected else { return }
#if BISCUIT_SMOKE
        if let fixtureTrust {
            guard fixtureTrust() else {
                fixtureRequestPermission?()
                status.stringValue = "Accessibility permission is required. Copy and paste manually."
                return
            }
            guard !secureInput(), let fixturePaste else {
                status.stringValue = "The previous target is unavailable. Copy and paste manually."
                return
            }
            guard write(entry) else { status.stringValue = "Could not copy this item."; return }
            if fixturePaste() { window?.orderOut(nil) }
            else { status.stringValue = "The previous target changed. The item was copied; paste it manually." }
            return
        }
#endif
        guard AXIsProcessTrusted() else {
            let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(prompt)
            status.stringValue = BiscuitLocalization.string("Allow Biscuit in System Settings → Privacy & Security → Accessibility to paste into another app. Then reopen Clipboard History from the target app.")
            return
        }
        guard let app = targetApp, let bundleID = app.bundleIdentifier, !Self.blockedSources.contains(bundleID.lowercased()),
              let element = targetElement, !app.isTerminated, !secureInput(), safeTarget(element) else {
            status.stringValue = BiscuitLocalization.string("The previous target is unavailable. Copy the item and paste it manually.")
            return
        }
        guard write(entry) else { status.stringValue = BiscuitLocalization.string("Could not copy this item."); return }
        let replayChangeCount = pasteboard.changeCount
        window?.orderOut(nil)
        app.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak app] in
            guard let self, self.pasteGeneration == generation else { return }
            @MainActor func failed() {
                guard BiscuitPresentation.show(self.window) else { return }
                NSApp.activate(ignoringOtherApps: true)
                self.status.stringValue = BiscuitLocalization.string("The previous target changed or is unavailable. The item was copied; paste it manually.")
            }
            guard let app, !app.isTerminated, !self.secureInput(), self.pasteboard.changeCount == replayChangeCount,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { failed(); return }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID(), CFEqual(value, element), self.safeTarget(element),
                  let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else { failed(); return }
            down.flags = .maskCommand; up.flags = .maskCommand
            down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        }
    }
    @objc private func deleteSelected() {
        guard let entry = selected else { return }
        do { try store?.delete(entry.id); refresh() } catch { status.stringValue = BiscuitLocalization.string("Could not delete this item.") + " " + error.localizedDescription }
    }
    @objc private func clearHistory() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = BiscuitLocalization.string("Clear clipboard history?")
        alert.informativeText = BiscuitLocalization.string("This permanently deletes the saved clipboard items.")
        alert.addButton(withTitle: BiscuitLocalization.string("Clear")); alert.addButton(withTitle: BiscuitLocalization.string("Cancel"))
        BiscuitPresentation.beginSheet(alert, for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { try self.store?.clear(); self.refresh() }
            catch { self.status.stringValue = BiscuitLocalization.string("Could not clear history.") + " " + error.localizedDescription }
        }
    }
}
