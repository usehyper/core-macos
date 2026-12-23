public struct CoreAudioInputFormatSignature: Equatable, Sendable {
    public let sampleRate: Double
    public let formatID: UInt32
    public let formatFlags: UInt32
    public let bytesPerPacket: UInt32
    public let framesPerPacket: UInt32
    public let bytesPerFrame: UInt32
    public let channelsPerFrame: UInt32
    public let bitsPerChannel: UInt32

    public init(
        sampleRate: Double,
        formatID: UInt32,
        formatFlags: UInt32,
        bytesPerPacket: UInt32,
        framesPerPacket: UInt32,
        bytesPerFrame: UInt32,
        channelsPerFrame: UInt32,
        bitsPerChannel: UInt32
    ) {
        self.sampleRate = sampleRate
        self.formatID = formatID
        self.formatFlags = formatFlags
        self.bytesPerPacket = bytesPerPacket
        self.framesPerPacket = framesPerPacket
        self.bytesPerFrame = bytesPerFrame
        self.channelsPerFrame = channelsPerFrame
        self.bitsPerChannel = bitsPerChannel
    }
}

public enum CoreAudioConfigurationRecoveryPolicy {
    /// AVAudioEngine stops and uninitializes itself for a real I/O format
    /// change. Notifications can also arrive in bursts while the graph is
    /// settling, so an already-running engine with the expected format must
    /// not be torn down again.
    public static func shouldRecover(
        captureActive: Bool,
        engineRunning: Bool,
        activeFormat: CoreAudioInputFormatSignature?,
        currentFormat: CoreAudioInputFormatSignature?
    ) -> Bool {
        guard captureActive else { return false }
        return !engineRunning || activeFormat != currentFormat
    }
}
