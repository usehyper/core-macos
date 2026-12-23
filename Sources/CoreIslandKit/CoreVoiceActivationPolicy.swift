public enum CoreVoiceActivationPhase: Equatable, Sendable {
    case off
    case requestingPermission
    case ready
    case listening
    case processing
    case speaking
    case denied
    case failure
}

public enum CoreVoiceActivationTrigger: Equatable, Sendable {
    case optionTap
    case optionHold
    case visibleMicrophone
}

public enum CoreVoiceActivationAction: Equatable, Sendable {
    case none
    case finishListening
    case beginListening(automaticEndpointing: Bool)
}

/// Keeps every native voice entry point on one turn-taking contract.
/// Processing and speaking are interruptible states, including when the
/// hands-free preference is enabled.
public enum CoreVoiceActivationPolicy {
    public static func action(
        phase: CoreVoiceActivationPhase,
        trigger: CoreVoiceActivationTrigger,
        handsFree: Bool
    ) -> CoreVoiceActivationAction {
        switch phase {
        case .requestingPermission:
            // A first-use TCC callback can remain pending after the user has
            // granted access, especially while Core is an accessory app.
            // Let an explicit microphone click supersede that stale request.
            return trigger == .visibleMicrophone
                ? .beginListening(automaticEndpointing: true)
                : .none
        case .listening:
            return trigger == .visibleMicrophone ? .finishListening : .none
        case .off, .ready, .processing, .speaking, .denied, .failure:
            let automaticEndpointing = trigger != .optionHold || handsFree
            return .beginListening(automaticEndpointing: automaticEndpointing)
        }
    }

    /// Turning hands-free off must also close a duplex barge-in capture that
    /// may be running underneath the speaking state. The spoken response can
    /// continue; only the microphone session is released.
    public static func shouldStopCaptureWhenDisablingHandsFree(
        phase: CoreVoiceActivationPhase,
        isCapturingAudio: Bool
    ) -> Bool {
        isCapturingAudio || phase == .listening || phase == .requestingPermission
    }
}
