import AppKit
import Carbon

@MainActor
enum BiscuitMacUpdateChecks {
    private struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func run(owner: AppDelegate) async {
        setbuf(stdout, nil)
        let env = ProcessInfo.processInfo.environment
        guard let data = env["BISCUIT_DATA_DIR"], let output = env["BISCUIT_SMOKE_OUTPUT"],
              env["BISCUIT_PREFERENCES_SUITE"]?.hasPrefix("org.biscuit.smoke.") == true,
              BiscuitPresentation.qaScreen() != nil,
              let image = Bundle.main.url(forResource: "public-band-07", withExtension: "png", subdirectory: "Fixtures/ImageEditor") else {
            fputs("Update smoke requires isolated data, preferences, reports, a built-in QA display, and the public image fixture.\n", stderr)
            exit(2)
        }
        let reports = URL(fileURLWithPath: output, isDirectory: true)
        let scratch = URL(fileURLWithPath: data, isDirectory: true).appendingPathComponent("update-checks", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            if let journey = env["BISCUIT_PARITY_JOURNEY"], journey != "compatibility", CommandLine.arguments.contains("--smoke-mac-parity") {
                print("Running \(journey) in owned fixture PID \(ProcessInfo.processInfo.processIdentifier)")
                try await MacParityJourneys.run(journey, owner: owner, image: image, reports: reports)
                try Data("complete\n".utf8).write(to: reports.appendingPathComponent("complete"), options: .atomic)
                print("PASS native \(journey)")
                exit(0)
            }
            try shortcutMigration()
            try memo(at: scratch.appendingPathComponent("memos"), reports: reports, image: image)
            print("PASS Managed memo text, image persistence, public attachment search and removal")
            try await power()
            print("PASS Lock action/assertion order, timeout cap, non-extension, cancellation, natural expiry and rollback; isolated adapters")
            try arrangement()
            print("PASS Window layout geometry with odd widths, displaced monitors and work areas")
            try portableSettings(in: scratch)
            print("PASS Portable settings export/import and rejection before mutation; private flags untouched")
            SettingsBehaviorChecks.main()
            try ClipboardHistoryUpdateChecks.run()
            print("PASS Opt-in typed clipboard monitor, private formats and typed history; named pasteboard only")
            await WritingTaskUpdateChecks.main()
            try CaptureThumbnailAutoHideChecks.run()
            try ScrollingCaptureBehaviorChecks.run()
            try LibraryExportBehaviorChecks.run()
            try ImageEditorBehaviorChecks.run(in: scratch)
            print("PASS Capture timers, sticky scroll strips, managed image import/export, editor sidecars and rendering")
            try CaptureThumbnailUpdateChecks.run(at: image)
            try Data("complete\n".utf8).write(to: reports.appendingPathComponent("complete"), options: .atomic)
            print("BISCUIT_MAC_UPDATE_SMOKE_PASS")
            fflush(stdout)
            exit(0)
        } catch {
            fputs("Biscuit update smoke failed: \(error) — \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(reason: message) }
    }

    private static func shortcutMigration() throws {
        let delegate = AppDelegate()
        let defaults = BiscuitPreferences.defaults
        let memoIndex = 6
        try require(delegate.settingsShortcut(memoIndex) == (UInt32(kVK_ANSI_D), UInt32(optionKey)),
                    "Quick Memo must start on Option-D")
        try require(delegate.settingsShortcut(7) == (UInt32(kVK_ANSI_F), UInt32(optionKey)),
                    "Proofreading must start on Option-F")
        try require(delegate.settingsShortcut(8) == (UInt32(kVK_ANSI_A), UInt32(controlKey | cmdKey)),
                    "Lock & Keep Awake must start on Control-Command-A")
        defaults.set(kVK_ANSI_D, forKey: "shortcut.3.code")
        defaults.set(optionKey, forKey: "shortcut.3.modifiers")
        defer {
            defaults.removeObject(forKey: "shortcut.3.code")
            defaults.removeObject(forKey: "shortcut.3.modifiers")
        }
        try require(delegate.settingsShortcut(3) == (UInt32(kVK_ANSI_D), UInt32(optionKey)) &&
                    delegate.settingsShortcut(memoIndex) == (UInt32(kVK_ANSI_D), UInt32(optionKey | shiftKey)),
                    "A saved Option-D Todos shortcut must keep its binding without hiding Quick Memo")
    }

    private static func memo(at directory: URL, reports: URL, image: URL) throws {
        let store = try QuickMemoStore(directory: directory)
        let id = try store.add()
        let text = "Public memo fixture\nMeeting at the train station"
        try store.update(id, text: text)
        let memo = try store.search("TRAIN STATION").first.unwrap("Saved memo not searchable after closing")
        try require(memo.text == text, "Saved memo did not preserve text")
        try store.attach(image, to: memo.id)
        let reopened = try QuickMemoStore(directory: directory)
        let saved = try reopened.search("PUBLIC-BAND").first.unwrap("Attachment name not searchable after restart")
        let attachment = try saved.attachments.first.unwrap("Attachment was not saved")
        try require(reopened.preview(attachment, pixels: 320)?.isValid == true, "Attached fixture did not decode after reopening")
        let invalid = reports.appendingPathComponent("not-an-image.png")
        try Data("public text, not an image".utf8).write(to: invalid)
        do {
            try reopened.attach(invalid, to: memo.id)
            throw Failure(reason: "Non-image was accepted as a memo attachment")
        } catch QuickMemoStore.Failure.unsuitableImage { }
        try reopened.removeAttachment(attachment, from: memo.id)
        let final = try QuickMemoStore(directory: directory)
        try require(final.search("PUBLIC-BAND").isEmpty && final.search("TRAIN STATION").first?.text == text,
                    "Removing attachment changed the memo text or left a searchable attachment")
    }

    private static func power() async throws {
        var calls: [String] = []
        var timeout: TimeInterval = 0
        var failLock = false
        let power = LockKeepAwake(preventIdleSleep: { requested in
            timeout = requested
            calls.append("prevent")
            return { calls.append("release") }
        }, requestLock: {
            calls.append("lock")
            if failLock { throw LockKeepAwake.Failure.lockEvent }
        })
        try power.lock(seconds: 100_000)
        try power.lock(seconds: 5)
        try require(timeout == 3600 && calls == ["prevent", "lock", "lock"] && power.isActive,
                    "Assertion not capped or repeat lock took a new assertion")
        power.cancel()
        power.cancel()
        try require(!power.isActive && calls == ["prevent", "lock", "lock", "release"], "Cancelling did not release exactly once")
        try power.lock(seconds: 0.025)
        try await Task.sleep(for: .milliseconds(110))
        try require(!power.isActive && calls.suffix(3) == ["prevent", "lock", "release"], "Assertion did not release on expiry")
        failLock = true
        do { try power.lock(); throw Failure(reason: "Failed lock appeared successful") }
        catch LockKeepAwake.Failure.lockEvent { }
        try require(!power.isActive && calls.suffix(3) == ["prevent", "lock", "release"], "Lock failure left assertion active")
        let denied = LockKeepAwake(preventIdleSleep: { _ in throw LockKeepAwake.Failure.assertion }, requestLock: { calls.append("unexpected lock") })
        do { try denied.lock(); throw Failure(reason: "Denied assertion appeared successful") }
        catch LockKeepAwake.Failure.assertion { }
        try require(!calls.contains("unexpected lock"), "Lock was requested after assertion failure")
    }

    private static func arrangement() throws {
        let leftDisplay = WindowArrangement.axFrame(CGRect(x: -1600, y: 60, width: 1600, height: 900), primaryMaxY: 1100)
        let visible = CGRect(x: 0, y: 28, width: 1001, height: 850)
        let window = CGRect(x: 820, y: 190, width: 180, height: 400)
        let left = WindowArrangement.Layout.left.frame(current: window, visible: visible, next: nil)
        let right = WindowArrangement.Layout.right.frame(current: window, visible: visible, next: nil)
        let moved = WindowArrangement.Layout.nextDisplay.frame(current: window, visible: visible, next: leftDisplay)
        try require(leftDisplay.minX == -1600 && leftDisplay.minY == 140, "Display origin was not converted to top-left AX coordinates")
        try require(left?.maxX == right?.minX && right?.maxX == visible.maxX, "Odd-width arrangement left a gap or overlap")
        try require(moved?.size == CGSize(width: 288, height: 424) && moved.map { leftDisplay.contains($0) } == true,
                    "Moving between unequal work areas did not preserve relative size or bounds")
        try require(WindowArrangement.Layout.nextDisplay.frame(current: window, visible: visible, next: nil) == nil,
                    "No next display should not move the window")
    }

    private static func portableSettings(in scratch: URL) throws {
        let senderDomain = "org.biscuit.smoke.portable-source.\(UUID())"
        let receiverDomain = "org.biscuit.smoke.portable-destination.\(UUID())"
        guard let sender = UserDefaults(suiteName: senderDomain), let receiver = UserDefaults(suiteName: receiverDomain) else {
            throw Failure(reason: "Cannot create disposable preferences")
        }
        defer { sender.removePersistentDomain(forName: senderDomain); receiver.removePersistentDomain(forName: receiverDomain) }
        sender.set(true, forKey: ClipboardHistoryController.enabledKey)
        sender.set(true, forKey: BiscuitUpdatePreferences.automaticChecksKey)
        sender.set(true, forKey: SettingsPreferences.imageTitlesEnabledKey)
        sender.set("PUBLIC_NONPORTABLE_SENTINEL", forKey: "account.fixture")
        sender.set("ja", forKey: SettingsPreferences.nativeCodeKey)
        sender.set("fr", forKey: SettingsPreferences.interfaceLanguageKey)
        sender.set(kVK_ANSI_X, forKey: "shortcut.6.code")
        sender.set(optionKey, forKey: "shortcut.6.modifiers")
        let file = scratch.appendingPathComponent("portable.json")
        try PortableSettings(defaults: sender).write(to: file)
        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        try require(!text.contains("PUBLIC_NONPORTABLE_SENTINEL") && !text.contains(ClipboardHistoryController.enabledKey) &&
                    !text.contains(SettingsPreferences.imageTitlesEnabledKey), "Export exposed a nonportable setting")
        let profile = try PortableSettings.read(from: file)
        profile.apply(to: receiver)
        try require(receiver.string(forKey: SettingsPreferences.nativeCodeKey) == "ja" &&
                    SettingsPreferences.interfaceLanguage(defaults: receiver) == .french &&
                    receiver.integer(forKey: "shortcut.6.code") == kVK_ANSI_X &&
                    receiver.integer(forKey: "shortcut.6.modifiers") == optionKey, "Portable shortcuts or language did not import")
        try require(!receiver.bool(forKey: ClipboardHistoryController.enabledKey) && !receiver.bool(forKey: BiscuitUpdatePreferences.automaticChecksKey) &&
                    !receiver.bool(forKey: SettingsPreferences.imageTitlesEnabledKey), "Import enabled monitoring, updates, or provider consent")
        var invalid = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        invalid["notificationDuration"] = 99
        try JSONSerialization.data(withJSONObject: invalid).write(to: file)
        do { _ = try PortableSettings.read(from: file); throw Failure(reason: "Invalid preference was accepted") }
        catch PortableSettings.Failure.invalidFile { }
        try require(receiver.string(forKey: SettingsPreferences.nativeCodeKey) == "ja", "Invalid import mutated existing preferences")
    }
}

private extension Optional {
    func unwrap(_ reason: String) throws -> Wrapped {
        guard let self else { throw NSError(domain: "BiscuitMacUpdateChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]) }
        return self
    }
}
