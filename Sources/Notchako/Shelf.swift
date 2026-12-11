import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// One thing on the shelf: always a real file on disk, so dragging it back
/// out gives you the full original file.
struct ShelfItem: Identifiable, Equatable {
    let url: URL
    /// A macOS "bookmark" to the file: still finds it after it's renamed or moved.
    var bookmark: Data?
    var id: URL { url }
    var name: String { url.lastPathComponent }

    init(url: URL, bookmark: Data? = nil) {
        self.url = url
        self.bookmark = bookmark ?? (try? url.bookmarkData(options: Self.createOptions,
                                                           includingResourceValuesForKeys: nil, relativeTo: nil))
    }

    /// The Mac App Store build runs in Apple's sandbox, where a file you
    /// dropped can only be opened again after a restart through a
    /// "security-scoped" bookmark.
    #if APPSTORE
    static let createOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
    static let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
    #else
    static let createOptions: URL.BookmarkCreationOptions = []
    static let resolveOptions: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    #endif

    /// Files the sandbox has already opened for us this session.
    @MainActor private static var accessing: Set<String> = []

    /// Where the file is now, following renames and moves.
    @MainActor func resolved() -> ShelfItem? {
        if Self.accessing.contains(url.path) || bookmark == nil || !Self.createOptions.contains(.withSecurityScope),
           FileManager.default.fileExists(atPath: url.path) {
            return self
        }
        guard let bookmark else { return nil }
        var stale = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: Self.resolveOptions,
                                   relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if Self.createOptions.contains(.withSecurityScope), found.startAccessingSecurityScopedResource() {
            Self.accessing.insert(found.standardizedFileURL.path)
        }
        guard FileManager.default.fileExists(atPath: found.path) else { return nil }
        return ShelfItem(url: found.standardizedFileURL, bookmark: stale ? nil : bookmark)
    }
}

/// The shelf: files you drop on the notch, kept until you remove them, even
/// after quitting the app or restarting the Mac. Everything stays on this Mac.
///
/// Your files stay where they are (the shelf just remembers them, and follows
/// them if you rename or move them). Things that aren't files yet, like an
/// image dragged from a web page, and files sitting in temporary folders that
/// macOS empties on restart, are saved into Notchako's own shelf folder.
@Observable
@MainActor
final class ShelfStore {
    private(set) var items: [ShelfItem] = []
    private(set) var thumbnails: [URL: NSImage] = [:]

    @ObservationIgnored private let store: UserDefaults
    /// Where dropped images/text that aren't files yet are saved.
    let folder: URL

    nonisolated static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    nonisolated static let defaultFolder = supportFolder.appendingPathComponent("Notchako/Shelf", isDirectory: true)

    /// Notchako used to be called Notchalant: moves its old folder over once,
    /// and points saved shelf items at the new place.
    nonisolated static func moveLegacyFolder(store: UserDefaults, support: URL = supportFolder) {
        let fm = FileManager.default
        let old = support.appendingPathComponent("Notchalant", isDirectory: true)
        let new = support.appendingPathComponent("Notchako", isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path),
              (try? fm.moveItem(at: old, to: new)) != nil,
              let paths = store.stringArray(forKey: "shelfItems") else { return }
        let prefix = old.path + "/"
        store.set(paths.map { $0.hasPrefix(prefix) ? new.path + "/" + $0.dropFirst(prefix.count) : $0 },
                  forKey: "shelfItems")
    }

    /// Types the notch accepts when you drop something on it.
    static let dropTypes: [UTType] = [.fileURL, .image, .url, .plainText]

    /// Copy files from temporary folders so they survive a restart.
    @ObservationIgnored let keepsTemporaryFiles: Bool

    init(store: UserDefaults = .standard, folder: URL = ShelfStore.defaultFolder, keepsTemporaryFiles: Bool = true) {
        if folder == Self.defaultFolder { Self.moveLegacyFolder(store: store) }
        self.store = store
        self.folder = folder
        self.keepsTemporaryFiles = keepsTemporaryFiles
        let paths = store.stringArray(forKey: "shelfItems") ?? []
        let bookmarks = store.array(forKey: "shelfBookmarks") as? [Data] ?? []
        items = paths.enumerated().map { i, path in
            ShelfItem(url: URL(fileURLWithPath: path), bookmark: i < bookmarks.count ? bookmarks[i] : nil)
        }
        prune()
        save()
        items.forEach(makeThumbnail)
    }

    // MARK: Adding and removing

    func add(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            var url = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            // macOS empties temporary folders, so keep our own copy.
            if keepsTemporaryFiles && Self.isTemporary(url) && !isOwned(url),
               let copy = Self.copyUnique(url, into: folder) {
                url = copy
            }
            guard !items.contains(where: { $0.url == url }) else { continue }
            let item = ShelfItem(url: url)
            items.append(item)
            makeThumbnail(item)
        }
        save()
    }

    /// Saves raw data (e.g. an image from a web page) as a file, then shelves it.
    @discardableResult
    func addData(_ data: Data, name: String) -> URL? {
        guard let url = Self.writeUnique(data, name: name, in: folder) else { return nil }
        add([url])
        return url
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0 == item }
        thumbnails[item.url] = nil
        // Only delete files Notchako made itself, never your own files.
        if isOwned(item.url) { try? FileManager.default.removeItem(at: item.url) }
        save()
    }

    func clear() { items.forEach(remove) }

    /// Follows files that were renamed or moved, and drops ones that were deleted.
    func prune() {
        let before = items
        items = items.compactMap { $0.resolved() }
        for item in items where before.first(where: { $0.url == item.url }) == nil { makeThumbnail(item) }
        if items != before { save() }
    }

    /// Folders macOS clears out (on restart or now and then).
    nonisolated static func isTemporary(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = ["/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/",
                     URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/",
                     home + "/Library/Caches/", home + "/.Trash/"]
        return roots.contains { path.hasPrefix($0) } || path.contains("/Library/Containers/") && path.contains("/tmp/")
    }

    /// Copies a file into `folder`, adding " 2", " 3"… instead of overwriting.
    nonisolated static func copyUnique(_ source: URL, into folder: URL) -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder.appendingPathComponent(source.lastPathComponent)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            url = folder.appendingPathComponent(name)
            n += 1
        }
        return (try? FileManager.default.copyItem(at: source, to: url)) != nil ? url : nil
    }

    func isOwned(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    /// Saved on this Mac only (Notchako's settings file), right away.
    private func save() {
        store.set(items.map(\.url.path), forKey: "shelfItems")
        store.set(items.map { $0.bookmark ?? Data() }, forKey: "shelfBookmarks")
    }

    // MARK: Actions

    func open(_ item: ShelfItem) { NSWorkspace.shared.open(item.url) }
    func reveal(_ item: ShelfItem) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    func copy(_ item: ShelfItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item.url as NSURL])
    }

    /// For dragging an item back out: hands over the real file.
    func dragProvider(for item: ShelfItem) -> NSItemProvider {
        NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
    }

    // MARK: Dropping in

    /// Accepts files, images, links and text dropped on the notch.
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        Self.resolveFiles(providers, savingInto: folder) { [weak self] urls in self?.add(urls) }
    }

    /// Turns whatever was dropped into real files. Files are used as they are;
    /// images, links and text are saved into `folder` first. Calls `done` once,
    /// on the main thread, with everything that worked. Returns false if
    /// nothing usable was dropped.
    @discardableResult
    nonisolated static func resolveFiles(_ providers: [NSItemProvider], savingInto folder: URL,
                             done: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        func found(_ url: URL?) {
            if let url { lock.lock(); urls.append(url); lock.unlock() }
            group.leave()
        }
        func save(_ data: Data, _ name: String) -> URL? { writeUnique(data, name: name, in: folder) }

        var accepted = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true; group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in found(url) }
            } else if let type = p.registeredTypeIdentifiers.compactMap(UTType.init).first(where: { $0.conforms(to: .image) }) {
                accepted = true; group.enter()
                let name = filename(p.suggestedName ?? "Image", ext: type.preferredFilenameExtension ?? "png")
                p.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    found(data.flatMap { save($0, name) })
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true; group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    // A web link becomes a .webloc file you can double-click.
                    let plist = url.flatMap {
                        try? PropertyListSerialization.data(fromPropertyList: ["URL": $0.absoluteString], format: .xml, options: 0)
                    }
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
            let result = urls
            MainActor.assumeIsolated { done(result) }
        }
        return accepted
    }

    /// Writes data to `folder/name`, adding " 2", " 3"… instead of overwriting.
    nonisolated static func writeUnique(_ data: Data, name: String, in folder: URL) -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return (try? data.write(to: url)) != nil ? url : nil
    }

    nonisolated static func filename(_ name: String, ext: String) -> String {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? "Item" : clean
        return (base as NSString).pathExtension.lowercased() == ext.lowercased() ? base : "\(base).\(ext)"
    }

    // MARK: Thumbnails

    /// Real previews for images, PDFs, videos…; the app icon for everything else.
    private func makeThumbnail(_ item: ShelfItem) {
        let url = item.url
        thumbnails[url] = NSWorkspace.shared.icon(forFile: url.path)
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96),
                                                   scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            guard let image = rep?.nsImage else { return }
            Task { @MainActor in
                if self.items.contains(where: { $0.url == url }) { self.thumbnails[url] = image }
            }
        }
    }
}
