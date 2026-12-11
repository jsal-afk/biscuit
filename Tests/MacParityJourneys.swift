#if BISCUIT_SMOKE
import AppKit
import ApplicationServices
import Carbon

/// Deliver local test events to our own windows without bringing this app ahead of the operator's app.
@MainActor
final class ParityFixtureApplication: NSApplication, NSOpenSavePanelDelegate {
    override func activate(ignoringOtherApps flag: Bool) { }
    override func activate() { }
    static var expectedFile: URL?

    static func prepareFilePanel(_ panel: NSSavePanel) {
        guard CommandLine.arguments.contains("--smoke-mac-parity"),
              let scratch = ProcessInfo.processInfo.environment["BISCUIT_DATA_DIR"] else { return }
        panel.directoryURL = expectedFile?.deletingLastPathComponent() ?? URL(fileURLWithPath: scratch, isDirectory: true)
        if let name = expectedFile?.lastPathComponent, !(panel is NSOpenPanel) { panel.nameFieldStringValue = name }
        panel.delegate = NSApp as? ParityFixtureApplication
    }

    func panel(_ sender: Any, validate url: URL) throws {
        // For a new Save destination, Foundation does not resolve /var versus /private/var
        // on the nonexistent leaf. Resolve its existing directory and compare the leaf exactly.
        guard let expected = Self.expectedFile, url.isFileURL, expected.lastPathComponent == url.lastPathComponent,
              expected.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path else {
            print("File chooser validation rejected an unexpected URL")
            throw ParityVisual.Failure("File chooser refused a destination outside its public fixture")
        }
        print("File chooser validated the exact public URL")
    }

    static func accept(_ panel: NSSavePanel) async throws {
        // AppKit attaches its remote sheet before its entry animation finishes accepting file actions.
        if panel is NSOpenPanel { try await Task.sleep(for: .milliseconds(750)) }
        guard let file = expectedFile, let parent = panel.sheetParent, parent.attachedSheet === panel, panel.isVisible,
              let screen = BiscuitPresentation.qaScreen(), screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(panel.frame) else {
            throw ParityVisual.Failure("File chooser is not an attached sheet on the designated display")
        }
        let host = parent.title, opening = panel is NSOpenPanel
        let prompt = panel.prompt ?? NSLocalizedString("Save", bundle: Bundle(for: NSSavePanel.self), comment: "")
        // Open/Save controls belong to AppKit's remote view. A self-AX request on the main
        // thread deadlocks the host; never use the system-wide element or post global events.
        try await Task.detached {
            func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
                var result: CFTypeRef?
                guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
                return result
            }
            func children(_ node: AXUIElement) -> [AXUIElement] {
                value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            let app = AXUIElementCreateApplication(getpid())
            let expected = file.resolvingSymlinksInPath().standardizedFileURL
            var previous: AXUIElement?
            for _ in 0..<30 {
                let windows = (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
                    value($0, kAXTitleAttribute) as? String == host
                }
                if windows.count == 1, let sheet = children(windows[0]).first(where: {
                    value($0, kAXRoleAttribute) as? String == kAXSheetRole
                }) {
                    var stack = [sheet], button: AXUIElement?, fileItem: AXUIElement?
                    var nameMatches = false
                    while let item = stack.popLast() {
                        let role = value(item, kAXRoleAttribute) as? String
                        if opening {
                            if role == kAXTextFieldRole, let url = value(item, kAXURLAttribute) as? URL, url.isFileURL,
                               url.lastPathComponent == expected.lastPathComponent,
                               url.resolvingSymlinksInPath().standardizedFileURL == expected {
                                var names: CFArray?
                                AXUIElementCopyActionNames(item, &names)
                                if (names as? [String])?.contains("AXOpen") == true { fileItem = item; break }
                            }
                        } else {
                            if role == kAXTextFieldRole, let text = value(item, kAXValueAttribute) as? String,
                               text == expected.lastPathComponent || text == expected.deletingPathExtension().lastPathComponent {
                                nameMatches = true
                            }
                            if role == kAXButtonRole, !prompt.isEmpty, value(item, kAXTitleAttribute) as? String == prompt,
                               value(item, kAXEnabledAttribute) as? Bool == true { button = item }
                        }
                        stack.append(contentsOf: children(item))
                    }
                    if let target = opening ? fileItem : (nameMatches ? button : nil) {
                        if let previous, CFEqual(target, previous) {
                            // The service may remove its element before replying. Only the actual
                            // validated import/export observed by the caller establishes success.
                            let result = AXUIElementPerformAction(target, (opening ? "AXOpen" : kAXPressAction) as CFString)
                            print("File chooser issued \(opening ? "Open" : "Save") to its public target; AX reply \(result.rawValue)")
                            return
                        }
                        previous = target
                    } else { previous = nil }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw ParityVisual.Failure("No matching public file or Save button in the owned sheet")
        }.value
    }
}

@MainActor
enum MacParityJourneys {
    private static func check(_ value: Bool, _ message: String) throws { if !value { throw ParityVisual.Failure(message) } }
    private static func find<T: NSView>(_ type: T.Type, in view: NSView, matching: (T) -> Bool) -> T? {
        if let result = view as? T, matching(result) { return result }
        for child in view.subviews { if let result = find(type, in: child, matching: matching) { return result } }
        return nil
    }
    private static func until(_ condition: () -> Bool, _ reason: String) async throws {
        for _ in 0..<160 { if condition() { return }; try await Task.sleep(for: .milliseconds(25)) }
        throw ParityVisual.Failure(reason)
    }
    private static func key(_ panel: NSWindow, _ code: Int, _ characters: String) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)) else { throw ParityVisual.Failure("Could not construct local key event") }
        panel.keyDown(with: event)
    }
    static func run(_ journey: String, owner: AppDelegate, image: URL, reports: URL) async throws {
        let visuals = reports.appendingPathComponent("visuals", isDirectory: true)
        try FileManager.default.createDirectory(at: visuals, withIntermediateDirectories: true)
        switch journey {
        case "menu-feedback": try await captureMenuAndFeedback(owner: owner, reports: visuals)
        case "shared-settings": try await sharedSettings(in: reports)
        case "edge": try await EdgeParityChecks.run(image: image, reports: visuals)
        case "spell-toast": try await SpellToastParityChecks.run(image: image, reports: visuals)
        case "desktop": try await DesktopParityChecks.run(image: image, reports: visuals)
        case "clipboard": try await ClipboardParityChecks.run(image: image, reports: visuals)
        case "capture": try await CaptureParityChecks.run(image: image, reports: visuals)
        case "editor": try await EditorParityChecks.run(image: image, reports: visuals)
        default: throw ParityVisual.Failure("Unknown native journey: \(journey)")
        }
    }

    private static func captureMenuAndFeedback(owner: AppDelegate, reports: URL) async throws {
        guard let menu = owner.fixtureStatusMenu else { throw ParityVisual.Failure("No native status menu") }
        let chord = SystemShortcutInventory.Chord(code: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey))
        try check(owner.settingsShortcut(10) == (UInt32(kVK_ANSI_3), UInt32(cmdKey | shiftKey)), "New capture default is not Command–Shift–3")
        owner.fixtureSystemShortcuts = [chord]
        owner.showSettings()
        guard let settings = NSApp.windows.first(where: { $0.isVisible && $0.title == BiscuitLocalization.string("biscuit Settings") }), let page = settings.contentView,
              let recorder = find(ShortcutRecorder.self, in: page, matching: { $0.identifier?.rawValue == "settings.shortcut.10" }),
              let status = find(NSTextField.self, in: page, matching: { $0.identifier?.rawValue == "settings.shortcutStatus" }),
              let reset = find(NSButton.self, in: page, matching: { $0.tag == 10 && $0.title == BiscuitLocalization.string("Default") }),
              let recheck = find(NSButton.self, in: page, matching: { $0.title == BiscuitLocalization.string("Recheck") }) else { throw ParityVisual.Failure("Capture settings controls missing") }
        try check(!status.isHidden && !status.stringValue.isEmpty, "Reserved system chord did not show conflict guidance")
        try await ParityVisual.record(settings, "settings-capture-conflict", in: reports)
        recorder.performClick(nil)
        guard let custom = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .shift], timestamp: 0, windowNumber: settings.windowNumber, context: nil, characters: "#", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: UInt16(kVK_ANSI_3)) else { throw ParityVisual.Failure("Cannot construct shortcut input") }
        recorder.keyDown(with: custom)
        try check(owner.settingsShortcut(10) == (UInt32(kVK_ANSI_3), UInt32(optionKey | shiftKey)) && status.isHidden, "Custom capture shortcut was not accepted")
        reset.performClick(nil); try check(!status.isHidden, "Reset lost macOS conflict")
        owner.fixtureSystemShortcuts = []; recheck.performClick(nil)
        try check(status.isHidden && owner.settingsShortcut(10) == (chord.code, chord.modifiers), "Recheck did not clear resolved conflict")
        settings.close()
        menu.update()
        let entries = menu.items.map { ["title": $0.title, "separator": $0.isSeparatorItem, "enabled": $0.isEnabled, "submenu": $0.hasSubmenu, "key": $0.keyEquivalent] as [String: Any] }
        try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys]).write(to: reports.appendingPathComponent("status-menu.json"))
        let capture = menu.indexOfItem(withTitle: BiscuitLocalization.string("Capture Menu"))
        try check(capture >= 0, "Actual status menu does not expose the palette")
        menu.performActionForItem(at: capture)
        guard let panel = NSApp.windows.compactMap({ $0 as? CapturePalette }).first(where: { $0.isVisible }), let screen = BiscuitPresentation.qaScreen() else { throw ParityVisual.Failure("Menu failed to open capture palette") }
        try check(abs(panel.frame.midX - screen.visibleFrame.midX) < 2 && abs(panel.frame.minY - screen.visibleFrame.minY - 20) < 2, "Capture toolbar is not bottom-centered")
        try await ParityVisual.record(panel, "capture-menu", in: reports)
        try key(panel, kVK_RightArrow, "\u{f703}"); try key(panel, kVK_RightArrow, "\u{f703}")
        try await ParityVisual.record(panel, "capture-menu-full-screen", in: reports)
        try key(panel, kVK_Escape, "\u{1b}"); try check(!panel.isVisible, "Escape did not cancel palette")
        var actions = [CaptureChoice]()
        let local = CapturePalette { actions.append($0) }
        for (index, code) in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5].enumerated() {
            local.toggle(); try key(local, code, "\(index + 1)")
        }
        local.toggle(); try key(local, kVK_RightArrow, "\u{f703}"); try key(local, kVK_Return, "\r")
        local.toggle(); guard let root = local.contentView, let edit = find(NSButton.self, in: root, matching: { $0.identifier?.rawValue == "capture.tile.5" }) else { throw ParityVisual.Failure("No image-edit tile") }; edit.performClick(nil)
        try check(actions == CaptureChoice.allCases + [.window, .edit] && !local.isVisible, "Number, arrow/Return and click did not dispatch the selected capture actions")
        let feedback = menu.indexOfItem(withTitle: BiscuitLocalization.string("Send Feedback…"))
        try check(feedback >= 0, "Feedback unavailable in status menu"); menu.performActionForItem(at: feedback)
        guard let window = NSApp.windows.first(where: { $0.title == BiscuitLocalization.string("Send Feedback") && $0.isVisible }), let content = window.contentView,
              let message = find(NSTextView.self, in: content, matching: { $0.identifier?.rawValue == "feedback.message" }),
              let save = find(NSButton.self, in: content, matching: { $0.identifier?.rawValue == "feedback.save" }),
              let share = find(NSButton.self, in: content, matching: { $0.identifier?.rawValue == "feedback.share" }) else { throw ParityVisual.Failure("Missing feedback controls") }
        defer { window.close() }
        try check(!save.isEnabled && !share.isEnabled, "An empty draft could be shared")
        message.insertText("Public fixture: keep the toolbar near the capture.", replacementRange: NSRange(location: 0, length: 0))
        try check(save.isEnabled && share.isEnabled, "Public draft did not enable export and share")
        try await ParityVisual.record(window, "feedback-draft", in: reports)
        let exported = reports.appendingPathComponent("public-feedback.txt")
        let cancelled = reports.appendingPathComponent("discarded-feedback.txt")
        ParityFixtureApplication.expectedFile = cancelled
        defer { ParityFixtureApplication.expectedFile = nil }
        await ParityVisual.act { save.performClick(nil) }; try await until({ window.attachedSheet is NSSavePanel }, "No feedback save sheet")
        await ParityVisual.act { (window.attachedSheet as? NSSavePanel)?.cancel(nil) }; try await until({ window.attachedSheet == nil }, "Feedback cancel did not dismiss")
        try check(!message.string.isEmpty && !FileManager.default.fileExists(atPath: cancelled.path), "Cancel lost the draft or exported a file")
        ParityFixtureApplication.expectedFile = exported
        await ParityVisual.act { save.performClick(nil) }; try await until({ window.attachedSheet is NSSavePanel }, "No reopened feedback save sheet")
        guard let sheet = window.attachedSheet as? NSSavePanel else { throw ParityVisual.Failure("Feedback sheet lost its owner") }
        try await ParityFixtureApplication.accept(sheet)
        try await until({ FileManager.default.fileExists(atPath: exported.path) }, "No feedback file was exported")
        let text = try String(contentsOf: exported, encoding: .utf8)
        try check(text == "Biscuit · \(BiscuitLocalization.string("Idea"))\n\n\(message.string)\n", "Exported feedback contained data outside the draft")
    }

    private static func sharedSettings(in directory: URL) async throws {
        let aa = "org.biscuit.smoke.sync.\(UUID())", bb = "org.biscuit.smoke.sync.\(UUID())"
        guard let a = UserDefaults(suiteName: aa), let b = UserDefaults(suiteName: bb) else { throw ParityVisual.Failure("Cannot create fixture domains") }
        defer { a.removePersistentDomain(forName: aa); b.removePersistentDomain(forName: bb) }
        let folder = directory.appendingPathComponent("public-settings-share", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var changes = 0
        let first = SharedPortableSettings(defaults: a) { }, second = SharedPortableSettings(defaults: b) { changes += 1 }
        defer { first.disconnect(); second.disconnect() }
        a.set(true, forKey: ClipboardHistoryController.enabledKey); a.set("fr", forKey: SettingsPreferences.interfaceLanguageKey)
        let initial = try await first.connect(to: folder); try check(initial == nil && first.isLinked, "New folder not linked")
        guard let existing = try await second.connect(to: folder) else { throw ParityVisual.Failure("Existing settings were not presented for confirmation") }
        try check(!second.isLinked && b.string(forKey: SettingsPreferences.interfaceLanguageKey) == nil, "Read preview mutated local preferences")
        _ = try await second.connect(to: folder, accepting: existing)
        try check(changes == 1 && b.string(forKey: SettingsPreferences.interfaceLanguageKey) == "fr" && !b.bool(forKey: ClipboardHistoryController.enabledKey), "Import did not preserve consent or copy allowed preference")
        a.set("ja", forKey: SettingsPreferences.interfaceLanguageKey); b.set("ko", forKey: SettingsPreferences.interfaceLanguageKey)
        await first.sync(); await second.sync()
        try check(second.conflict && b.string(forKey: SettingsPreferences.interfaceLanguageKey) == "ko", "Concurrent edits were silently overwritten")
        await second.sync(.useShared)
        try check(!second.conflict && b.string(forKey: SettingsPreferences.interfaceLanguageKey) == "ja", "Explicit shared-copy resolution failed")
        a.set("de", forKey: SettingsPreferences.interfaceLanguageKey); b.set("es", forKey: SettingsPreferences.interfaceLanguageKey)
        await first.sync(); await second.sync(); await second.sync(.useThisMac); await first.sync()
        try check(!second.conflict && a.string(forKey: SettingsPreferences.interfaceLanguageKey) == "es", "Explicit local-copy resolution did not propagate")
        let file = folder.appendingPathComponent("biscuit-shared-settings.json"), valid = try Data(contentsOf: file)
        try Data("not settings".utf8).write(to: file, options: .atomic); await second.sync()
        try check(b.string(forKey: SettingsPreferences.interfaceLanguageKey) == "es" && second.message.contains("paused"), "Malformed remote changed preferences or was accepted")
        try valid.write(to: file, options: .atomic)
        second.disconnect(); a.set("fr", forKey: SettingsPreferences.interfaceLanguageKey); await first.sync(); await second.sync()
        try check(b.string(forKey: SettingsPreferences.interfaceLanguageKey) == "es" && !second.isLinked && FileManager.default.fileExists(atPath: file.path), "Unlink deleted the file or continued to sync")
    }
}
#endif
