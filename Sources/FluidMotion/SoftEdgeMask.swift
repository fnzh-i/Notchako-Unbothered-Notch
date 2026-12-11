import SwiftUI

/// A soft "optical window": a true alpha mask that fades to 0% at the top and
/// bottom edges. Works over any background (no painted cover rectangles).
///
/// The fade zones sit in extra room *outside* the glyph box (`overscan`), so a
/// glyph resting in place is always 100% opaque, even while the mask is on.
/// That is why removing the mask after settling causes no visible snap.
public struct SoftEdgeMask: ViewModifier {
    public var active: Bool
    public var topFade: Double
    public var bottomFade: Double
    /// When false the mask stays attached (fully opaque) while inactive. Use that
    /// when removing it would reset child views mid-transition.
    public var removeWhenInactive: Bool
    public var overscan: CGFloat

    public init(active: Bool, topFade: Double = 0.18, bottomFade: Double = 0.18,
                removeWhenInactive: Bool = true, overscan: CGFloat = 0.35) {
        self.active = active
        self.topFade = topFade
        self.bottomFade = bottomFade
        self.removeWhenInactive = removeWhenInactive
        self.overscan = overscan
    }

    public func body(content: Content) -> some View {
        if removeWhenInactive && !active {
            content
        } else {
            content.mask {
                GeometryReader { g in
                    let pad = g.size.height * overscan
                    Group {
                        if active {
                            LinearGradient(stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: topFade),
                                .init(color: .black, location: 1 - bottomFade),
                                .init(color: .clear, location: 1),
                            ], startPoint: .top, endPoint: .bottom)
                        } else {
                            Color.black
                        }
                    }
                    .frame(width: g.size.width + 24, height: g.size.height + pad * 2)
                    .offset(x: -12, y: -pad)
                }
            }
        }
    }
}

/// Wraps any content in a soft-edged masked viewport.
public struct MaskedTextViewport<Content: View>: View {
    @Environment(\.fluidMotion) private var config
    private let active: Bool
    private let content: Content

    public init(active: Bool = true, @ViewBuilder content: () -> Content) {
        self.active = active
        self.content = content()
    }

    public var body: some View {
        content.modifier(SoftEdgeMask(active: active && config.mask.enabled,
                                      topFade: config.mask.topFade,
                                      bottomFade: config.mask.bottomFade))
    }
}
