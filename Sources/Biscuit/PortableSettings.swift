import AppKit
import Carbon

@MainActor
struct PortableSettings: Codable {
    struct Shortcut: Codable {
        let code: UInt32
        let modifiers: UInt32
    }

    enum Failure: LocalizedError {
        case invalidFile
        var errorDescription: String? {
            BiscuitLocalization.string("This is not a supported Biscuit settings file. No preferences were changed.")
        }
    }

    private static let maxBytes = 16 * 1024
    private static let corner = "capture.cornerThumbnails"
    private static let autoHide = "capture.cornerThumbnailsAutoHide"
    private static let languages = [SettingsPreferences.nativeCodeKey, SettingsPreferences.learningTargetCodeKey,
                                    SettingsPreferences.manualTargetCodeKey]
    private static let shortcutIDs = ["copyArea", "translateArea", "learnArea", "todos", "captureArea", "captureScroll",
                                      "quickMemo", "proofread", "lockAwake", "clipboardHistory", "captureMenu", "arrangeWindow"]

    private let version: Int
    private let interfaceLanguage: String
    private let notificationDuration: Double
    private let clipboardOutput: String
    private let offerTranslationAfterCopy: Bool
    private let explanationLevel: String
    private let automaticTranslationDirection: Bool
    private let translationLanguages: [String: String]
    private let ocrLanguage: String?
    private let ocrAutoDetect: Bool
    private let ocrCorrection: Bool
    private let captureThumbnails: Bool
    private let thumbnailAutoHide: Bool
    private let todoEdge: Bool
    private let todoKeepOnTop: Bool
    private let shortcuts: [String: Shortcut]

    init(defaults: UserDefaults) {
        version = 1
        interfaceLanguage = SettingsPreferences.interfaceLanguage(defaults: defaults).rawValue
        notificationDuration = SettingsPreferences.notificationDuration(defaults: defaults)
        clipboardOutput = SettingsPreferences.clipboardOutput(defaults: defaults).rawValue
        offerTranslationAfterCopy = SettingsPreferences.offerTranslationAfterCopy(defaults: defaults)
        explanationLevel = SettingsPreferences.explanationLevel(defaults: defaults).rawValue
        automaticTranslationDirection = SettingsPreferences.automaticDirection(defaults: defaults)
        translationLanguages = Dictionary(uniqueKeysWithValues: Self.languages.compactMap { key in
            guard let value = defaults.string(forKey: key), LanguageController.supportsPortableLanguage(value) else { return nil }
            return (key, value)
        })
        ocrLanguage = defaults.string(forKey: CaptureOCRPreferences.languageKey).flatMap {
            CaptureOCRPreferences.supportedLanguages.contains($0) ? $0 : nil
        }
        ocrAutoDetect = defaults.object(forKey: CaptureOCRPreferences.autoDetectKey) == nil || defaults.bool(forKey: CaptureOCRPreferences.autoDetectKey)
        ocrCorrection = defaults.object(forKey: CaptureOCRPreferences.correctionKey) == nil || defaults.bool(forKey: CaptureOCRPreferences.correctionKey)
        captureThumbnails = defaults.object(forKey: Self.corner) == nil || defaults.bool(forKey: Self.corner)
        thumbnailAutoHide = defaults.bool(forKey: Self.autoHide)
        todoEdge = defaults.bool(forKey: TodoController.edgeEnabledPreferenceKey)
        todoKeepOnTop = defaults.bool(forKey: TodoController.keepOnTopPreferenceKey)
        shortcuts = Dictionary(uniqueKeysWithValues: Self.shortcutIDs.enumerated().compactMap { index, id in
            let code = defaults.object(forKey: "shortcut.\(index).code") as? NSNumber
            let modifiers = defaults.object(forKey: "shortcut.\(index).modifiers") as? NSNumber
            guard let code, let modifiers, let c = UInt32(exactly: code.int64Value),
                  let m = UInt32(exactly: modifiers.int64Value), Self.validShortcut(code: c, modifiers: m) else { return nil }
            return (id, Shortcut(code: c, modifiers: m))
        })
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    func write(to url: URL) throws {
        try encoded().write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> Self {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...maxBytes).contains(size) else { throw Failure.invalidFile }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: maxBytes + 1) else { throw Failure.invalidFile }
        return try decode(bytes)
    }

    static func decode(_ bytes: Data) throws -> Self {
        guard (1...maxBytes).contains(bytes.count), let file = try? JSONDecoder().decode(Self.self, from: bytes),
              file.valid else { throw Failure.invalidFile }
        return file
    }

    private var valid: Bool {
        version == 1 && InterfaceLanguageChoice(rawValue: interfaceLanguage) != nil &&
        SettingsPreferences.notificationDurations.contains(notificationDuration) &&
        ClipboardOutput(rawValue: clipboardOutput) != nil && ExplanationLevel(rawValue: explanationLevel) != nil &&
        translationLanguages.allSatisfy { Self.languages.contains($0.key) && LanguageController.supportsPortableLanguage($0.value) } &&
        (ocrLanguage?.range(of: "^[A-Za-z]{2,3}(-[A-Za-z]{2,8}){0,3}$", options: .regularExpression) != nil || ocrLanguage == nil) &&
        shortcuts.allSatisfy { Self.shortcutIDs.contains($0.key) && Self.validShortcut(code: $0.value.code, modifiers: $0.value.modifiers) }
    }

    private static func validShortcut(code: UInt32, modifiers: UInt32) -> Bool {
        let base = UInt32(cmdKey | optionKey | controlKey)
        return code <= 127 && modifiers & base != 0 && modifiers & ~(base | UInt32(shiftKey)) == 0
    }

    /// Does not enable monitoring, enable a provider, start update checks, trim history, or import local data.
    func apply(to defaults: UserDefaults) {
        if let choice = InterfaceLanguageChoice(rawValue: interfaceLanguage) {
            SettingsPreferences.setInterfaceLanguage(choice, defaults: defaults)
        }
        defaults.set(notificationDuration, forKey: SettingsPreferences.notificationDurationKey)
        defaults.set(clipboardOutput, forKey: SettingsPreferences.clipboardOutputKey)
        defaults.set(offerTranslationAfterCopy, forKey: SettingsPreferences.offerTranslationAfterCopyKey)
        defaults.set(explanationLevel, forKey: SettingsPreferences.explanationLevelKey)
        defaults.set(automaticTranslationDirection, forKey: SettingsPreferences.autoDirectionKey)
        for key in Self.languages { defaults.set(translationLanguages[key], forKey: key) }
        defaults.set(ocrLanguage.flatMap { CaptureOCRPreferences.supportedLanguages.contains($0) ? $0 : nil }, forKey: CaptureOCRPreferences.languageKey)
        defaults.set(ocrAutoDetect, forKey: CaptureOCRPreferences.autoDetectKey)
        defaults.set(ocrCorrection, forKey: CaptureOCRPreferences.correctionKey)
        defaults.set(captureThumbnails, forKey: Self.corner)
        defaults.set(thumbnailAutoHide, forKey: Self.autoHide)
        defaults.set(todoEdge, forKey: TodoController.edgeEnabledPreferenceKey)
        defaults.set(todoKeepOnTop, forKey: TodoController.keepOnTopPreferenceKey)
        for (index, id) in Self.shortcutIDs.enumerated() {
            let shortcut = shortcuts[id]
            defaults.set(shortcut.map { Int($0.code) }, forKey: "shortcut.\(index).code")
            defaults.set(shortcut.map { Int($0.modifiers) }, forKey: "shortcut.\(index).modifiers")
        }
    }
}
