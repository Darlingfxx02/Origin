import AppKit
import CryptoKit
import Network

struct LoginAttempt {
    let client: String
    let edit: Bool
    let state: String
    let verifier: String
    var scope: String { edit ? "user-library-read user-library-modify" : "user-library-read" }
    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init(client: String, edit: Bool) {
        self.client = client
        self.edit = edit
        func random() -> String { Self.encode(Data((0..<48).map { _ in UInt8.random(in: 0...255) })) }
        state = random()
        verifier = random()
    }
    func loginURL(redirect: String) -> URL {
        var url = URLComponents(string: "https://accounts.spotify.com/authorize")!
        url.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: client),
            .init(name: "scope", value: scope), .init(name: "redirect_uri", value: redirect),
            .init(name: "state", value: state), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.encode(Data(SHA256.hash(data: Data(verifier.utf8))))),
        ]
        return url.url!
    }
    // A spurious request on the loopback port must not consume the actual login.
    func parse(_ header: String, port: UInt16) -> Result<String, Error>? {
        let lines = header.components(separatedBy: "\r\n")
        let bits = lines.first?.split(separator: " ") ?? []
        guard bits.count == 3, bits[0] == "GET", bits[1].hasPrefix("/?"),
            lines.filter({ $0.lowercased().hasPrefix("host:") }).map({ $0.lowercased() }) == [
                "host: 127.0.0.1:\(port)"
            ],
            let parts = URLComponents(string: String(bits[1])), parts.path == "/", parts.fragment == nil,
            let fields = parts.queryItems
        else { return nil }
        let states = fields.filter { $0.name == "state" }
        guard states.count == 1, states[0].value == state else { return nil }
        let codes = fields.filter { $0.name == "code" }
        guard !fields.contains(where: { $0.name == "error" }), codes.count == 1,
            let code = codes.first?.value, !code.isEmpty
        else {
            return .failure(Problem("Spotify не дал доступ. Лайки не изменены."))
        }
        return .success(code)
    }
}

// One callback per authorization. No external listener, persistent credentials or server dependency.
@MainActor
final class BrowserLogin {
    private var listener: NWListener?
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    private var redirect = ""
    private let attempt: LoginAttempt
    init(_ attempt: LoginAttempt) { self.attempt = attempt }
    private func finish(_ result: Result<String, Error>) {
        timeout?.cancel()
        listener?.cancel()
        listener = nil
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
    private func read(_ connection: NWConnection, port: UInt16, prior: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
            [weak self] payload, _, complete, error in
            Task { @MainActor in
                guard let self, self.continuation != nil, error == nil, let payload,
                    prior.count + payload.count <= 16384
                else {
                    connection.cancel()
                    return
                }
                let data = prior + payload
                guard let text = String(data: data, encoding: .utf8), text.contains("\r\n\r\n") else {
                    if complete { connection.cancel() } else { self.read(connection, port: port, prior: data) }
                    return
                }
                let result = self.attempt.parse(text, port: port)
                let status = result == nil ? "400 Bad Request" : "200 OK"
                let message =
                    result == nil
                    ? "Invalid request" : "Ответ получен. Вернитесь в Origin. Эту вкладку можно закрыть."
                let body =
                    "<!doctype html><meta charset=utf-8><title>Origin</title><h1>Origin</h1><p>\(message)</p>"
                let reply =
                    "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; frame-ancestors 'none'\r\nConnection: close\r\n\r\n\(body)"
                connection.send(
                    content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                if let result { self.finish(result) }
            }
        }
    }

    func run(open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) async throws -> (String, String) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: params)
        self.listener = server
        let code = try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
                    continuation = reply
                    if Task.isCancelled {
                        finish(.failure(CancellationError()))
                        return
                    }
                    server.stateUpdateHandler = { [weak self] state in
                        Task { @MainActor in
                            guard let self, self.continuation != nil else { return }
                            switch state {
                            case .ready:
                                guard let port = self.listener?.port, self.redirect.isEmpty else { return }
                                self.redirect = "http://127.0.0.1:\(port.rawValue)/"
                                if !open(self.attempt.loginURL(redirect: self.redirect)) {
                                    self.finish(.failure(Problem("Не получилось открыть браузер.")))
                                }
                            case .failed(_):
                                self.finish(.failure(Problem("Недоступен локальный адрес для входа.")))
                            default: break
                            }
                        }
                    }
                    server.newConnectionHandler = { [weak self] connection in
                        Task { @MainActor in
                            guard let self, let port = self.listener?.port else {
                                connection.cancel()
                                return
                            }
                            connection.start(queue: .main)
                            self.read(connection, port: port.rawValue)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { connection.cancel() }
                        }
                    }
                    timeout = Task { [weak self] in
                        do { try await Task.sleep(nanoseconds: 300_000_000_000) } catch { return }
                        self?.finish(.failure(Problem("Время входа истекло. Начните сверку заново.")))
                    }
                    server.start(queue: .main)
                }
            }, onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } })
        return (code, redirect)
    }
}
