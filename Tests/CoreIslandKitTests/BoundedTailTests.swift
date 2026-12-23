import Testing
@testable import CoreIslandKit

@Suite("Bounded presentation tails")
struct BoundedTailTests {
    @Test("preserves input below capacity")
    func preservesInputBelowCapacity() {
        #expect(BoundedTail.keepingNewest([1, 2], capacity: 3) == [1, 2])
    }

    @Test("retains the newest elements in their original order")
    func retainsNewestElements() {
        #expect(BoundedTail.keepingNewest([1, 2, 3, 4], capacity: 2) == [3, 4])
    }
}
