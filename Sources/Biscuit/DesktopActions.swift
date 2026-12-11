import AppKit
import ApplicationServices
import Carbon
import IOKit.pwr_mgt

@MainActor
final class LockKeepAwake {
    enum Failure: LocalizedError {
        case permission, assertion, displayAssertion, lockEvent
        var errorDescription: String? {
            switch self {
            case .permission:
                return BiscuitLocalization.string("Allow Biscuit in System Settings › Privacy & Security › Accessibility, then try again.")
            case .assertion:
                return BiscuitLocalization.string("macOS did not allow Biscuit to keep the Mac awake. The screen was not locked.")
            case .displayAssertion:
                return BiscuitLocalization.string("macOS did not allow Biscuit to keep the display awake.")
            case .lockEvent:
                return BiscuitLocalization.string("Biscuit could not send the macOS lock shortcut. Use Control–Command–Q to lock normally.")
            }
        }
    }

    nonisolated static let maximumSeconds: TimeInterval = 3600
    private let preventIdleSleep: (TimeInterval) throws -> () -> Void
    private let preventDisplaySleep: (TimeInterval) throws -> () -> Void
    private let requestLock: () throws -> Void
    private var release: (() -> Void)?
    private var expiration: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private(set) var expiresAt: Date?
    var isActive: Bool { deadline.map { ContinuousClock.now < $0 } ?? false }

    init(preventIdleSleep: @escaping (TimeInterval) throws -> () -> Void,
         preventDisplaySleep: @escaping (TimeInterval) throws -> () -> Void = { _ in throw Failure.displayAssertion },
         requestLock: @escaping () throws -> Void) {
        self.preventIdleSleep = preventIdleSleep
        self.preventDisplaySleep = preventDisplaySleep
        self.requestLock = requestLock
    }

    convenience init() {
        self.init(preventIdleSleep: { seconds in
            var assertion: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithDescription(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                "Biscuit: keep work running after locking" as CFString,
                nil, nil, nil, seconds, kIOPMAssertionTimeoutActionTurnOff as CFString, &assertion
            )
            guard result == kIOReturnSuccess else { throw Failure.assertion }
            return { IOPMAssertionRelease(assertion) }
        }, preventDisplaySleep: { seconds in
            var assertion: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithDescription(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                "Biscuit: keep the display awake" as CFString,
                nil, nil, nil, seconds, kIOPMAssertionTimeoutActionTurnOff as CFString, &assertion
            )
            guard result == kIOReturnSuccess else { throw Failure.displayAssertion }
            return { IOPMAssertionRelease(assertion) }
        }, requestLock: {
            guard CGPreflightPostEventAccess() || CGRequestPostEventAccess(),
                  let source = CGEventSource(stateID: .privateState),
                  let press = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
                  let release = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false) else {
                throw Failure.lockEvent
            }
            press.flags = [.maskControl, .maskCommand]
            release.flags = press.flags
            press.post(tap: .cghidEventTap)
            release.post(tap: .cghidEventTap)
        })
    }

    func lock(seconds: TimeInterval = LockKeepAwake.maximumSeconds) throws {
        if isActive { try requestLock(); return }
        try activate(seconds: seconds, display: false, lock: true)
    }

    func keepAwake(seconds: TimeInterval, display: Bool) throws {
        guard !isActive else { return }
        try activate(seconds: seconds, display: display, lock: false)
    }

    func lockNow() throws { try requestLock() }

    func keepAwakeAndLock(seconds: TimeInterval, display: Bool) throws {
        if isActive { try requestLock(); return }
        try activate(seconds: seconds, display: display, lock: true)
    }

    private func activate(seconds: TimeInterval, display: Bool, lock: Bool) throws {
        cancel()
        let duration = seconds.isFinite ? min(max(seconds, 0.01), Self.maximumSeconds) : Self.maximumSeconds
        let deadline = ContinuousClock.now.advanced(by: .seconds(duration))
        let releaseIdle = try preventIdleSleep(duration)
        var releaseDisplay: (() -> Void)?
        do {
            if display { releaseDisplay = try preventDisplaySleep(duration) }
            if lock { try requestLock() }
        } catch {
            releaseDisplay?()
            releaseIdle()
            throw error
        }
        self.release = { releaseDisplay?(); releaseIdle() }
        self.deadline = deadline
        self.expiresAt = Date().addingTimeInterval(duration)
        expiration = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.cancel()
        }
    }

    func cancel() {
        expiration?.cancel()
        expiration = nil
        deadline = nil
        expiresAt = nil
        let end = release
        release = nil
        end?()
    }
}

@MainActor
final class WindowArrangement: NSObject {
    enum Layout: Int, CaseIterable {
        case left, right, top, bottom, fill, previousDisplay, nextDisplay

        var title: String {
            switch self {
            case .left: return "Left Half"
            case .right: return "Right Half"
            case .top: return "Top Half"
            case .bottom: return "Bottom Half"
            case .fill: return "Maximize"
            case .previousDisplay: return "Previous Display"
            case .nextDisplay: return "Next Display"
            }
        }

        var symbol: String {
            switch self {
            case .left: return "rectangle.lefthalf.filled"
            case .right: return "rectangle.righthalf.filled"
            case .top: return "rectangle.tophalf.filled"
            case .bottom: return "rectangle.bottomhalf.filled"
            case .fill: return "rectangle"
            case .previousDisplay: return "arrow.left.to.line"
            case .nextDisplay: return "arrow.right.to.line"
            }
        }

        func frame(current: CGRect, visible: CGRect, next: CGRect?, fraction: CGFloat = 0.5) -> CGRect? {
            guard visible.width > 0, visible.height > 0 else { return nil }
            let width = floor(visible.width * fraction)
            let height = floor(visible.height * fraction)
            switch self {
            case .left:
                return CGRect(x: visible.minX, y: visible.minY, width: width, height: visible.height)
            case .right:
                return CGRect(x: visible.maxX - (visible.width - floor(visible.width * (1 - fraction))),
                              y: visible.minY, width: visible.width - floor(visible.width * (1 - fraction)), height: visible.height)
            case .top:
                return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: height)
            case .bottom:
                let h = visible.height - floor(visible.height * (1 - fraction))
                return CGRect(x: visible.minX, y: visible.maxY - h, width: visible.width, height: h)
            case .fill:
                return visible
            case .previousDisplay, .nextDisplay:
                guard let next, next.width > 0, next.height > 0 else { return nil }
                let width = min(next.width, max(1, (current.width / visible.width * next.width).rounded()))
                let height = min(next.height, max(1, (current.height / visible.height * next.height).rounded()))
                let x = next.minX + (current.minX - visible.minX) / visible.width * next.width
                let y = next.minY + (current.minY - visible.minY) / visible.height * next.height
                return CGRect(x: min(max(x, next.minX), next.maxX - width),
                              y: min(max(y, next.minY), next.maxY - height), width: width, height: height)
            }
        }
    }

    struct Display {
        let id: UInt32
        let bounds: CGRect
        let visible: CGRect
    }

    struct Target {
        let identity: String
        let axWindow: AXUIElement?
        let frame: () -> CGRect?
        let valid: () -> Bool
        let move: (CGRect) -> Bool

        func matches(_ other: Target) -> Bool {
            guard identity == other.identity else { return false }
            switch (axWindow, other.axWindow) {
            case (nil, nil): return true
            case let (lhs?, rhs?): return CFEqual(lhs, rhs)
            default: return false
            }
        }
    }

    private struct Cycle {
        let target: Target
        let layout: Layout
        let display: Display
        let frame: CGRect
        let index: Int
    }

    private let showError: (String, String) -> Void
    private let captureTarget: (() -> Target?)?
    private let getDisplays: () -> [Display]
    private var target: Target?
    private var targetFrame: CGRect?
    private var cycle: Cycle?
    private var layoutButtons: [NSButton] = []
    private let preview = ArrangementPreview()
    private(set) var window: NSPanel?

    init(showError: @escaping (String, String) -> Void,
         captureTarget: (() -> Target?)? = nil,
         displays: (() -> [Display])? = nil) {
        self.showError = showError
        self.captureTarget = captureTarget
        self.getDisplays = displays ?? Self.currentDisplays
    }

    @discardableResult
    func repeatPaletteShortcut() -> Bool {
        guard window?.isVisible == true else { return false }
        arrange(.left)
        return true
    }

    func performShortcut() {
        if !repeatPaletteShortcut() { show() }
    }

    func show() {
        let captured: Target?
        if let captureTarget {
            captured = captureTarget()
        } else {
            guard AXIsProcessTrusted() else {
                let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(prompt)
                fail("Allow Biscuit in System Settings › Privacy & Security › Accessibility, then try again.")
                return
            }
            captured = Self.captureFocusedWindow()
        }
        guard let captured, captured.valid(), let frame = captured.frame() else {
            cycle = nil
            fail("Focus a standard app window before arranging it.")
            return
        }
        if let cycle, !cycle.target.matches(captured) || cycle.frame != frame { self.cycle = nil }
        target = captured
        targetFrame = frame
        if window == nil { window = makeWindow() }
        guard let window else { return }
        for button in layoutButtons {
            if let layout = Layout(rawValue: button.tag), layout == .nextDisplay || layout == .previousDisplay {
                button.isEnabled = getDisplays().count > 1
            }
        }
        updatePreview(frame)
        BiscuitPresentation.center(window)
        _ = BiscuitPresentation.show(window)
    }

    private func makeWindow() -> NSPanel {
        let panel = ArrangementPanel(contentRect: NSRect(x: 0, y: 0, width: 570, height: 335),
                                     styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = BiscuitLocalization.string("Arrange Window")
        panel.isReleasedWhenClosed = false
        panel.keyAction = { [weak self] layout in self?.arrange(layout) }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let hint = NSTextField(labelWithString: BiscuitLocalization.string("Repeat a direction to cycle ½ → ⅔ → ⅓"))
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(hint)

        func tile(_ layout: Layout, hint: String, width: CGFloat = 112) -> NSStackView {
            let button = NSButton(title: BiscuitLocalization.string(layout.title), target: self, action: #selector(pressed(_:)))
            button.tag = layout.rawValue
            button.bezelStyle = .rounded
            button.image = NSImage(systemSymbolName: layout.symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.toolTip = hint
            button.setAccessibilityHelp(hint)
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
            layoutButtons.append(button)
            let shortcut = NSTextField(labelWithString: hint)
            shortcut.font = .systemFont(ofSize: 10, weight: .medium)
            shortcut.textColor = .secondaryLabelColor
            shortcut.alignment = .center
            let tile = NSStackView(views: [button, shortcut])
            tile.orientation = .vertical
            tile.alignment = .centerX
            tile.spacing = 2
            return tile
        }
        func spacer() -> NSView {
            let view = NSView()
            view.widthAnchor.constraint(equalToConstant: 112).isActive = true
            return view
        }
        func row(_ views: [NSView]) -> NSStackView {
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 4
            return row
        }
        let directions = NSStackView(views: [
            row([spacer(), tile(.top, hint: "↑"), spacer()]),
            row([tile(.left, hint: "⌃⌥A · ←"), tile(.fill, hint: "⌃⌥S · M"), tile(.right, hint: "⌃⌥D · →")]),
            row([spacer(), tile(.bottom, hint: "↓"), spacer()])
        ])
        directions.orientation = .vertical
        directions.spacing = 6
        preview.widthAnchor.constraint(equalToConstant: 164).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 125).isActive = true
        stack.addArrangedSubview(row([directions, preview]))
        let separator = NSBox()
        separator.boxType = .separator
        stack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalToConstant: 530).isActive = true
        stack.addArrangedSubview(row([tile(.previousDisplay, hint: "⌃⌥⌘← · P", width: 172),
                                     tile(.nextDisplay, hint: "⌃⌥⌘→ · N", width: 172)]))
        panel.contentView?.addSubview(stack)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                                         stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                                         stack.topAnchor.constraint(equalTo: content.topAnchor),
                                         stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor)])
        }
        return panel
    }

    @objc private func pressed(_ button: NSButton) {
        guard let layout = Layout(rawValue: button.tag) else { return }
        arrange(layout)
    }

    private func arrange(_ layout: Layout) {
        if (layout == .previousDisplay || layout == .nextDisplay), getDisplays().count < 2 { return }
        guard let target, target.valid(), let frame = target.frame(), frame == targetFrame else {
            cycle = nil
            window?.orderOut(nil)
            fail("The focused window changed. Open Arrange Window again.")
            return
        }
        let screens = getDisplays()
        guard let index = screens.indices.max(by: { Self.overlap(screens[$0].bounds, frame) < Self.overlap(screens[$1].bounds, frame) }),
              Self.overlap(screens[index].bounds, frame) > 0 else {
            cycle = nil
            fail("The focused window is not on an active display.")
            return
        }
        let display = screens[index]
        let isFraction = layout == .left || layout == .right || layout == .top || layout == .bottom
        let previous = cycle
        let cycleIndex = isFraction && previous.map {
            $0.target.matches(target) && $0.layout == layout && $0.display.id == display.id &&
            $0.display.visible == display.visible && $0.frame == frame
        } == true ? ((previous!.index + 1) % 3) : 0
        let destinationIndex = layout == .previousDisplay ? (index + screens.count - 1) % screens.count : (index + 1) % screens.count
        let next = screens.count > 1 ? screens[destinationIndex].visible : nil
        let fractions: [CGFloat] = [0.5, 2.0 / 3.0, 1.0 / 3.0]
        guard let destination = layout.frame(current: frame, visible: display.visible, next: next, fraction: fractions[cycleIndex]),
              target.move(destination), let applied = target.frame() else {
            cycle = nil
            fail("This window could not be moved or sized to fit the requested layout.")
            return
        }
        targetFrame = applied
        updatePreview(applied)
        cycle = isFraction ? Cycle(target: target, layout: layout, display: display, frame: applied, index: cycleIndex) : nil
    }

    private func updatePreview(_ frame: CGRect) {
        let screens = getDisplays()
        guard let display = screens.max(by: { Self.overlap($0.bounds, frame) < Self.overlap($1.bounds, frame) }),
              Self.overlap(display.bounds, frame) > 0 else {
            preview.update(window: nil, in: nil)
            return
        }
        preview.update(window: frame, in: display.visible)
    }

    private static func captureFocusedWindow() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let window = focusedWindow(app) else { return nil }
        let identity = "\(app.processIdentifier):\(CFHash(window))"
        return Target(identity: identity, axWindow: window, frame: { Self.frame(window) }, valid: {
            guard !app.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  let focused = Self.focusedWindow(app) else { return false }
            return CFEqual(focused, window)
        }, move: { Self.setFrame($0, on: window) })
    }

    private static func currentDisplays() -> [Display] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return Display(id: number.uint32Value,
                           bounds: axFrame(screen.frame, primaryMaxY: primary.frame.maxY),
                           visible: axFrame(screen.visibleFrame, primaryMaxY: primary.frame.maxY))
        }
    }

    static func axFrame(_ cocoa: CGRect, primaryMaxY: CGFloat) -> CGRect {
        CGRect(x: cocoa.minX, y: primaryMaxY - cocoa.maxY, width: cocoa.width, height: cocoa.height)
    }

    private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private func fail(_ message: String) {
        showError(BiscuitLocalization.string("Cannot arrange window"), BiscuitLocalization.string(message))
    }

    private static func focusedWindow(_ app: NSRunningApplication) -> AXUIElement? {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole) == .success,
              subrole as? String == kAXStandardWindowSubrole else { return nil }
        return window
    }

    private static func frame(_ window: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions), point.x.isFinite, point.y.isFinite,
              dimensions.width.isFinite, dimensions.height.isFinite, dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private static func setFrame(_ frame: CGRect, on window: AXUIElement) -> Bool {
        var positionSettable = DarwinBoolean(false)
        var sizeSettable = DarwinBoolean(false)
        let position = kAXPositionAttribute as CFString
        let size = kAXSizeAttribute as CFString
        guard AXUIElementIsAttributeSettable(window, position, &positionSettable) == .success, positionSettable.boolValue,
              AXUIElementIsAttributeSettable(window, size, &sizeSettable) == .success, sizeSettable.boolValue else { return false }
        var origin = frame.origin
        var dimensions = frame.size
        guard let point = AXValueCreate(.cgPoint, &origin), let length = AXValueCreate(.cgSize, &dimensions) else { return false }
        guard let original = Self.frame(window) else { return false }
        let resize = original.size != frame.size
        if resize, AXUIElementSetAttributeValue(window, size, length) != .success {
            var oldSize = original.size
            var oldOrigin = original.origin
            if let restore = AXValueCreate(.cgSize, &oldSize) { _ = AXUIElementSetAttributeValue(window, size, restore) }
            if let restore = AXValueCreate(.cgPoint, &oldOrigin) { _ = AXUIElementSetAttributeValue(window, position, restore) }
            return false
        }
        if AXUIElementSetAttributeValue(window, position, point) == .success,
           let applied = Self.frame(window), abs(applied.minX - frame.minX) <= 1,
           abs(applied.minY - frame.minY) <= 1, abs(applied.width - frame.width) <= 1,
           abs(applied.height - frame.height) <= 1 { return true }
        var oldSize = original.size
        var oldOrigin = original.origin
        if resize, let restore = AXValueCreate(.cgSize, &oldSize) { _ = AXUIElementSetAttributeValue(window, size, restore) }
        if let restore = AXValueCreate(.cgPoint, &oldOrigin) { _ = AXUIElementSetAttributeValue(window, position, restore) }
        return false
    }
}

@MainActor
private final class ArrangementPreview: NSView {
    private var windowFrame: CGRect?
    private var workArea: CGRect?
    override var isFlipped: Bool { true }

    func update(window: CGRect?, in workArea: CGRect?) {
        windowFrame = window
        self.workArea = workArea
        setAccessibilityLabel(BiscuitLocalization.string(window == nil ? "No window preview" : "Window position on display"))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let display = bounds.insetBy(dx: 4, dy: 12)
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: display, xRadius: 7, yRadius: 7).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: display, xRadius: 7, yRadius: 7).stroke()
        guard let frame = windowFrame, let area = workArea, area.width > 0, area.height > 0 else { return }
        let clipped = frame.intersection(area)
        guard !clipped.isNull, !clipped.isEmpty else { return }
        let content = display.insetBy(dx: 5, dy: 5)
        let rect = NSRect(x: content.minX + (clipped.minX - area.minX) / area.width * content.width,
                          y: content.minY + (clipped.minY - area.minY) / area.height * content.height,
                          width: clipped.width / area.width * content.width,
                          height: clipped.height / area.height * content.height)
        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        NSColor.controlAccentColor.setStroke()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).stroke()
    }
}

@MainActor
private final class ArrangementPanel: NSPanel {
    var keyAction: ((WindowArrangement.Layout) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { super.sendEvent(event); return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        let layout: WindowArrangement.Layout?
        if flags == [.control, .option] {
            switch code {
            case kVK_ANSI_A: layout = .left
            case kVK_ANSI_D: layout = .right
            case kVK_ANSI_S: layout = .fill
            default: layout = nil
            }
        } else if flags == [.control, .option, .command] {
            switch code {
            case kVK_LeftArrow: layout = .previousDisplay
            case kVK_RightArrow: layout = .nextDisplay
            default: layout = nil
            }
        } else if flags.isEmpty {
            switch code {
            case kVK_LeftArrow: layout = .left
            case kVK_RightArrow: layout = .right
            case kVK_UpArrow: layout = .top
            case kVK_DownArrow: layout = .bottom
            case kVK_ANSI_M: layout = .fill
            case kVK_ANSI_P: layout = .previousDisplay
            case kVK_ANSI_N: layout = .nextDisplay
            case kVK_Escape:
                orderOut(nil)
                return
            default: layout = nil
            }
        } else {
            layout = nil
        }
        if let layout {
            keyAction?(layout)
        } else {
            super.sendEvent(event)
        }
    }
}

@MainActor
final class LockAwakeControls: NSObject, NSWindowDelegate {
    private let power: LockKeepAwake
    private(set) var window: NSWindow?
    private let status = NSTextField(wrappingLabelWithString: "")
    private let displayOption = NSButton(checkboxWithTitle: BiscuitLocalization.string("Keep the display on"), target: nil, action: nil)
    private let shortcutOption = NSButton(checkboxWithTitle: BiscuitLocalization.string("Keep awake when using the lock shortcut"), target: nil, action: nil)
    private let duration = NSPopUpButton()
    private var startButton: NSButton?
    private var combinedButton: NSButton?
    private var stopButton: NSButton?
    private var timer: Timer?
    private var lastError: String?

    init(power: LockKeepAwake) {
        self.power = power
    }

    func performShortcut() {
        do {
            lastError = nil
            if shortcutOption.state == .on {
                try power.keepAwakeAndLock(seconds: seconds, display: displayOption.state == .on)
            } else {
                try power.lockNow()
            }
            refresh()
        } catch {
            lastError = error.localizedDescription
            show()
        }
    }

    func show() {
        if window == nil { window = makeWindow() }
        refresh()
        guard let window else { return }
        BiscuitPresentation.center(window)
        _ = BiscuitPresentation.show(window)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func makeWindow() -> NSWindow {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 365),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = BiscuitLocalization.string("Lock & Keep Awake")
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let description = NSTextField(wrappingLabelWithString: BiscuitLocalization.string("Keep work running for a limited time, with or without locking your Mac. macOS handles locking and unlocking."))
        stack.addArrangedSubview(description)
        description.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true
        duration.addItems(withTitles: ["15 minutes", "30 minutes", "1 hour"].map { BiscuitLocalization.string($0) })
        duration.selectItem(at: 2)
        stack.addArrangedSubview(duration)
        stack.addArrangedSubview(displayOption)
        stack.addArrangedSubview(shortcutOption)
        let start = NSButton(title: BiscuitLocalization.string("Keep Awake"), target: self, action: #selector(start(_:)))
        let combined = NSButton(title: BiscuitLocalization.string("Keep Awake & Lock"), target: self, action: #selector(startAndLock(_:)))
        let lock = NSButton(title: BiscuitLocalization.string("Lock Screen"), target: self, action: #selector(lockNow(_:)))
        let stop = NSButton(title: BiscuitLocalization.string("Stop Keeping Awake"), target: self, action: #selector(stop(_:)))
        startButton = start
        combinedButton = combined
        stopButton = stop
        let firstRow = NSStackView(views: [start, combined])
        firstRow.orientation = .horizontal
        firstRow.spacing = 8
        let secondRow = NSStackView(views: [lock, stop])
        secondRow.orientation = .horizontal
        secondRow.spacing = 8
        stack.addArrangedSubview(firstRow)
        stack.addArrangedSubview(secondRow)
        status.textColor = .secondaryLabelColor
        stack.addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true
        panel.contentView?.addSubview(stack)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                                         stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                                         stack.topAnchor.constraint(equalTo: content.topAnchor),
                                         stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor)])
        }
        return panel
    }

    private var seconds: TimeInterval {
        ([900, 1800, 3600] as [TimeInterval])[max(0, min(duration.indexOfSelectedItem, 2))]
    }

    private func perform(_ action: () throws -> Void) {
        do {
            lastError = nil
            try action()
            refresh()
        } catch {
            lastError = error.localizedDescription
            refresh()
        }
    }

    @objc private func start(_ sender: Any?) {
        perform { try power.keepAwake(seconds: seconds, display: displayOption.state == .on) }
    }

    @objc private func startAndLock(_ sender: Any?) {
        perform { try power.keepAwakeAndLock(seconds: seconds, display: displayOption.state == .on) }
    }

    @objc private func lockNow(_ sender: Any?) {
        perform { try power.lockNow() }
    }

    @objc private func stop(_ sender: Any?) {
        lastError = nil
        power.cancel()
        refresh()
    }

    private func refresh() {
        let active = power.isActive
        duration.isEnabled = !active
        displayOption.isEnabled = !active
        startButton?.isEnabled = !active
        combinedButton?.isEnabled = !active
        stopButton?.isEnabled = active
        if let lastError {
            status.stringValue = lastError
        } else if active, let expiry = power.expiresAt {
            let remaining = max(0, Int(ceil(expiry.timeIntervalSinceNow / 60)))
            status.stringValue = BiscuitLocalization.format("Keeping awake · %d min remaining · ends at %@", arguments: [remaining, expiry.formatted(date: .omitted, time: .shortened)])
        } else {
            status.stringValue = BiscuitLocalization.string("Not keeping awake")
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
}
