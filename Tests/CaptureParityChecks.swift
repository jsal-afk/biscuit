#if BISCUIT_SMOKE
import AppKit
import ImageIO
import ScreenCaptureKit

@MainActor
enum CaptureParityChecks {
    private struct Failure: Error { let message: String }

    static func run(image: URL, reports: URL) async throws {
        guard let screen = BiscuitPresentation.qaScreen(),
              let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let fixture = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure(message: "Public capture fixture or QA display unavailable")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("biscuit-capture-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("org.biscuit.capture-parity.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let defaults = BiscuitPreferences.defaults
        let prior = defaults.object(forKey: "capture.cornerThumbnails")
        defer {
            if let prior { defaults.set(prior, forKey: "capture.cornerThumbnails") }
            else { defaults.removeObject(forKey: "capture.cornerThumbnails") }
        }
        var captured: [URL] = []
        var edited: URL?
        let controller = CaptureController(onText: { _ in }, onImage: { captured.append($0) },
                                           onCopiedText: { _ in }, onCopiedImage: { _ in },
                                           onEditImage: { edited = $0 })
        controller.setCornerThumbnailsEnabled(true)
        controller.smokePasteboard = pasteboard
        controller.smokeStore = { data in
            let destination = root.appendingPathComponent("\(UUID().uuidString).png")
            try data.write(to: destination)
            return destination
        }
        var frame = fixture
        controller.smokeFrameSource = { _, _ in frame }
        let height = min(480, floor(screen.visibleFrame.height / 2))
        let fixtureWindow = NSPanel(contentRect: NSRect(x: screen.visibleFrame.minX + 80, y: screen.visibleFrame.minY + 80,
                                                       width: height * CGFloat(fixture.width) / CGFloat(fixture.height), height: height),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        fixtureWindow.hasShadow = false
        fixtureWindow.isReleasedWhenClosed = false
        let imageView = NSImageView(frame: fixtureWindow.contentView?.bounds ?? .zero)
        imageView.image = NSImage(cgImage: fixture, size: NSSize(width: CGFloat(fixture.width), height: CGFloat(fixture.height)))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        fixtureWindow.contentView = imageView
        guard BiscuitPresentation.show(fixtureWindow) else { throw Failure(message: "Fixture window unavailable") }
        defer { fixtureWindow.close(); controller.smokeShelf?.smokeCloseAll() }
        try await ParityVisual.record(fixtureWindow, "capture-source", in: reports)
        if #available(macOS 14.4, *) {
            do {
                let content = try await SCShareableContent.currentProcess
                if let owned = content.windows.first(where: { $0.windowID == CGWindowID(fixtureWindow.windowNumber) && $0.owningApplication?.processID == getpid() }) {
                    let filter = SCContentFilter(desktopIndependentWindow: owned)
                    controller.smokeFrameSource = { area, _ in
                        guard area == .zero || area == fixtureWindow.frame else { throw Failure(message: "Selected area is outside the public fixture") }
                        do {
                            let config = SCStreamConfiguration()
                            let scale = fixtureWindow.backingScaleFactor
                            config.width = Int((fixtureWindow.frame.width * scale).rounded())
                            config.height = Int((fixtureWindow.frame.height * scale).rounded())
                            config.showsCursor = false; config.ignoreShadowsSingleWindow = true
                            let captured = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                            print("Capture parity acquisition: owned fixture window via ScreenCaptureKit, \(captured.width)×\(captured.height)")
                            return captured
                        } catch {
                            print("Capture parity acquisition: owned-window capture unavailable (\(error)); using public injected frame")
                            return frame
                        }
                    }
                } else {
                    print("Capture parity acquisition: owned fixture absent from current-process content; using public injected frame")
                }
            } catch {
                print("Capture parity acquisition: current-process content unavailable (\(error)); using public injected frame")
            }
        } else {
            print("Capture parity acquisition: macOS before 14.4; using public injected frame")
        }
        guard let ownedSource = controller.smokeFrameSource else { throw Failure(message: "Public frame source unavailable") }

        controller.selectImage()
        guard let overlay = controller.smokeSelectionWindow else { throw Failure(message: "No region selection window") }
        let region = overlay.convertFromScreen(fixtureWindow.frame)
        try dragSelection(controller, from: region.origin, to: NSPoint(x: region.maxX, y: region.maxY))
        try await until { captured.count == 1 }
        guard let shelf = controller.smokeShelf else { throw Failure(message: "Capture did not create shelf") }
        let data = try Data(contentsOf: captured[0])
        try require(pasteboard.data(forType: .png) == data, "Capture output was not copied to the named pasteboard")
        guard let decoded = CGImageSourceCreateWithData(data as CFData, nil),
              let result = CGImageSourceCreateImageAtIndex(decoded, 0, nil), result.width >= 64, result.height >= 128,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure(message: "Unmeasurable region capture") }
        // Compare flat band interiors, not anti-aliased letters. The compositor returns Display P3.
        func samples(_ image: CGImage) throws -> CGContext {
            guard let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw Failure(message: "No sRGB sampling context")
            }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return context
        }
        let reference = try samples(fixture), acquired = try samples(result)
        try withExtendedLifetime((reference, acquired)) {
            let a = reference.data!.assumingMemoryBound(to: UInt8.self), b = acquired.data!.assumingMemoryBound(to: UInt8.self)
            for row in stride(from: 1, to: 16, by: 2) {
                for component in 0..<3 {
                    let i = row * 64 + component
                    try require(abs(Int(a[i]) - Int(b[i])) <= 4, "Region capture did not preserve public band \(row / 2 + 1)")
                }
            }
        }
        try await ParityVisual.record(shelf.smokeShelfWindow, "capture-corner", in: reports)
        for appearance in ["light", "dark"] {
            try checkPortraitThumbnail(reports.appendingPathComponent("capture-corner-\(appearance).png"),
                                       aspect: CGFloat(fixture.width) / CGFloat(fixture.height))
        }
        shelf.smokeClickThumbnail()
        try require(shelf.smokePreviewWindow.isVisible, "Thumbnail did not open preview")
        try await ParityVisual.record(shelf.smokePreviewWindow, "capture-preview", in: reports)
        shelf.smokePreviewButton("Copy")
        try require(pasteboard.data(forType: .png) == data, "Preview copy differs")
        shelf.smokePreviewButton("Edit")
        try require(edited == captured[0], "Edit did not target the captured image")
        shelf.smokePreviewButton("Pin")
        guard let pin = shelf.smokePinnedWindows.first else { throw Failure(message: "Pin did not open") }
        try require(pin.level == .floating && pin.styleMask.contains(.resizable), "Pin is not floating and resizable")
        try await ParityVisual.record(pin, "capture-pin", in: reports)
        pin.performClose(nil)
        try require(shelf.smokePinnedWindows.isEmpty, "Pin did not close")
        shelf.smokePreviewWindow.cancelOperation(nil)
        try require(!shelf.smokePreviewWindow.isVisible, "Preview did not close")

        controller.smokeFrameSource = { _, _ in frame }
        controller.selectScrollingImage()
        try dragSelection(controller, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 240, y: 210))
        try await until { controller.smokeScrollingSession != nil }
        guard let session = controller.smokeScrollingSession, let hud = session.smokeWindow else { throw Failure(message: "Scrolling controls unavailable") }
        try await ParityVisual.record(hud, "capture-scroll-ready", in: reports)
        frame = try bandFrame(offset: 0)
        session.smokePressStart()
        try await until { session.smokeSections == 1 }
        try await ParityVisual.record(hud, "capture-scroll-active", in: reports)
        frame = try bandFrame(offset: 80)
        session.smokeRequestFrame()
        try await until { session.smokeSections == 2 }
        session.smokePressDone()
        try await until { captured.count == 2 }
        try require(controller.smokeScrollingSession == nil, "Done did not close scrolling controls")
        try await ParityVisual.record(shelf.smokeShelfWindow, "capture-scroll-result", in: reports)

        controller.selectScrollingImage()
        try dragSelection(controller, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 240, y: 210))
        try await until { controller.smokeScrollingSession != nil }
        controller.smokeScrollingSession?.smokePressCancel()
        try require(controller.smokeScrollingSession == nil && captured.count == 2, "Cancel saved an image")

        let fixtureID = CGWindowID(fixtureWindow.windowNumber)
        controller.smokeTargetWindows = [.init(id: fixtureID, frame: fixtureWindow.frame)]
        var targetImage: CGImage?
        var chosenIDs: [CGWindowID?] = []
        frame = fixture
        controller.smokeTargetFrameSource = { id in
            chosenIDs.append(id)
            if id == fixtureID {
                let acquired = try await ownedSource(.zero, [])
                targetImage = acquired
                print("Capture parity window target: owned fixture; acquisition mode logged above")
                return acquired
            }
            guard id == nil else { throw Failure(message: "Unexpected window selected") }
            print("Capture parity full display target: public injected frame")
            targetImage = fixture
            return fixture
        }
        controller.selectWindowImage()
        let firstAim = try aimAtFixture(controller, fixtureWindow: fixtureWindow)
        try await ParityVisual.record(firstAim.window, "capture-window-aim", in: reports)
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: firstAim.window.windowNumber, context: nil,
                                             characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                             isARepeat: false, keyCode: 53) else {
            throw Failure(message: "Could not create local Escape event")
        }
        firstAim.window.keyDown(with: escape)
        try require(controller.smokeSelectionWindow == nil && chosenIDs.isEmpty && captured.count == 2,
                    "Escape must cancel window aiming without capture")
        controller.selectWindowImage()
        let secondAim = try aimAtFixture(controller, fixtureWindow: fixtureWindow)
        secondAim.view.mouseDown(with: secondAim.event)
        try await until { captured.count == 3 }
        try require(chosenIDs.count == 1 && chosenIDs[0] == fixtureID, "Window aim selected the wrong target")
        guard let windowImage = targetImage else { throw Failure(message: "Window target did not acquire a frame") }
        let windowData = try Data(contentsOf: captured[2])
        try require(windowData == CaptureScreenImage.pngData(from: windowImage) &&
                    pasteboard.data(forType: .png) == windowData, "Window target output differs from its acquired frame")

        controller.selectDisplayImage()
        try await until { captured.count == 4 }
        try require(chosenIDs.count == 2 && chosenIDs[1] == nil, "Full display did not dispatch directly")
        let displayData = try Data(contentsOf: captured[3])
        try require(displayData == CaptureScreenImage.pngData(from: fixture) &&
                    pasteboard.data(forType: .png) == displayData, "Full display output differs from the injected public frame")
        try require(controller.smokeSelectionWindow == nil, "Full display unexpectedly opened a target chooser")
        print("PASS capture: area, preview/copy/edit/pin/close, scroll Done/Cancel, window aim/Escape/reopen and injected display bytes")
        shelf.smokeClickThumbnail()
        try require(shelf.smokePreviewWindow.isVisible && shelf.smokePreviewData == displayData, "Latest capture did not reopen in preview")
        try await savePreview(shelf, expected: displayData, in: root, receipt: reports.deletingLastPathComponent().appendingPathComponent("public-export.png"))
    }

    private static func checkPortraitThumbnail(_ url: URL, aspect: CGFloat) throws {
        guard let pixels = NSBitmapImageRep(data: try Data(contentsOf: url)) else { throw Failure(message: "No shelf pixels") }
        func color(_ x: Int, _ y: Int) -> NSColor? { pixels.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) }
        func isBand(_ x: Int, _ y: Int) -> Bool {
            guard let c = color(x, y), c.alphaComponent > 0.5 else { return false }
            return max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent) > 0.14
        }
        // The public portrait has saturated bands against a neutral shelf. Measure its painted extent.
        let columns = 0..<pixels.pixelsWide, rows = 0..<pixels.pixelsHigh, mid = pixels.pixelsHigh / 2
        guard let left = columns.first(where: { isBand($0, mid) }), let right = columns.last(where: { isBand($0, mid) }) else {
            throw Failure(message: "Portrait missing from shelf")
        }
        let x = left + (right - left) / 10
        guard let top = rows.first(where: { isBand(x, $0) }), let bottom = rows.last(where: { isBand(x, $0) }),
              let first = color(x, top + (bottom - top) / 32), let last = color(x, bottom - (bottom - top) / 32) else {
            throw Failure(message: "Portrait bands missing from shelf")
        }
        try require(abs(CGFloat(right - left + 1) - CGFloat(bottom - top + 1) * aspect) <= 3, "Shelf stretched the portrait")
        try require(first.redComponent > first.blueComponent && last.blueComponent > last.redComponent, "Shelf inverted the portrait")
    }

    private static func savePreview(_ shelf: CaptureThumbnailShelf, expected data: Data, in root: URL, receipt: URL) async throws {
        let exported = root.appendingPathComponent("public-export.png")
        let cancelled = root.appendingPathComponent("discarded-export.png")
        ParityFixtureApplication.expectedFile = cancelled
        defer { ParityFixtureApplication.expectedFile = nil }
        await ParityVisual.act { shelf.smokePreviewButton("Save…") }
        try await until { shelf.smokePreviewWindow.attachedSheet != nil }
        guard let save = shelf.smokePreviewWindow.attachedSheet as? NSSavePanel else { throw Failure(message: "Save sheet unavailable") }
        await ParityVisual.act { save.cancel(nil) }
        try await until { shelf.smokePreviewWindow.attachedSheet == nil }
        try require(!FileManager.default.fileExists(atPath: cancelled.path), "Cancel exported capture data")
        ParityFixtureApplication.expectedFile = exported
        await ParityVisual.act { shelf.smokePreviewButton("Save…") }
        try await until { shelf.smokePreviewWindow.attachedSheet != nil }
        guard let acceptedSave = shelf.smokePreviewWindow.attachedSheet as? NSSavePanel else { throw Failure(message: "Second save sheet unavailable") }
        try await ParityFixtureApplication.accept(acceptedSave)
        try await until { FileManager.default.fileExists(atPath: exported.path) }
        let output = try Data(contentsOf: exported)
        try require(output == data, "Save sheet export bytes differ")
        try output.write(to: receipt, options: .atomic)
    }

    private static func aimAtFixture(_ controller: CaptureController, fixtureWindow: NSWindow) throws
        -> (window: NSWindow, view: CaptureWindowAimView, event: NSEvent) {
        guard let overlay = controller.smokeSelectionWindow, let view = overlay.contentView as? CaptureWindowAimView else {
            throw Failure(message: "Window aiming overlay unavailable")
        }
        let point = overlay.convertPoint(fromScreen: NSPoint(x: fixtureWindow.frame.midX, y: fixtureWindow.frame.midY))
        guard let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: overlay.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 0, pressure: 0),
              let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: overlay.windowNumber, context: nil,
                                            eventNumber: 2, clickCount: 1, pressure: 1) else {
            throw Failure(message: "Could not create local aiming events")
        }
        view.mouseMoved(with: move)
        try require(view.smokeHighlightedID == CGWindowID(fixtureWindow.windowNumber), "Hover did not highlight the fixture window")
        return (overlay, view, click)
    }

    private static func dragSelection(_ controller: CaptureController, from: NSPoint, to: NSPoint) throws {
        guard let window = controller.smokeSelectionWindow, let view = window.contentView as? CaptureSelectionOverlayView else {
            throw Failure(message: "Selection overlay unavailable")
        }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            guard let result = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                 clickCount: 1, pressure: 1) else { throw Failure(message: "Could not create local mouse event") }
            return result
        }
        view.mouseDown(with: try event(.leftMouseDown, from))
        view.mouseDragged(with: try event(.leftMouseDragged, to))
        view.mouseUp(with: try event(.leftMouseUp, to))
    }

    private static func until(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw Failure(message: "Timed out waiting for capture state")
    }

    private static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw Failure(message: message) }
    }

    private static func bandFrame(offset: Int) throws -> CGImage {
        let width = 192, height = 240
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let row = y + offset
            for x in 0..<width {
                let i = (y * width + x) * 4
                bytes[i] = UInt8(24 + ((row / 120) * 27) % 208)
                bytes[i + 1] = UInt8(20 + row % 220)
                bytes[i + 2] = ((x / 5 + row / 6) & 1) == 0 ? 32 : 220
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure(message: "Could not create scrolling fixture")
        }
        return image
    }
}
#endif
