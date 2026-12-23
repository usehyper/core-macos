/// Retains the newest elements of a presentation projection without changing
/// the durable authority that produced it.
public enum BoundedTail {
    public static func keepingNewest<Element>(
        _ elements: [Element],
        capacity: Int
    ) -> [Element] {
        precondition(capacity > 0, "BoundedTail capacity must be positive")
        guard elements.count > capacity else { return elements }
        return Array(elements.suffix(capacity))
    }
}
