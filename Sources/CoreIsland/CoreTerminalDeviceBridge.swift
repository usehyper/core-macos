import Foundation
import CoreIslandKit

/// A stdio front door to the existing native executor, not an agent or tool loop.
/// The parent ACP adapter receives Core device-action events and owns the TUI
/// approval exchange. No listener, inference, new identity, or memory store.
struct CoreTerminalDeviceScope {
    let identity: CoreEntityIdentity
    private(set) var conversations: Set<String> = []

    mutating func register(_ conversation: String) throws {
        guard conversation.hasPrefix("core-tui-"), conversation.count <= 512,
              !conversation.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw BridgeError.invalidScope
        }
        conversations.insert(conversation)
    }

    func validateDeadline(_ value: String?, required: Bool, now: Date = Date()) throws {
        guard let value else {
            if required { throw BridgeError.expiredAction }
            return
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var expiry = formatter.date(from: value)
        if expiry == nil {
            formatter.formatOptions = [.withInternetDateTime]
            expiry = formatter.date(from: value)
        }
        guard let expiry, expiry > now else { throw BridgeError.expiredAction }
    }

    func validate(_ action: CoreDeviceActionRequested, approved: Bool) throws {
        guard action.schemaVersion == 1,
              action.entityID == identity.userEntityID,
              action.deviceID == identity.deviceEntityID,
              conversations.contains(action.conversationID),
              action.invocationID.hasPrefix("capability.invocation."),
              action.application == "core-studio", action.bundleID == "com.hyper.core-island" else {
            throw BridgeError.invalidScope
        }
        let capabilities = [
            "list_files": "core.workspace.list", "find_projects": "core.workspace.project.find",
            "read_file": "core.workspace.read", "search_files": "core.workspace.search",
            "write_file": "core.workspace.write", "edit_file": "core.workspace.edit",
            "run_command": "core.workspace.run", "get_artifact_runtime": "core.workspace.runtime.get",
            "stop_artifact_runtime": "core.workspace.runtime.stop", "renew_artifact_runtime": "core.workspace.runtime.renew",
        ]
        guard capabilities[action.action] == action.capability else { throw BridgeError.invalidScope }
        let reads: Set<String> = ["list_files", "find_projects", "read_file", "search_files", "get_artifact_runtime"]
        guard reads.contains(action.action) || approved else { throw BridgeError.approvalRequired }
    }
}

enum BridgeError: LocalizedError {
    case invalidScope, approvalRequired, missingIdentity, invalidRequest, expiredAction
    var errorDescription: String? {
        switch self {
        case .expiredAction: "Core device action deadline is missing or expired; no work was executed."
        case .invalidScope: "Device action is outside the registered terminal identity or capability scope."
        case .approvalRequired: "This workspace action requires explicit TUI approval."
        case .missingIdentity: "Core Island's existing Keychain identity is unavailable. Open Core and complete setup first."
        case .invalidRequest: "Invalid terminal device request."
        }
    }
}

private struct TerminalDeviceRequest: Decodable {
    let id: Int
    let method: String
    let conversationID: String?
    let action: CoreDeviceActionRequested?
    let approved: Bool?
    let expiresAt: String?
}

@MainActor
func runCoreTerminalDeviceBridge() async -> Int32 {
    guard let identity = KeychainEntityIdentityStore().existingIdentity() else {
        FileHandle.standardError.write(Data("\(BridgeError.missingIdentity.localizedDescription)\n".utf8))
        return 1
    }
    var scope = CoreTerminalDeviceScope(identity: identity)
    let executor = CoreLocalWorkspaceExecutor()
    var receipts: [String: (CoreDeviceActionRequested, CoreWorkspaceExecutionOutcome)] = [:]
    while let line = readLine() {
        var id: Int?
        do {
            guard line.utf8.count <= 4 * 1024 * 1024 else { throw BridgeError.invalidRequest }
            let request = try JSONDecoder().decode(TerminalDeviceRequest.self, from: Data(line.utf8))
            id = request.id
            let result: [String: Any]
            switch request.method {
            case "identity":
                result = ["entity_id": identity.userEntityID, "device_id": identity.deviceEntityID,
                          "identity_authority": identity.authority]
            case "session/register":
                guard let conversation = request.conversationID else { throw BridgeError.invalidRequest }
                try scope.register(conversation)
                result = ["registered": true]
            case "workspace/execute":
                guard let action = request.action else { throw BridgeError.invalidRequest }
                try scope.validate(action, approved: request.approved == true)
                let outcome: CoreWorkspaceExecutionOutcome
                if let prior = receipts[action.invocationID] {
                    guard prior.0 == action else { throw BridgeError.invalidRequest }
                    outcome = prior.1
                }
                else {
                    try scope.validateDeadline(request.expiresAt, required: request.approved == true)
                    guard receipts.count < 10_000 else { throw BridgeError.invalidRequest }
                    outcome = await executor.execute(action)
                    receipts[action.invocationID] = (action, outcome)
                }
                result = ["success": outcome.success, "message": outcome.message,
                          "result": outcome.result.mapValues(\.foundationValue)]
            default: throw BridgeError.invalidRequest
            }
            let data = try JSONSerialization.data(withJSONObject: ["id": request.id, "result": result])
            FileHandle.standardOutput.write(data + Data([10]))
        } catch {
            let response: [String: Any] = ["id": id.map { $0 as Any } ?? NSNull(), "error": error.localizedDescription]
            if let data = try? JSONSerialization.data(withJSONObject: response) {
                FileHandle.standardOutput.write(data + Data([10]))
            }
        }
    }
    return 0
}
