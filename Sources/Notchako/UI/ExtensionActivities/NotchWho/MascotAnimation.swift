import CoreGraphics
import NotchWhoContract
import SwiftUI

/// Everything the mascot shows at rest for one expression/phase. The view animates
/// between poses: stroke geometry through `Animatable` shapes, the rest through
/// native opacity/offset/scale/rotation modifiers.
struct MascotPose: Equatable {
    var leftEye: StrokePoints
    var rightEye: StrokePoints
    var mouth: StrokePoints
    var eyes: Double = 1          // eye opacity (0 under the sunglasses)
    var mouthStroke: Double = 1
    var mouthFill: Double = 0     // opacity of the filled grin layer
    var brackets: Double = 1      // 1 = shown, 0 = retracted
    var sunglasses: Double = 0    // 1 = fully descended
    var sparkle: Double = 0
    var gaze: CGSize = .zero      // static eye offset in canvas units
    var tilt: Double = 0          // degrees, features only
    var visibility: Double = 1
    /// Identity used for crossfades when Reduce Motion is on.
    var expression: MascotExpression

    init(expression: MascotExpression, phase: NotchWhoPhase? = nil, sparkle: Bool = false) {
        self.expression = expression
        (leftEye, rightEye) = MascotEyes.strokes(for: expression)
        let mouth = MascotMouth.shape(for: expression)
        self.mouth = mouth.stroke
        mouthFill = mouth.filled ? 1 : 0
        switch expression {
        case .hidden:
            eyes = 0; mouthStroke = 0; brackets = 0; visibility = 0
        case .cool:
            eyes = 0; brackets = 0; sunglasses = 1; self.sparkle = sparkle ? 1 : 0
        default: break
        }
        switch phase {
        case .livenessChallenge(let direction): gaze = Self.gaze(toward: direction)
        case .unrecognized: tilt = -7       // asymmetric "who dis?" tilt
        default: break
        }
    }

    /// 5 canvas units ≈ 2.2pt at the 28pt notch size: clearly visible, still inside the brackets.
    static func gaze(toward direction: LookDirection, distance: CGFloat = 5) -> CGSize {
        switch direction {
        case .left: CGSize(width: -distance, height: 0)
        case .right: CGSize(width: distance, height: 0)
        case .up: CGSize(width: 0, height: -distance)
        case .down: CGSize(width: 0, height: distance)
        }
    }

    /// Same face with the eyes still closed, used for the sleepy → open entrance.
    var entranceStart: MascotPose {
        var pose = self
        (pose.leftEye, pose.rightEye) = MascotEyes.strokes(for: .sleepy)
        return pose
    }

    /// Stroked and filled outlines that would be visible, for tests and previews.
    func visiblePaths(in rect: CGRect) -> [Path] {
        guard visibility > 0 else { return [] }
        var paths: [Path] = []
        if brackets > 0 { paths.append(MascotBracketsShape().path(in: rect)) }
        if eyes > 0 { paths.append(MascotEyesShape(left: leftEye, right: rightEye).path(in: rect)) }
        if mouthStroke > 0 { paths.append(MascotMouthShape(stroke: mouth).path(in: rect)) }
        if mouthFill > 0 { paths.append(MascotMouthShape(stroke: mouth, closed: true).path(in: rect)) }
        if sunglasses > 0 { paths.append(MascotSunglassesShape().path(in: rect)) }
        if sparkle > 0 { paths.append(MascotSparkleShape().path(in: rect)) }
        return paths.filter { !$0.isEmpty }
    }
}

/// The motion table. All timing is driven by phase changes; nothing here polls.
enum MascotMotion {
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.78, blendDuration: 0.1)
    static let entrance = Animation.easeOut(duration: 0.25)
    static let reducedCrossfade = Animation.easeInOut(duration: 0.2)

    /// One-shot effects that only fire on a specific phase transition.
    enum Cue: Equatable { case successSequence, shake }

    static func cue(from old: NotchWhoPhase?, to new: NotchWhoPhase?) -> Cue? {
        if old == .recognized, new == .welcome { return .successSequence }
        if new == .retry, old != .retry { return .shake }
        return nil
    }

    static func animation(for phase: NotchWhoPhase?) -> Animation {
        switch phase {
        case .idle: .easeOut(duration: 0.25)                 // dismissal fade
        case .initializing, .poorLighting: .easeInOut(duration: 0.25)
        case .faceDetected: .easeOut(duration: 0.18)         // eye expansion
        case .verifying: .easeInOut(duration: 0.3)           // squint / think
        case .unrecognized, .retry: .easeInOut(duration: 0.3)
        case .timeout: .easeInOut(duration: 0.4)             // eyes slowly close
        case .welcome: .spring(response: 0.4, dampingFraction: 0.78, blendDuration: 0.1)
        default: spring                                       // recognized: ~350ms spring
        }
    }

    /// Whether the idle-free glance loop should run. Only while actively looking.
    static func glances(in phase: NotchWhoPhase?) -> Bool {
        switch phase {
        case .searching, .livenessChallenge: true
        default: false
        }
    }

    /// Glance direction (canvas units at amplitude 1) and the keyframe amplitudes a → b → c.
    static func glancePlan(for phase: NotchWhoPhase?) -> (vector: CGSize, a: Double, b: Double, c: Double) {
        if case .livenessChallenge(let direction) = phase {
            // Point toward the requested direction, ease partway back, repeat.
            return (MascotPose.gaze(toward: direction, distance: 1.5), 1, 0.35, 0)
        }
        return (CGSize(width: 3, height: 0), -1, 1, 0)        // subtle left / right look-around
    }

    /// Signature recognized → welcome sequence: widen, happy, shades on + smirk, sparkle.
    static func successSteps(from current: MascotPose, to target: MascotPose) -> [(pose: MascotPose, animation: Animation)] {
        var widen = current
        (widen.leftEye, widen.rightEye) = MascotEyes.strokes(for: .attentive)
        // Matching mouth, so the widened eyes never touch the grin's outline.
        widen.mouth = MascotMouth.shape(for: .attentive).stroke
        widen.mouthFill = 0
        var happy = current
        (happy.leftEye, happy.rightEye) = MascotEyes.strokes(for: .recognized)
        var shades = target
        shades.sparkle = 0
        return [
            (widen, .easeOut(duration: 0.12)),
            (happy, .easeInOut(duration: 0.15)),
            (shades, .spring(response: 0.4, dampingFraction: 0.72, blendDuration: 0.1)),
            (target, .spring(response: 0.3, dampingFraction: 0.6)),
        ]
    }
}
