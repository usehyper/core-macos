import CoreIslandKit
import Foundation

@MainActor
final class SpotifyNowPlayingObserver {
    var onChange: ((IslandActivitySurface?, [String: String]) -> Void)?

    private var timer: Timer?
    private var lastSnapshot: Snapshot?
    private var lastPublishedAt: Date?
    private var isPolling = false

    func start() {
        stop()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.poll() }
        }
        timer?.tolerance = 0.15
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func control(
        _ command: MediaPlaybackCommand,
        completion: ((Bool, String) -> Void)? = nil
    ) {
        Task { [weak self] in
            let result = await Self.send(command)
            guard result.succeeded else {
                NSLog("Core media command failed: %@", result.error)
                completion?(false, result.error)
                return
            }
            completion?(true, result.message)
            guard let self else { return }
            // Force the next snapshot through even when only playback state
            // changed, then retry after Spotify has committed the command.
            lastSnapshot = nil
            self.poll()
            try? await Task.sleep(for: .milliseconds(350))
            self.poll()
        }
    }

    func search(
        query: String,
        completion: ((Bool, String) -> Void)? = nil
    ) {
        Task {
            guard let url = SpotifyResourceRequest.searchURL(for: query) else {
                completion?(false, "The Spotify search query was empty or invalid.")
                return
            }
            let result = await Self.openInBackground(url)
            completion?(
                result.succeeded,
                result.succeeded ? "Opened Spotify search for \(query.trimmingCharacters(in: .whitespacesAndNewlines))." : result.error
            )
        }
    }

    func play(
        resourceURI: String,
        completion: ((Bool, String) -> Void)? = nil
    ) {
        Task { [weak self] in
            guard let uri = SpotifyResourceRequest.validatedTrackURI(resourceURI) else {
                completion?(false, "The Spotify track URI was invalid.")
                return
            }
            let firstAttempt = await Self.playTrack(uri)
            guard firstAttempt.succeeded else {
                completion?(false, firstAttempt.error)
                return
            }

            var observed = await Self.waitForResourcePlayback(uri)
            if observed == nil {
                // A cold Spotify launch can accept the first AppleScript command
                // before its player is ready. Retry this exact idempotent target
                // once, but never report success without observed playback.
                let secondAttempt = await Self.playTrack(uri)
                guard secondAttempt.succeeded else {
                    completion?(false, secondAttempt.error)
                    return
                }
                observed = await Self.waitForResourcePlayback(uri)
            }

            guard let observed else {
                completion?(false, "Spotify accepted the requested track but did not play it.")
                return
            }
            completion?(true, observed.receiptMessage)
            guard let self else { return }
            lastSnapshot = nil
            self.poll()
            try? await Task.sleep(for: .milliseconds(350))
            self.poll()
        }
    }

    private func poll() {
        guard !isPolling else { return }
        isPolling = true
        Task { [weak self] in
            let serialized = await Self.readSpotifySnapshot()
            guard let self else { return }
            isPolling = false
            let snapshot = Snapshot(serialized: serialized)
            let now = Date()
            let refreshExpired = lastPublishedAt.map { now.timeIntervalSince($0) >= 30 } ?? true
            guard snapshot != lastSnapshot || refreshExpired else { return }
            lastSnapshot = snapshot
            lastPublishedAt = now
            // The island only renders actively playing media, but Core still
            // needs the observed paused/stopped track. Do not erase perception
            // merely because the visual surface is intentionally hidden.
            onChange?(
                snapshot.flatMap(\.activitySurface),
                snapshot?.signalData ?? [
                    "application": "Spotify",
                    "status": "unavailable",
                    "summary": "Spotify playback is unavailable.",
                ]
            )
        }
    }

    private nonisolated static func readSpotifySnapshot() async -> String {
        await Task.detached(priority: .utility) {
            let source = """
            if application "Spotify" is not running then return ""
            tell application "Spotify"
              if player state is stopped then return "stopped|||Spotify|||Ready||||||0|||0||||||"
              set t to current track
              return (player state as text) & "|||" & (name of t) & "|||" & (artist of t) & "|||" & (album of t) & "|||" & (player position as text) & "|||" & ((duration of t) / 1000 as text) & "|||" & (artwork url of t) & "|||" & (spotify url of t)
            end tell
            """
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return ""
            }
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                process.terminate()
                return ""
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }.value
    }

    private nonisolated static func send(_ command: MediaPlaybackCommand) async -> ScriptResult {
        let before = Snapshot(serialized: await readSpotifySnapshot())
        let firstAttempt = await execute(command)
        guard firstAttempt.succeeded else { return firstAttempt }

        if let after = await waitForTransition(command, from: before) {
            return ScriptResult(
                succeeded: true,
                message: after.receiptMessage,
                error: ""
            )
        }

        // Spotify commonly interprets the first previous command as "restart
        // this track" once playback has advanced. The user asked for the prior
        // song, so retry exactly once only after observing that the track did
        // not change. Every other command remains one effect per invocation.
        if case .previous = command {
            let secondAttempt = await execute(command)
            guard secondAttempt.succeeded else { return secondAttempt }
            if let after = await waitForTransition(command, from: before) {
                return ScriptResult(
                    succeeded: true,
                    message: after.receiptMessage,
                    error: ""
                )
            }
        }

        return ScriptResult(
            succeeded: false,
            message: "",
            error: transitionFailure(command)
        )
    }

    private nonisolated static func execute(_ command: MediaPlaybackCommand) async -> ScriptResult {
        let instructions = switch command {
        case .previous:
            """
            set player position to 0
            previous track
            """
        case .play:
            "play"
        case .pause:
            "pause"
        case .togglePlayback:
            "playpause"
        case .next:
            "next track"
        }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            let error = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            let source = """
            tell application "Spotify"
              \(instructions)
            end tell
            """
            process.arguments = ["-e", source]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = error
            do {
                try process.run()
            } catch {
                return ScriptResult(succeeded: false, message: "", error: error.localizedDescription)
            }
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
            if process.isRunning {
                process.terminate()
                return ScriptResult(succeeded: false, message: "", error: "Spotify did not answer within two seconds.")
            }
            let message = String(
                data: error.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ScriptResult(
                succeeded: process.terminationStatus == 0,
                message: process.terminationStatus == 0 ? "Spotify playback updated." : "",
                error: message.isEmpty ? "osascript exited with status \(process.terminationStatus)." : message
            )
        }.value
    }

    private nonisolated static func waitForTransition(
        _ command: MediaPlaybackCommand,
        from before: Snapshot?
    ) async -> Snapshot? {
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let after = Snapshot(serialized: await readSpotifySnapshot()) else { continue }
            if transitionSatisfied(command, before: before, after: after) {
                return after
            }
        }
        return nil
    }

    private nonisolated static func waitForResourcePlayback(_ resourceURI: String) async -> Snapshot? {
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let snapshot = Snapshot(serialized: await readSpotifySnapshot()) else { continue }
            if resourcePlaybackSatisfied(resourceURI, snapshot: snapshot) {
                return snapshot
            }
        }
        return nil
    }

    nonisolated static func resourcePlaybackSatisfied(
        _ resourceURI: String,
        snapshot: Snapshot
    ) -> Bool {
        snapshot.normalizedState == "playing" && snapshot.spotifyURL == resourceURI
    }

    nonisolated static func transitionSatisfied(
        _ command: MediaPlaybackCommand,
        before: Snapshot?,
        after: Snapshot
    ) -> Bool {
        switch command {
        case .play:
            after.normalizedState == "playing"
        case .pause:
            after.normalizedState == "paused" || after.normalizedState == "stopped"
        case .togglePlayback:
            before.map { $0.normalizedState != after.normalizedState } ?? false
        case .next, .previous:
            before.map { $0.trackIdentity != after.trackIdentity } ?? false
        }
    }

    private nonisolated static func transitionFailure(_ command: MediaPlaybackCommand) -> String {
        switch command {
        case .play:
            "Spotify accepted play but did not enter the playing state."
        case .pause:
            "Spotify accepted pause but did not stop playback."
        case .togglePlayback:
            "Spotify accepted the playback toggle but its state did not change."
        case .next:
            "Spotify accepted next but the current track did not change."
        case .previous:
            "Spotify accepted previous but no prior track became current."
        }
    }

    private nonisolated static func openInBackground(_ url: URL) async -> ScriptResult {
        await Task.detached(priority: .userInitiated) {
            await runProcess(
                executable: "/usr/bin/open",
                arguments: ["-g", url.absoluteString],
                timeoutMessage: "Spotify search did not open within two seconds."
            )
        }.value
    }

    private nonisolated static func playTrack(_ uri: String) async -> ScriptResult {
        await Task.detached(priority: .userInitiated) {
            let source = """
            on run argv
              tell application "Spotify" to play track (item 1 of argv)
            end run
            """
            return await runProcess(
                executable: "/usr/bin/osascript",
                arguments: ["-e", source, "--", uri],
                timeoutMessage: "Spotify did not start the requested track within two seconds."
            )
        }.value
    }

    private nonisolated static func runProcess(
        executable: String,
        arguments: [String],
        timeoutMessage: String
    ) async -> ScriptResult {
        let process = Process()
        let error = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = error
        do {
            try process.run()
        } catch {
            return ScriptResult(succeeded: false, message: "", error: error.localizedDescription)
        }
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        if process.isRunning {
            process.terminate()
            return ScriptResult(succeeded: false, message: "", error: timeoutMessage)
        }
        let errorMessage = String(
            data: error.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ScriptResult(
            succeeded: process.terminationStatus == 0,
            message: "",
            error: errorMessage.isEmpty ? "Process exited with status \(process.terminationStatus)." : errorMessage
        )
    }

    private struct ScriptResult: Sendable {
        let succeeded: Bool
        let message: String
        let error: String
    }

    struct Snapshot: Equatable {
        let state: String
        let title: String
        let artist: String
        let album: String
        let position: String
        let duration: String
        let artworkURL: String
        let spotifyURL: String

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.state == rhs.state
                && lhs.title == rhs.title
                && lhs.artist == rhs.artist
                && lhs.album == rhs.album
                && lhs.duration == rhs.duration
                && lhs.artworkURL == rhs.artworkURL
                && lhs.spotifyURL == rhs.spotifyURL
        }

        init?(serialized: String) {
            guard !serialized.isEmpty else { return nil }
            let fields = serialized.components(separatedBy: "|||")
            guard fields.count >= 8 else { return nil }
            (state, title, artist, album) = (fields[0], fields[1], fields[2], fields[3])
            (position, duration, artworkURL, spotifyURL) = (fields[4], fields[5], fields[6], fields[7])
        }

        var normalizedState: String { state.lowercased() }

        var trackIdentity: String {
            if !spotifyURL.isEmpty { return spotifyURL }
            return [title, artist, album]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .joined(separator: "|")
        }

        var receiptMessage: String {
            let track = title.isEmpty ? "Spotify" : title
            let attribution = artist.isEmpty ? "" : " by \(artist)"
            return "Spotify is \(normalizedState): \(track)\(attribution)."
        }

        var activitySurface: IslandActivitySurface? {
            guard state.caseInsensitiveCompare("playing") == .orderedSame else { return nil }
            return IslandActivitySurface(
                id: "spotify-now-playing",
                app: "Spotify",
                title: title,
                detail: artist.isEmpty ? album : artist,
                metadata: [
                    "playback": state,
                    "album": album,
                    "position": position,
                    "duration": duration,
                    "artwork_url": artworkURL,
                    "spotify_url": spotifyURL,
                ]
            )
        }

        var signalData: [String: String] {
            let normalizedState = state.lowercased()
            var data: [String: String] = [
                "application": "Spotify",
                "status": "available",
                "playback": normalizedState,
                "title": title,
                "artist": artist,
                "album": album,
                "position": position,
                "duration": duration,
                "artwork_url": artworkURL,
                "spotify_url": spotifyURL,
            ]
            if title.isEmpty {
                data["summary"] = "Spotify is \(normalizedState)."
            } else if artist.isEmpty {
                data["summary"] = "Spotify is \(normalizedState): \(title)."
            } else {
                data["summary"] = "Spotify is \(normalizedState): \(title) by \(artist)."
            }
            return data
        }
    }
}
