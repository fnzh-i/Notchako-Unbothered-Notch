import AppKit
import SwiftUI

/// Compact notch row: mascot on the left, "NOTCHWHO" label over the status line.
/// The host places it below the hardware notch strip, so nothing covers the camera;
/// it never draws a camera indicator of its own.
public struct NotchWhoActivityView: View {
    private let phase: NotchWhoPhase

    public static let contentHeight: CGFloat = 52
    static let mascotSize: CGFloat = 28
    static let spacing: CGFloat = 14
    static let horizontalPadding: CGFloat = 18
    static let labelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let labelTracking: CGFloat = 1.75
    static let messageFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    static let label = "NOTCHWHO"

    public init(phase: NotchWhoPhase) { self.phase = phase }

    public var body: some View {
        HStack(spacing: Self.spacing) {
            NotchWhoMascot(phase: phase, size: Self.mascotSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: Self.label)
                    .font(Font(Self.labelFont))
                    .tracking(Self.labelTracking)
                    .foregroundStyle(MascotGeometry.foreground.opacity(0.55))
                Text(verbatim: phase.message)   // already localized by NotchWhoPhase
                    .font(Font(Self.messageFont))
                    .foregroundStyle(MascotGeometry.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: phase.message)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Self.horizontalPadding)
        .frame(height: Self.contentHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "NotchWho: \(phase.message)"))
    }

    /// Width the row needs for `phase`, so the notch can size itself to the message.
    public static func contentWidth(for phase: NotchWhoPhase) -> CGFloat {
        let text = max(width(of: phase.message, font: messageFont),
                       width(of: label, font: labelFont, kern: labelTracking))
        return ceil(horizontalPadding * 2 + mascotSize + spacing + text + 2)
    }

    private static func width(of string: String, font: NSFont, kern: CGFloat = 0) -> CGFloat {
        NSAttributedString(string: string, attributes: [.font: font, .kern: kern]).size().width
    }
}
