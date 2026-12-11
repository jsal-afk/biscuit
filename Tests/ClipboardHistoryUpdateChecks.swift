import AppKit
import Foundation

@MainActor enum ClipboardHistoryUpdateChecks {
    private struct Failure: Error, LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(description: message) }
    }

    static func run() throws {
        let name = "org.biscuit.clipboard-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        var secure = false
        var source = "org.example.public-fixture"
        let controller = ClipboardHistoryController(defaults: defaults, pasteboard: pasteboard, dataDirectory: directory,
                                                    secureInput: { secure }, sourceBundleID: { source })
        try check(!defaults.bool(forKey: ClipboardHistoryController.enabledKey), "Clipboard monitoring must default off")
        controller.start()
        try check(!FileManager.default.fileExists(atPath: directory.path), "Opted-out startup loaded clipboard storage")
        pasteboard.clearContents(); pasteboard.setString("before enabling", forType: .string)
        controller.poll()
        try check(try ClipboardHistoryStore(directory: directory).entries.isEmpty, "Disabled monitoring captured an item")
        controller.setEnabled(true)
        controller.poll()
        try check(try ClipboardHistoryStore(directory: directory).entries.isEmpty, "Enabling captured the baseline clipboard")

        let publicItem = NSPasteboardItem(); publicItem.setString("public fixture", forType: .string)
        let secretItem = NSPasteboardItem(); secretItem.setString("private fixture", forType: .string)
        secretItem.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents(); pasteboard.writeObjects([publicItem, secretItem]); controller.poll()
        try check(try ClipboardHistoryStore(directory: directory).entries.isEmpty, "Mixed private pasteboard was captured")
        source = "com.bitwarden.desktop"
        pasteboard.clearContents(); pasteboard.setString("blocked fixture", forType: .string); controller.poll()
        source = "org.example.public-fixture"
        secure = true
        pasteboard.clearContents(); pasteboard.setString("secure fixture", forType: .string); controller.poll()
        secure = false
        try check(try ClipboardHistoryStore(directory: directory).entries.isEmpty, "Blocked or secure input was captured")

        pasteboard.clearContents(); pasteboard.setString("Public searchable text", forType: .string); controller.poll()
        let image = NSPasteboardItem(); image.setData(Data([137, 80, 78, 71]), forType: .png)
        pasteboard.clearContents(); pasteboard.writeObjects([image]); controller.poll()
        let url = URL(fileURLWithPath: "/tmp/public-fixture.txt")
        pasteboard.clearContents(); pasteboard.writeObjects([url as NSURL]); controller.poll()
        let store = try ClipboardHistoryStore(directory: directory)
        try check(store.entries.count == 3, "Expected text, image and file items")
        try check(store.search("searchable", kind: .text).count == 1, "Text search failed")
        try check(store.search("searchable", kind: .image).isEmpty, "Typed search returned the wrong kind")
        try check(store.search("public-fixture", kind: .file).count == 1, "File search failed")
        try check(store.search("", kind: .image).count == 1, "Image filter failed")
        let imageEntry = store.search("", kind: .image)[0]
        try check(store.payload(for: imageEntry) == Data([1, 137, 80, 78, 71]), "Image payload was not loaded on demand")
        let id = store.search("searchable", kind: .text)[0].id
        try store.delete(id)
        try check(try ClipboardHistoryStore(directory: directory).search("searchable", kind: nil).isEmpty, "Deletion was not persisted")
        pasteboard.clearContents(); pasteboard.setString("Biscuit capture public fixture", forType: .string)
        controller.recordCopiedText("Biscuit capture public fixture")
        controller.poll()
        try check(try ClipboardHistoryStore(directory: directory).search("Biscuit capture", kind: .text).count == 1,
                  "A Biscuit copy must be saved exactly once")
        try ClipboardHistoryStore(directory: directory).clear()
        controller.setEnabled(false)
        try check(try ClipboardHistoryStore(directory: directory).entries.isEmpty, "Clear was not persisted")
    }
}
