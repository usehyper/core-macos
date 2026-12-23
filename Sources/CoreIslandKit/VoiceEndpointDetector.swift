import Foundation

/// Local, provider-independent end-of-turn detection. Audio energy determines
/// when speech stopped; transcript stability prevents committing while Apple's
/// recognizer is still revising the final words.
public struct VoiceEndpointDetector: Sendable {
    public struct Configuration: Sendable {
        public var silenceDuration: TimeInterval
        public var transcriptStabilityDuration: TimeInterval
        public var maximumStableTranscriptDuration: TimeInterval
        public var minimumSpeechDuration: TimeInterval
        public var thresholdMarginDB: Float

        public init(
            silenceDuration: TimeInterval = 1.15,
            transcriptStabilityDuration: TimeInterval = 0.45,
            maximumStableTranscriptDuration: TimeInterval = 2.0,
            minimumSpeechDuration: TimeInterval = 0.20,
            thresholdMarginDB: Float = 10
        ) {
            self.silenceDuration = silenceDuration
            self.transcriptStabilityDuration = transcriptStabilityDuration
            self.maximumStableTranscriptDuration = maximumStableTranscriptDuration
            self.minimumSpeechDuration = minimumSpeechDuration
            self.thresholdMarginDB = thresholdMarginDB
        }
    }

    private let configuration: Configuration
    private var noiseFloorDB: Float = -60
    private var speechStartedAt: TimeInterval?
    private var lastSpeechAt: TimeInterval?
    private var lastTranscriptChangeAt: TimeInterval?
    private var lastTranscript = ""
    private var transcriptIsAvailable = false
    private var emitted = false
    public private(set) var lastEndpointSilenceDuration: TimeInterval?

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    public mutating func reset() {
        noiseFloorDB = -60
        speechStartedAt = nil
        lastSpeechAt = nil
        lastTranscriptChangeAt = nil
        lastTranscript = ""
        transcriptIsAvailable = false
        emitted = false
        lastEndpointSilenceDuration = nil
    }

    public mutating func noteTranscript(_ transcript: String, at timestamp: TimeInterval) {
        let normalized = transcript
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        transcriptIsAvailable = true
        guard normalized != lastTranscript else { return }
        lastTranscript = normalized
        lastTranscriptChangeAt = timestamp

        // A recognizer transcript is itself authoritative evidence that the
        // user spoke. Quiet microphones can produce valid words without ever
        // crossing the raw-energy threshold, which previously left hands-free
        // capture listening forever instead of committing the turn.
        if speechStartedAt == nil {
            speechStartedAt = timestamp - configuration.minimumSpeechDuration
        }
        lastSpeechAt = timestamp
    }

    public mutating func observe(powerDB: Float, at timestamp: TimeInterval) -> Bool {
        guard !emitted else { return false }

        // Before recognition produces words, audio energy alone cannot prove
        // that the user is speaking. Calibrate against the current room first
        // so a fan, open speakers, or a sensitive microphone does not become a
        // permanent utterance that hands-free mode can never submit.
        guard transcriptIsAvailable else {
            noiseFloorDB = max(-72, min(-38, (noiseFloorDB * 0.80) + (powerDB * 0.20)))
            return false
        }

        // Once the recognizer has produced a stable utterance, sustained
        // speaker bleed or room noise must not keep hands-free capture open
        // forever. Transcript changes still extend this deadline, so natural
        // speech continues while the recognizer is hearing new words.
        if let speechStartedAt,
           let lastSpeechAt,
           let lastTranscriptChangeAt,
           lastSpeechAt - speechStartedAt >= configuration.minimumSpeechDuration,
           timestamp - lastTranscriptChangeAt >= configuration.maximumStableTranscriptDuration {
            emitted = true
            lastEndpointSilenceDuration = nil
            return true
        }

        let threshold = min(-30, max(-48, noiseFloorDB + configuration.thresholdMarginDB))
        if powerDB >= threshold {
            if speechStartedAt == nil { speechStartedAt = timestamp }
            lastSpeechAt = timestamp
            return false
        }

        guard let speechStartedAt,
              let lastSpeechAt,
              let lastTranscriptChangeAt,
              lastSpeechAt - speechStartedAt >= configuration.minimumSpeechDuration,
              timestamp - lastSpeechAt >= configuration.silenceDuration,
              timestamp - lastTranscriptChangeAt >= configuration.transcriptStabilityDuration
        else { return false }

        emitted = true
        lastEndpointSilenceDuration = timestamp - lastSpeechAt
        return true
    }
}
