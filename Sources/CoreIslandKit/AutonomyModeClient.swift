import Foundation

public struct AutonomyModeState: Decodable, Sendable {
    public let entityID: String
    public let enabled: Bool
    public let revision: Int
    enum CodingKeys: String, CodingKey {
        case entityID = "entity_id", enabled, revision
    }
}

/// User-authenticated platform broker only. No Core operator credential or
/// caller-supplied principal is sent by the desktop app.
public struct AutonomyModeClient: Sendable {
    public let baseURL: URL
    private let session: URLSession
    public init(baseURL: URL, session: URLSession = .shared) { self.baseURL = baseURL; self.session = session }

    public func read(token: String) async throws -> AutonomyModeState {
        try await request(token: token, body: nil)
    }

    public func set(enabled: Bool, expectedRevision: Int, token: String) async throws -> AutonomyModeState {
        let body = Update(enabled: enabled, expected_revision: expectedRevision,
                          request_id: "native.autonomy.\(UUID().uuidString)",
                          reason: "Operator changed autonomy in Core Settings")
        return try await request(token: token, body: JSONEncoder().encode(body))
    }

    private struct Update: Encodable {
        let enabled: Bool
        let expected_revision: Int
        let request_id: String
        let reason: String
    }
    private struct Envelope: Decodable { let mode: AutonomyModeState }

    private func request(token: String, body: Data?) async throws -> AutonomyModeState {
        guard !token.isEmpty else { throw ClientError.signInRequired }
        var request = URLRequest(url: baseURL.appending(path: "api/core/operator/autonomy/mode"))
        request.httpMethod = body == nil ? "GET" : "PUT"
        request.httpBody = body
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ClientError.notConfirmed
        }
        let mode = try JSONDecoder().decode(Envelope.self, from: data).mode
        guard mode.revision >= 0, !mode.entityID.isEmpty else { throw ClientError.notConfirmed }
        return mode
    }

    public enum ClientError: LocalizedError {
        case signInRequired, notConfirmed
        public var errorDescription: String? {
            switch self {
            case .signInRequired: "Sign in to manage autonomous mode."
            case .notConfirmed: "Autonomy state was not confirmed. Refresh before retrying."
            }
        }
    }
}
