#if BISCUIT_SMOKE
import AppKit
import Foundation

@MainActor
private final class EdgeFixtureTransport: WritingTaskTransport {
    var answer = "[]"
    var requests: [String] = []
    func request(text: String, instructions: String) async throws -> String {
        requests.append(text)
        return answer
    }
}
private final class EdgeFixtureDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ board: NSPasteboard) { draggingPasteboard = board }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}


@MainActor
enum EdgeParityChecks {
    private struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }
    private static func require(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
        if !condition() { throw Failure(reason: reason) }
    }
    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
    private static func cardButton(_ title: String, text: String, in view: NSView) -> NSButton? {
        descendants(view).compactMap { $0 as? NSStackView }.first { card in
            card.arrangedSubviews.contains { ($0 as? NSTextField)?.stringValue == text }
        }.flatMap { card in
            let identifier = title == "Edit" ? "memo.card.edit" : "memo.card.todo"
            return descendants(card).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == identifier }
        }
    }
    private static func fixtureImage(text: String?) throws -> Data {
        let image = NSImage(size: NSSize(width: 900, height: 220))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 900, height: 220).fill()
        if let text {
            (text as NSString).draw(at: NSPoint(x: 24, y: 65), withAttributes: [
                .font: NSFont.boldSystemFont(ofSize: 72), .foregroundColor: NSColor.black
            ])
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { throw Failure(reason: "Could not render OCR fixture") }
        return png
    }

    static func run(image: URL, reports: URL) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("edge-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try TodoStore(dataDirectory: scratch)
        let item = try store.add(text: "Public task")
        let snapshot = store.items
        let json = "[{\"operation\":\"add\",\"targetID\":null,\"text\":\"Second task\",\"dueDate\":null,\"completed\":null},{\"operation\":\"setCompleted\",\"targetID\":\"\(item.id)\",\"text\":null,\"dueDate\":null,\"completed\":true}]"
        let batch = try JSONDecoder().decode([TodoProposal].self, from: Data(json.utf8)).map { try $0.validated(items: snapshot) }
        try store.applyProposals(batch, snapshot: snapshot)
        try require(store.items.count == 2 && store.items.first(where: { $0.id == item.id })?.isCompleted == true, "Batch did not apply")
        let reloaded = try TodoStore(dataDirectory: scratch)
        try require(reloaded.items == store.items, "Batch was not durable")
        let before = try Data(contentsOf: store.fileURL)
        do { try store.applyProposals(batch, snapshot: snapshot); throw Failure(reason: "Stale batch accepted") }
        catch TodoProposalError.stale { }
        let afterStale = try Data(contentsOf: store.fileURL)
        try require(afterStale == before, "Stale batch changed disk")

        let memo = try QuickMemoStore(directory: scratch.appendingPathComponent("memos"))
        let memoID = try memo.add()
        try memo.update(memoID, text: "Public memo fixture")
        let board = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.writeObjects([image as NSURL])
        let accepted = try EdgeImageIngress.read(board) { try memo.attach($0, name: $1, to: memoID) }
        try require(accepted, "Image ingress failed")
        let attachment = memo.memos[0].attachments[0]
        try require(memo.preview(attachment, pixels: 128) != nil, "Image preview failed")
        try memo.removeAttachment(attachment, from: memoID)
        let reopenedMemo = try QuickMemoStore(directory: scratch.appendingPathComponent("memos"))
        try require(reopenedMemo.search("public memo").first?.attachments.isEmpty == true, "Memo reload/removal failed")

        let transport = EdgeFixtureTransport()
        transport.answer = "[{\"operation\":\"add\",\"targetID\":null,\"text\":\"AI fixture\",\"dueDate\":null,\"completed\":null}]"
        let proposals = TodoProposalController(store: store, transport: transport, onApplied: {})
        let proposalView = proposals.makeView()
        guard let input = descendants(proposalView).first(where: { $0.identifier?.rawValue == "todo.ai.input" }) as? NSTextField,
              let apply = descendants(proposalView).first(where: { $0.identifier?.rawValue == "todo.ai.apply" }) as? NSButton else { throw Failure(reason: "Proposal controls missing") }
        input.stringValue = "Add a fixture"
        proposals.submit()
        for _ in 0..<100 where !apply.isEnabled { try await Task.sleep(nanoseconds: 1_000_000) }
        try require(apply.isEnabled && !transport.requests.isEmpty, "Proposal preview missing")
        proposals.applyProposal()
        try require(store.items.contains(where: { $0.text == "AI fixture" }), "Proposal apply failed")
        proposals.submit(); proposals.cancelRequest()
        try await Task.sleep(nanoseconds: 2_000_000)
        try require(!apply.isEnabled, "Cancelled proposal remained applicable")
        proposals.submit()
        for _ in 0..<100 where !apply.isEnabled { try await Task.sleep(nanoseconds: 1_000_000) }
        try store.updateText("Changed concurrently", for: item.id)
        proposals.applyProposal()
        try require(store.items.filter { $0.text == "AI fixture" }.count == 1 && !apply.isEnabled, "Stale preview applied")
        transport.answer = "[]"
        proposals.submit()
        try await Task.sleep(nanoseconds: 5_000_000)
        try require(!apply.isEnabled, "Empty proposal was applicable")
        guard let imageInput = descendants(proposalView).first(where: { $0.identifier?.rawValue == "todo.ai.imageDrop" }) as? EdgeImageTextView,
              let extracted = descendants(proposalView).first(where: { $0.identifier?.rawValue == "todo.ai.extracted" }) as? NSTextField,
              let imageStatus = descendants(proposalView).first(where: { $0.identifier?.rawValue == "todo.ai.imageStatus" }) as? NSTextField,
              let extract = descendants(proposalView).compactMap({ $0 as? NSButton }).first(where: { $0.title == BiscuitLocalization.string("Extract Text") }) else { throw Failure(reason: "Image proposal controls missing") }
        let ocrBoard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { ocrBoard.releaseGlobally() }
        let publicTextImage = try fixtureImage(text: "PUBLIC FIXTURE")
        ocrBoard.setData(publicTextImage, forType: .png)
        try require(imageInput.readSelection(from: ocrBoard, type: .png), "AI image paste failed")
        extract.performClick(nil)
        try require(extracted.stringValue.uppercased().contains("PUBLIC"), "OCR did not expose recognized text")
        proposals.submit()
        for _ in 0..<100 where transport.requests.last?.contains("PUBLIC") != true { try await Task.sleep(nanoseconds: 1_000_000) }
        try require(transport.requests.last?.contains("PUBLIC") == true, "Reviewed OCR text was not submitted")
        ocrBoard.clearContents()
        let blank = try fixtureImage(text: nil)
        ocrBoard.setData(blank, forType: .png)
        try require(imageInput.readSelection(from: ocrBoard, type: .png), "Blank image paste failed")
        extract.performClick(nil)
        try require(extracted.stringValue.isEmpty && imageStatus.stringValue.contains("No text"), "Blank image did not report no text")



        let controller = TodoController()
        try require(controller.flush(), "Pristine controller vetoed quit")
        controller.toggle()
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView.map { descendants($0).contains { $0.identifier?.rawValue == "edge.tabs" } } == true }), let content = window.contentView,
              let tabs = descendants(content).first(where: { $0.identifier?.rawValue == "edge.tabs" }) as? NSSegmentedControl else { throw Failure(reason: "Tabbed edge panel missing") }
        try await ParityVisual.record(window, "edge-todos", in: reports)
        if let propose = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == BiscuitLocalization.string("Propose…") }) {
            propose.performClick(nil)
            try await ParityVisual.record(window, "edge-proposal", in: reports)
            propose.performClick(nil)
        }
        tabs.selectedSegment = 1
        NSApp.sendAction(tabs.action!, to: tabs.target, from: tabs)
        try require(window.title == BiscuitLocalization.string("Quick Memo"), "Memo tab title missing")
        guard let editor = descendants(content).first(where: { $0.identifier?.rawValue == "memo.composer" }) as? EdgeImageTextView,
              let send = descendants(content).first(where: { $0.identifier?.rawValue == "memo.send" }) as? NSButton else { throw Failure(reason: "Memo composer missing") }
        editor.string = ""
        window.makeFirstResponder(editor)
        editor.insertText("Keyboard submitted fixture", replacementRange: NSRange(location: 0, length: 0))
        guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil,
                                           characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { throw Failure(reason: "Could not construct local Return") }
        window.sendEvent(enter)
        try require(editor.string.isEmpty && descendants(content).contains { ($0 as? NSTextField)?.stringValue == "Keyboard submitted fixture" }, "Return did not submit memo card")
        editor.insertText("Panel memo fixture", replacementRange: NSRange(location: 0, length: 0))
        try require(editor.readSelection(from: board, type: .fileURL), "Panel image paste failed")
        send.performClick(nil)
        try require(editor.string.isEmpty && cardButton("Edit", text: "Panel memo fixture", in: content) != nil, "Image memo was not sent")
        editor.insertText("Persistent panel draft", replacementRange: NSRange(location: 0, length: 0))
        guard let makeTodo = cardButton("Make a Todo", text: "Keyboard submitted fixture", in: content) else { throw Failure(reason: "Card conversion missing") }
        makeTodo.performClick(nil)
        try require(controller.store?.items.contains(where: { $0.text == "Keyboard submitted fixture" }) == true &&
                    controller.store?.items.contains(where: { $0.text == "Persistent panel draft" }) == false &&
                    editor.string == "Persistent panel draft", "Card conversion misattributed the composer draft")
        guard let edit = cardButton("Edit", text: "Panel memo fixture", in: content) else { throw Failure(reason: "Card edit missing") }
        edit.performClick(nil)
        try require(editor.string == "Panel memo fixture", "Card edit selected the wrong memo")
        guard let removeImage = descendants(content).compactMap({ $0 as? NSButton }).first(where: {
            $0.identifier?.rawValue == "memo.attachment.remove" && !$0.isHiddenOrHasHiddenAncestor
        }) else { throw Failure(reason: "Selected attachment removal missing") }
        removeImage.performClick(nil)
        for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        guard let sheet = window.attachedSheet, let sheetContent = sheet.contentView,
              let confirmRemove = descendants(sheetContent).compactMap({ $0 as? NSButton }).first(where: {
                  $0.title == BiscuitLocalization.string("Delete")
              }) else { throw Failure(reason: "Attachment removal confirmation missing") }
        confirmRemove.performClick(nil)
        for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(nanoseconds: 1_000_000) }
        guard let selectedImages = descendants(content).first(where: {
            $0.identifier?.rawValue == "memo.attachments"
        }) as? NSPopUpButton else { throw Failure(reason: "Selected attachment list missing") }
        try require(selectedImages.numberOfItems == 0, "Selected attachment was not removed")
        send.performClick(nil)
        try require(editor.string == "Persistent panel draft", "Card edit lost the composer draft")
        tabs.selectedSegment = 0
        NSApp.sendAction(tabs.action!, to: tabs.target, from: tabs)
        try require(window.title == BiscuitLocalization.string("Todos"), "Todos tab title missing")
        tabs.selectedSegment = 1
        NSApp.sendAction(tabs.action!, to: tabs.target, from: tabs)
        try require(editor.string == "Persistent panel draft", "Tab change lost the composer draft")
        controller.toggleMemo()
        try require(!window.isVisible, "Memo shortcut did not dismiss panel")
        controller.toggleMemo()
        try require(window.isVisible && editor.string == "Persistent panel draft", "Draft was not restored on reopen")
        guard let cardArea = descendants(content).first(where: { $0.identifier?.rawValue == "memo.cards" }) as? EdgeImageDropScrollView else { throw Failure(reason: "Memo card drop area missing") }
        let drag = EdgeFixtureDrag(board)
        try require(cardArea.draggingEntered(drag) == .copy && cardArea.performDragOperation(drag), "Local image drop failed")
        let originalFrame = window.frame
        window.setContentSize(NSSize(width: 360, height: 390))
        try await Task.sleep(nanoseconds: 50_000_000)
        content.layoutSubtreeIfNeeded()
        let clip = cardArea.contentView
        let boundedViews = descendants(cardArea).filter {
            $0.identifier?.rawValue == "memo.card" || $0.identifier?.rawValue == "memo.card.edit" ||
                $0.identifier?.rawValue == "memo.card.todo"
        }
        try require(!boundedViews.isEmpty && clip.bounds.width > 0, "Resized memo cards have no visible clip")
        for view in boundedViews {
            let frame = clip.convert(view.bounds, from: view)
            try require(frame.width > 0 && frame.minX >= clip.bounds.minX - 1 &&
                        frame.maxX <= clip.bounds.maxX + 1, "Memo card or action is horizontally clipped after resize")
        }
        guard let newest = cardButton("Edit", text: "Persistent panel draft", in: content) else { throw Failure(reason: "Newest memo card missing") }
        let newestFrame = clip.convert(newest.bounds, from: newest)
        try require(newestFrame.minY >= clip.bounds.minY - 1 && newestFrame.maxY <= clip.bounds.maxY + 1,
                    "Newest memo action is not visible after resize")
        window.setFrame(originalFrame, display: true)
        try await Task.sleep(nanoseconds: 50_000_000)
        try await ParityVisual.record(window, "edge-memo", in: reports)
        try require(controller.flush(), "Panel memo did not flush")
        let draftDirectory = scratch.appendingPathComponent("draft-reopen")
        let firstPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let firstController = QuickMemoController(directory: draftDirectory)
        let firstContent = firstController.embedded(in: firstPanel)
        firstPanel.contentView = firstContent
        guard let firstEditor = descendants(firstContent).first(where: { $0.identifier?.rawValue == "memo.composer" }) as? EdgeImageTextView else { throw Failure(reason: "Isolated composer missing") }
        firstEditor.insertText("Image draft across quit", replacementRange: NSRange(location: 0, length: 0))
        try require(firstEditor.readSelection(from: board, type: .fileURL) && firstController.flush(), "Image draft did not save")
        guard let firstCards = descendants(firstContent).first(where: { $0.identifier?.rawValue == "memo.cards" }),
              let thumbnail = descendants(firstCards).compactMap({ $0 as? NSImageView }).first else { throw Failure(reason: "Image draft thumbnail missing") }
        firstEditor.insertText(" updated", replacementRange: NSRange(location: (firstEditor.string as NSString).length, length: 0))
        try require(firstController.flush() && descendants(firstCards).contains(where: { $0 === thumbnail }), "Draft edit rebuilt the photo list")
        let secondPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let secondController = QuickMemoController(directory: draftDirectory)
        let secondContent = secondController.embedded(in: secondPanel)
        secondPanel.contentView = secondContent
        guard let secondEditor = descendants(secondContent).first(where: { $0.identifier?.rawValue == "memo.composer" }) as? EdgeImageTextView,
              let attachments = descendants(secondContent).compactMap({ $0 as? NSPopUpButton }).first else { throw Failure(reason: "Reopened composer controls missing") }
        try require(secondEditor.string == "Image draft across quit updated" && attachments.numberOfItems == 1, "Image draft did not survive controller reopening")
        window.performClose(nil)
    }
}
#endif
