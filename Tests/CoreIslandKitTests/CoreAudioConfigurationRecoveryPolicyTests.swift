import Testing
@testable import CoreIslandKit

struct CoreAudioConfigurationRecoveryPolicyTests {
    private let mono48K = CoreAudioInputFormatSignature(
        sampleRate: 48_000,
        formatID: 1,
        formatFlags: 2,
        bytesPerPacket: 4,
        framesPerPacket: 1,
        bytesPerFrame: 4,
        channelsPerFrame: 1,
        bitsPerChannel: 32
    )

    @Test("inactive capture ignores configuration notifications")
    func ignoresInactiveCapture() {
        #expect(!CoreAudioConfigurationRecoveryPolicy.shouldRecover(
            captureActive: false,
            engineRunning: false,
            activeFormat: mono48K,
            currentFormat: nil
        ))
    }

    @Test("stopped capture engine is recovered")
    func recoversStoppedEngine() {
        #expect(CoreAudioConfigurationRecoveryPolicy.shouldRecover(
            captureActive: true,
            engineRunning: false,
            activeFormat: mono48K,
            currentFormat: mono48K
        ))
    }

    @Test("running engine with stable input format ignores notification burst")
    func ignoresStableRunningEngine() {
        #expect(!CoreAudioConfigurationRecoveryPolicy.shouldRecover(
            captureActive: true,
            engineRunning: true,
            activeFormat: mono48K,
            currentFormat: mono48K
        ))
    }

    @Test("running engine is rebuilt when its input format changed")
    func recoversChangedInputFormat() {
        let stereo48K = CoreAudioInputFormatSignature(
            sampleRate: 48_000,
            formatID: 1,
            formatFlags: 2,
            bytesPerPacket: 8,
            framesPerPacket: 1,
            bytesPerFrame: 8,
            channelsPerFrame: 2,
            bitsPerChannel: 32
        )

        #expect(CoreAudioConfigurationRecoveryPolicy.shouldRecover(
            captureActive: true,
            engineRunning: true,
            activeFormat: mono48K,
            currentFormat: stereo48K
        ))
    }
}
