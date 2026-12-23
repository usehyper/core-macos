import Foundation
import Testing
import CoreIslandKit
@testable import CoreIsland

@Suite("Terminal device bridge scope")
struct CoreTerminalDeviceBridgeTests {
    let identity = CoreEntityIdentity(userEntityID: "user.fixture", deviceEntityID: "device.fixture", authority: "local-keychain")

    private func action(_ overrides: [String: Any] = [:]) throws -> CoreDeviceActionRequested {
        var fields: [String: Any] = [
            "schema_version": 1, "invocation_id": "capability.invocation.fixture",
            "entity_id": "user.fixture", "device_id": "device.fixture",
            "conversation_id": "core-tui-fixture", "capability": "core.workspace.read",
            "action": "read_file", "application": "core-studio", "bundle_id": "com.hyper.core-island",
            "occurred_at": "2026-09-13T00:00:00Z", "path": "/workspace/fixture.txt",
        ]
        fields.merge(overrides) { _, new in new }
        return try JSONDecoder().decode(CoreDeviceActionRequested.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test("queued effects cannot execute after their canonical deadline")
    func deadlineCheck() throws {
        let scope = CoreTerminalDeviceScope(identity: identity)
        let now = Date(timeIntervalSince1970: 1000)
        #expect(throws: BridgeError.self) { try scope.validateDeadline(nil, required: true, now: now) }
        #expect(throws: BridgeError.self) { try scope.validateDeadline("invalid", required: true, now: now) }
        #expect(throws: BridgeError.self) { try scope.validateDeadline("1970-01-01T00:16:40.000Z", required: true, now: now) }
        try scope.validateDeadline("1970-01-01T00:16:41.000Z", required: true, now: now)
        try scope.validateDeadline(nil, required: false, now: now)
    }

    @Test("only registered conversations with matching device and capability execute")
    func rejectsWrongScope() throws {
        var scope = CoreTerminalDeviceScope(identity: identity)
        #expect(throws: BridgeError.self) { try scope.validate(action(), approved: true) }
        try scope.register("core-tui-fixture")
        try scope.validate(action(), approved: false)
        for fields in [
            ["entity_id": "another-user"], ["device_id": "another-device"],
            ["conversation_id": "core-tui-another"], ["capability": "core.workspace.write"],
            ["bundle_id": "another-app"], ["invocation_id": "untrusted"],
        ] {
            #expect(throws: BridgeError.self) { try scope.validate(action(fields), approved: true) }
        }
    }

    @Test("commands and writes need explicit approval even with valid device scope")
    func requiresApproval() throws {
        var scope = CoreTerminalDeviceScope(identity: identity)
        try scope.register("core-tui-fixture")
        for (name, capability) in [("write_file", "core.workspace.write"), ("edit_file", "core.workspace.edit"), ("run_command", "core.workspace.run")] {
            let request = try action(["action": name, "capability": capability])
            #expect(throws: BridgeError.self) { try scope.validate(request, approved: false) }
            try scope.validate(request, approved: true)
        }
    }

    @Test("invalid conversation registrations are refused")
    func rejectsInvalidRegistration() {
        var scope = CoreTerminalDeviceScope(identity: identity)
        for value in ["", "other-conversation", "core-tui-\n", "core-tui-" + String(repeating: "x", count: 513)] {
            #expect(throws: BridgeError.self) { try scope.register(value) }
        }
    }
}
