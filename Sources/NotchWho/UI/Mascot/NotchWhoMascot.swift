import SwiftUI

/// The NotchWho mascot: scanning brackets around a minimal two-eye face.
/// Purely presentational; it only ever sees a phase or an expression.
public struct NotchWhoMascot: View {
    private struct Input: Equatable {
        var phase: NotchWhoPhase?
        var expression: MascotExpression
        var sparkle: Bool
    }

    private let input: Input
    private let size: CGFloat
    private let entrance: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pose: MascotPose
    @State private var shakes = 0
    /// Bumped on every input change so an in-flight success sequence stops.
    @State private var generation = 0

    public init(phase: NotchWhoPhase, size: CGFloat = 28) {
        self.init(input: Input(phase: phase, expression: phase.expression, sparkle: phase == .welcome), size: size)
    }

    public init(expression: MascotExpression, size: CGFloat = 28, sparkle: Bool = false) {
        self.init(input: Input(phase: nil, expression: expression, sparkle: sparkle), size: size)
    }

    /// `entrance: false` renders the resting pose immediately (static renders, tests).
    init(expression: MascotExpression, size: CGFloat, sparkle: Bool, entrance: Bool) {
        self.init(input: Input(phase: nil, expression: expression, sparkle: sparkle), size: size, entrance: entrance)
    }

    private init(input: Input, size: CGFloat, entrance: Bool = true) {
        self.input = input
        self.size = size
        let target = Self.pose(for: input)
        // Sleepy → open on first appearance, except for faces that start closed/hidden/shaded.
        self.entrance = entrance && ![.hidden, .sleepy, .cool].contains(input.expression)
        _pose = State(initialValue: self.entrance ? target.entranceStart : target)
    }

    private static func pose(for input: Input) -> MascotPose {
        MascotPose(expression: input.expression, phase: input.phase, sparkle: input.sparkle)
    }

    public var body: some View {
        ZStack {
            face
                // Reduce Motion: crossfade whole expressions instead of morphing/moving.
                .id(reduceMotion ? pose.expression : nil)
                .transition(.opacity)
        }
        .frame(width: size, height: size)
        .opacity(pose.visibility)
        .keyframeAnimator(initialValue: 0.0, trigger: shakes) { content, x in
            content.offset(x: x * MascotGeometry.scale(for: size))
        } keyframes: { _ in
            KeyframeTrack {   // ~300ms small shake for "retry"
                CubicKeyframe(-3, duration: 0.06)
                CubicKeyframe(3, duration: 0.07)
                CubicKeyframe(-2, duration: 0.06)
                CubicKeyframe(1, duration: 0.05)
                CubicKeyframe(0, duration: 0.06)
            }
        }
        .accessibilityHidden(true)
        .onAppear {
            guard pose != Self.pose(for: input) else { return }
            if reduceMotion { pose = Self.pose(for: input) }
            else { withAnimation(MascotMotion.entrance) { pose = Self.pose(for: input) } }
        }
        .onChange(of: input) { old, new in update(from: old, to: new) }
    }

    private var face: some View {
        let style = MascotGeometry.strokeStyle(for: size)
        let unit = MascotGeometry.scale(for: size)
        let ink = MascotGeometry.foreground
        let glance = MascotMotion.glancePlan(for: input.phase)
        return ZStack {
            MascotBracketsShape()
                .stroke(ink, style: style)
                .scaleEffect(1.15 - 0.15 * pose.brackets)   // retract outward as they fade
                .opacity(pose.brackets)

            ZStack {
                MascotEyesShape(left: pose.leftEye, right: pose.rightEye)
                    .stroke(ink, style: style)
                    .opacity(pose.eyes)
                    .offset(x: pose.gaze.width * unit, y: pose.gaze.height * unit)
                    // Runs only while searching / in a liveness challenge; otherwise static.
                    .keyframeAnimator(initialValue: 0.0, repeating: !reduceMotion && MascotMotion.glances(in: input.phase)) { content, amount in
                        content.offset(x: glance.vector.width * amount * unit, y: glance.vector.height * amount * unit)
                    } keyframes: { _ in
                        KeyframeTrack {
                            CubicKeyframe(0, duration: 0.4)
                            CubicKeyframe(glance.a, duration: 0.8)
                            LinearKeyframe(glance.a, duration: 0.3)
                            CubicKeyframe(glance.b, duration: 1.0)
                            LinearKeyframe(glance.b, duration: 0.3)
                            CubicKeyframe(glance.c, duration: 0.8)
                        }
                    }

                MascotMouthShape(stroke: pose.mouth)
                    .stroke(ink, style: style)
                    .opacity(pose.mouthStroke)
                MascotMouthShape(stroke: pose.mouth, closed: true)
                    .fill(ink)
                    .overlay(MascotMouthShape(stroke: pose.mouth, closed: true).stroke(ink, style: style))
                    .opacity(pose.mouthFill)
            }
            .rotationEffect(.degrees(pose.tilt))

            MascotSunglassesShape()
                .fill(ink)
                .offset(y: -(1 - pose.sunglasses) * 14 * unit)   // descend into place
                .opacity(pose.sunglasses)

            MascotSparkleShape()
                .fill(MascotGeometry.sparkleColor)
                .scaleEffect(0.3 + 0.7 * pose.sparkle, anchor: MascotSparkleShape.anchor)
                .opacity(pose.sparkle)
        }
    }

    private func update(from old: Input, to new: Input) {
        generation &+= 1
        let target = Self.pose(for: new)
        if reduceMotion {
            withAnimation(MascotMotion.reducedCrossfade) { pose = target }
            return
        }
        switch MascotMotion.cue(from: old.phase, to: new.phase) {
        case .successSequence:
            runSteps(MascotMotion.successSteps(from: pose, to: target), index: 0, generation: generation)
        case .shake:
            shakes &+= 1
            withAnimation(MascotMotion.animation(for: new.phase)) { pose = target }
        case nil:
            withAnimation(new.phase == nil ? MascotMotion.spring : MascotMotion.animation(for: new.phase)) { pose = target }
        }
    }

    /// Chains animation steps via completion handlers (no timers); a newer input wins.
    private func runSteps(_ steps: [(pose: MascotPose, animation: Animation)], index: Int, generation token: Int) {
        guard index < steps.count, token == generation else { return }
        withAnimation(steps[index].animation, completionCriteria: .logicallyComplete) {
            pose = steps[index].pose
        } completion: {
            runSteps(steps, index: index + 1, generation: token)
        }
    }
}

/// Static renders of every expression, for previews and tests.
enum MascotGallery {
    @MainActor
    static func image(_ expression: MascotExpression, size: CGFloat, sparkle: Bool = false,
                      background: Color? = nil, scale: CGFloat = 2) -> CGImage? {
        let mascot = NotchWhoMascot(expression: expression, size: size, sparkle: sparkle, entrance: false)
            .padding(size * 0.25)
            .background(background ?? .clear)
        let renderer = ImageRenderer(content: mascot)
        renderer.scale = scale
        return renderer.cgImage
    }

    @MainActor
    static func renderAll(size: CGFloat, background: Color? = nil) -> [(MascotExpression, CGImage)] {
        MascotExpression.allCases.compactMap { expression in
            image(expression, size: size, sparkle: expression == .cool, background: background).map { (expression, $0) }
        }
    }
}

#if DEBUG
struct NotchWhoMascot_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: 16) {
            ForEach(MascotExpression.allCases) { NotchWhoMascot(expression: $0, size: 32, sparkle: $0 == .cool) }
        }
        .padding(20)
        .background(.black, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding()
    }
}
#endif
