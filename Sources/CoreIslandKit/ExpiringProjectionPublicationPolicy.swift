import Foundation

/// Keeps mutable, expiring observations fresh without turning stable polling
/// into an event stream. A changed fingerprint publishes immediately; an
/// unchanged projection publishes only when its bounded heartbeat is due.
public enum ExpiringProjectionPublicationPolicy {
    public static func shouldPublish(
        fingerprint: String,
        previousFingerprint: String?,
        now: Date,
        lastPublishedAt: Date?,
        maximumSilence: TimeInterval
    ) -> Bool {
        guard fingerprint == previousFingerprint, let lastPublishedAt else { return true }
        let elapsed = now.timeIntervalSince(lastPublishedAt)
        return elapsed < 0 || elapsed >= maximumSilence
    }
}
