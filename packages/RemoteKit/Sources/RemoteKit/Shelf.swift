import Foundation

/// Keeps the few things that were used last. Each belongs to somebody, and once that one is gone, nothing of it stays or comes back:
/// something that was still being made when it went is refused. May be used from any thread.
public final class Shelf<Owner: Hashable & Sendable, Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock(), most: Int
    /// The one that was used last is at the end.
    private var kept: [(key: Key, owner: Owner?, value: Value)] = []
    private var gone: Set<Owner> = []

    public init(_ most: Int) { self.most = most }

    public subscript(_ key: Key) -> Value? {
        lock.withLock {
            guard let at = kept.firstIndex(where: { $0.key == key }) else { return nil }
            let one = kept.remove(at: at)
            kept.append(one)
            return one.value
        }
    }

    /// False when `owner` is gone already. Without an owner it stays until others need the place.
    @discardableResult public func put(_ value: Value, for key: Key, of owner: Owner?) -> Bool {
        lock.withLock {
            if let owner, gone.contains(owner) { return false }
            kept.removeAll { $0.key == key }
            kept.append((key, owner, value))
            if kept.count > most { kept.removeFirst(kept.count - most) }
            return true
        }
    }

    public func forget(_ owner: Owner) {
        lock.withLock { gone.insert(owner); kept.removeAll { $0.owner == owner } }
    }
}
