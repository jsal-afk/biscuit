import Foundation
import CryptoKit

/// The user supplies the folder and its transport (for example, a mounted share).
/// Only the same allowlisted document used by manual export crosses machines.
@MainActor
final class SharedPortableSettings {
    enum Direction { case automatic, useThisMac, useShared }
    private struct Link: Codable {
        let bookmark: Data
        var localDigest: Data
        var sharedDigest: Data
    }
    private static let linkKey = "settings.sharedFolder.link.v1"
    private let defaults: UserDefaults
    private let applied: () -> Void
    private var timer: Timer?
    private var revision = UUID()
    private var busy = false
    private var link: Link?
    private(set) var conflict = false
    private(set) var message = ""
    var changed: (() -> Void)?
    var isLinked: Bool { link != nil }

    init(defaults: UserDefaults, applied: @escaping () -> Void) {
        self.defaults = defaults; self.applied = applied
        if let bytes = defaults.data(forKey: Self.linkKey) { link = try? JSONDecoder().decode(Link.self, from: bytes) }
    }

    func start(checkImmediately: Bool = true) {
        guard link != nil, timer == nil else { return }
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in Task { @MainActor in await self?.sync() } }
        timer.tolerance = 2; RunLoop.main.add(timer, forMode: .common); self.timer = timer
        if checkImmediately { Task { @MainActor [weak self] in await self?.sync() } }
    }

    /// Existing documents require confirmation of the exact bytes that will be imported.
    func connect(to folder: URL, accepting: Data? = nil) async throws -> Data? {
        guard !busy, link == nil, folder.isFileURL else { throw CocoaError(.userCancelled) }
        busy = true; defer { busy = false }
        let originalRevision = revision
        let scoped = folder.startAccessingSecurityScopedResource(); defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let file = folder.appendingPathComponent(SharedSettingsFile.name)
        let existing = try await SharedSettingsFile.read(file)
        let incoming = try existing.map { try PortableSettings.decode($0) }
        guard revision == originalRevision else { throw CocoaError(.userCancelled) }
        if let existing, existing != accepting { return existing }
        if accepting != nil && existing == nil { throw CocoaError(.fileReadNoSuchFile) }
        let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let local = try PortableSettings(defaults: defaults).encoded()
        if existing == nil { try await SharedSettingsFile.write(local, to: file, replacing: nil) }
        guard revision == originalRevision else { throw CocoaError(.userCancelled) }
        incoming?.apply(to: defaults)
        let localNow = incoming == nil ? local : try PortableSettings(defaults: defaults).encoded()
        try remember(Link(bookmark: bookmark, localDigest: digest(localNow), sharedDigest: digest(existing ?? local)))
        if incoming != nil { applied() }
        publish("Shared folder linked."); start(checkImmediately: false); return nil
    }

    func disconnect() {
        revision = UUID(); timer?.invalidate(); timer = nil; link = nil; conflict = false
        defaults.removeObject(forKey: Self.linkKey); publish("Shared settings are off. The file in the folder was not deleted.")
    }

    func sync(_ direction: Direction = .automatic) async {
        guard var current = link, !busy else { return }
        busy = true; defer { busy = false }
        let token = revision
        do {
            var stale = false
            let folder = try URL(resolvingBookmarkData: current.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale else { throw CocoaError(.fileReadNoSuchFile) }
            let scoped = folder.startAccessingSecurityScopedResource(); defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let file = folder.appendingPathComponent(SharedSettingsFile.name)
            guard let remote = try await SharedSettingsFile.read(file) else { throw CocoaError(.fileReadNoSuchFile) }
            guard token == revision else { return }
            let local = try PortableSettings(defaults: defaults).encoded(), l = digest(local), r = digest(remote)
            let localChanged = l != current.localDigest, remoteChanged = r != current.sharedDigest
            if direction == .automatic && localChanged && remoteChanged && l != r {
                conflict = true; publish("Both copies changed. Choose which portable settings to keep."); return
            }
            if direction == .useShared || (direction == .automatic && remoteChanged && !localChanged) {
                let incoming = try PortableSettings.decode(remote)
                incoming.apply(to: defaults); current.localDigest = digest(try PortableSettings(defaults: defaults).encoded()); current.sharedDigest = r
                try remember(current); applied()
            } else if direction == .useThisMac || (direction == .automatic && localChanged && !remoteChanged) {
                if l != r { try await SharedSettingsFile.write(local, to: file, replacing: remote) }
                guard token == revision else { return }
                current.localDigest = l; current.sharedDigest = l; try remember(current)
            } else if localChanged || remoteChanged {
                current.localDigest = l; current.sharedDigest = r; try remember(current)
            }
            conflict = false; publish("Portable settings are up to date.")
        } catch {
            if token == revision { publish("Shared settings paused. Check the folder and its settings file, then sync again.") }
        }
    }
    private func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    private func remember(_ value: Link) throws {
        defaults.set(try JSONEncoder().encode(value), forKey: Self.linkKey); link = value
    }
    private func publish(_ text: String) { message = BiscuitLocalization.string(text); changed?() }
    deinit { timer?.invalidate() }
}

private enum SharedSettingsFile {
    static let name = "biscuit-shared-settings.json"
    private static func bytes(at url: URL) throws -> Data? {
        // A missing share isn't an empty shared folder. Never auto-create its parent.
        let parent = try url.deletingLastPathComponent().resourceValues(forKeys: [.isDirectoryKey]); guard parent.isDirectory == true else { throw CocoaError(.fileReadNoSuchFile) }
        do {
            let stat = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard stat.isRegularFile == true, stat.isSymbolicLink != true, let size = stat.fileSize, (1...16384).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
            let f = try FileHandle(forReadingFrom: url); defer { try? f.close() }
            guard let data = try f.read(upToCount: 16385), data.count <= 16384 else { throw CocoaError(.fileReadCorruptFile) }
            return data
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return nil }
    }
    static func read(_ url: URL) async throws -> Data? {
        try await Task.detached(priority: .utility) {
            var error: NSError?, result: Result<Data?, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { path in result = Result { try bytes(at: path) } }
            if let error {
                if error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) { return try bytes(at: url) }
                throw error
            }
            guard let result else { throw CocoaError(.fileReadUnknown) }; return try result.get()
        }.value
    }
    static func write(_ data: Data, to url: URL, replacing expected: Data?) async throws {
        try await Task.detached(priority: .utility) {
            var error: NSError?, result: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { path in
                result = Result {
                    guard try bytes(at: path) == expected else { throw CocoaError(.fileWriteFileExists) }
                    guard NSFileVersion.unresolvedConflictVersionsOfItem(at: path)?.isEmpty != false else { throw CocoaError(.fileWriteFileExists) }
                    try data.write(to: path, options: .atomic)
                }
            }
            if let error { throw error }; guard let result else { throw CocoaError(.fileWriteUnknown) }; try result.get()
        }.value
    }
}
