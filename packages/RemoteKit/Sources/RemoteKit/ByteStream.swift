import Foundation
import Network
import os

/// Where computers that may be opened are found on the local network.
public enum LocalService {
    public static let bonjourType = "_tiptop._tcp"
    public static let port: NWEndpoint.Port = 47110
}

/// An ordered, reliable byte pipe. `send` never blocks; a dead pipe shows up as an error from `receive`.
public protocol ByteStream: AnyObject, Sendable {
    func send(_ data: Data)
    func receive(exactly count: Int) async throws -> Data
    func close()
    /// The other end has proved who it is, so it may send a lot at once.
    func allowLargeFrames()
    /// The most it is allowed to carry, in bits a second.
    var limit: Int { get }
}

public extension ByteStream {
    var limit: Int { .max }
    func allowLargeFrames() {}
}

public enum StreamError: LocalizedError {
    case closed
    case unreachable(String)
    /// The computer is there, but Tiptop doesn't listen on it.
    case refused

    /// The same words wherever it is shown. The log takes `forLog`.
    public var errorDescription: String? { OpeningProblem(self).words }
}

/// What was sent but hasn't left yet. The other end may stop reading at any moment, and that must not fill our memory.
final class Backlog: Sendable {
    static let most = 32 << 20
    private let bytes = OSAllocatedUnfairLock(initialState: 0)
    /// False when so much waits already that nobody can be reading.
    func add(_ count: Int) -> Bool { bytes.withLock { guard $0 <= Self.most else { return false }; $0 += count; return true } }
    func left(_ count: Int) { bytes.withLock { $0 -= count } }
}

/// `ByteStream` over TCP.
public final class NetworkStream: ByteStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tiptop.stream", qos: .userInteractive)
    private let backlog = Backlog()
    private let lock = NSLock()
    /// Whoever waits for bytes. The connection doesn't always tell them that it is over, so this does.
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var reads = 0
    private var isClosed = false

    public init(_ connection: NWConnection) { self.connection = connection }

    public static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 4
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    public func start(timeout: TimeInterval = 10) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler { try await begin(timeout) } onCancel: { connection.cancel() }
    }

    private func begin(_ timeout: TimeInterval) async throws {
        let attempt = Attempt()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            attempt.continuation = continuation
            connection.stateUpdateHandler = { [connection, weak self] state in
                switch state {
                case .ready:
                    attempt.finish(.success(()))
                case .waiting(let error):
                    // "Waiting" also covers the local-network permission prompt, so only a refusal is final.
                    attempt.lastError = error.localizedDescription
                    if case .posix(.ECONNREFUSED) = error {
                        attempt.finish(.failure(StreamError.refused))
                        connection.cancel()
                    }
                case .failed(let error):
                    attempt.finish(.failure(StreamError.unreachable(error.localizedDescription)))
                    self?.fail(error)
                case .cancelled:
                    attempt.finish(.failure(StreamError.closed))
                    self?.stopReading(StreamError.closed)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                if attempt.finish(.failure(StreamError.unreachable(attempt.lastError ?? "It didn't answer."))) {
                    connection.cancel()
                }
            }
        }
    }

    public func send(_ data: Data) {
        guard backlog.add(data.count) else { connection.forceCancel(); return }
        connection.send(content: data, completion: .contentProcessed { [connection, backlog, weak self] error in
            backlog.left(data.count)
            guard let error else { return }
            if let self { fail(error) } else { connection.cancel() }
        })
    }

    /// It broke. What arrived before may still be read for a moment: often it is the reason, such as "denied".
    private func fail(_ error: any Error) {
        queue.asyncAfter(deadline: .now() + 1) { [connection, weak self] in
            self?.stopReading(error)
            connection.cancel()
        }
    }

    public func receive(exactly count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            let read = lock.withLock { () -> Int? in
                guard !isClosed else { return nil }
                reads += 1
                waiting[reads] = continuation
                return reads
            }
            guard let read else { return continuation.resume(throwing: StreamError.closed) }
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { [self] data, _, _, error in
                let waiting = lock.withLock { self.waiting.removeValue(forKey: read) }
                if let data, data.count == count {
                    waiting?.resume(returning: data)
                } else {
                    waiting?.resume(throwing: error ?? StreamError.closed)
                }
            }
        }
    }

    /// Nothing is read any more, and nobody waits any longer.
    private func stopReading(_ error: any Error) {
        let left = lock.withLock { () -> [CheckedContinuation<Data, Error>] in
            isClosed = true
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        for one in left { one.resume(throwing: error) }
    }

    /// Lets what was already sent go out first: `cancel` alone would drop a final "denied" message.
    public func close() {
        stopReading(StreamError.closed)
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
        queue.asyncAfter(deadline: .now() + 1) { [connection] in connection.cancel() }
    }

    /// Only touched on `queue` once the connection starts.
    private final class Attempt: @unchecked Sendable {
        var continuation: CheckedContinuation<Void, Error>?
        var lastError: String?

        @discardableResult func finish(_ result: Result<Void, Error>) -> Bool {
            guard let continuation else { return false }
            self.continuation = nil
            continuation.resume(with: result)
            return true
        }
    }
}
