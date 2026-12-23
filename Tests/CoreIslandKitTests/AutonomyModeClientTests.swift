import XCTest
@testable import CoreIslandKit

private final class ModeProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (code, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
final class AutonomyModeClientTests: XCTestCase {
    func testReadUsesUserBearerAndBrokerRoute() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModeProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ModeProtocol.handler = nil }
        ModeProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-hyper-core-operator"))
            XCTAssertEqual(request.url?.path, "/api/core/operator/autonomy/mode")
            return (200, Data(#"{"mode":{"entity_id":"fixture","enabled":false,"revision":3}}"#.utf8))
        }
        let mode = try await AutonomyModeClient(baseURL: URL(string:"https://fixture.invalid")!, session:session).read(token:"fixture")
        XCTAssertFalse(mode.enabled)
        XCTAssertEqual(mode.revision,3)
    }
    func testConflictDoesNotBecomeAcknowledgement() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModeProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); ModeProtocol.handler = nil }
        ModeProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod,"PUT")
            return (409, Data())
        }
        do {
            _ = try await AutonomyModeClient(baseURL:URL(string:"https://fixture.invalid")!,session:session)
                .set(enabled:true,expectedRevision:3,token:"fixture")
            XCTFail("Conflict must fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("not confirmed")) }
    }
}
