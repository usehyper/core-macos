import Testing
@testable import CoreIslandKit

struct BoundedInsertionOrderCacheTests {
    @Test("evicts the oldest insertion rather than sorting opaque keys")
    func evictsOldestInsertion() {
        var cache = BoundedInsertionOrderCache<String, Int>(capacity: 2)
        cache.insert(1, forKey: "z-new-first")
        cache.insert(2, forKey: "a-new-second")
        cache.insert(3, forKey: "m-new-third")

        #expect(cache["z-new-first"] == nil)
        #expect(cache["a-new-second"] == 2)
        #expect(cache["m-new-third"] == 3)
        #expect(cache.count == 2)
    }

    @Test("updates an existing receipt without consuming another slot")
    func updatesExistingReceipt() {
        var cache = BoundedInsertionOrderCache<String, Int>(capacity: 2)
        cache.insert(1, forKey: "first")
        cache.insert(2, forKey: "second")
        cache.insert(20, forKey: "second")
        cache.insert(3, forKey: "third")

        #expect(cache["first"] == nil)
        #expect(cache["second"] == 20)
        #expect(cache["third"] == 3)
        #expect(cache.count == 2)
    }
}
