import Darwin
import Foundation

enum Transport {
    static let unavailable = CommandProblem("Can’t reach Oriv. Open it and turn on page reading in Settings > AI Agents.", .unavailable)

    static func connect(app: URL, identifier: String, launch: Bool) throws -> Int32 {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var path = home.appendingPathComponent("Library/Containers/\(identifier)/Data/tmp/oriv-agents.sock").path
        var canLaunch = launch
        #if DEBUG
        if let socket = ProcessInfo.processInfo.environment["ORIV_TEST_SOCKET"] {
            path = socket
            canLaunch = false
        }
        #endif
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw unavailable }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let end = ContinuousClock.now + .seconds(6)
        var opened = false
        repeat {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw unavailable }
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            if result == 0 {
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); throw unavailable }
                return fd
            }
            let error = errno
            close(fd)
            if error == EPERM || error == EACCES {
                throw CommandProblem("macOS didn’t let your terminal or agent app reach Oriv’s data. Quit and reopen that app, then try again and choose Allow when macOS asks about data from other apps.", .denied)
            }
            guard canLaunch, error == ENOENT || error == ECONNREFUSED else { throw unavailable }
            if !opened {
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = ["-g", "--env", "ORIV_AUTOMATION_LAUNCH=1", app.path]
                open.standardError = FileHandle.nullDevice
                try open.run()
                opened = true
            }
            usleep(100_000)
        } while ContinuousClock.now < end
        throw unavailable
    }

    static func send(_ hello: AgentHello, to fd: Int32) throws {
        let line = try hello.line()
        guard line.count <= AgentHello.requestLimit else { throw CommandProblem("That request is too large.", .usage) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        try line.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw unavailable }
                sent += n
            }
        }
    }

    static func response(_ fd: Int32, progress: (String) -> Void) throws -> CommandReply {
        var data = Data(), chunk = [UInt8](repeating: 0, count: 32 * 1024)
        let end = ContinuousClock.now + .seconds(AgentHello.patience + 60)
        var asking = false
        while ContinuousClock.now < end {
            var input = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&input, 1, 1000)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw unavailable }
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw unavailable }
            var unread = chunk.prefix(n)
            while !unread.isEmpty {
                let newline = unread.firstIndex(of: 10)
                data.append(contentsOf: unread[..<(newline ?? unread.endIndex)])
                guard data.count <= AgentHello.replyLimit else { throw CommandProblem("Oriv’s reply was too large.") }
                guard let newline else { break }
                let reply = try JSONDecoder().decode(CommandReply.self, from: data)
                if !reply.asking { return reply }
                if !asking { progress(reply.text) }
                asking = true
                data.removeAll(keepingCapacity: true)
                unread = unread[(newline + 1)...]
            }
        }
        throw CommandProblem("Oriv didn’t answer in time.", asking ? .waiting : .failed)
    }

    // At most one chunk in each direction. A slow reader stops its writer without blocking the other direction.
    static func bridge(_ fd: Int32) throws {
        let descriptors = [STDIN_FILENO, fd, STDOUT_FILENO]
        let flags = descriptors.map { fcntl($0, F_GETFL) }
        defer {
            for (file, flag) in zip(descriptors, flags) { _ = fcntl(file, F_SETFL, flag) }
        }
        for (file, flag) in zip(descriptors, flags) {
            guard flag >= 0, fcntl(file, F_SETFL, flag | O_NONBLOCK) == 0 else { throw unavailable }
        }
        var toServer = Data(), toClient = Data()
        let input = Int16(POLLIN), output = Int16(POLLOUT)
        while true {
            var polls = [
                pollfd(fd: STDIN_FILENO, events: toServer.isEmpty ? input : 0, revents: 0),
                pollfd(fd: fd, events: (toClient.isEmpty ? input : 0) | (toServer.isEmpty ? 0 : output), revents: 0),
                pollfd(fd: STDOUT_FILENO, events: toClient.isEmpty ? 0 : output, revents: 0)
            ]
            let n = poll(&polls, 3, -1)
            if n < 0, errno == EINTR { continue }
            guard n > 0, !polls.contains(where: { $0.revents & Int16(POLLERR | POLLNVAL) != 0 }) else { return }
            if polls[2].revents & output != 0, !flush(&toClient, to: STDOUT_FILENO) { return }
            if polls[1].revents & output != 0, !flush(&toServer, to: fd) { return }
            if polls[1].revents & input != 0, !fill(&toClient, from: fd) { return }
            if polls[0].revents & input != 0, !fill(&toServer, from: STDIN_FILENO) { return }
            // A hangup keeps poll awake even with no requested events. Drain readable bytes
            // while the other end can make progress, then leave instead of spinning.
            let hungUp = Int16(POLLHUP)
            if polls[2].revents & hungUp != 0 { return }
            for i in 0...1 where polls[i].revents & hungUp != 0 {
                if polls[i].revents & input == 0 && polls[i + 1].revents & output == 0 { return }
            }
        }
    }

    private static func fill(_ buffer: inout Data, from fd: Int32) -> Bool {
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        let n = read(fd, &bytes, bytes.count)
        if n < 0 { return errno == EINTR || errno == EAGAIN }
        buffer.append(contentsOf: bytes.prefix(n))
        return n > 0
    }

    private static func flush(_ buffer: inout Data, to fd: Int32) -> Bool {
        let n = buffer.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n < 0 { return errno == EINTR || errno == EAGAIN }
        buffer.removeFirst(n)
        return n > 0
    }
}
