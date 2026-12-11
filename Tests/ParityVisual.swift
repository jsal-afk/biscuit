#if BISCUIT_SMOKE
import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
#if BISCUIT_BEFORE_PARITY
@testable import BiscuitBefore
#endif

@MainActor
enum ParityVisual {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// Send modal UI actions from a native run-loop callback after the Swift task yields.
    static func act<T>(_ action: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.common, .modalPanel, .eventTracking]) {
                MainActor.assumeIsolated { continuation.resume(returning: action()) }
            }
        }
    }

    /// Only capture the requested fixture window. Never use a display-wide image as a fallback.
    static func record(_ window: NSWindow, _ name: String, in directory: URL, waitForOpaqueInterior: Bool = false) async throws {
        guard let screen = BiscuitPresentation.qaScreen(), window.isVisible,
              screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(window.frame),
              NSApp.windows.contains(where: { $0 === window }), let view = window.contentView else {
            throw Failure("\(name): fixture window not visible within the designated display")
        }
        let old = window.appearance
        defer { window.appearance = old }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            view.needsDisplay = true; view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            var method = "AppKit content view"
            let url = directory.appendingPathComponent("\(name)-\(suffix).png")
            var bitmap: CGImage?
            if #available(macOS 14.4, *) {
                if let content = try? await SCShareableContent.currentProcess,
                   let own = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }) {
                    let filter = SCContentFilter(desktopIndependentWindow: own)
                    let config = SCStreamConfiguration(); config.showsCursor = false; config.ignoreShadowsSingleWindow = true
                    config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
                    config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
                    let attempts = waitForOpaqueInterior ? 12 : 1
                    for attempt in 0..<attempts {
                        guard let captured = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { break }
                        if waitForOpaqueInterior {
                            // AppKit's order-in animation can return a correctly sized, almost invisible window.
                            let center = CGRect(x: captured.width / 2, y: captured.height / 2, width: 1, height: 1)
                            let alpha = captured.cropping(to: center).flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: 0, y: 0)?.alphaComponent }
                            if (alpha ?? 0) < 0.95 {
                                guard attempt + 1 < attempts else { throw Failure("\(name): window interior did not become opaque") }
                                try await Task.sleep(for: .milliseconds(100))
                                continue
                            }
                        }
                        bitmap = captured
                        method = "ScreenCaptureKit: owned single window"
                        break
                    }
                }
            }
            if bitmap == nil, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
                bitmap = rep.cgImage
            }
            guard let bitmap, let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw Failure("\(name): no fixture-window pixels") }
            CGImageDestinationAddImage(dest, bitmap, nil)
            guard CGImageDestinationFinalize(dest) else { throw Failure("\(name): writing PNG failed") }
            let descriptions = controls(view)
            let data = try JSONSerialization.data(withJSONObject: ["state": name, "appearance": suffix, "capture": method, "width": bitmap.width, "height": bitmap.height, "controls": descriptions], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url.deletingPathExtension().appendingPathExtension("json"), options: .atomic)
        }
    }

    private static func controls(_ view: NSView) -> [[String: Any]] {
        guard !view.isHidden else { return [] }
        var result: [[String: Any]] = []
        if let control = view as? NSControl {
            var item: [String: Any] = ["type": String(describing: type(of: control)), "enabled": control.isEnabled]
            if let id = control.identifier?.rawValue { item["id"] = id }
            let frame = control.convert(control.bounds, to: nil)
            item["frame"] = [frame.minX, frame.minY, frame.width, frame.height]
            if let text = control as? NSTextField, !text.isEditable, !(text is NSSecureTextField) { item["label"] = text.stringValue }
            if let hint = control.toolTip { item["help"] = hint }
            if let button = control as? NSButton { item["title"] = button.title }
            if let tabs = control as? NSSegmentedControl { item["segments"] = (0..<tabs.segmentCount).map { tabs.label(forSegment: $0) ?? "" }; item["selected"] = tabs.selectedSegment }
            result.append(item)
        }
        for child in view.subviews { result.append(contentsOf: controls(child)) }
        return result
    }
}
#endif
