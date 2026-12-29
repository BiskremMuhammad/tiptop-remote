import Foundation

/// `ByteStream` over the server's relay, for devices that can't reach each other directly.
/// The server passes the bytes on and can't read them: the whole protocol, encryption included, runs inside.
public final class RelayStream: ByteStream, @unchecked Sendable {
    private static let largest = 64 * 1024
    /// The server passes on 20 Mbit/s each way and slows down what is above. This leaves room for everything that isn't a picture.
    public let limit = 16_000_000
    private let socket: URLSessionWebSocketTask
    private let lock = NSLock()
    private let backlog = Backlog()
    private var inbox = Data()
    /// How much of the inbox was already handed out.
    private var used = 0
    /// How much may wait to be read. Little, until the other end has proved who it is.
    private var mostUnread = 128 * 1024
    private var waiting: (count: Int, continuation: CheckedContinuation<Data, Error>)?
    /// The other end left. What it sent before may still be read.
    private var isOver = false
    /// The server didn't let us through to the other end, so nobody there has said anything.
    private var isRefused = false
    /// This end closed it. Nothing is read any more.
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
        let (ready, fits): ((() -> Void)?, Bool) = lock.withLock {
            // Still listening for a moment, because only then the last thing we sent gets out.
            guard !isClosed else { return (nil, true) }
            inbox.append(data)
            guard let (count, continuation) = waiting, unread >= count else { return (nil, unread <= mostUnread) }
            waiting = nil
            let part = take(count)
            return ({ continuation.resume(returning: part) }, unread <= mostUnread)
        }
        ready?()
        return fits
    }

    private var unread: Int { inbox.count - used }

    private func take(_ count: Int) -> Data {
        let part = Data(inbox[used..<used + count])
        used += count
        // Moved together only now and then: doing it on every read would copy everything that waits each time.
        if used > inbox.count / 2 { inbox = Data(inbox[used...]); used = 0 }
        return part
    }

    public func allowLargeFrames() { lock.withLock { mostUnread = 2 * SecureChannel.largestFrame } }

    public func send(_ data: Data) {
        guard backlog.add(data.count) else { finish(); return }
        for start in stride(from: 0, to: data.count, by: Self.largest) {
            let part = data.dropFirst(start).prefix(Self.largest)
            socket.send(.data(Data(part))) { [weak self, backlog] error in
                backlog.left(part.count)
                if error != nil { self?.finish() }
            }
        }
    }

    public func receive(exactly count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            let now: Result<Data, Error>? = lock.withLock {
                if !isClosed, unread >= count { return .success(take(count)) }
                if isClosed || isOver { return .failure(isRefused && !isClosed ? Self.refusal : StreamError.closed) }
                waiting = (count, continuation)
                return nil
            }
            if let now { continuation.resume(with: now) }
        }
    }

    public func close() {
        let left = lock.withLock { () -> CheckedContinuation<Data, Error>? in
            isClosed = true
            inbox = Data()
            used = 0
            defer { waiting = nil }
            return waiting?.continuation
        }
        left?.resume(throwing: StreamError.closed)
        // Let a final "denied" go out first: a ping is answered only after what was sent before it.
        socket.sendPing { [weak self] _ in self?.finish() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in self?.finish() }
    }

    /// For the person this is a computer that didn't answer.
    static let refusal = StreamError.unreachable("The server refused.")

    private func finish() {
        // 101 is a yes. Without an answer the connection broke, which says nothing.
        let isNo = (socket.response as? HTTPURLResponse).map { $0.statusCode != 101 } ?? false
        let (left, error) = lock.withLock { () -> (CheckedContinuation<Data, Error>?, StreamError) in
            isOver = true
            if isNo { isRefused = true }
            defer { waiting = nil }
            return (waiting?.continuation, isRefused ? Self.refusal : .closed)
        }
        socket.cancel(with: .normalClosure, reason: nil)
        left?.resume(throwing: error)
    }
}
