#if BISCUIT_SMOKE
import AppKit
import CoreGraphics
import Foundation

@MainActor
private final class ParityWritingTransport: WritingTaskTransport {
    var received: [String] = []
    var pending: [CheckedContinuation<String, Error>] = []
    func request(text: String, instructions: String) async throws -> String {
        received.append(text)
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func finish(_ result: Result<String, Error>) { pending.removeFirst().resume(with: result) }
}

@MainActor
private final class ParityWritingAccess: WritingSelectionAccess {
    var current: WritingSelection
    var replacements: [String] = []
    init(_ selection: WritingSelection) { current = selection }
    func reset() {}
    func capture() throws -> WritingSelection { current }
    func replace(_ text: String, matching selection: WritingSelection) throws {
        guard selection.permitsReplacement(current: current) else { throw NSError(domain: "selection changed", code: 1) }
        replacements.append(text)
    }
}

@MainActor
enum SpellToastParityChecks {
    private struct Failure: Error { let message: String }
    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message: message) }
    }
    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
    private static func control<T: NSView>(_ id: String, window: NSWindow, as: T.Type) throws -> T {
        guard let root = window.contentView, let found = descendants(root).first(where: { $0.identifier?.rawValue == id }) as? T else {
            throw Failure(message: "Missing control \(id)")
        }
        return found
    }
    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], window: NSWindow) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: code == 8 ? "c" : "\r", charactersIgnoringModifiers: code == 8 ? "c" : "\r", isARepeat: false, keyCode: code) else { throw Failure(message: "key event unavailable") }
        window.sendEvent(event)
    }
    private static func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw Failure(message: "Timed out waiting for fixture")
    }
    static func run(image: URL, reports: URL) async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("biscuit-spelling-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let selection = WritingSelection(processID: 42, elementID: "fixture", range: NSRange(location: 3, length: 9), text: "café tezt", secure: false)
        let access = ParityWritingAccess(selection)
        let transport = ParityWritingTransport()
        let controller = ProofreadingController(transport: transport, access: access, pasteboard: board)
        controller.show()
        guard let first = controller.panel else { throw Failure(message: "proofreading window missing") }
        let apply = try control("proofreading.apply", window: first, as: NSButton.self)
        let copy = try control("proofreading.copy", window: first, as: NSButton.self)
        try require(!apply.isEnabled && !copy.isEnabled, "checking exposed actions")
        try await waitFor { transport.pending.count == 1 }
        try require(transport.received == [selection.text], "shortcut did not immediately submit exact selected text")
        try await ParityVisual.record(first, "spell-checking", in: reports)
        transport.finish(.success("café test!"))
        try await waitFor { copy.isEnabled }
        let preview = try control("proofreading.revised", window: first, as: NSTextView.self)
        let rendered = preview.attributedString()
        try require(rendered.string.contains("z") && rendered.string.contains("s") && rendered.string.contains("!"), "inline diff lost deletion or insertion")
        let deletion = (rendered.string as NSString).range(of: "z")
        let insertion = (rendered.string as NSString).range(of: "!")
        try require(rendered.attribute(.strikethroughStyle, at: deletion.location, effectiveRange: nil) != nil, "deleted text not styled")
        try require(rendered.attribute(.underlineStyle, at: insertion.location, effectiveRange: nil) != nil, "inserted text not styled")
        try await ParityVisual.record(first, "spell-revision", in: reports)
        try key(8, .command, window: first)
        try require(board.string(forType: .string) == "café test!" && access.replacements.isEmpty, "copy must not apply the revision")
        access.current = WritingSelection(processID: 42, elementID: "fixture", range: selection.range, text: selection.text, secure: true)
        try key(36, window: first)
        try require(access.replacements.isEmpty && controller.panel != nil, "secure target accepted")
        access.current = WritingSelection(processID: 42, elementID: "fixture", range: NSRange(location: 4, length: 9), text: selection.text, secure: false)
        try key(36, window: first)
        try require(access.replacements.isEmpty, "changed selection accepted")
        access.current = selection
        try key(36, window: first)
        try require(access.replacements == ["café test!"] && controller.panel == nil, "Return did not replace unchanged target")

        controller.show()
        guard let canceled = controller.panel else { throw Failure(message: "reopened window missing") }
        try await waitFor { transport.pending.count == 1 }
        try key(53, window: canceled)
        try require(controller.panel == nil, "Escape did not close checking panel")
        controller.show()
        guard let reopened = controller.panel else { throw Failure(message: "second reopen missing") }
        try await waitFor { transport.pending.count == 2 }
        transport.finish(.success("stale response"))
        let reopenedCopy = try control("proofreading.copy", window: reopened, as: NSButton.self)
        try await Task.sleep(nanoseconds: 5_000_000)
        try require(!reopenedCopy.isEnabled, "canceled response entered new session")
        transport.finish(.success(selection.text))
        try await waitFor { reopenedCopy.isEnabled }
        let noChangeApply = try control("proofreading.apply", window: reopened, as: NSButton.self)
        let status = try control("proofreading.status", window: reopened, as: NSTextField.self)
        try require(!noChangeApply.isEnabled && status.stringValue == BiscuitLocalization.string("No corrections needed"), "no-change state wrong")
        try await ParityVisual.record(reopened, "spell-no-changes", in: reports)
        reopened.close()
        controller.show()
        guard let failed = controller.panel else { throw Failure(message: "error window missing") }
        try await waitFor { transport.pending.count == 1 }
        transport.finish(.failure(NSError(domain: "offline fixture", code: 7)))
        let errorStatus = try control("proofreading.status", window: failed, as: NSTextField.self)
        try await waitFor { errorStatus.stringValue != BiscuitLocalization.string("Checking…") }
        let errorCopy = try control("proofreading.copy", window: failed, as: NSButton.self)
        try require(!errorCopy.isEnabled, "error enabled copying")
        try await ParityVisual.record(failed, "spell-error", in: reports)
        failed.close()

        let defaults = BiscuitPreferences.defaults
        let oldProvider = defaults.object(forKey: "language.provider.selected")
        let oldEnabled = defaults.object(forKey: "language.provider.claudeSubscription.enabled")
        defer {
            if let oldProvider { defaults.set(oldProvider, forKey: "language.provider.selected") } else { defaults.removeObject(forKey: "language.provider.selected") }
            if let oldEnabled { defaults.set(oldEnabled, forKey: "language.provider.claudeSubscription.enabled") } else { defaults.removeObject(forKey: "language.provider.claudeSubscription.enabled") }
        }
        defaults.set("claudeSubscription", forKey: "language.provider.selected")
        defaults.set(false, forKey: "language.provider.claudeSubscription.enabled")
        do {
            _ = try await LanguageController.requestWritingTask(text: "public fixture", instructions: "fixture")
            throw Failure(message: "disabled provider accepted")
        } catch is Failure { throw Failure(message: "disabled provider accepted") } catch {}
        defaults.set("apple", forKey: "language.provider.selected")
        do {
            _ = try await LanguageController.requestWritingTask(text: "public fixture", instructions: "fixture")
            throw Failure(message: "Apple writing provider accepted")
        } catch is Failure { throw Failure(message: "Apple writing provider accepted") } catch {}

        let toast = CopyNotificationController(duration: { 60 }, offerEnabled: { true }, shortcutLabel: { _ in "⌥T" }, onTranslate: { _ in })
        toast.showCopiedText("Public toast fixture")
        try require(toast.hasVisibleText, "toast not visible")
        try await ParityVisual.record(toast.smokeWindow, "copy-toast", in: reports)
        let close = try control("copyToast.close", window: toast.smokeWindow, as: NSButton.self)
        close.performClick(nil)
        try require(!toast.hasVisibleText && toast.takeTranslationText() == nil, "manual close retained offer")
        toast.showCopiedText("Public toast fixture")
        try require(toast.takeTranslationText() == "Public toast fixture", "reopened toast lost translation offer")
        toast.showCopiedText("Public toast fixture")
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 80, wheel3: 0), let scroll = NSEvent(cgEvent: cg) else { throw Failure(message: "scroll event unavailable") }
        toast.smokeWindow.sendEvent(scroll)
        try require(!toast.hasVisibleText, "right swipe did not dismiss toast")
        toast.showCopiedText("Public toast fixture")
        toast.smokeExpire()
        try require(!toast.hasVisibleText, "toast timer did not dismiss")

        let language = LanguageController(onCopied: { _ in }, onOfferAfterCopyChanged: { _ in })
        language.show(text: "Public manual fixture", mode: .learn)
        guard let manual = language.smokeWindow else { throw Failure(message: "manual language window missing") }
        language.show(text: "Public transient fixture", mode: .translate, transientResult: true)
        guard let child = language.smokeTransientChild, let transient = child.smokeWindow, let lifetime = child.smokeTransientLifetime, let view = transient.contentView else { throw Failure(message: "transient language window missing") }
        child.smokeCompleteTranslation("Translated public fixture")
        lifetime.setHovered(false)
        guard let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: transient.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil),
              let exited = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: transient.windowNumber, context: nil, eventNumber: 2, trackingNumber: 1, userData: nil) else { throw Failure(message: "hover events unavailable") }
        view.mouseEntered(with: entered)
        try require(!lifetime.smokeScheduled && transient.isVisible, "hover did not pause close")
        try await ParityVisual.record(transient, "translation-hover", in: reports)
        view.mouseExited(with: exited)
        try require(lifetime.smokeScheduled, "hover exit did not resume close")
        lifetime.smokeExpire()
        try require(!transient.isVisible && manual.isVisible, "transient close affected manual study window")
        manual.close()
    }
}
#endif
