import Testing
@testable import CoreIsland

@Suite("Spotify playback transition receipts")
struct SpotifyPlaybackTransitionTests {
    private let paused = SpotifyNowPlayingObserver.Snapshot(
        serialized: "paused|||Teardrop|||Massive Attack|||Mezzanine|||12|||330|||art|||spotify:track:0F1QTIQTjkD31llfgxZvMT"
    )!
    private let playing = SpotifyNowPlayingObserver.Snapshot(
        serialized: "playing|||Teardrop|||Massive Attack|||Mezzanine|||13|||330|||art|||spotify:track:0F1QTIQTjkD31llfgxZvMT"
    )!
    private let next = SpotifyNowPlayingObserver.Snapshot(
        serialized: "playing|||Angel|||Massive Attack|||Mezzanine|||0|||379|||art|||spotify:track:0F1QTIQTjkD31llfgxZvMU"
    )!

    @Test("play and pause require the observed player state")
    func verifiesPlaybackState() {
        #expect(SpotifyNowPlayingObserver.transitionSatisfied(.play, before: paused, after: playing))
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.play, before: paused, after: paused))
        #expect(SpotifyNowPlayingObserver.transitionSatisfied(.pause, before: playing, after: paused))
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.pause, before: playing, after: playing))
    }

    @Test("track navigation requires a different observed track")
    func verifiesTrackIdentity() {
        #expect(SpotifyNowPlayingObserver.transitionSatisfied(.next, before: playing, after: next))
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.next, before: playing, after: playing))
        #expect(SpotifyNowPlayingObserver.transitionSatisfied(.previous, before: next, after: playing))
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.previous, before: next, after: next))
    }

    @Test("stateful controls fail closed without an observed baseline")
    func requiresBaselineForRelativeControls() {
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.togglePlayback, before: nil, after: playing))
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.next, before: nil, after: next))
        #expect(!SpotifyNowPlayingObserver.transitionSatisfied(.previous, before: nil, after: playing))

        #expect(SpotifyNowPlayingObserver.transitionSatisfied(.play, before: nil, after: playing))
        #expect(SpotifyNowPlayingObserver.transitionSatisfied(.pause, before: nil, after: paused))
    }

    @Test("receipt describes the state macOS actually observed")
    func reportsObservedState() {
        #expect(next.receiptMessage == "Spotify is playing: Angel by Massive Attack.")
    }

    @Test("exact-track playback requires the requested URI in the playing state")
    func verifiesRequestedResource() {
        #expect(SpotifyNowPlayingObserver.resourcePlaybackSatisfied(
            "spotify:track:0F1QTIQTjkD31llfgxZvMT",
            snapshot: playing
        ))
        #expect(!SpotifyNowPlayingObserver.resourcePlaybackSatisfied(
            "spotify:track:0F1QTIQTjkD31llfgxZvMT",
            snapshot: paused
        ))
        #expect(!SpotifyNowPlayingObserver.resourcePlaybackSatisfied(
            "spotify:track:0F1QTIQTjkD31llfgxZvMT",
            snapshot: next
        ))
    }
}
