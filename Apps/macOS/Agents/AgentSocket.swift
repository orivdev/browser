import Darwin
import Foundation
import Synchronization

/// A Unix domain socket in Oriv's own container that local AI agents connect to. Only
/// processes of the same macOS user get in, the socket file is readable by that user alone,
/// and each connection speaks newline-delimited JSON, the framing MCP uses over stdio.
final class AgentSocket: @unchecked Sendable {
    /// Longest message accepted; the requests here are tiny.
    static let messageLimit = AgentHello.requestLimit
    /// Most that waits for an agent to read it. One that falls further behind is disconnected.
    static let waitingLimit = AgentHello.replyLimit

    enum Message: Sendable {
        case mcp(String, AgentCaller?)
        case command(PageCommand, AgentCaller)
    }

    /// The first complete frame fixes the protocol before any work is scheduled on the main actor.
    struct Handshake {
        private var first = true
        private var hello: AgentHello?

        mutating func receive(_ line: String, verified: @autoclosure () -> Bool) throws -> Message? {
            defer { first = false }
            if line.hasPrefix(AgentHello.prefix) {
                guard first, verified() else { throw Failure.refused }
                let data = Data(line.utf8.dropFirst(AgentHello.prefix.utf8.count))
                let statement = try JSONDecoder().decode(AgentHello.self, from: data)
                hello = statement
                if let command = statement.command {
                    guard let caller = statement.caller else { throw Failure.refused }
                    return .command(command, caller)
                }
                return nil
            }
            guard hello?.command == nil else { throw Failure.refused }
            return .mcp(line, hello?.caller)
        }
    }

    typealias Reply = @Sendable (String?) -> Void
    typealias Handler = @MainActor @Sendable (Message, @escaping Reply, Int) async -> Void

    let path: String
    private let queue = DispatchQueue(label: "dev.oriv.agents")
    private var listener: DispatchSourceRead?
    private var boundNode: Node?
    private var connections: [Int: Connection] = [:]
    /// Connections are numbered, never reused, because the system reuses file descriptors.
    private static let lastConnection = Mutex(0)
    private let handle: Handler
    private let closed: @Sendable (Int) -> Void

    init(path: String, handle: @escaping Handler,
         closed: @escaping @Sendable (Int) -> Void) {
        self.path = path
        self.handle = handle
        self.closed = closed
    }

    enum Failure: Error { case refused, pathTooLong, socket(Int32) }

    private struct Node: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private func unlinkBoundNode() {
        if let boundNode, Node(path) == boundNode { unlink(path) }
        boundNode = nil
    }

    func start() throws {
        try queue.sync {
            guard listener == nil else { return }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                buffer.copyBytes(from: bytes)
                buffer[bytes.count] = 0
            }
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            // Only a socket left by an interrupted run may be removed. A live listener
            // (or a full listen queue) belongs to a different copy of the app.
            if let old = Node(path) {
                let probe = socket(AF_UNIX, SOCK_STREAM, 0)
                guard probe >= 0 else { throw Failure.socket(errno) }
                defer { close(probe) }
                let stale = fcntl(probe, F_SETFL, O_NONBLOCK) == 0 && withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, length) == -1 && errno == ECONNREFUSED }
                }
                guard stale, Node(path) == old, unlink(path) == 0 else { throw Failure.refused }
            }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure.socket(errno) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
            }
            guard bound == 0 else { let error = errno; close(fd); throw Failure.socket(error) }
            boundNode = Node(path)
            guard boundNode != nil, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, chmod(path, 0o600) == 0,
                  listen(fd, Int32(SOMAXCONN)) == 0 else {
                let error = errno
                close(fd)
                unlinkBoundNode()
                throw Failure.socket(error)
            }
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
            unlinkBoundNode()
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.close() }
            connections = [:]
        }
    }

    private func accept(on fd: Int32) {
        // Several helpers can arrive in one dispatch event. Drain a burst without
        // starving existing connections or stop() on this same queue.
        for _ in 0..<32 {
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            start(client)
        }
    }

    private func start(_ client: Int32) {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { Darwin.close(client); return }
        var noSigPipe: Int32 = 1
        // Nothing waits for a slow agent: what it hasn't read yet is kept and sent as it reads.
        guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(client, F_SETFL, O_NONBLOCK) == 0 else { Darwin.close(client); return }
        let id = Self.lastConnection.withLock { $0 += 1; return $0 }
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
        private let handle: Handler
        private let ended: () -> Void
        private var source: DispatchSourceRead?
        private var buffer = Data()
        private var waiting = Data()
        private var writer: DispatchSourceWrite?
        private var isOpen = true
        private var handshake = Handshake()
        private var pending: [UUID: Task<Void, Never>] = [:]

        init(id: Int, fd: Int32, queue: DispatchQueue, handle: @escaping Handler,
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
                guard line.count <= AgentSocket.messageLimit, let text = String(data: line, encoding: .utf8) else { close(); return }
                buffer.removeSubrange(buffer.startIndex...newline)
                let message: Message
                do {
                    guard let frame = try handshake.receive(text, verified: AgentPeer.verified(fd)),
                          !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                    message = frame
                } catch { close(); return }
                guard pending.count < 1024 else { close(); return }
                let key = UUID()
                pending[key] = Task { @MainActor [weak self, handle, id] in
                    guard !Task.isCancelled else { return }
                    await handle(message, { [weak self] reply in
                        guard let reply else { return }
                        self?.queue.async { [weak self] in self?.send(reply) }
                    }, id)
                    self?.queue.async { [weak self] in self?.pending[key] = nil }
                }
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
            for task in pending.values { task.cancel() }
            pending = [:]
            waiting = Data()
            writer?.cancel()
            writer = nil
            source?.cancel()
            source = nil
            ended()
        }
    }
}
