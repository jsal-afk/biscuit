import AppKit
import ImageIO

#if BISCUIT_SMOKE
@MainActor
enum CaptureThumbnailUpdateChecks {
    private struct CheckFailure: Error, CustomStringConvertible {
        let description: String
    }

    static func run(at fixtureURL: URL) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("biscuit-preview-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.png")
        let data = try Data(contentsOf: fixtureURL)
        try data.write(to: source)
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw CheckFailure(description: "public preview fixture is not an image")
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("org.biscuit.preview-check.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var copyCount = 0
        var editedURL: URL?
        let shelf = CaptureThumbnailShelf(onText: { _ in }, onCopiedText: { _ in },
                                          onCopiedImage: { _ in copyCount += 1 },
                                          onEditImage: { editedURL = $0 }, pasteboard: pasteboard)
        defer { shelf.smokeCloseAll() }
        shelf.append(image: image, fileURL: source)
        shelf.smokeEnterThumbnail(source, image: NSImage(cgImage: image, size: .zero))
        try check(shelf.smokeHoverVisible, "hover still enlarges the thumbnail")
        shelf.smokeClickThumbnail()
        let preview = shelf.smokePreviewWindow
        try check(preview.isVisible, "thumbnail click displays the preview")
        try check(!shelf.smokeHoverVisible, "centered preview replaces the hover preview")
        try check(shelf.smokePreviewData == data, "preview loads the complete managed image")
        try check(pasteboard.data(forType: .png) == data && copyCount == 1, "thumbnail click preserves copy behavior")
        guard let screen = BiscuitPresentation.qaScreen() else { throw CheckFailure(description: "QA display is unavailable") }
        try check(abs(preview.frame.midX - screen.visibleFrame.midX) < 1 && abs(preview.frame.midY - screen.visibleFrame.midY) < 1,
                  "preview is centered on the selected QA display")
        shelf.smokeExitThumbnail(source)
        try check(preview.isVisible, "leaving the thumbnail does not dismiss the preview")
        shelf.smokePreviewButton("Copy")
        try check(copyCount == 2 && pasteboard.data(forType: .png) == data, "preview Copy writes the image")
        shelf.smokePreviewButton("Edit")
        try check(editedURL?.standardizedFileURL == source.standardizedFileURL, "preview Edit opens the managed image")
        shelf.smokePreviewButton("Pin")
        guard let pin = shelf.smokePinnedWindows.first else { throw CheckFailure(description: "preview Pin did not create a window") }
        try check(pin.isVisible && pin.level == .floating && pin.styleMask.contains(.resizable), "pin is visible, floating and resizable")
        try check(screen.visibleFrame.contains(pin.frame), "pin remains on the selected QA display")
        let destination = root.appendingPathComponent("export.png")
        try CaptureThumbnailShelf.exportPreviewData(data, source: source, destination: destination)
        let exported = try Data(contentsOf: destination)
        try check(exported == data, "save exports full image bytes")
        try CaptureThumbnailShelf.exportPreviewData(Data("must not replace".utf8), source: source, destination: source)
        let preserved = try Data(contentsOf: source)
        try check(preserved == data, "saving to the source path does not overwrite it")
        let alias = root.appendingPathComponent("alias.png")
        try FileManager.default.linkItem(at: source, to: alias)
        try CaptureThumbnailShelf.exportPreviewData(Data("must not replace".utf8), source: source, destination: alias)
        try check(try Data(contentsOf: alias) == data, "saving through a hard link does not replace the source")
        preview.cancelOperation(nil)
        try check(!preview.isVisible, "Escape closes the preview")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CheckFailure(description: message) }
    }
}
#endif
