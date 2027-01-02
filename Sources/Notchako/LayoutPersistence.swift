import Foundation
import Darwin

/// One versioned record is committed before any destructive UI change is shown.
/// No backend promises protection from OS backups or sudden hardware failure.
@MainActor
protocol LayoutPersistence: AnyObject {
    func readCurrent() throws -> Data?
    func readLegacy() throws -> (profiles: Data, activeID: UUID)?
    func commit(_ data: Data, replacing expected: Data?) throws
    func retireLegacy(matching expected: (profiles: Data, activeID: UUID)) throws
}

enum LayoutPersistenceError: Error { case malformed, tooLarge, stale, unavailable }

@MainActor
final class DefaultsLayoutPersistence: LayoutPersistence {
    static let key = "layoutState.v1"
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
    func readCurrent() throws -> Data? {
        guard let value = defaults.object(forKey: Self.key) else { return nil }
        guard let data = value as? Data else { throw LayoutPersistenceError.malformed }
        return data
    }
    func readLegacy() throws -> (profiles: Data, activeID: UUID)? {
        let profiles = defaults.object(forKey: "layoutProfiles")
        let active = defaults.object(forKey: "activeLayout")
        guard profiles != nil || active != nil else { return nil }
        guard let data = profiles as? Data, let id = active as? String, let uuid = UUID(uuidString: id) else {
            throw LayoutPersistenceError.malformed
        }
        return (data, uuid)
    }
    func commit(_ data: Data, replacing expected: Data?) throws {
        guard try readCurrent() == expected else { throw LayoutPersistenceError.stale }
        defaults.set(data, forKey: Self.key)
        guard try readCurrent() == data else { throw LayoutPersistenceError.unavailable }
    }
    func retireLegacy(matching expected: (profiles: Data, activeID: UUID)) throws {
        guard let actual = try readLegacy(), actual.profiles == expected.profiles,
              actual.activeID == expected.activeID else { throw LayoutPersistenceError.stale }
        defaults.removeObject(forKey: "layoutProfiles")
        defaults.removeObject(forKey: "activeLayout")
    }
}

@MainActor
final class MemoryLayoutPersistence: LayoutPersistence {
    var data: Data?
    init(data: Data? = nil) { self.data = data }
    func readCurrent() throws -> Data? { data }
    func readLegacy() throws -> (profiles: Data, activeID: UUID)? { nil }
    func commit(_ data: Data, replacing expected: Data?) throws {
        guard self.data == expected else { throw LayoutPersistenceError.stale }
        self.data = data
    }
    func retireLegacy(matching expected: (profiles: Data, activeID: UUID)) throws {}
}

@MainActor
final class FileLayoutPersistence: LayoutPersistence {
    private let folder: URL
    private let legacy: DefaultsLayoutPersistence
    private var file: URL { folder.appendingPathComponent("LayoutState-v1.json") }
    init(folder: URL, legacy: UserDefaults) {
        self.folder = folder
        self.legacy = DefaultsLayoutPersistence(legacy)
    }
    func readCurrent() throws -> Data? {
        if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw LayoutPersistenceError.malformed }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw LayoutPersistenceError.unavailable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= Int64(LayoutStore.maximumStateBytes) else { throw LayoutPersistenceError.malformed }
        let data = try handle.read(upToCount: LayoutStore.maximumStateBytes + 1) ?? Data()
        guard data.count <= LayoutStore.maximumStateBytes else { throw LayoutPersistenceError.tooLarge }
        return data
    }
    func readLegacy() throws -> (profiles: Data, activeID: UUID)? { try legacy.readLegacy() }
    func commit(_ data: Data, replacing expected: Data?) throws {
        guard data.count <= LayoutStore.maximumStateBytes else { throw LayoutPersistenceError.tooLarge }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else { throw LayoutPersistenceError.malformed }
        // A second local process cannot interleave the comparison and replace.
        let lock = open(folder.appendingPathComponent(".layout.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw LayoutPersistenceError.unavailable }
        defer { close(lock) }
        var lockInfo = stat()
        guard fstat(lock, &lockInfo) == 0, (lockInfo.st_mode & S_IFMT) == S_IFREG else { throw LayoutPersistenceError.malformed }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw LayoutPersistenceError.unavailable }
        defer { flock(lock, LOCK_UN) }
        guard try readCurrent() == expected else { throw LayoutPersistenceError.stale }
        try data.write(to: file, options: [.atomic])
        guard try readCurrent() == data else { throw LayoutPersistenceError.unavailable }
    }
    func retireLegacy(matching expected: (profiles: Data, activeID: UUID)) throws { try legacy.retireLegacy(matching: expected) }
}
