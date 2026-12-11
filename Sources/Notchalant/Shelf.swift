import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// One thing on the shelf: always a real file on disk, so dragging it back
/// out gives you the full original file.
struct ShelfItem: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

/// The shelf: files you drop on the notch, kept until you remove them.
/// Dropped files stay where they are (the shelf just remembers them).
/// Things that aren't files yet, like an image dragged from a web page,
/// are saved into Notchalant's own shelf folder.
@Observable
@MainActor
final class ShelfStore {
    private(set) var items: [ShelfItem] = []
    private(set) var thumbnails: [URL: NSImage] = [:]

    @ObservationIgnored private let store: UserDefaults
    /// Where dropped images/text that aren't files yet are saved.
    let folder: URL

    nonisolated static let defaultFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Notchalant/Shelf", isDirectory: true)

    /// Types the notch accepts when you drop something on it.
    static let dropTypes: [UTType] = [.fileURL, .image, .url, .plainText]

    init(store: UserDefaults = .standard, folder: URL = ShelfStore.defaultFolder) {
        self.store = store
        self.folder = folder
        let paths = store.stringArray(forKey: "shelfItems") ?? []
        items = paths.map { ShelfItem(url: URL(fileURLWithPath: $0)) }
        prune()
        items.forEach(makeThumbnail)
    }

    // MARK: Adding and removing

    func add(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let url = url.standardizedFileURL
            guard !items.contains(where: { $0.url == url }),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            items.append(ShelfItem(url: url))
            makeThumbnail(ShelfItem(url: url))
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
        // Only delete files Notchalant made itself, never your own files.
        if isOwned(item.url) { try? FileManager.default.removeItem(at: item.url) }
        save()
    }

    func clear() { items.forEach(remove) }

    /// Drops files that were moved or deleted elsewhere.
    func prune() {
        let before = items.count
        items.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
        if items.count != before { save() }
    }

    func isOwned(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    private func save() {
        store.set(items.map(\.url.path), forKey: "shelfItems")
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
