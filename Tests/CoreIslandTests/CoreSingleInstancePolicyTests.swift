import Foundation
import Testing
@testable import CoreIsland

@Suite("Core single live instance")
struct CoreSingleInstancePolicyTests {
    @Test("keeps the oldest live process")
    func keepsOldestProcess() {
        let now = Date()
        let processes = [
            CoreProcessIdentity(processIdentifier: 42, launchedAt: now),
            CoreProcessIdentity(processIdentifier: 84, launchedAt: now.addingTimeInterval(2)),
        ]

        #expect(CoreSingleInstancePolicy.preferredProcessID(from: processes) == 42)
    }

    @Test("uses process identifier as a deterministic tie breaker")
    func breaksTiesByPID() {
        let now = Date()
        let processes = [
            CoreProcessIdentity(processIdentifier: 84, launchedAt: now),
            CoreProcessIdentity(processIdentifier: 42, launchedAt: now),
        ]

        #expect(CoreSingleInstancePolicy.preferredProcessID(from: processes) == 42)
    }

    @Test("prefers a known launch date over missing metadata")
    func prefersKnownLaunchDate() {
        let processes = [
            CoreProcessIdentity(processIdentifier: 10, launchedAt: nil),
            CoreProcessIdentity(processIdentifier: 20, launchedAt: Date()),
        ]

        #expect(CoreSingleInstancePolicy.preferredProcessID(from: processes) == 20)
    }
}
