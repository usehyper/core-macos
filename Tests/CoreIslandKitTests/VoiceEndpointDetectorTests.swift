import Testing
@testable import CoreIslandKit

@Suite("Voice endpoint detector")
struct VoiceEndpointDetectorTests {
    @Test("does not end a turn during a natural pause")
    func preservesNaturalPause() {
        var detector = VoiceEndpointDetector()
        detector.noteTranscript("Tell me a story", at: 0.4)
        #expect(detector.observe(powerDB: -22, at: 0.0) == false)
        #expect(detector.observe(powerDB: -22, at: 0.4) == false)
        #expect(detector.observe(powerDB: -65, at: 1.1) == false)
        #expect(detector.observe(powerDB: -20, at: 1.2) == false)
    }

    @Test("ends after speech, a stable transcript, and sustained silence")
    func endsStableUtterance() {
        var detector = VoiceEndpointDetector()
        #expect(detector.observe(powerDB: -20, at: 0.0) == false)
        detector.noteTranscript("Build the app", at: 0.3)
        #expect(detector.observe(powerDB: -21, at: 0.4) == false)
        #expect(detector.observe(powerDB: -65, at: 1.2) == false)
        #expect(detector.observe(powerDB: -65, at: 1.56) == true)
        #expect(abs((detector.lastEndpointSilenceDuration ?? 0) - 1.16) < 0.001)
        #expect(detector.observe(powerDB: -65, at: 2.0) == false)
    }

    @Test("identical partial callbacks do not postpone a stable endpoint")
    func ignoresRepeatedIdenticalTranscriptCallbacks() {
        var detector = VoiceEndpointDetector()
        #expect(detector.observe(powerDB: -20, at: 0.0) == false)
        detector.noteTranscript("Build the app", at: 0.3)
        #expect(detector.observe(powerDB: -21, at: 0.4) == false)
        detector.noteTranscript("Build   the app", at: 1.0)
        detector.noteTranscript("Build the app", at: 1.3)
        #expect(detector.observe(powerDB: -65, at: 1.56) == true)
    }

    @Test("never submits background noise without recognized words")
    func ignoresNoiseWithoutTranscript() {
        var detector = VoiceEndpointDetector()
        #expect(detector.observe(powerDB: -20, at: 0.0) == false)
        #expect(detector.observe(powerDB: -65, at: 2.0) == false)
    }

    @Test("recognized quiet speech still reaches an endpoint")
    func endsRecognizedSpeechBelowEnergyThreshold() {
        var detector = VoiceEndpointDetector()
        #expect(detector.observe(powerDB: -62, at: 0.0) == false)
        detector.noteTranscript("Core what time is it", at: 0.4)
        #expect(detector.observe(powerDB: -62, at: 1.2) == false)
        #expect(detector.observe(powerDB: -62, at: 1.56) == true)
    }

    @Test("steady room noise does not keep a recognized turn open forever")
    func calibratesBeforeFirstTranscript() {
        var detector = VoiceEndpointDetector()

        for sample in 0..<20 {
            #expect(detector.observe(powerDB: -40, at: Double(sample) * 0.02) == false)
        }

        detector.noteTranscript("What is on my calendar", at: 0.5)
        #expect(detector.observe(powerDB: -40, at: 1.2) == false)
        #expect(detector.observe(powerDB: -40, at: 1.7) == true)
    }

    @Test("stable recognized speech commits despite sustained loud playback")
    func stableTranscriptOutlivesSpeakerBleed() {
        var detector = VoiceEndpointDetector()

        for sample in 0..<20 {
            #expect(detector.observe(powerDB: -52, at: Double(sample) * 0.02) == false)
        }
        detector.noteTranscript("Yeah", at: 0.5)

        #expect(detector.observe(powerDB: -18, at: 1.8) == false)
        #expect(detector.observe(powerDB: -18, at: 2.51) == true)
        #expect(detector.lastEndpointSilenceDuration == nil)
    }
}
