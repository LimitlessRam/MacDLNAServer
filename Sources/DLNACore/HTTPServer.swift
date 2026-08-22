import Foundation
import Network
import os

private let log = Logger(subsystem: "com.macdlnaserver.app", category: "http")

enum HTTPServerError: Error, LocalizedError {
    case timeout
    case failed(Error)

    var errorDescription: String? {
        switch self {
        case .timeout: return "HTTP listener did not become ready."
        case .failed(let error): return error.localizedDescription
        }
    }
}

final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPBody

    private let queue = DispatchQueue(label: "com.macdlnaserver.http", qos: .userInitiated)
    private var listener: NWListener?
    private var handler: Handler?
    private var connections: [ObjectIdentifier: ConnectionSession] = [:]
    private let stateLock = NSLock()

    private(set) var boundPort: UInt16 = 0
    var onActivityChange: (@Sendable ([StreamSession]) -> Void)?

    private var streams: [UUID: StreamSession] = [:]

    /// Binds and waits until the listener is actually ready. `NWListener` does not
    /// throw when the port is already taken — it fails asynchronously instead.
    func start(port: UInt16, handler: @escaping Handler) async throws {
        stop()
        self.handler = handler

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true

        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        params.acceptLocalOnly = false
        params.includePeerToPeer = false

        // SSDP advertises an IPv4 LOCATION. Listen on IPv4 so the TV can connect.
        let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.any), port: nwPort)

        let listener = try NWListener(using: params)
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resume = ResumeOnce(continuation)

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue {
                        self?.boundPort = p
                        log.info("HTTP listener ready on port \(p, privacy: .public)")
                    }
                    resume.resume(returning: ())
                case .failed(let error):
                    log.error("HTTP listener failed: \(error.localizedDescription, privacy: .public)")
                    resume.resume(throwing: HTTPServerError.failed(error))
                default:
                    break
                }
            }

            listener.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 2.0) {
                resume.resume(throwing: HTTPServerError.timeout)
            }
        }

        if boundPort == 0 {
            listener.cancel()
            self.listener = nil
            throw HTTPServerError.timeout
        }
    }

    func stop() {
        stateLock.lock()
        let sessions = Array(connections.values)
        connections.removeAll()
        streams.removeAll()
        stateLock.unlock()

        sessions.forEach { $0.cancel() }
        listener?.cancel()
        listener = nil
        boundPort = 0
        publishActivity()
    }

    private func accept(_ connection: NWConnection) {
        let session = ConnectionSession(connection: connection, server: self)
        stateLock.lock()
        connections[ObjectIdentifier(session)] = session
        stateLock.unlock()
        session.start()
    }

    fileprivate func drop(_ session: ConnectionSession) {
        stateLock.lock()
        connections.removeValue(forKey: ObjectIdentifier(session))
        stateLock.unlock()
    }

    fileprivate func handle(_ request: HTTPRequest) -> HTTPBody {
        handler?(request) ?? .complete(.error(500, reason: "Internal Server Error", message: "No handler"))
    }

    fileprivate func beginStream(_ session: StreamSession) {
        stateLock.lock()
        streams[session.id] = session
        stateLock.unlock()
        publishActivity()
    }

    fileprivate func endStream(_ id: UUID) {
        stateLock.lock()
        streams.removeValue(forKey: id)
        stateLock.unlock()
        publishActivity()
    }

    private func publishActivity() {
        stateLock.lock()
        let snapshot = Array(streams.values)
        stateLock.unlock()
        onActivityChange?(snapshot)
    }
}

public struct StreamSession: Sendable, Identifiable {
    public let id: UUID
    public let clientIP: String
    public let filename: String

    public init(id: UUID = UUID(), clientIP: String, filename: String) {
        self.id = id
        self.clientIP = clientIP
        self.filename = filename
    }
}

private final class ConnectionSession: @unchecked Sendable {
    private let connection: NWConnection
    private weak var server: HTTPServer?
    private var buffer = Data()
    private var cancelled = false
    private var didFinish = false
    private let finishLock = NSLock()
    private let chunkSize = 256 * 1024

    init(connection: NWConnection, server: HTTPServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receiveMore()
            case .failed, .cancelled:
                self.finish()
            default:
                break
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
    }

    func cancel() {
        cancelled = true
        connection.cancel()
    }

    private func peerIP() -> String {
        if case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint {
            return "\(host)"
        }
        if case .hostPort(let host, _) = connection.endpoint {
            return "\(host)"
        }
        return "unknown"
    }

    private func receiveMore() {
        if cancelled { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.cancelled else { return }
            if let error {
                log.debug("HTTP receive error: \(error.localizedDescription, privacy: .public)")
                self.finish()
                return
            }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                if self.buffer.count > 2 * 1024 * 1024 {
                    log.error("HTTP request exceeded 2 MiB; closing")
                    self.finish()
                    return
                }
            }
            self.processBuffer(isComplete: isComplete)
        }
    }

    private func processBuffer(isComplete: Bool) {
        let ip = peerIP()
        if let (request, consumed) = HTTPParser.parse(buffer: buffer, remoteIP: ip) {
            buffer.removeSubrange(0..<consumed)
            dispatch(request)
            return
        }
        if isComplete {
            finish()
        } else {
            receiveMore()
        }
    }

    private func dispatch(_ request: HTTPRequest) {
        guard let server else {
            finish()
            return
        }
        let body = server.handle(request)
        switch body {
        case .complete(let response):
            send(response.serialized(), complete: true) { [weak self] in
                self?.finish()
            }
        case .stream(let headers, let fileURL, let range):
            streamFile(headers: headers, url: fileURL, range: range, clientIP: request.remoteIP)
        }
    }

    private func streamFile(headers: HTTPResponse, url: URL, range: ByteRange, clientIP: String) {
        let activity = StreamSession(clientIP: clientIP, filename: url.lastPathComponent)
        server?.beginStream(activity)

        send(headers.headerData(), complete: false) { [weak self] in
            guard let self else { return }
            self.writeFileChunks(url: url, range: range, activityID: activity.id)
        }
    }

    private func writeFileChunks(url: URL, range: ByteRange, activityID: UUID) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            defer { self.server?.endStream(activityID) }

            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: range.start)

                var remaining = range.length
                while remaining > 0, !self.cancelled {
                    let toRead = Int(min(UInt64(self.chunkSize), remaining))
                    guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else { break }
                    remaining -= UInt64(chunk.count)
                    let isLast = remaining == 0
                    let ok = self.sendBlocking(chunk, complete: isLast)
                    if !ok { break }
                }
            } catch {
                log.error("Media stream failed: \(error.localizedDescription, privacy: .public)")
            }
            self.finish()
        }
    }

    private func send(_ data: Data, complete: Bool, then: @escaping () -> Void) {
        connection.send(content: data, contentContext: .defaultMessage, isComplete: complete, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.finish()
                return
            }
            then()
        })
    }

    private func sendBlocking(_ data: Data, complete: Bool) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var success = true
        connection.send(content: data, contentContext: .defaultMessage, isComplete: complete, completion: .contentProcessed { error in
            if error != nil { success = false }
            semaphore.signal()
        })
        semaphore.wait()
        return success && !cancelled
    }

    private func finish() {
        finishLock.lock()
        if didFinish {
            finishLock.unlock()
            return
        }
        didFinish = true
        finishLock.unlock()
        cancelled = true
        connection.cancel()
        server?.drop(self)
    }
}

/// Ensures a `CheckedContinuation` is resumed at most once.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: Void) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(throwing: error)
    }
}
