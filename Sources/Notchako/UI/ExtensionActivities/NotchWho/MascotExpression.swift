import NotchWhoContract

/// Facial expressions the mascot can show. The mascot only ever receives these
/// (or a `NotchWhoPhase`), never camera frames or scores.
enum MascotExpression: String, CaseIterable, Sendable, Identifiable {
    case hidden, sleepy, searching, attentive, thinking, recognized, cool, confused, squint, neutral, winking
    var id: Self { self }
}

extension NotchWhoPhase {
    /// NotchWho reports what is happening; Notchako decides which face goes with it.
    var expression: MascotExpression {
        switch self {
        case .idle: .hidden
        case .initializing: .sleepy
        case .searching, .livenessChallenge: .searching
        case .faceDetected: .attentive
        case .verifying: .thinking
        case .recognized: .recognized
        case .welcome: .cool
        case .unrecognized, .retry: .confused
        case .poorLighting: .squint
        case .timeout: .sleepy
        case .cameraUnavailable, .authenticationFallback: .neutral
        }
    }
}
