import AppKit
import Darwin
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// A generated file is only ours while both its original managed location and
/// its non-followed filesystem identity still match. Never infer provenance
/// from a directory name, including for legacy records.
struct ShelfFileIdentity: Codable, Equatable {
    let device: Int64
    let inode: UInt64
    let birthSeconds: Int64
    let birthNanos: Int64
    let originalPath: String
    let parentPath: String

    static func read(_ url: URL) -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFDIR) else { return nil }
        return Self(device: Int64(info.st_dev), inode: UInt64(info.st_ino),
                    birthSeconds: Int64(info.st_birthtimespec.tv_sec), birthNanos: Int64(info.st_birthtimespec.tv_nsec),
                    originalPath: url.standardizedFileURL.path,
                    parentPath: url.deletingLastPathComponent().resolvingSymlinksInPath().path)
    }

    static func readReference(_ url: URL) -> Self? { read(url.resolvingSymlinksInPath()) }

    func sameObject(as other: ShelfFileIdentity?) -> Bool {
        guard let other else { return false }
        return device == other.device && inode == other.inode && birthSeconds == other.birthSeconds && birthNanos == other.birthNanos
    }

    func matches(_ url: URL, in folder: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
            && parentPath == folder.resolvingSymlinksInPath().path
            && Self.read(url) == self
    }
}

struct ShelfPendingRemoval: Codable, Equatable {
    let stage: URL
    let stageIdentity: ShelfFileIdentity
}

struct ShelfItem: Identifiable, Equatable, Codable {
    let id: UUID
    var url: URL
    var bookmark: Data?
    var generatedIdentity: ShelfFileIdentity?
    var referenceIdentity: ShelfFileIdentity? = nil
    var pendingRemoval: ShelfPendingRemoval? = nil
    var isAvailable: Bool
    var isGenerated: Bool { generatedIdentity != nil }
    var name: String { url.lastPathComponent }

    init(url: URL, bookmark: Data? = nil, id: UUID = UUID(), generatedIdentity: ShelfFileIdentity? = nil,
         isAvailable: Bool = true, referenceIdentity: ShelfFileIdentity? = nil) {
        self.id = id; self.url = url; self.bookmark = bookmark
        self.generatedIdentity = generatedIdentity; self.referenceIdentity = referenceIdentity; self.isAvailable = isAvailable
    }

    #if APPSTORE
    static let createOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
    static let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
    #else
    static let createOptions: URL.BookmarkCreationOptions = []
    static let resolveOptions: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    #endif
}

/// Retaining a lease keeps the exact URL used to start access alive until the
/// last consumer (store, native drag, sharing service or thumbnail) is done.
final class ShelfAccessLease {
    let url: URL
    private let end: (() -> Void)?
    private let lock = NSLock()
    private var operationCount = 0
    var hasActiveOperation: Bool { lock.lock(); defer { lock.unlock() }; return operationCount > 0 }
    func operation() -> ShelfAccessLease {
        lock.lock(); operationCount += 1; lock.unlock()
        return ShelfAccessLease(url: url, end: { [self] in
            lock.lock(); operationCount -= 1; lock.unlock()
        })
    }
    init(url: URL, end: (() -> Void)? = nil) { self.url = url; self.end = end }
    deinit { end?() }

    static func acquire(_ url: URL) -> ShelfAccessLease? { ShelfIO.live.lease(url) }
}

/// File/OS seams keep tests entirely synthetic; no real Trash or permission request.
private final class WeakShelfLease {
    weak var value: ShelfAccessLease?
    init(_ value: ShelfAccessLease) { self.value = value }
}

struct ShelfIO {
    var securityScoped: Bool
    var start: (URL) -> Bool
    var stop: (URL) -> Void
    var readable: (URL) -> Bool
    var resolve: (Data) -> (URL, Bool)?
    var bookmark: (URL) -> Data?
    var trash: (URL) throws -> Void
    var thumbnail: ((URL, @escaping (NSImage?) -> Void) -> Void)?
    var beforeQuarantineMove: ((URL) -> Void)? = nil

    static var live: ShelfIO {
        ShelfIO(securityScoped: ShelfItem.createOptions.contains(.withSecurityScope),
                start: { $0.startAccessingSecurityScopedResource() }, stop: { $0.stopAccessingSecurityScopedResource() },
                readable: { FileManager.default.fileExists(atPath: $0.path) && FileManager.default.isReadableFile(atPath: $0.path) },
                resolve: { data in
                    var stale = false
                    guard let url = try? URL(resolvingBookmarkData: data, options: ShelfItem.resolveOptions,
                                             relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
                    return (url, stale)
                }, bookmark: { try? $0.bookmarkData(options: ShelfItem.createOptions, includingResourceValuesForKeys: nil, relativeTo: nil) },
                trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                thumbnail: { url, done in
                    let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96),
                                                               scale: 2, representationTypes: .thumbnail)
                    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in done(rep?.nsImage) }
                })
    }

    func lease(_ url: URL) -> ShelfAccessLease? {
        let didStart = securityScoped && start(url)
        guard readable(url) else { if didStart { stop(url) }; return nil }
        let stop = self.stop
        return ShelfAccessLease(url: url, end: didStart ? { stop(url) } : nil)
    }
}

struct ShelfResolvedDrop {
    let url: URL
    let generated: Bool
    /// Capture ownership at the point of creation, before asynchronous delivery.
    let identity: ShelfFileIdentity?
    let accessLease: ShelfAccessLease?
    init(url: URL, generated: Bool, accessLease: ShelfAccessLease? = nil) {
        self.url = url; self.generated = generated; self.accessLease = accessLease
        identity = generated ? ShelfFileIdentity.read(url) : nil
    }
}

private struct ShelfState: Codable {
    let version: Int
    let items: [ShelfItem]
}

@Observable @MainActor final class ShelfStore {
    private(set) var items: [ShelfItem] = []
    private(set) var thumbnails: [URL: NSImage] = [:]
    private(set) var lastError: String?
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let io: ShelfIO
    @ObservationIgnored private var leases: [UUID: ShelfAccessLease] = [:]
    @ObservationIgnored private var operationBases: [UUID: [WeakShelfLease]] = [:]
    @ObservationIgnored private var writable = true
    let folder: URL
    @ObservationIgnored let keepsTemporaryFiles: Bool
    static let stateKey = "shelfStateV1"
    nonisolated static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    nonisolated static let defaultFolder = supportFolder.appendingPathComponent("\(EditionStorage.folderName)/Shelf", isDirectory: true)
    static let dropTypes: [UTType] = [.fileURL, .image, .url, .plainText]

    init(store: UserDefaults = EditionStorage.preferences, folder: URL = ShelfStore.defaultFolder,
         keepsTemporaryFiles: Bool = true, io: ShelfIO = .live) {
        self.store = store; self.folder = folder; self.keepsTemporaryFiles = keepsTemporaryFiles; self.io = io
        if let raw = store.object(forKey: Self.stateKey) {
            guard let data = raw as? Data, let state = try? JSONDecoder().decode(ShelfState.self, from: data),
                  state.version == 1, Set(state.items.map(\.id)).count == state.items.count,
                  state.items.allSatisfy({ $0.url.isFileURL }) else {
                writable = false; lastError = "Saved shelf could not be read. Nothing was changed."; return
            }
            items = state.items
        } else {
            let paths = store.stringArray(forKey: "shelfItems") ?? []
            let bookmarks = store.array(forKey: "shelfBookmarks") as? [Data] ?? []
            items = paths.enumerated().map { i, path in
                let bookmark = i < bookmarks.count && !bookmarks[i].isEmpty ? bookmarks[i] : nil
                return ShelfItem(url: URL(fileURLWithPath: path), bookmark: bookmark, isAvailable: false)
            }
        }
        prune()
        save()
    }

    func add(_ urls: [URL]) { addResolved(urls.map { ShelfResolvedDrop(url: $0, generated: false) }) }

    private func addResolved(_ drops: [ShelfResolvedDrop]) {
        guard writable else { return }
        lastError = nil
        for drop in drops where drop.url.isFileURL {
            var url = drop.url.standardizedFileURL
            guard !items.contains(where: { $0.url == url }) else { continue }
            guard let sourceLease = drop.accessLease ?? io.lease(drop.url) else {
                lastError = "Could not access a dropped file; its original was not changed."; continue
            }
            // Internal references are never copied again, even when the shelf
            // folder itself happens to live in a test/temp directory.
            var identity = drop.identity.flatMap { $0.matches(url, in: folder) ? $0 : nil }
            var held = sourceLease
            if !drop.generated && keepsTemporaryFiles && Self.isTemporary(url),
               url.deletingLastPathComponent().standardizedFileURL.path != folder.standardizedFileURL.path {
                if let copy = Self.copyUnique(url, into: folder), let copyLease = io.lease(copy) {
                    url = copy; identity = ShelfFileIdentity.read(copy); held = copyLease
                } else { lastError = "Could not keep a temporary file; its original was not changed." }
            }
            guard !items.contains(where: { $0.url == url }) else { continue }
            let item = ShelfItem(url: url, bookmark: io.bookmark(held.url), generatedIdentity: identity,
                                 referenceIdentity: ShelfFileIdentity.readReference(url))
            items.append(item); leases[item.id] = held
            makeThumbnail(item)
        }
        save()
    }

    @discardableResult func addData(_ data: Data, name: String) -> URL? {
        guard writable, let url = Self.writeUnique(data, name: name, in: folder) else { return nil }
        addResolved([ShelfResolvedDrop(url: url, generated: true)])
        return items.contains(where: { $0.url == url }) ? url : nil
    }

    func remove(_ item: ShelfItem) {
        guard writable else { return }
        lastError = nil
        removeRecord(item.id)
        save()
    }

    private func removeRecord(_ id: UUID) {
        guard writable, let item = items.first(where: { $0.id == id }) else { return }
        guard item.pendingRemoval == nil else {
            lastError = "A previous removal still needs recovery. The file was kept."; return
        }
        if let identity = item.generatedIdentity, identity.matches(item.url, in: folder) {
            guard leases[id]?.hasActiveOperation != true,
                  !(operationBases[id]?.contains { $0.value?.hasActiveOperation == true } ?? false) else {
                lastError = "This shelf copy is in use. Try removing it after the transfer finishes."; return
            }
            guard quarantineAndTrash(item, identity: identity) else { return }
        }
        items.removeAll { $0.id == id }
        thumbnails[item.url] = nil
        leases[item.id] = nil
        operationBases[item.id] = nil
    }

    /// A pathname precheck alone is insufficient: another process can replace
    /// the file before Trash opens that path. Move it exclusively into a new
    /// private directory, then verify the moved inode before asking Trash.
    private func quarantineAndTrash(_ item: ShelfItem, identity: ShelfFileIdentity) -> Bool {
        let stage = folder.appendingPathComponent(".notchako-recovery-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(stage.path, 0o700) == 0, let stageIdentity = ShelfFileIdentity.read(stage),
              let index = items.firstIndex(where: { $0.id == item.id }) else {
            lastError = "Could not prepare a private recovery folder. The shelf copy was kept."; return false
        }
        let pending = ShelfPendingRemoval(stage: stage, stageIdentity: stageIdentity)
        let payload = stage.appendingPathComponent(item.url.lastPathComponent)
        items[index].pendingRemoval = pending
        save() // Journal before moving; a restart can recover an interrupted removal.
        io.beforeQuarantineMove?(item.url)
        guard stageIdentity.matches(stage, in: folder),
              renamex_np(item.url.path, payload.path, UInt32(RENAME_EXCL)) == 0 else {
            clearPending(item.id, pending: pending)
            lastError = "The file changed or could not be moved. Nothing was trashed."; return false
        }
        guard stageIdentity.matches(stage, in: folder), identity.sameObject(as: ShelfFileIdentity.read(payload)) else {
            recoverPending(item.id, message: "The file changed during removal. Nothing was trashed.")
            return false
        }
        do {
            try io.trash(payload)
            clearPending(item.id, pending: pending)
            return true
        } catch {
            recoverPending(item.id, message: "Could not move a shelf copy to Trash.")
            return false
        }
    }

    private func clearPending(_ id: UUID, pending: ShelfPendingRemoval) {
        // Only the exact, empty directory we created may be removed. Never
        // recursively delete a directory containing an unknown/recovery file.
        if pending.stageIdentity.matches(pending.stage, in: folder) { _ = rmdir(pending.stage.path) }
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].pendingRemoval = nil }
    }

    private func recoverPending(_ id: UUID, message: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), let pending = items[index].pendingRemoval else { return }
        let item = items[index]
        let stage = pending.stage
        let payload = stage.appendingPathComponent(item.url.lastPathComponent)
        let prefix = ".notchako-recovery-"
        guard stage.lastPathComponent.hasPrefix(prefix), UUID(uuidString: String(stage.lastPathComponent.dropFirst(prefix.count))) != nil,
              stage.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              item.url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              item.generatedIdentity?.originalPath == item.url.standardizedFileURL.path,
              item.generatedIdentity?.parentPath == folder.resolvingSymlinksInPath().path else {
            lastError = message + " Recovery record was invalid; nothing was moved."
            return
        }
        guard pending.stageIdentity.matches(stage, in: folder) else {
            // Missing stage after a successful Trash/crash is not proof of loss;
            // keep the shelf row and never touch a replaced stage directory.
            var info = stat()
            if lstat(stage.path, &info) != 0 && errno == ENOENT { items[index].pendingRemoval = nil }
            lastError = message + " Recovery folder unavailable; the shelf record was kept."
            return
        }
        var info = stat()
        if lstat(payload.path, &info) != 0 {
            if errno == ENOENT { clearPending(id, pending: pending) }
            lastError = message + " The shelf record was kept."
            return
        }
        if renamex_np(payload.path, item.url.path, UInt32(RENAME_EXCL)) == 0 {
            clearPending(id, pending: pending)
            lastError = message + " The file was restored."
            return
        }
        // The original path is now occupied or unavailable. Keep the exact
        // quarantined bytes in an explicit referenced recovery row, never
        // authorize further automatic deletion from their location.
        let recoveredIdentity = ShelfFileIdentity.read(payload)
        let recoveredLease = io.lease(payload)
        let recovered = ShelfItem(url: payload, bookmark: recoveredLease.flatMap { io.bookmark($0.url) },
                                  id: item.generatedIdentity?.sameObject(as: recoveredIdentity) == true ? id : UUID(),
                                  isAvailable: recoveredLease != nil, referenceIdentity: recoveredIdentity)
        if recovered.id == id {
            thumbnails[item.url] = nil
            items[index] = recovered; leases[id] = recoveredLease
        } else {
            items[index].pendingRemoval = nil
            if !items.contains(where: { $0.url == payload }) {
                items.append(recovered); leases[recovered.id] = recoveredLease
            }
        }
        lastError = message + " The original location was occupied; a recovered reference was kept on the shelf."
    }

    func clear() {
        guard writable else { return }
        lastError = nil
        for id in items.map(\.id) { removeRecord(id) }
        save()
    }

    /// Retry missing/offline/revoked references without silently forgetting any row.
    func prune() {
        guard writable else { return }
        for id in items.filter({ $0.pendingRemoval != nil }).map(\.id) {
            recoverPending(id, message: "Recovered an interrupted removal.")
        }
        for id in items.map(\.id) { refreshItem(id) }
        save()
    }

    /// Resolve the bookmark again before handing a URL to any native consumer.
    /// A readable replacement pathname is not evidence that it is our file.
    private func refreshItem(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let old = items[index]
        var item = old
        let resolved = old.bookmark.flatMap(io.resolve)
        let candidate = resolved?.0 ?? old.url
        let existing = leases[id]
        var lease: ShelfAccessLease?
        if old.pendingRemoval != nil || (old.bookmark != nil && resolved == nil && old.generatedIdentity?.matches(old.url, in: folder) != true) {
            lease = nil
        } else if let existing, existing.url.standardizedFileURL == candidate.standardizedFileURL, io.readable(existing.url) {
            lease = existing
        } else { lease = io.lease(candidate) }
        if let acquired = lease {
            let actual = ShelfFileIdentity.readReference(acquired.url)
            let verified = old.generatedIdentity != nil ? ShelfFileIdentity.read(acquired.url) : actual
            if let expected = old.generatedIdentity ?? old.referenceIdentity, !expected.sameObject(as: verified) {
                lease = nil // Retain the record, never silently adopt a replacement.
            }
            if lease != nil {
                item.url = candidate.standardizedFileURL; item.isAvailable = true
                leases[id] = acquired
                item.referenceIdentity = old.referenceIdentity ?? actual
                if old.bookmark == nil || resolved?.1 == true { item.bookmark = io.bookmark(acquired.url) ?? old.bookmark }
                // Following a verified original outside the managed folder
                // preserves access but permanently relinquishes deletion authority.
                if let identity = item.generatedIdentity, !identity.matches(item.url, in: folder) { item.generatedIdentity = nil }
            }
        }
        if lease == nil { item.isAvailable = false; leases[id] = nil }
        items[index] = item
        if old.url != item.url || !item.isAvailable { thumbnails[old.url] = nil }
        if item.isAvailable && thumbnails[item.url] == nil { makeThumbnail(item) }
    }

    nonisolated static func isTemporary(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = ["/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/",
                     URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/",
                     home + "/Library/Caches/", home + "/.Trash/"]
        return roots.contains { path.hasPrefix($0) } || path.contains("/Library/Containers/") && path.contains("/tmp/")
    }

    /// Materialize into an exclusive private staging directory, then atomically
    /// publish on the same filesystem with RENAME_EXCL. No check-then-write,
    /// even across concurrent callbacks, processes, or pre-existing symlinks.
    private nonisolated static func unique(_ name: String, in folder: URL, operation: (URL) throws -> Void) -> URL? {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = clean.isEmpty || clean == "." || clean == ".." ? "Item" : clean
        let stage = folder.appendingPathComponent(".notchako-stage-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        let stageIdentity = ShelfFileIdentity.read(stage)
        defer { if stageIdentity?.matches(stage, in: folder) == true { try? FileManager.default.removeItem(at: stage) } }
        let staged = stage.appendingPathComponent("payload")
        do { try operation(staged) } catch { return nil }
        let base = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        for n in 1...10_000 {
            let stem = n == 1 ? base : "\(base) \(n)"
            let url = folder.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
            if renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) == 0 { return url }
            guard errno == EEXIST else { return nil }
        }
        return nil
    }

    nonisolated static func copyUnique(_ source: URL, into folder: URL) -> URL? {
        unique(source.lastPathComponent, in: folder) { try FileManager.default.copyItem(at: source, to: $0) }
    }

    nonisolated static func writeUnique(_ data: Data, name: String, in folder: URL) -> URL? {
        unique(name, in: folder) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    func isOwned(_ url: URL) -> Bool {
        items.contains { $0.url.standardizedFileURL.path == url.standardizedFileURL.path && $0.generatedIdentity?.matches(url, in: folder) == true }
    }

    private func save() {
        guard writable, let data = try? JSONEncoder().encode(ShelfState(version: 1, items: items)) else { return }
        store.set(data, forKey: Self.stateKey)
        // Legacy arrays remain untouched as a conservative recovery source.
    }

    func access(_ item: ShelfItem) -> ShelfAccessLease? {
        guard writable else { return nil }
        refreshItem(item.id)
        save()
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { lastError = "This item is no longer on the shelf."; return nil }
        guard items[index].isAvailable, let lease = leases[item.id], io.readable(lease.url) else {
            items[index].isAvailable = false
            thumbnails[items[index].url] = nil
            leases[item.id] = nil
            lastError = "This file is currently unavailable. It was kept on the shelf."
            save(); return nil
        }
        lastError = nil
        var activeBases = (operationBases[item.id] ?? []).filter { $0.value?.hasActiveOperation == true }
        if !activeBases.contains(where: { $0.value === lease }) { activeBases.append(WeakShelfLease(lease)) }
        operationBases[item.id] = activeBases
        return lease.operation()
    }

    func open(_ item: ShelfItem) {
        if let lease = access(item), !NSWorkspace.shared.open(lease.url) { lastError = "Could not open this file." }
    }
    func reveal(_ item: ShelfItem) { if let lease = access(item) { NSWorkspace.shared.activateFileViewerSelecting([lease.url]) } }
    func copy(_ item: ShelfItem) {
        guard let lease = access(item) else { return }
        NSPasteboard.general.clearContents()
        if !NSPasteboard.general.writeObjects([lease.url as NSURL]) { lastError = "Could not copy this file reference." }
    }
    func dragProvider(for item: ShelfItem) -> NSItemProvider {
        guard let lease = access(item) else { return NSItemProvider() }
        return NSItemProvider(contentsOf: lease.url) ?? NSItemProvider()
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard writable else { return false }
        return Self.resolveDrop(providers, savingInto: folder) { [weak self] drops in self?.addResolved(drops) }
    }

    @discardableResult nonisolated static func resolveFiles(_ providers: [NSItemProvider], savingInto folder: URL,
                                                             done: @escaping @MainActor ([URL]) -> Void) -> Bool {
        resolveDrop(providers, savingInto: folder) { done($0.map(\.url)) }
    }

    @discardableResult nonisolated static func resolveDrop(_ providers: [NSItemProvider], savingInto folder: URL,
                                                           done: @escaping @MainActor ([ShelfResolvedDrop]) -> Void) -> Bool {
        let group = DispatchGroup(), lock = NSLock()
        var drops: [ShelfResolvedDrop] = []
        func found(_ drop: ShelfResolvedDrop?) {
            if let drop { lock.lock(); drops.append(drop); lock.unlock() }
            group.leave()
        }
        func save(_ data: Data, _ name: String) -> ShelfResolvedDrop? {
            writeUnique(data, name: name, in: folder).map { ShelfResolvedDrop(url: $0, generated: true) }
        }
        var accepted = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true; group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in found(url.map { ShelfResolvedDrop(url: $0, generated: false, accessLease: ShelfAccessLease.acquire($0)) }) }
            } else if let type = p.registeredTypeIdentifiers.compactMap(UTType.init).first(where: { $0.conforms(to: .image) }) {
                accepted = true; group.enter()
                let name = filename(p.suggestedName ?? "Image", ext: type.preferredFilenameExtension ?? "png")
                p.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in found(data.flatMap { save($0, name) }) }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true; group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    let plist = url.flatMap { try? PropertyListSerialization.data(fromPropertyList: ["URL": $0.absoluteString], format: .xml, options: 0) }
                    found(plist.flatMap { save($0, filename(url?.host() ?? "Link", ext: "webloc")) })
                }
            } else if p.canLoadObject(ofClass: String.self) {
                accepted = true; group.enter()
                _ = p.loadObject(ofClass: String.self) { text, _ in
                    let title = text.map { String($0.prefix(24)).components(separatedBy: .newlines).first ?? "Text" } ?? "Text"
                    found(text.flatMap { save(Data($0.utf8), filename(title, ext: "txt")) })
                }
            }
        }
        group.notify(queue: .main) {
            lock.lock(); let result = drops; lock.unlock()
            MainActor.assumeIsolated { done(result) }
        }
        return accepted
    }

    nonisolated static func filename(_ name: String, ext: String) -> String {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? "Item" : clean
        return (base as NSString).pathExtension.lowercased() == ext.lowercased() ? base : "\(base).\(ext)"
    }

    private func makeThumbnail(_ item: ShelfItem) {
        guard let generate = io.thumbnail, item.isAvailable, let lease = leases[item.id] else { return }
        let url = item.url
        thumbnails[url] = NSWorkspace.shared.icon(forFile: url.path)
        generate(lease.url) { [weak self, lease] image in
            Task { @MainActor in
                _ = lease // Keep security scope through completion.
                guard let self, let image,
                      self.items.contains(where: { $0.id == item.id && $0.url == url && $0.isAvailable }) else { return }
                self.thumbnails[url] = image
            }
        }
    }
}
