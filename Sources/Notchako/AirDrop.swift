import AppKit
import Darwin

/// Completion, rather than merely opening the system sheet, is authoritative.
enum AirDropOutcome: Equatable {
    case sent, cancelled, failed

    var message: String {
        switch self {
        case .sent: "AirDrop completed."
        case .cancelled: "AirDrop cancelled."
        case .failed: "AirDrop could not send these files."
        }
    }
}

@MainActor
protocol AirDropSharingService: AnyObject {
    /// Returns false when the sheet cannot be opened. Completion may be
    /// synchronous; repeated or late delegate callbacks are ignored.
    func perform(_ urls: [URL], completion: @escaping (AirDropOutcome) -> Void) -> Bool
}

@MainActor
private final class NativeAirDropService: NSObject, AirDropSharingService, NSSharingServiceDelegate {
    private let service: NSSharingService
    private var completion: ((AirDropOutcome) -> Void)?

    init(service: NSSharingService) { self.service = service }

    func perform(_ urls: [URL], completion: @escaping (AirDropOutcome) -> Void) -> Bool {
        guard service.canPerform(withItems: urls) else { return false }
        self.completion = completion
        service.delegate = self
        NSApp.activate()
        service.perform(withItems: urls)
        return true
    }

    private func finish(_ outcome: AirDropOutcome) {
        let callback = completion
        completion = nil
        service.delegate = nil
        callback?(outcome)
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        Task { @MainActor in self.finish(.sent) }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        let ns = error as NSError
        let outcome: AirDropOutcome = ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError ? .cancelled : .failed
        Task { @MainActor in self.finish(outcome) }
    }
}

/// Exactly one staging directory is created for a direct drop, never shared
/// across sends. Only typed generated URLs are recorded in the manifest;
/// original file URLs are never moved, copied, or cleaned by this layer.
struct AirDropStaging {
    static let prefix = "send-v1-"
    static let marker = ".notchako-airdrop-v1.json"

    struct FileRecord: Codable {
        let name: String
        let identity: ShelfFileIdentity
    }

    struct Manifest: Codable {
        let id: UUID
        let directoryIdentity: ShelfFileIdentity
        let files: [FileRecord]
    }

    let id: UUID
    let folder: URL

    static func make(in root: URL) throws -> AirDropStaging {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard try isRealDirectory(root) else { throw CocoaError(.fileWriteInvalidFileName) }
        let id = UUID()
        let path = root.appendingPathComponent(prefix + id.uuidString, isDirectory: true)
        try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let stage = AirDropStaging(id: id, folder: path)
        try stage.record(generated: [])
        return stage
    }

    func record(generated: [URL]) throws {
        let records = try generated.map { url -> FileRecord in
            guard let identity = ShelfFileIdentity.read(url) else { throw CocoaError(.fileWriteInvalidFileName) }
            return FileRecord(name: url.lastPathComponent, identity: identity)
        }
        try record(files: records)
    }

    func record(resolved: [ShelfResolvedDrop]) throws {
        let records = try resolved.filter(\.generated).map { drop -> FileRecord in
            guard let identity = drop.identity, identity.matches(drop.url, in: folder) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            return FileRecord(name: drop.url.lastPathComponent, identity: identity)
        }
        try record(files: records)
    }

    private func record(files: [FileRecord]) throws {
        guard try Self.isRealDirectory(folder), let directoryIdentity = ShelfFileIdentity.read(folder) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        for file in files {
            let url = folder.appendingPathComponent(file.name)
            guard Self.isValidFileName(file.name), file.identity.matches(url, in: folder),
                  try Self.isRealFile(url) else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        guard Set(files.map(\.name)).count == files.count else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try JSONEncoder().encode(Manifest(id: id, directoryIdentity: directoryIdentity, files: files))
        let manifestURL = folder.appendingPathComponent(Self.marker)
        if FileManager.default.fileExists(atPath: manifestURL.path), !(try Self.isRealFile(manifestURL)) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try data.write(to: manifestURL, options: .atomic)
    }

    /// Isolate the whole send directory and verify identities again after the
    /// exclusive rename. An unexpected replacement is preserved, not unlinked.
    /// The private cleanup name is deliberately excluded from janitor scans.
    @discardableResult
    func clean(beforeIsolation: (() throws -> Void)? = nil) -> Bool {
        do {
            let fm = FileManager.default
            guard try Self.isRealDirectory(folder) else { return false }
            let markerURL = folder.appendingPathComponent(Self.marker)
            guard try Self.isRealFile(markerURL),
                  let markerIdentity = ShelfFileIdentity.read(markerURL),
                  let markerSize = try markerURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  markerSize <= 65_536 else { return false }
            let markerBytes = try Data(contentsOf: markerURL)
            let manifest = try JSONDecoder().decode(Manifest.self, from: markerBytes)
            let names = Set(manifest.files.map(\.name))
            guard manifest.id == id, ShelfFileIdentity.read(folder) == manifest.directoryIdentity,
                  names.count == manifest.files.count, names.allSatisfy(Self.isValidFileName),
                  manifest.files.allSatisfy({ $0.identity.matches(folder.appendingPathComponent($0.name), in: folder) }),
                  try Self.exactFiles(folder, names: names.union([Self.marker])) else { return false }
            try beforeIsolation?()
            let isolated = folder.deletingLastPathComponent().appendingPathComponent(".cleanup-v1-\(UUID().uuidString)", isDirectory: true)
            guard renamex_np(folder.path, isolated.path, UInt32(RENAME_EXCL)) == 0 else { return false }
            // Even if the directory was swapped immediately before rename, never
            // destroy it. Restore exclusively or retain the isolated recovery.
            let movedDirectory = ShelfFileIdentity.read(isolated)
            defer {
                if movedDirectory.map({ Self.sameObject($0, at: isolated) }) ?? true {
                    _ = renamex_np(isolated.path, folder.path, UInt32(RENAME_EXCL))
                }
            }
            guard Self.sameObject(manifest.directoryIdentity, at: isolated),
                  try Self.exactFiles(isolated, names: names.union([Self.marker])),
                  Self.sameObject(markerIdentity, at: isolated.appendingPathComponent(Self.marker)),
                  try Data(contentsOf: isolated.appendingPathComponent(Self.marker)) == markerBytes,
                  manifest.files.allSatisfy({ Self.sameObject($0.identity, at: isolated.appendingPathComponent($0.name)) }) else { return false }
            let quarantine = isolated.appendingPathComponent(".verified-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: quarantine, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            guard let quarantineIdentity = ShelfFileIdentity.read(quarantine) else { return false }
            defer { if Self.sameObject(quarantineIdentity, at: quarantine) { _ = rmdir(quarantine.path) } }
            // Each entry is independently isolated before unlink, closing the
            // check/rename window on the original pathname. No recursive delete.
            for (name, expected) in manifest.files.map({ ($0.name, $0.identity) }) + [(Self.marker, markerIdentity)] {
                let source = isolated.appendingPathComponent(name)
                let target = quarantine.appendingPathComponent(UUID().uuidString)
                guard Self.sameObject(manifest.directoryIdentity, at: isolated), Self.sameObject(quarantineIdentity, at: quarantine),
                      Self.sameObject(expected, at: source),
                      renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else { return false }
                guard Self.sameObject(expected, at: target), try Self.isRealFile(target) else {
                    _ = renamex_np(target.path, source.path, UInt32(RENAME_EXCL)); return false
                }
                guard unlink(target.path) == 0 else {
                    _ = renamex_np(target.path, source.path, UInt32(RENAME_EXCL)); return false
                }
            }
            guard Self.sameObject(quarantineIdentity, at: quarantine), rmdir(quarantine.path) == 0,
                  Self.sameObject(manifest.directoryIdentity, at: isolated) else { return false }
            return rmdir(isolated.path) == 0
        } catch { return false }
    }

    private static func sameObject(_ expected: ShelfFileIdentity, at url: URL) -> Bool {
        guard let actual = ShelfFileIdentity.read(url) else { return false }
        return actual.device == expected.device && actual.inode == expected.inode &&
            actual.birthSeconds == expected.birthSeconds && actual.birthNanos == expected.birthNanos
    }

    private static func exactFiles(_ directory: URL, names: Set<String>) throws -> Bool {
        let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard Set(contents.map(\.lastPathComponent)) == names else { return false }
        return try contents.allSatisfy { try isRealFile($0) }
    }

    static func janitor(root: URL, excluding active: Set<URL>, now: Date = .now) {
        let fm = FileManager.default
        guard (try? isRealDirectory(root)) == true,
              let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            guard !active.contains(entry.standardizedFileURL),
                  let id = UUID(uuidString: String(entry.lastPathComponent.dropFirst(prefix.count))),
                  entry.lastPathComponent == prefix + id.uuidString,
                  (try? isRealDirectory(entry)) == true,
                  let modified = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified < now.addingTimeInterval(-86_400) else { continue }
            _ = AirDropStaging(id: id, folder: entry).clean()
        }
    }

    private static func isValidFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name != marker &&
        !name.contains("/") && !name.contains("\\")
    }

    private static func isRealDirectory(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func isRealFile(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
}

/// Retains operation leases, the native delegate, and the private staging
/// session until a definitive system callback. No timed deletion while a
/// share is still pending, even if the notch closes or a second send starts.
@MainActor
final class AirDropCoordinator {
    let folder: URL
    private let makeService: () -> (any AirDropSharingService)?
    private struct Session {
        let service: any AirDropSharingService
        let leases: [ShelfAccessLease]
        let staging: AirDropStaging?
        let completion: (AirDropOutcome) -> Void
    }
    private var active: [UUID: Session] = [:]
    private var resolving: Set<URL> = []

    init(folder: URL, makeService: @escaping () -> (any AirDropSharingService)?) {
        self.folder = folder
        self.makeService = makeService
    }

    var pendingCount: Int { active.count }

    @discardableResult
    func send(_ leases: [ShelfAccessLease], staging: AirDropStaging? = nil,
              completion: @escaping (AirDropOutcome) -> Void) -> Bool {
        let urls = leases.map(\.url)
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL), let service = makeService() else {
            _ = staging?.clean()
            completion(.failed)
            return false
        }
        let id = UUID()
        active[id] = Session(service: service, leases: leases, staging: staging, completion: completion)
        let started = service.perform(urls) { [weak self] result in self?.finish(id, result) }
        if !started { finish(id, .failed) }
        return started
    }

    private func finish(_ id: UUID, _ outcome: AirDropOutcome) {
        guard let session = active.removeValue(forKey: id) else { return }
        _ = session.staging?.clean()
        session.completion(outcome)
    }

    /// Direct drops keep external URLs intact and put raw generated items in
    /// this send's own directory. Never silently send only part of a drop.
    @discardableResult
    func sendDrop(_ providers: [NSItemProvider], completion: @escaping (AirDropOutcome) -> Void) -> Bool {
        guard !providers.isEmpty, let staging = try? AirDropStaging.make(in: folder) else {
            completion(.failed)
            return false
        }
        let key = staging.folder.standardizedFileURL
        resolving.insert(key)
        let accepted = ShelfStore.resolveDrop(providers, savingInto: staging.folder) { [weak self] resolved in
            guard let self else { return }
            self.resolving.remove(key)
            do {
                try staging.record(resolved: resolved)
            } catch {
                completion(.failed) // unknown contents remain for recovery
                return
            }
            let leases = resolved.compactMap { $0.accessLease ?? ShelfAccessLease.acquire($0.url) }
            guard resolved.count == providers.count, leases.count == resolved.count else {
                _ = staging.clean()
                completion(.failed)
                return
            }
            self.send(leases, staging: staging, completion: completion)
        }
        // resolveDrop's callback is delivered once, including empty results.
        return accepted
    }

    func cleanUp(now: Date = .now) {
        let activeFolders = Set(active.values.compactMap { $0.staging?.folder.standardizedFileURL })
        AirDropStaging.janitor(root: folder, excluding: activeFolders.union(resolving), now: now)
    }
}

/// Sends files with macOS's own AirDrop window. The production coordinator
/// never signs into another app or changes sharing preferences.
@MainActor
enum AirDrop {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(EditionStorage.folderName)/AirDrop", isDirectory: true)

    static let coordinator = AirDropCoordinator(folder: folder) {
        NSSharingService(named: .sendViaAirDrop).map { NativeAirDropService(service: $0) }
    }

    static var isAvailable: Bool { NSSharingService(named: .sendViaAirDrop) != nil }

    @discardableResult
    static func send(_ leases: [ShelfAccessLease], completion: @escaping (AirDropOutcome) -> Void) -> Bool {
        coordinator.send(leases, completion: completion)
    }

    @discardableResult
    static func sendDrop(_ providers: [NSItemProvider], completion: @escaping (AirDropOutcome) -> Void) -> Bool {
        coordinator.sendDrop(providers, completion: completion)
    }

    static func cleanUp() { coordinator.cleanUp() }
}
