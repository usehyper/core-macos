import Foundation

struct CoreProcessIdentity: Equatable {
    let processIdentifier: Int32
    let launchedAt: Date?
}

enum CoreSingleInstancePolicy {
    static func preferredProcessID(from processes: [CoreProcessIdentity]) -> Int32? {
        processes.min { lhs, rhs in
            switch (lhs.launchedAt, rhs.launchedAt) {
            case let (left?, right?) where left != right:
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.processIdentifier < rhs.processIdentifier
            }
        }?.processIdentifier
    }
}
