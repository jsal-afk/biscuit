#if BISCUIT_SMOKE
import AppKit
import Foundation

@MainActor enum ClipboardParityChecks {
    private struct Failure: Error, LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(description: message) }
    }
    private static func key(_ code: UInt16, _ chars: String, _ window: NSWindow, flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: chars, charactersIgnoringModifiers: chars,
                                          isARepeat: false, keyCode: code) else { return }
        window.sendEvent(event)
    }
    private static func click(_ card: NSView, in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws {
        let point = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        guard let hit = window.contentView?.hitTest(point), hit === card else { throw Failure(description: "Clipboard card is not the mouse hit target") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            else { throw Failure(description: "Could not create mouse event") }
            if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
        }
    }
    private static func card(_ controller: ClipboardHistoryController, _ window: NSWindow) throws -> NSView {
        window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        guard let view = controller.fixtureCard(0) else { throw Failure(description: "Visible clipboard card unavailable") }
        return view
    }
    private static func editor(_ controller: ClipboardHistoryController, _ window: NSWindow) throws -> NSTextView {
        guard let fieldEditor = controller.fixtureSearch.currentEditor() as? NSTextView,
              window.firstResponder === fieldEditor else { throw Failure(description: "Clipboard search did not receive field-editor focus") }
        return fieldEditor
    }
    private static func type(_ text: String, into editor: NSTextView) {
        for character in text { editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }
    private static func clear(_ editor: NSTextView) {
        editor.selectAll(nil); editor.deleteBackward(nil)
    }
    static func run(image: URL, reports: URL) async throws {
        let name = "org.biscuit.clipboard-parity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let board = NSPasteboard(name: NSPasteboard.Name(name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        defer { defaults.removePersistentDomain(forName: name); board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        var secure = false, trusted = false, requests = 0, pasteCount = 0, stale = false
        let controller = ClipboardHistoryController(defaults: defaults, pasteboard: board, dataDirectory: root.appendingPathComponent("history"), secureInput: { secure }, sourceBundleID: { "org.example.fixture" })
        controller.fixtureTrust = { trusted }
        controller.fixtureRequestPermission = { requests += 1 }
        let library = try LibraryStore(dataDirectory: root.appendingPathComponent("library"))
        try library.addText("Saved public result")
        guard let source = NSImage(contentsOf: image), let tiff = source.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure(description: "Public image is unreadable") }
        let sourcePNG = root.appendingPathComponent("capture.png")
        try png.write(to: sourcePNG)
        try library.addImage(sourcePNG)
        controller.importRecent(library)
        try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("history").path), "Opted-out import accessed history")
        board.clearContents(); board.setString("baseline not imported", forType: .string)
        controller.setEnabled(true); controller.poll()
        controller.recordCopiedText("Saved public result"); controller.recordCopiedPNG(png)
        controller.importRecent(library); controller.importRecent(library)
        var stored = try ClipboardHistoryStore(directory: root.appendingPathComponent("history"))
        try check(stored.entries.count == 2 && stored.search("baseline", kind: nil).isEmpty, "Import duplicated direct copies or read baseline")
        let restarted = ClipboardHistoryController(defaults: defaults, pasteboard: board, dataDirectory: root.appendingPathComponent("history"), secureInput: { secure }, sourceBundleID: { "org.example.fixture" })
        restarted.importRecent(library)
        try check(try ClipboardHistoryStore(directory: root.appendingPathComponent("history")).entries.count == 2, "Restart duplicated direct captures")
        try controller.fixtureDelete(stored.entries[0].id)
        restarted.importRecent(library)
        stored = try ClipboardHistoryStore(directory: root.appendingPathComponent("history"))
        try check(stored.entries.count == 1, "Deleted item was resurrected after restart")
        try controller.fixtureClear()
        let afterClear = ClipboardHistoryController(defaults: defaults, pasteboard: board, dataDirectory: root.appendingPathComponent("history"), secureInput: { secure }, sourceBundleID: { "org.example.fixture" })
        afterClear.importRecent(library)
        stored = try ClipboardHistoryStore(directory: root.appendingPathComponent("history"))
        try check(stored.entries.isEmpty, "Cleared items were resurrected after restart")
        board.clearContents(); board.setString("Public clipboard text", forType: .string); controller.poll()
        // Reuse the same public PNG bytes for the pasteboard capture.
        let picture = NSPasteboardItem(); picture.setData(png, forType: .png)
        board.clearContents(); board.writeObjects([picture]); controller.poll()
        let file = root.appendingPathComponent("public-fixture.txt")
        try Data("public file".utf8).write(to: file)
        board.clearContents(); board.writeObjects([file as NSURL]); controller.poll()
        stored = try ClipboardHistoryStore(directory: root.appendingPathComponent("history"))
        try check(stored.entries.count == 3, "Typed clipboard captures were not retained")
        let fixture = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        fixture.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 10, y: 30, width: 260, height: 24)); fixture.contentView?.addSubview(field)
        guard BiscuitPresentation.show(fixture) else { throw Failure(description: "QA display unavailable") }
        defer { fixture.close(); controller.fixtureWindow?.close(); controller.setEnabled(false) }
        controller.fixturePaste = {
            guard !stale else { return false }
            pasteCount += 1
            field.stringValue = board.string(forType: .string) ?? ""
            return true
        }
        controller.show()
        guard let window = controller.fixtureWindow, window.isVisible else { throw Failure(description: "Clipboard panel not visible") }
        try check(requests == 1, "Accessibility request was not immediate")
        try await ParityVisual.record(window, "clipboard-all", in: reports)
        let query = "Public clipboard text"
        let searchEditor = try editor(controller, window)
        type(query, into: searchEditor)
        try check(controller.fixtureSearch.stringValue == query && controller.fixtureEntryCount == 1,
                  "Typing query '\(controller.fixtureSearch.stringValue)' produced \(controller.fixtureEntryCount) results; expected one for '\(query)'")
        try await ParityVisual.record(window, "clipboard-search", in: reports)
        clear(searchEditor)
        try check(controller.fixtureSearch.stringValue.isEmpty && controller.fixtureEntryCount == 3,
                  "Clearing query '\(controller.fixtureSearch.stringValue)' produced \(controller.fixtureEntryCount) results; expected three")
        key(48, "\t", window)
        try check(controller.fixtureFilter == 1 && controller.fixtureSelection?.kind == .text, "Tab did not select text filter")
        try await ParityVisual.record(window, "clipboard-text", in: reports)
        key(36, "\r", window)
        try check(requests == 2 && pasteCount == 0 && window.isVisible, "Denied Accessibility did not refuse paste")
        trusted = true; stale = true
        key(36, "\r", window)
        try check(pasteCount == 0 && controller.fixtureStatus.contains("copied"), "Stale target did not report copy fallback")
        stale = false; secure = true
        key(36, "\r", window)
        try check(pasteCount == 0, "Secure input accepted a paste")
        secure = false
        key(36, "\r", window)
        try check(pasteCount == 1 && field.stringValue == "Public clipboard text" && !window.isVisible, "Granted paste did not reach fixture")
        controller.show()
        key(36, "\r", window, flags: .command)
        try check(pasteCount == 1 && board.string(forType: .string) == "Public clipboard text" && !window.isVisible, "Command-Return did not copy only")
        controller.show()
        let textCard = try card(controller, window)
        guard let hover = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            trackingNumber: 0, userData: nil) else { throw Failure(description: "Could not create hover event") }
        textCard.mouseEntered(with: hover)
        try check(controller.fixtureHovered(0), "Card hover was not reflected")
        try await ParityVisual.record(window, "clipboard-hover", in: reports)
        try click(textCard, in: window)
        try check(pasteCount == 2 && field.stringValue == "Public clipboard text" && !window.isVisible,
                  "First single click did not paste text")
        controller.show()
        try click(try card(controller, window), in: window, flags: .command)
        try check(pasteCount == 2 && board.string(forType: .string) == "Public clipboard text" && !window.isVisible,
                  "Command-click did not copy text without pasting")
        controller.show(); key(48, "\t", window)
        try check(controller.fixtureFilter == 2 && controller.fixtureSelection?.kind == .image, "Image filter failed")
        try click(try card(controller, window), in: window, flags: .command)
        try check(pasteCount == 2 && board.data(forType: .png) == png && !window.isVisible, "Command-click did not copy PNG")
        controller.show(); key(48, "\t", window)
        try check(controller.fixtureFilter == 3 && controller.fixtureSelection?.kind == .file, "File filter failed")
        try click(try card(controller, window), in: window, flags: .command)
        try check(pasteCount == 2 && board.string(forType: .fileURL).flatMap(URL.init(string:)) == file && !window.isVisible,
                  "Command-click did not copy file URL")
        controller.show(); key(48, "\t", window)
        let before = controller.fixtureSelection?.id
        key(124, "\u{f703}", window)
        try check(controller.fixtureSelection?.id != before, "Arrow did not change selection")
        window.orderOut(nil)
        for index in 0..<100 { controller.recordCopiedText("Large history public item \(index)") }
        controller.show(); window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        try check(controller.fixtureEntryCount == 103 && controller.fixtureVisibleCardCount < 30,
                  "Unlimited history instantiated more than visible collection cells")
        let largeQuery = "public item 99"
        let largeEditor = try editor(controller, window)
        type(largeQuery, into: largeEditor)
        try check(controller.fixtureEntryCount == 1 && controller.fixtureSelection?.label.contains(largeQuery) == true,
                  "Query '\(controller.fixtureSearch.stringValue)' produced \(controller.fixtureEntryCount) results; expected one for '\(largeQuery)'")
        clear(largeEditor)
        window.orderOut(nil)
        for index in 0..<40 {
            var distinctPNG = png
            distinctPNG.append(contentsOf: "fixture-\(index)".utf8)
            controller.recordCopiedPNG(distinctPNG)
        }
        let loadsBefore = controller.fixtureImageLoads
        controller.show(); window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        key(48, "\t", window); key(48, "\t", window)
        window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let loaded = controller.fixtureImageLoads - loadsBefore
        try check(controller.fixtureEntryCount == 41 && loaded > 0 && loaded < 30,
                  "Image filter did not limit payload loading to visible cards")
    }
}
#endif
