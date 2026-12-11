#if BISCUIT_SMOKE
import AppKit
import Foundation

@MainActor
enum EditorParityChecks {
    private struct Failure: Error { let message: String }
    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message: message) }
    }
    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
    static func run(image: URL, reports: URL) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("editor-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = ImageEditorPersistence(dataDirectory: directory)
        let id = UUID()
        var session = try persistence.open(itemID: id, imageURL: image)
        let point = ImageEditorPoint(x: 0.15, y: 0.15)
        let legacy = ImageEditorAnnotation(kind: .text, start: point, end: point, text: "Parity text", bold: false, italic: true)
        session.document.annotations = [legacy]
        try persistence.saveOriginalAndDocument(session)
        let reopened = try persistence.open(itemID: id, imageURL: image)
        try require(reopened.document.annotations.first?.textStyle == nil, "legacy optional style must decode")
        try require(reopened.document.annotations.first?.italic == true, "legacy italic must survive")
        var saved: ImageEditorSession?
        var savedPNG: Data?
        let controller = try ImageEditorWindowController(itemID: id, title: "Editor parity", imageURL: image, persistence: persistence, onSave: { session, png, completion in
            saved = session; savedPNG = png
            do { try persistence.saveOriginalAndDocument(session); completion(.success(())) }
            catch { completion(.failure(error)) }
        }, onClose: { _ in })
        guard let window = controller.window, let root = window.contentView else { throw Failure(message: "editor window missing") }
        controller.present()
        root.layoutSubtreeIfNeeded()
        let views = descendants(root)
        guard let canvas = views.compactMap({ $0 as? ImageEditorCanvasView }).first,
              let swatch = views.compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "editor.swatch.4" }),
              let sample = views.compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "editor.sampleColor" }),
              let styles = views.compactMap({ $0 as? NSPopUpButton }).first(where: { $0.identifier?.rawValue == "editor.textStyle" }),
              let colorWell = views.compactMap({ $0 as? NSColorWell }).first(where: { $0.identifier?.rawValue == "editor.moreColors" }),
              let bold = views.compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "editor.bold" }),
              let italic = views.compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "editor.italic" }),
              let save = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == BiscuitLocalization.string("Save") }) else {
            throw Failure(message: "editor palette controls missing")
        }
        let chips = (0..<8).compactMap { index in
            views.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "editor.swatch.\(index)" }
        }
        try require(chips.count == 8, "all palette swatches must be present")
        let previousAppearance = window.appearance
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearanceName)
            root.layoutSubtreeIfNeeded()
            var colors: [(CGFloat, CGFloat, CGFloat)] = []
            for chip in chips {
                let width = Int(chip.bounds.width), height = Int(chip.bounds.height)
                guard width > 0, height > 0,
                      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                    throw Failure(message: "swatch rendering unavailable")
                }
                chip.cacheDisplay(in: chip.bounds, to: bitmap)
                guard let color = bitmap.colorAt(x: width / 2, y: height / 2)?.usingColorSpace(.deviceRGB) else {
                    throw Failure(message: "swatch center unavailable")
                }
                colors.append((color.redComponent, color.greenComponent, color.blueComponent))
            }
            for first in colors.indices {
                for second in colors.indices where second > first {
                    let a = colors[first], b = colors[second]
                    let distance = abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
                    try require(distance > 0.12, "rendered swatches must have distinct colors in both appearances")
                }
            }
            try require(colors[6].0 < 0.25 && colors[7].0 > 0.85, "black and white swatches must remain visible")
        }
        window.appearance = previousAppearance
        canvas.displayIfNeeded()
        let location = canvas.convert(NSPoint(x: 12 + CGFloat(point.x) * CGFloat(canvas.original.width) * CGFloat(canvas.zoom) + 3,
                                              y: 12 + CGFloat(point.y) * CGFloat(canvas.original.height) * CGFloat(canvas.zoom) + 3), to: nil)
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { throw Failure(message: "canvas events unavailable") }
        canvas.mouseDown(with: down); canvas.mouseUp(with: up)
        try require(canvas.selectedID == legacy.id, "native canvas selection failed")
        try require(canvas.annotations[0] == legacy, "selecting text changed its annotation")
        try require(bold.state == .off && italic.state == .on, "selected text font traits are not reflected")
        try require(styles.indexOfSelectedItem == 0, "legacy text style must display Standard")
        let selectedColor = colorWell.color.usingColorSpace(.deviceRGB)
        let legacyColor = NSColor(calibratedRed: 0xE5 / 255.0, green: 0x39 / 255.0, blue: 0x35 / 255.0, alpha: 1).usingColorSpace(.deviceRGB)
        try require(selectedColor == legacyColor, "selected text color is not reflected")
        canvas.setSelected(nil)
        try require(bold.state == .on && italic.state == .off, "new-annotation defaults changed when selecting existing text")
        canvas.setSelected(legacy.id)
        swatch.performClick(nil)
        let swatchColor = canvas.annotations[0].colorHex
        try require(swatchColor == "#1565C0", "swatch must apply its displayed color")
        controller.sampleColor = { completion in completion(nil) }
        sample.performClick(nil)
        try require(canvas.annotations[0].colorHex == swatchColor, "sampler cancellation changed color")
        controller.sampleColor = { completion in completion(NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)) }
        sample.performClick(nil)
        try require(canvas.annotations[0].colorHex == "#336699", "sampled color did not restyle selection")
        try require(styles.numberOfItems == ImageEditorTextStyle.allCases.count, "text style menu incomplete")
        for (index, style) in ImageEditorTextStyle.allCases.enumerated() {
            styles.selectItem(at: index)
            _ = NSApp.sendAction(styles.action!, to: styles.target, from: styles)
            try require(canvas.annotations[0].textStyle == style, "selected text style not applied")
        }
        let styled = canvas.annotations[0]
        canvas.setSelected(nil)
        canvas.setSelected(legacy.id)
        try require(canvas.annotations[0] == styled && styles.indexOfSelectedItem == ImageEditorTextStyle.allCases.firstIndex(of: .outlined), "reselection must reflect the saved text style without modifying it")
        try require(bold.state == .off && italic.state == .on, "reselection lost font traits")
        try await ParityVisual.record(window, "editor-palette-outlined", in: reports)
        styles.selectItem(at: ImageEditorTextStyle.allCases.firstIndex(of: .roundedBox)!)
        _ = NSApp.sendAction(styles.action!, to: styles.target, from: styles)
        try await ParityVisual.record(window, "editor-palette-rounded-box", in: reports)
        save.performClick(nil)
        guard let saved, let savedPNG else { throw Failure(message: "save action did not deliver editor session") }
        let changed = try persistence.open(itemID: id, imageURL: image)
        try require(changed.document == saved.document && changed.document.annotations[0].textStyle == .roundedBox, "styled sidecar reopen failed")
        try require(changed.document.annotations[0].italic == true && changed.document.annotations[0].bold == false, "style changed legacy font traits")
        let expected = try ImageEditorRenderer.flattenedPNG(original: saved.originalImage, annotations: saved.document.annotations, cropRect: saved.document.cropRect)
        canvas.setSelected(nil)
        canvas.zoom = 1
        let flat = NSBitmapImageRep(cgImage: try ImageEditorRenderer.render(original: saved.originalImage, annotations: saved.document.annotations))
        guard let preview = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.bounds.width),
                                             pixelsHigh: Int(canvas.bounds.height), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw Failure(message: "preview bitmap unavailable")
        }
        canvas.cacheDisplay(in: canvas.bounds, to: preview)
        let bounds = ImageEditorRenderer.resolvedBounds(for: saved.document.annotations[0], in: NSSize(width: CGFloat(flat.pixelsWide), height: CGFloat(flat.pixelsHigh)))
        var compared = 0
        var differences = [0, 0]
        for y in max(0, Int(bounds.minY * Double(flat.pixelsHigh)))..<min(flat.pixelsHigh, Int(ceil(bounds.maxY * Double(flat.pixelsHigh)))) {
            for x in max(0, Int(bounds.minX * Double(flat.pixelsWide)))..<min(flat.pixelsWide, Int(ceil(bounds.maxX * Double(flat.pixelsWide)))) {
                guard let actual = preview.colorAt(x: x + 12, y: y + 12)?.usingColorSpace(.deviceRGB) else { continue }
                compared += 1
                for orientation in 0...1 {
                    let flatY = orientation == 0 ? y : flat.pixelsHigh - 1 - y
                    guard let expected = flat.colorAt(x: x, y: flatY)?.usingColorSpace(.deviceRGB) else { continue }
                    let distance = abs(actual.redComponent - expected.redComponent) + abs(actual.greenComponent - expected.greenComponent) + abs(actual.blueComponent - expected.blueComponent)
                    if distance > 0.18 { differences[orientation] += 1 }
                }
            }
        }
        try require(compared > 0 && (differences.min() ?? compared) * 5 < compared, "canvas preview diverges from flattened styled pixels")
        try require(savedPNG == expected, "save differs from flattened renderer")
        let export = directory.appendingPathComponent("export.png")
        let exported = try ImageEditorRenderer.exportFlattened(original: saved.originalImage, annotations: saved.document.annotations, cropRect: saved.document.cropRect, to: export)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("editor-parity-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let copied = try ImageEditorRenderer.copyFlattened(original: saved.originalImage, annotations: saved.document.annotations, cropRect: saved.document.cropRect, to: pasteboard)
        try require(exported == expected && copied == expected && pasteboard.data(forType: .png) == expected, "export/copy differ from renderer")
        window.orderOut(nil)
        try await checkOpenImageJourney(image: image, directory: directory, reports: reports)
    }

    private static func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw Failure(message: "Timed out waiting for image chooser or editor")
    }

    private static func checkOpenImageJourney(image: URL, directory: URL, reports: URL) async throws {
        guard let screen = BiscuitPresentation.qaScreen() else { throw Failure(message: "QA display unavailable") }
        let host = NSPanel(contentRect: NSRect(x: screen.visibleFrame.minX + 80, y: screen.visibleFrame.minY + 80, width: 640, height: 480),
                           styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        host.title = "Image chooser fixture"
        host.isReleasedWhenClosed = false
        guard BiscuitPresentation.show(host) else { throw Failure(message: "QA chooser parent unavailable") }
        defer { host.close() }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("editor-chooser-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let library = LibraryController(dataDirectory: directory.appendingPathComponent("chooser-library"),
                                        onRemovingImages: { _ in [] }, onCopied: { _, _ in },
                                        imageTitleEnabled: { false }, requestImageTitle: { _, _, _ in nil },
                                        scheduleImageFileMutation: { _, action in action() },
                                        onImageFileURLChanged: { _, _, _ in },
                                        recognizeImageText: { _ in "" }, pasteboard: pasteboard)
        library.smokeImageChooserParent = host
        await ParityVisual.act { library.openImageFile() }
        try await until { host.attachedSheet != nil }
        guard let cancelPanel = host.attachedSheet as? NSOpenPanel else { throw Failure(message: "Open image sheet unavailable") }
        try require(cancelPanel.isVisible, "System chooser was not visible before cancellation")
        await ParityVisual.act { cancelPanel.cancel(nil) }
        try await until { host.attachedSheet == nil }
        try require(library.store?.items.isEmpty == true, "Cancel imported an image")

        let inputs = directory.appendingPathComponent("public-input", isDirectory: true)
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: false)
        let fixture = inputs.appendingPathComponent("chooser-public.\(image.pathExtension)")
        try FileManager.default.copyItem(at: image, to: fixture)
        ParityFixtureApplication.expectedFile = fixture
        defer { ParityFixtureApplication.expectedFile = nil }
        await ParityVisual.act { library.openImageFile() }
        try await until { host.attachedSheet != nil }
        guard let openPanel = host.attachedSheet as? NSOpenPanel else { throw Failure(message: "Reopened image sheet unavailable") }
        try await ParityFixtureApplication.accept(openPanel)
        try await until { library.store?.items.count == 1 }
        guard let store = library.store, let item = store.items.first,
              let editor = library.smokeImageEditor(for: item.id),
              let window = editor.window, let content = window.contentView,
              let canvas = descendants(content).compactMap({ $0 as? ImageEditorCanvasView }).first,
              let textTool = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == BiscuitLocalization.string("Text") }),
              let save = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == BiscuitLocalization.string("Save") }) else {
            throw Failure(message: "Accepted image did not open a managed editor")
        }
        defer { window.orderOut(nil) }
        guard let managed = store.imageURL(for: item) else { throw Failure(message: "Managed image missing") }
        try require(managed.standardizedFileURL != fixture.standardizedFileURL, "Chooser did not import a managed image")
        textTool.performClick(nil)
        canvas.displayIfNeeded()
        let start = canvas.convert(NSPoint(x: 12 + CGFloat(canvas.original.width) * CGFloat(canvas.zoom) * 0.2,
                                           y: 12 + CGFloat(canvas.original.height) * CGFloat(canvas.zoom) * 0.2), to: nil)
        let end = canvas.convert(NSPoint(x: 12 + CGFloat(canvas.original.width) * CGFloat(canvas.zoom) * 0.5,
                                         y: 12 + CGFloat(canvas.original.height) * CGFloat(canvas.zoom) * 0.4), to: nil)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                clickCount: 1, pressure: 1) else { throw Failure(message: "Editor event unavailable") }
            return event
        }
        canvas.mouseDown(with: try event(.leftMouseDown, start))
        canvas.mouseDragged(with: try event(.leftMouseDragged, end))
        canvas.mouseUp(with: try event(.leftMouseUp, end))
        try require(canvas.annotations.count == 1 && canvas.annotations[0].kind == .text, "Imported image was not editable")
        let expected = try ImageEditorRenderer.flattenedPNG(original: canvas.original, annotations: canvas.annotations)
        try await ParityVisual.record(window, "editor-open-image-managed", in: reports)
        save.performClick(nil)
        try await until { ImageEditorPersistence(dataDirectory: store.dataDirectory).hasSavedDocument(for: item.id) }
        guard let updated = store.items.first(where: { $0.id == item.id }), let output = store.imageURL(for: updated) else {
            throw Failure(message: "Managed edited image missing")
        }
        let outputData = try Data(contentsOf: output)
        try require(outputData == expected, "Managed editor output differs from preview renderer")
        let reopened = try ImageEditorPersistence(dataDirectory: store.dataDirectory).open(itemID: item.id, imageURL: output)
        try require(reopened.document.annotations == canvas.annotations, "Managed editor sidecar did not reopen")
        try outputData.write(to: reports.deletingLastPathComponent().appendingPathComponent("public-managed.png"), options: .atomic)
    }
}
#endif
