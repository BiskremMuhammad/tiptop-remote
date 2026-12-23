import Foundation

/// `ByteStream` over the server's relay, for devices that can't reach each other directly.
/// The server passes the bytes on and can't read them: the whole protocol, encryption included, runs inside.
public final class RelayStream: ByteStream, @unchecked Sendable {
    private static let largest = 64 * 1024
    private let socket: URLSessionWebSocketTask
    private let lock = NSLock()
    private var inbox = Data()
    private var waiting: (count: Int, continuation: CheckedContinuation<Data, Error>)?
    private var isClosed = false

    init(_ socket: URLSessionWebSocketTask) {
        self.socket = socket
        socket.maximumMessageSize = Self.largest
        socket.resume()
        listen()
    }

    private func listen() {
        socket.receive { [weak self] result in
            guard let self else { return }
            guard case .success(.data(let data)) = result else { return finish() }
            guard deliver(data) else { return finish() }
            listen()
        }
    }

    /// False when the other end sends far more than is being read.
    private func deliver(_ data: Data) -> Bool {
        let ready: (() -> Void)? = lock.withLock {
            inbox.append(data)
            guard let (count, continuation) = waiting, inbox.count >= count else { return nil }
            waiting = nil
            let part = take(count)
            return { continuation.resume(returning: part) }
        }
        ready?()
        return lock.withLock { inbox.count <= 2 * SecureChannel.largestFrame }
    }

    private func take(_ count: Int) -> Data {
        let part = Data(inbox.prefix(count))
        inbox = Data(inbox.dropFirst(count))
        return part
    }

    public func send(_ data: Data) {
        for start in stride(from: 0, to: data.count, by: Self.largest) {
            let part = data.dropFirst(start).prefix(Self.largest)
            socket.send(.data(Data(part))) { [weak self] error in if error != nil { self?.finish() } }
        }
    }

    public func receive(exactly count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            let now: Result<Data, Error>? = lock.withLock {
                if inbox.count >= count { return .success(take(count)) }
                if isClosed { return .failure(StreamError.closed) }
                waiting = (count, continuation)
                return nil
            }
            if let now { continuation.resume(with: now) }
        }
    }

    public func close() {
        // Let a final "denied" go out first: a ping is answered only after what was sent before it.
        socket.sendPing { [weak self] _ in self?.finish() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in self?.finish() }
    }

    private func finish() {
        let left = lock.withLock { () -> CheckedContinuation<Data, Error>? in
            isClosed = true
            defer { waiting = nil }
            return waiting?.continuation
        }
        socket.cancel(with: .normalClosure, reason: nil)
        left?.resume(throwing: StreamError.closed)
    }
}
