import AppKit
import XCTest
@testable import CoreIsland
import CoreIslandKit

@MainActor
final class AutonomySettingsRenderTests: XCTestCase {
    func testSettingsWindowWithoutNetworkOrKeychainAccess() async throws {
        _ = NSApplication.shared
        let controller = CoreSettingsWindowController(accountEmail: "fixture@example.invalid", connectionLabel: "Fixture", actions: CoreSettingsActions(
            readAutonomy: {
                guard let value = ProcessInfo.processInfo.environment["CORE_SETTINGS_FIXTURE_MODE"] else {
                    throw AutonomyModeClient.ClientError.signInRequired
                }
                let json = "{\"entity_id\":\"fixture\",\"enabled\":\(value == "on" ? "true" : "false"),\"revision\":8}"
                return try JSONDecoder().decode(AutonomyModeState.self, from: Data(json.utf8))
            },
            setAutonomy: { _, _ in throw AutonomyModeClient.ClientError.signInRequired },
            setHandsFreeVoice: { _ in }, setSpokenResponses: { _ in },
            setWeatherContext: { _ in }, setShortcutsContext: { _ in },
            setAppActivity: { _ in }, setVoiceReactiveMotion: { _ in },
            setMotionProfile: { _ in }, openMicrophonePrivacy: {}
        ))
        defer { controller.close() }
        let view = try XCTUnwrap(controller.window?.contentView)
        controller.window?.appearance = NSAppearance(named: .aqua)
        controller.window?.orderBack(nil)
        try await Task.sleep(for: .milliseconds(250))
        view.setFrameSize(NSSize(width: 680, height: 470))
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.displayIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 600)
        XCTAssertGreaterThan(bitmap.pixelsHigh, 400)
        if let path = ProcessInfo.processInfo.environment["CORE_SETTINGS_RENDER_PATH"] {
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(controller.window!.windowNumber), path]
            try capture.run()
            capture.waitUntilExit()
            XCTAssertEqual(capture.terminationStatus, 0, "Window capture unavailable")
        }
    }
}
