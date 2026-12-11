#if BISCUIT_SMOKE
import AppKit
import Carbon

@MainActor
enum DesktopParityChecks {
    private struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(reason: message) }
    }

    private static func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(views)
    }

    private static func button(_ title: String, in window: NSWindow) throws -> NSButton {
        guard let content = window.contentView,
              let result = views(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else {
            throw Failure(reason: "Missing desktop control: \(title)")
        }
        return result
    }

    private static func key(_ code: Int, in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws {
        let arrows = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
        let modifiers: NSEvent.ModifierFlags = arrows.contains(code) ? flags.union([.function, .numericPad]) : flags
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil,
                                           characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                           keyCode: UInt16(code)) else {
            throw Failure(reason: "Could not make local key event")
        }
        window.sendEvent(event)
    }

    static func run(image: URL, reports: URL) async throws {
        guard BiscuitPresentation.qaScreen() != nil else { throw Failure(reason: "Desktop checks require the guarded QA display") }
        _ = image
        try await arrangement(reports: reports)
        try await power(reports: reports)
    }

    private static func arrangement(reports: URL) async throws {
        let fixture = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        fixture.title = "Desktop layout fixture"
        fixture.isReleasedWhenClosed = false
        BiscuitPresentation.center(fixture)
        try require(BiscuitPresentation.show(fixture), "Fixture window could not be shown")
        defer { fixture.orderOut(nil) }

        let first = WindowArrangement.Display(id: 10, bounds: CGRect(x: -1400, y: -200, width: 1400, height: 900),
                                              visible: CGRect(x: -1380, y: -170, width: 1361, height: 821))
        let second = WindowArrangement.Display(id: 20, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                               visible: CGRect(x: 20, y: 40, width: 960, height: 720))
        var displays = [first, second]
        var virtualFrame = CGRect(x: -1300, y: -100, width: 400, height: 300)
        var identity = "fixture-a"
        var valid = true
        var moveFails = false
        var failures: [String] = []
        let arrangement = WindowArrangement(showError: { _, message in failures.append(message) }, captureTarget: {
            let capturedIdentity = identity
            return WindowArrangement.Target(identity: capturedIdentity, axWindow: nil, frame: { virtualFrame },
                                            valid: { valid && identity == capturedIdentity }, move: { destination in
                if moveFails { return false }
                virtualFrame = destination
                return true
            })
        }, displays: { displays })
        try require(!arrangement.repeatPaletteShortcut(), "Hidden palette consumed its global shortcut")
        arrangement.show()
        guard let panel = arrangement.window else { throw Failure(reason: "Layout palette missing") }
        defer { panel.orderOut(nil) }
        try await ParityVisual.record(panel, "desktop-layout-enabled", in: reports, waitForOpaqueInterior: true)
        try require(arrangement.repeatPaletteShortcut(), "Visible palette did not consume its global shortcut")
        try require(virtualFrame == WindowArrangement.Layout.left.frame(current: virtualFrame, visible: first.visible, next: nil), "Left keyboard action failed")
        try key(kVK_Escape, in: panel)
        arrangement.show()
        try key(kVK_LeftArrow, in: panel)
        try require(virtualFrame.width == floor(first.visible.width * 2 / 3), "Repeated left did not choose two thirds")
        try key(kVK_LeftArrow, in: panel)
        try require(virtualFrame.width == floor(first.visible.width / 3), "Third left did not choose one third")
        try key(kVK_LeftArrow, in: panel)
        try require(virtualFrame.width == floor(first.visible.width / 2), "Fourth left did not wrap to half")
        try button("Top Half", in: panel).performClick(nil)
        try require(virtualFrame.minY == first.visible.minY && virtualFrame.height == floor(first.visible.height / 2), "Top button used wrong AX origin")
        try button("Bottom Half", in: panel).performClick(nil)
        try require(virtualFrame.maxY == first.visible.maxY, "Bottom button did not anchor to bottom")
        try key(kVK_RightArrow, in: panel)
        try require(virtualFrame.maxX == first.visible.maxX, "Right keyboard action failed")
        let referenceChord: NSEvent.ModifierFlags = [.control, .option]
        try key(kVK_ANSI_A, in: panel, flags: referenceChord)
        try require(virtualFrame.minX == first.visible.minX && virtualFrame.width == floor(first.visible.width / 2),
                    "Reference left chord failed")
        try key(kVK_ANSI_D, in: panel, flags: referenceChord)
        try key(kVK_ANSI_D, in: panel, flags: referenceChord)
        try key(kVK_ANSI_D, in: panel, flags: referenceChord)
        try require(abs(virtualFrame.width / first.visible.width - 1.0 / 3.0) < 0.002 &&
                    virtualFrame.maxX == first.visible.maxX, "Reference right chord did not cycle to the right third")
        try key(kVK_RightArrow, in: panel, flags: [.control, .option, .command])
        try require(abs(virtualFrame.width / second.visible.width - 1.0 / 3.0) < 0.002 &&
                    abs(virtualFrame.maxX - second.visible.maxX) < 1 &&
                    abs(virtualFrame.minY - second.visible.minY) < 1 &&
                    abs(virtualFrame.height - second.visible.height) < 1,
                    "Display chord did not preserve the proportional right-third layout")
        try await ParityVisual.record(panel, "desktop-layout-right-third-next", in: reports, waitForOpaqueInterior: true)
        try key(kVK_LeftArrow, in: panel, flags: [.control, .option, .command])
        try require(abs(virtualFrame.maxX - first.visible.maxX) < 1, "Previous-display chord did not return the right-third window")
        try key(kVK_ANSI_S, in: panel, flags: referenceChord)
        try require(virtualFrame == first.visible, "Reference maximize chord failed")
        try button("Maximize", in: panel).performClick(nil)
        try require(virtualFrame == first.visible, "Maximize did not use the work area")
        try button("Next Display", in: panel).performClick(nil)
        try require(second.visible.contains(virtualFrame), "Next display did not fit its visible area")
        try button("Previous Display", in: panel).performClick(nil)
        try require(first.visible.contains(virtualFrame), "Previous display did not return to the first display")
        try key(kVK_UpArrow, in: panel)
        try require(virtualFrame.minY == first.visible.minY, "Up arrow did not place the window at the top")
        try key(kVK_DownArrow, in: panel)
        try require(virtualFrame.maxY == first.visible.maxY, "Down arrow did not place the window at the bottom")
        try key(kVK_LeftArrow, in: panel)
        virtualFrame.origin.x += 5
        let changed = virtualFrame
        try key(kVK_LeftArrow, in: panel)
        try require(virtualFrame == changed && !failures.isEmpty, "External geometry change was not rejected")
        arrangement.show()
        try key(kVK_LeftArrow, in: panel)
        try require(virtualFrame.width == floor(first.visible.width / 2), "External change did not reset cycle")
        identity = "fixture-b"
        let beforeStale = virtualFrame
        try key(kVK_RightArrow, in: panel)
        try require(virtualFrame == beforeStale, "Changed target was moved")
        arrangement.show()
        try key(kVK_LeftArrow, in: panel)
        try require(virtualFrame.width == floor(first.visible.width / 2), "Target change did not reset cycle")
        moveFails = true
        let beforeFailure = virtualFrame
        try button("Top Half", in: panel).performClick(nil)
        try require(virtualFrame == beforeFailure, "Failed move changed fixture geometry")
        moveFails = false
        displays = [first]
        arrangement.show()
        let next = try button("Next Display", in: panel)
        let previous = try button("Previous Display", in: panel)
        try require(!next.isEnabled && !previous.isEnabled, "Single display controls should be disabled")
        try await ParityVisual.record(panel, "desktop-layout-one-display", in: reports, waitForOpaqueInterior: true)
        let beforeCancel = virtualFrame
        try key(kVK_Escape, in: panel)
        try require(!panel.isVisible && virtualFrame == beforeCancel, "Escape did not cancel the layout palette")
        valid = false
        arrangement.show()
        try require(!panel.isVisible, "Invalid target opened the palette")
    }

    private static func power(reports: URL) async throws {
        var calls: [String] = []
        var failDisplay = false
        var failLock = false
        let power = LockKeepAwake(preventIdleSleep: { duration in
            calls.append("idle:\(Int(duration))")
            return { calls.append("release-idle") }
        }, preventDisplaySleep: { _ in
            calls.append("display")
            if failDisplay { throw LockKeepAwake.Failure.displayAssertion }
            return { calls.append("release-display") }
        }, requestLock: {
            calls.append("lock")
            if failLock { throw LockKeepAwake.Failure.lockEvent }
        })
        let controls = LockAwakeControls(power: power)
        controls.performShortcut()
        try require(calls == ["lock"] && !power.isActive, "Default shortcut must lock without an awake assertion")
        controls.show()
        guard let panel = controls.window else { throw Failure(reason: "Awake controls missing") }
        defer { panel.performClose(nil); power.cancel() }
        try await ParityVisual.record(panel, "desktop-power-idle", in: reports)
        let display = try button("Keep the display on", in: panel)
        let shortcut = try button("Keep awake when using the lock shortcut", in: panel)
        let start = try button("Keep Awake", in: panel)
        let stop = try button("Stop Keeping Awake", in: panel)
        try require(!stop.isEnabled && start.isEnabled && display.state == .off && shortcut.state == .off,
                    "Awake controls must initially be opt-in")
        guard let duration = panel.contentView.flatMap({ views($0).compactMap { $0 as? NSPopUpButton }.first }) else {
            throw Failure(reason: "Awake duration control missing")
        }
        duration.selectItem(at: 0)
        start.performClick(nil)
        try require(power.isActive && calls.last == "idle:900", "Duration or idle-only option was not honored")
        stop.performClick(nil)
        duration.selectItem(at: 2)
        let lockButton = try button("Lock Screen", in: panel)
        lockButton.performClick(nil)
        try require(calls.last == "lock" && !power.isActive, "Lock button did not use the lock adapter alone")
        display.performClick(nil)
        start.performClick(nil)
        try require(power.isActive && calls.suffix(2) == ["idle:3600", "display"] && !start.isEnabled && stop.isEnabled,
                    "Awake controls did not acquire the selected assertions")
        let expiry = power.expiresAt
        controls.performShortcut()
        try require(power.expiresAt == expiry && calls.last == "lock", "Lock extended the awake session")
        try await ParityVisual.record(panel, "desktop-power-active", in: reports)
        stop.performClick(nil)
        try require(!power.isActive && calls.suffix(2) == ["release-display", "release-idle"], "Stop did not release assertions")
        shortcut.performClick(nil)
        controls.performShortcut()
        try require(power.isActive && calls.suffix(3) == ["idle:3600", "display", "lock"], "Opted-in shortcut did not lock with awake options")
        let before = power.expiresAt
        controls.performShortcut()
        try require(power.expiresAt == before && calls.last == "lock", "Repeated opted-in shortcut extended its deadline")
        stop.performClick(nil)
        failDisplay = true
        start.performClick(nil)
        try require(!power.isActive && calls.suffix(3) == ["idle:3600", "display", "release-idle"], "Display assertion failure did not roll back")
        try await ParityVisual.record(panel, "desktop-power-error", in: reports)
        failDisplay = false
        failLock = true
        let combined = try button("Keep Awake & Lock", in: panel)
        combined.performClick(nil)
        try require(!power.isActive && calls.suffix(5) == ["idle:3600", "display", "lock", "release-display", "release-idle"],
                    "Lock failure did not roll back both assertions")
        failLock = false
        try power.keepAwake(seconds: 0.025, display: true)
        try await Task.sleep(for: .milliseconds(110))
        try require(!power.isActive && calls.suffix(2) == ["release-display", "release-idle"], "Expiry did not release both assertions")
    }
}
#endif
