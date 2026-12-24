import Darwin
import Foundation

/// A Unix domain socket in Oriv's own container that local AI agents connect to. Only
/// processes of the same macOS user get in, the socket file is readable by that user alone,
/// and each connection speaks newline-delimited JSON, the framing MCP uses over stdio.
final class AgentSocket: @unchecked Sendable {
    /// Longest message accepted; the requests here are tiny.
    static let messageLimit = 64 * 1024
    /// Most that waits for an agent to read it. One that falls further behind is disconnected.
    static let waitingLimit = 16 * 1024 * 1024

    let path: String
    private let queue = DispatchQueue(label: "dev.oriv.agents")
    private var listener: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    /// Connections are numbered, never reused, because the system reuses file descriptors.
    private var lastConnection = 0
    private let handle: @Sendable (String, @escaping @Sendable (String?) -> Void, Int) -> Void
    private let closed: @Sendable (Int) -> Void

    /// `handle` gets each line with a reply function, called once with nil for no reply.
    init(path: String, handle: @escaping @Sendable (String, @escaping @Sendable (String?) -> Void, Int) -> Void,
         closed: @escaping @Sendable (Int) -> Void) {
        self.path = path
        self.handle = handle
        self.closed = closed
    }

    enum Failure: Error { case pathTooLong, socket(Int32) }

    func start() throws {
        try queue.sync {
            guard listener == nil else { return }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure.socket(errno) }
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                buffer.copyBytes(from: bytes)
                buffer[bytes.count] = 0
            }
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
            }
            guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
                let error = errno
                close(fd)
                unlink(path)
                throw Failure.socket(error)
            }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.accept(on: fd) }
            // `stop()` removes the socket file itself, so a late cancel can't remove a newer one.
            source.setCancelHandler { close(fd) }
            source.resume()
            listener = source
        }
    }

    func stop() {
        queue.sync {
            if listener != nil { unlink(path) }
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.close() }
            connections = [:]
        }
    }

    private func accept(on fd: Int32) {
        let client = Darwin.accept(fd, nil, nil)
        guard client >= 0 else { return }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { Darwin.close(client); return }
        var noSigPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        // Nothing waits for a slow agent: what it hasn't read yet is kept and sent as it reads.
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) | O_NONBLOCK)
        lastConnection += 1
        let id = lastConnection
        let connection = Connection(id: id, fd: client, queue: queue, handle: handle) { [weak self] in
            self?.connections[id] = nil
            self?.closed(id)
        }
        connections[id] = connection
        connection.start()
    }

    private final class Connection: @unchecked Sendable {
        let id: Int
        let fd: Int32
        private let queue: DispatchQueue
        private let handle: @Sendable (String, @escaping @Sendable (String?) -> Void, Int) -> Void
        private let ended: () -> Void
        private var source: DispatchSourceRead?
        private var buffer = Data()
        private var waiting = Data()
        private var writer: DispatchSourceWrite?
        private var isOpen = true

        init(id: Int, fd: Int32, queue: DispatchQueue, handle: @escaping @Sendable (String, @escaping @Sendable (String?) -> Void, Int) -> Void,
             ended: @escaping () -> Void) {
            self.id = id
            self.fd = fd
            self.queue = queue
            self.handle = handle
            self.ended = ended
        }

        func start() {
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.read() }
            source.setCancelHandler { [fd] in Darwin.close(fd) }
            source.resume()
            self.source = source
        }

        private func read() {
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR || errno == EAGAIN { return }
            guard count > 0 else { close(); return }
            buffer.append(contentsOf: chunk.prefix(count))
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let text = String(data: line, encoding: .utf8), !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                handle(text, { [weak self] reply in
                    guard let reply else { return }
                    self?.queue.async { self?.send(reply) }
                }, id)
            }
            if buffer.count > AgentSocket.messageLimit { close() }
        }

        private func send(_ text: String) {
            guard isOpen else { return }
            waiting.append(Data((text + "\n").utf8))
            guard waiting.count <= AgentSocket.waitingLimit else { close(); return }
            if writer == nil { flush() }
        }

        private func flush() {
            while isOpen, !waiting.isEmpty {
                let result = waiting.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if result < 0, errno == EINTR { continue }
                if result < 0, errno == EAGAIN {
                    guard writer == nil else { return }
                    // Its own descriptor, since each source closes one when it's done.
                    let copy = dup(fd)
                    guard copy >= 0 else { close(); return }
                    let writer = DispatchSource.makeWriteSource(fileDescriptor: copy, queue: queue)
                    writer.setEventHandler { [weak self] in self?.flush() }
                    writer.setCancelHandler { Darwin.close(copy) }
                    writer.resume()
                    self.writer = writer
                    return
                }
                if result <= 0 { close(); return }
                waiting.removeFirst(result)
            }
            writer?.cancel()
            writer = nil
        }

        func close() {
            guard isOpen else { return }
            isOpen = false
            waiting = Data()
            writer?.cancel()
            writer = nil
            source?.cancel()
            source = nil
            ended()
        }
    }
}
