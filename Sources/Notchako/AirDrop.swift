import AppKit

/// Sends files with AirDrop using macOS's own AirDrop window.
@MainActor
enum AirDrop {
    /// Where dropped images/links/text are saved before sending.
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(EditionStorage.folderName)/AirDrop", isDirectory: true)

    static var isAvailable: Bool { NSSharingService(named: .sendViaAirDrop) != nil }

    /// Opens the AirDrop window for these files.
    static func send(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else { NSSound.beep(); return }
        // The AirDrop window needs Notchako to be in front for a moment.
        NSApp.activate()
        service.perform(withItems: urls)
    }

    /// Clears old temporary files from earlier sends.
    static func cleanUp() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let dayAgo = Date().addingTimeInterval(-86_400)
        for f in files {
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < dayAgo { try? fm.removeItem(at: f) }
        }
    }
}
