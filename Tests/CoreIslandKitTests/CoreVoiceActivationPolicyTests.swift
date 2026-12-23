import Testing
@testable import CoreIslandKit

struct CoreVoiceActivationPolicyTests {
    @Test("hands-free Option hold interrupts a speaking turn")
    func handsFreeHoldInterruptsSpeaking() {
        #expect(CoreVoiceActivationPolicy.action(
            phase: .speaking,
            trigger: .optionHold,
            handsFree: true
        ) == .beginListening(automaticEndpointing: true))
    }

    @Test("visible microphone interrupts processing instead of doing nothing")
    func microphoneInterruptsProcessing() {
        #expect(CoreVoiceActivationPolicy.action(
            phase: .processing,
            trigger: .visibleMicrophone,
            handsFree: false
        ) == .beginListening(automaticEndpointing: true))
    }

    @Test("manual Option hold remains push-to-talk")
    func manualHoldDisablesAutomaticEndpointing() {
        #expect(CoreVoiceActivationPolicy.action(
            phase: .ready,
            trigger: .optionHold,
            handsFree: false
        ) == .beginListening(automaticEndpointing: false))
    }

    @Test("microphone finishes an open utterance")
    func microphoneFinishesListening() {
        #expect(CoreVoiceActivationPolicy.action(
            phase: .listening,
            trigger: .visibleMicrophone,
            handsFree: true
        ) == .finishListening)
    }

    @Test("microphone retries a stalled permission request")
    func microphoneRetriesPermissionRequest() {
        #expect(CoreVoiceActivationPolicy.action(
            phase: .requestingPermission,
            trigger: .visibleMicrophone,
            handsFree: true
        ) == .beginListening(automaticEndpointing: true))
    }

    @Test("disabling hands-free closes duplex capture while Core is speaking")
    func disablingHandsFreeClosesSpeakingCapture() {
        #expect(CoreVoiceActivationPolicy.shouldStopCaptureWhenDisablingHandsFree(
            phase: .speaking,
            isCapturingAudio: true
        ))
        #expect(!CoreVoiceActivationPolicy.shouldStopCaptureWhenDisablingHandsFree(
            phase: .speaking,
            isCapturingAudio: false
        ))
    }

    @Test("disabling hands-free cancels a pending permission request")
    func disablingHandsFreeCancelsPendingPermission() {
        #expect(CoreVoiceActivationPolicy.shouldStopCaptureWhenDisablingHandsFree(
            phase: .requestingPermission,
            isCapturingAudio: false
        ))
    }
}
