import AppKit
import OSLog

struct MediaDuckingRestoreReceipt: Equatable {
    let disposition: String
    let observedVolume: Int?

    init?(scriptResult: String) {
        let fields = scriptResult.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        let disposition = String(fields[0])
        guard disposition == "restored" || disposition == "preserved" || disposition == "unavailable" else {
            return nil
        }
        if disposition == "unavailable" {
            guard fields[1].isEmpty else { return nil }
            self.observedVolume = nil
        } else {
            guard let volume = Int(fields[1]), (0...100).contains(volume) else { return nil }
            self.observedVolume = volume
        }
        self.disposition = disposition
    }
}

/// Temporarily lowers active media without lowering Core's own system voice.
///
/// NSSpeechSynthesizer and media share the Mac's master output. Changing the
/// master volume would make both quieter, so duck supported players at their
/// application volume instead and restore only if the user did not change it
/// while Core was speaking.
@MainActor
final class MediaPlaybackDucker {
    private static let evidenceLogger = Logger(
        subsystem: "com.hyper.core-island",
        category: "acceptance"
    )

    private struct Snapshot {
        let application: String
        let originalVolume: Int
        let duckedVolume: Int
    }

    private var snapshot: Snapshot?

    func begin() {
        guard snapshot == nil else { return }
        guard let result = run(Self.duckScript), !result.isEmpty else { return }
        let fields = result.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 3,
              let originalVolume = Int(fields[1]),
              let duckedVolume = Int(fields[2])
        else { return }

        snapshot = Snapshot(
            application: String(fields[0]),
            originalVolume: originalVolume,
            duckedVolume: duckedVolume
        )
        recordEvidence(
            event: "began",
            application: String(fields[0]),
            originalVolume: originalVolume,
            duckedVolume: duckedVolume
        )
    }

    func restore() {
        guard let snapshot else { return }
        self.snapshot = nil

        guard snapshot.application == "Spotify" || snapshot.application == "Music" else { return }
        let application = snapshot.application
        // Spotify reports a truncated integer but applies setters on a slightly
        // different scale. Advancing the setter by one restores the exact
        // observed level instead of returning one point quieter.
        let restoreVolume = application == "Spotify"
            ? min(snapshot.originalVolume + 1, 100)
            : snapshot.originalVolume
        let source = """
        if application "\(application)" is running then
          tell application "\(application)"
            set currentVolume to sound volume
            set volumeDelta to currentVolume - \(snapshot.duckedVolume)
            if volumeDelta < 0 then set volumeDelta to volumeDelta * -1
            if volumeDelta is less than or equal to 2 then
              set sound volume to \(restoreVolume)
              return "restored|" & (sound volume as integer)
            end if
            return "preserved|" & (currentVolume as integer)
          end tell
        end if
        return "unavailable|"
        """
        guard let result = run(source), let receipt = MediaDuckingRestoreReceipt(scriptResult: result) else {
            NSLog("Core media ducking restore returned an invalid receipt")
            return
        }
        recordEvidence(
            event: receipt.disposition,
            application: application,
            originalVolume: snapshot.originalVolume,
            duckedVolume: snapshot.duckedVolume,
            observedVolume: receipt.observedVolume
        )
    }

    private func run(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard error == nil else {
            NSLog("Core media ducking failed: %@", error?.description ?? "Unknown AppleScript error")
            return nil
        }
        return result?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func recordEvidence(
        event: String,
        application: String,
        originalVolume: Int,
        duckedVolume: Int,
        observedVolume: Int? = nil
    ) {
        var payload: [String: Any] = [
            "event": event,
            "application": application,
            "original_volume": originalVolume,
            "ducked_volume": duckedVolume,
        ]
        if let observedVolume { payload["observed_volume"] = observedVolume }
        guard
            JSONSerialization.isValidJSONObject(payload),
            let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
            let json = String(data: data, encoding: .utf8)
        else { return }
        Self.evidenceLogger.notice("Core media ducking: \(json, privacy: .public)")
    }

    private static let duckScript = """
    if application "Spotify" is running then
      tell application "Spotify"
        if player state is playing then
          set originalVolume to sound volume
          set duckedVolume to originalVolume * 0.28 as integer
          if duckedVolume < 12 then set duckedVolume to 12
          if duckedVolume > originalVolume then set duckedVolume to originalVolume
          set sound volume to duckedVolume
          return "Spotify|" & originalVolume & "|" & duckedVolume
        end if
      end tell
    end if
    if application "Music" is running then
      tell application "Music"
        if player state is playing then
          set originalVolume to sound volume
          set duckedVolume to originalVolume * 0.28 as integer
          if duckedVolume < 12 then set duckedVolume to 12
          if duckedVolume > originalVolume then set duckedVolume to originalVolume
          set sound volume to duckedVolume
          return "Music|" & originalVolume & "|" & duckedVolume
        end if
      end tell
    end if
    return ""
    """
}
