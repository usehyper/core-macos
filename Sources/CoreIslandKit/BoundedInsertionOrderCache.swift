/// A small bounded cache with deterministic oldest-insertion eviction.
///
/// Updating an existing key preserves its original position. This is useful for
/// idempotency receipts: repeated delivery refreshes the stored receipt without
/// allowing one noisy invocation to keep itself resident forever.
public struct BoundedInsertionOrderCache<Key: Hashable, Value> {
    public let capacity: Int

    private var values: [Key: Value] = [:]
    private var insertionOrder: [Key] = []

    public init(capacity: Int) {
        precondition(capacity > 0, "Cache capacity must be positive")
        self.capacity = capacity
        values.reserveCapacity(capacity)
        insertionOrder.reserveCapacity(capacity + 1)
    }

    public var count: Int { values.count }

    public subscript(key: Key) -> Value? {
        values[key]
    }

    public mutating func insert(_ value: Value, forKey key: Key) {
        let isNewKey = values.updateValue(value, forKey: key) == nil
        guard isNewKey else { return }

        insertionOrder.append(key)
        guard values.count > capacity else { return }

        let oldestKey = insertionOrder.removeFirst()
        values.removeValue(forKey: oldestKey)
    }
}
