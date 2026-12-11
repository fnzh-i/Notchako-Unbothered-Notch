import AppKit
import MachO
import SwiftUI

/// Notako's look: its colours, its App Store page, and Tako the dog.
enum Notako {
    static let appStore = URL(string: "https://apps.apple.com/app/id6806778468")!

    static let gold = Color(hex: 0xFFBF1F)
    static let orange = Color(hex: 0xF27A21)
    static let yellow = Color(hex: 0xFFD24A)
    static let brown = Color(hex: 0x5A3418)

    @MainActor static func openAppStore() {
        Sounds.play(.press)
        NSWorkspace.shared.open(appStore)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Tako, Notako's dog, peeking over a ledge. A vector drawing
/// (Support/Notako/tako-peeking.svg) built into the app, so it's sharp at any size.
struct TakoMark: View {
    static let image: NSImage? = {
        var size: UInt = 0
        let header = UnsafeRawPointer(#dsohandle).assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__TEXT", "__tako", &size), size > 0 else { return nil }
        return NSImage(data: Data(bytes: bytes, count: Int(size)))
    }()

    /// Width ÷ height of the drawing.
    static var aspect: CGFloat {
        guard let s = image?.size, s.height > 0 else { return 1.28 }
        return s.width / s.height
    }

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "dog.fill").resizable().foregroundStyle(Notako.gold)
            }
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityLabel("Tako, the Notako dog")
    }
}

/// A note split the way Notako shows it: a bold title, the body, and #tags.
struct NoteParts: Equatable {
    var title: String
    var body: String
    var tags: [String]

    init(_ text: String) {
        var lines = text.components(separatedBy: .newlines)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        let rawTitle = lines.first ?? ""
        // "# Heading" style titles drop their markdown hashes.
        title = rawTitle.replacingOccurrences(of: #"^\s*#+\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let rest = lines.dropFirst().joined(separator: "\n")

        var found: [String] = []
        for match in text.matches(of: #/(?:^|\s)#([\p{L}\p{N}_-]+)/#) {
            let tag = String(match.1)
            if !found.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { found.append(tag) }
        }
        tags = found
        // The body shows without its tags; they get their own pills.
        body = rest.replacing(#/(?:^|[ \t])#[\p{L}\p{N}_-]+/#, with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
