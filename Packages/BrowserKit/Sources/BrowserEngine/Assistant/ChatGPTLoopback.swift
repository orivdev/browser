#if os(macOS)
import AuthenticationServices
import Darwin
import Foundation

struct ChatGPTCallback: ChatGPTPrivate {
    let code, client, redirect: String
}

/// The system browser owns sign-in. Only the local HTTP redirect completes it.
@MainActor final class ChatGPTLoopback {
    typealias ResultHandler = CheckedContinuation<ChatGPTCallback, any Error>
    private var pending: ResultHandler?
    private var browser: ASWebAuthenticationSession?
    private var presentation: Presentation?
    private var listener: DispatchSourceRead?
    private var readers: [Int32: DispatchSourceRead] = [:]
    private var deadline: Task<Void, Never>?
    private let attempt: ChatGPTAttempt
    private var port: UInt16 = 0
    private var authority: String { "127.0.0.1:" + String(port) }
    private var redirect: String { "http://127.0.0.1:" + String(port) + "/auth/callback" }

    init(_ attempt: ChatGPTAttempt) { self.attempt = attempt }

    private final class Presentation: NSObject, ASWebAuthenticationPresentationContextProviding {
        let anchor: ASPresentationAnchor
        init(_ anchor: ASPresentationAnchor) { self.anchor = anchor }
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
    }

    func signIn() async throws -> ChatGPTCallback {
        guard let window = NSApp.keyWindow else { throw AssistantProblem.planCancelled }
        presentation = Presentation(window)
        return try await wait { [self] url in
            // No custom scheme. Cancel the sheet ourselves after the loopback response.
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { [weak self] _, _ in
                Task { @MainActor in self?.cancel() }
            }
            browser = session
            session.presentationContextProvider = presentation
            session.prefersEphemeralWebBrowserSession = true
            guard session.start() else { throw AssistantProblem.planRegistration }
        }
    }

    func wait(timeout: Duration = .seconds(600), open: (URL) throws -> Void) async throws -> ChatGPTCallback {
        guard pending == nil else { throw AssistantProblem.planPending }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                do {
                    try listen()
                    deadline = Task { [weak self] in
                        do { try await Task.sleep(for: timeout) } catch { return }
                        self?.finish(.failure(.planTimeout))
                    }
                    try open(attempt.authorize(redirect: redirect))
                } catch { finish(.failure(error as? AssistantProblem ?? .planRegistration)) }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func cancel() { finish(.failure(.planCancelled)) }

    private func finish(_ result: Result<ChatGPTCallback, AssistantProblem>) {
        guard let continuation = pending else { return }
        pending = nil
        deadline?.cancel()
        listener?.cancel()
        listener = nil
        for reader in readers.values { reader.cancel() }
        readers.removeAll()
        browser?.cancel()
        browser = nil
        continuation.resume(with: result.mapError { $0 as any Error })
    }

    private func listen() throws {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw AssistantProblem.planRegistration }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard bound, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, Darwin.listen(fd, 8) == 0 else {
            close(fd)
            throw AssistantProblem.planRegistration
        }
        port = UInt16(bigEndian: address.sin_port)
        listener = watch(fd) { [weak self] in self?.acceptConnection(fd) }
    }

    private func watch(_ fd: Int32, read: @escaping @MainActor () -> Void) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { read() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func acceptConnection(_ socket: Int32) {
        guard pending != nil else { return }
        let fd = accept(socket, nil, nil)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        guard readers.count < 8, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else {
            close(fd)
            return
        }
        var data = Data()
        readers[fd] = watch(fd) { [weak self] in
            guard let self, self.readers[fd] != nil else { return }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = recv(fd, &bytes, bytes.count, 0)
            if count < 0 && errno == EAGAIN { return }
            guard count > 0, data.count + count <= 16384 else { self.drop(fd); return }
            data.append(contentsOf: bytes.prefix(count))
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return }
            guard end.upperBound == data.endIndex, let request = String(data: data[..<end.lowerBound], encoding: .ascii),
                  let result = self.parse(request) else { self.drop(fd); return }
            let reply = "HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Type: text/plain\r\n\r\nReturn to Oriv."
            _ = reply.withCString { send(fd, $0, reply.utf8.count, 0) }
            self.finish(result)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak source = readers[fd] as AnyObject?] in
            if let source, self?.readers[fd] as AnyObject? === source { self?.drop(fd) }
        }
    }

    private func drop(_ fd: Int32) { readers.removeValue(forKey: fd)?.cancel() }

    private func parse(_ request: String) -> Result<ChatGPTCallback, AssistantProblem>? {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].components(separatedBy: " ")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard first.count == 3, first[0] == "GET", first[2] == "HTTP/1.1",
              hosts.count == 1, hosts.first?.dropFirst(5).trimmingCharacters(in: .whitespaces) == authority,
              first[1].hasPrefix("/auth/callback?"), !first[1].contains("#"),
              let items = URLComponents(string: first[1].replacingOccurrences(of: "+", with: "%20"))?.queryItems,
              Set(items.map(\.name)).count == items.count else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == attempt.state else { return nil }
        if items.contains(where: { $0.name == "error" }) {
            return .failure(value("error") == "access_denied" ? .planDenied : .planRegistration)
        }
        guard let code = value("code"), !code.isEmpty, let client = value("client_id") ?? attempt.client,
              !client.isEmpty, client != "dynamic_agent_client", client.utf8.allSatisfy({ (33...126).contains($0) }),
              !items.contains(where: { $0.name == "client_id" && $0.value == nil }),
              attempt.client == nil || client == attempt.client else { return .failure(.planRegistration) }
        return .success(ChatGPTCallback(code: code, client: client, redirect: redirect))
    }
}
#endif
