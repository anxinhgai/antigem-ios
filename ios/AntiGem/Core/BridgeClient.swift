// Swift 5 · iOS 15.0+ · HTTP + WebSocket client for the Go bridge
// Android equivalent: LocalServerManager + LocalTerminalBridge + the Retrofit/
// OkHttp layer. URLSession does the same work here with no third-party deps,
// which matters: an unsigned TrollStore IPA cannot embed SwiftPM binaries that
// are code-signed at build time, so fewer dynamic frameworks is better.

import Foundation

enum BridgeError: LocalizedError {
    case badURL(String)
    case http(status: Int, body: String)
    case transport(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let s): return "Bad bridge URL: \(s)"
        case .http(let status, let body): return "Bridge HTTP \(status): \(body.prefix(300))"
        case .transport(let m): return "Transport: \(m)"
        case .decoding(let m): return "Decode: \(m)"
        }
    }
}

final class BridgeClient: ObservableObject {
    @Published private(set) var health: BridgeHealth?
    @Published private(set) var reachable = false
    @Published private(set) var lastError: String?

    private var baseURL: URL
    private let session: URLSession

    // Endpoint constants live in one place because the Go side names them.
    // Existing routes (verified against agy_ide_bridge/main.go):
    //   GET /api/health, GET /api/status, GET /api/conversations, POST /api/abort
    // New routes this client needs (see bridge/ios_endpoints.go):
    //   POST /api/ios/chat/stream   (SSE)
    //   GET  /api/ios/fs/read?path=…  /  POST /api/ios/fs/write
    //   GET  /api/ios/fs/list?path=…
    //   WS   /api/ios/term          (pty bridge)
    enum Route {
        static let health = "/api/health"
        static let status = "/api/status"
        static let conversations = "/api/conversations"
        static let abort = "/api/abort"
        static let chatStream = "/api/ios/chat/stream"
        static let fsRead = "/api/ios/fs/read"
        static let fsWrite = "/api/ios/fs/write"
        static let fsList = "/api/ios/fs/list"
        static let term = "/api/ios/term"
    }

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func update(baseURL: URL) {
        guard baseURL != self.baseURL else { return }
        self.baseURL = baseURL
        health = nil
        reachable = false
    }

    private func url(_ path: String, query: [String: String] = [:]) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        components.path = path
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url
    }

    private func request(_ path: String,
                         method: String = "GET",
                         query: [String: String] = [:],
                         body: Data? = nil,
                         timeout: TimeInterval = 20) throws -> URLRequest {
        guard let url = url(path, query: query) else { throw BridgeError.badURL(path) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    // MARK: - Health

    @discardableResult
    func checkHealth() async -> BridgeHealth? {
        do {
            let req = try request(Route.health, timeout: 5)
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw BridgeError.http(status: (response as? HTTPURLResponse)?.statusCode ?? -1,
                                       body: String(data: data, encoding: .utf8) ?? "")
            }
            let decoded = try JSONDecoder().decode(BridgeHealth.self, from: data)
            await MainActor.run {
                self.health = decoded
                self.reachable = decoded.ok
                self.lastError = nil
            }
            return decoded
        } catch {
            await MainActor.run {
                self.health = nil
                self.reachable = false
                self.lastError = error.localizedDescription
            }
            return nil
        }
    }

    // MARK: - Conversations

    func conversations() async throws -> [ConversationSummary] {
        let req = try request(Route.conversations)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw BridgeError.http(status: (response as? HTTPURLResponse)?.statusCode ?? -1,
                                   body: String(data: data, encoding: .utf8) ?? "")
        }
        do {
            return try JSONDecoder().decode([ConversationSummary].self, from: data)
        } catch {
            throw BridgeError.decoding(error.localizedDescription)
        }
    }

    func abort() async {
        guard let req = try? request(Route.abort, method: "POST", body: Data("{}".utf8)) else { return }
        _ = try? await session.data(for: req)
    }

    // MARK: - Chat (SSE)

    /// Streams a turn. Server emits `data: {"type":"text","text":"…"}` lines and
    /// a final `{"type":"done","conversation_id":"…"}`. Parsing is line-oriented
    /// and tolerant: unknown events are skipped, not fatal.
    func streamTurn(prompt: String,
                    conversationID: String?,
                    model: String,
                    systemPrompt: String?) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var payload: [String: Any] = ["prompt": prompt, "model": model]
                    if let conversationID = conversationID { payload["conversation_id"] = conversationID }
                    if let systemPrompt = systemPrompt { payload["system"] = systemPrompt }
                    let body = try JSONSerialization.data(withJSONObject: payload)

                    // 300s: an agent turn that touches a dozen files can outlive
                    // any shorter default and URLSession would drop the socket.
                    let req = try self.request(Route.chatStream, method: "POST", body: body, timeout: 300)
                    let (bytes, response) = try await self.session.bytes(for: req)

                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw BridgeError.http(status: http.statusCode, body: "stream rejected")
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data:") else { continue }
                        let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if raw.isEmpty { continue }
                        if let event = Self.decodeEvent(raw) {
                            continuation.yield(event)
                            if case .done = event { break }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func decodeEvent(_ raw: String) -> StreamEvent? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }

        switch type {
        case "text":
            return .text(object["text"] as? String ?? "")
        case "step":
            let kind = AgentStep.Kind(rawValue: object["kind"] as? String ?? "tool") ?? .tool
            return .step(AgentStep(kind: kind,
                                   title: object["title"] as? String ?? "step",
                                   detail: object["detail"] as? String ?? ""))
        case "error":
            return .error(object["message"] as? String ?? "unknown bridge error")
        case "done":
            return .done(object["conversation_id"] as? String)
        default:
            return .ignored
        }
    }

    // MARK: - Filesystem

    func readFile(_ path: String) async throws -> String {
        let req = try request(Route.fsRead, query: ["path": path])
        let (data, _) = try await session.data(for: req)
        struct Payload: Decodable { let content: String }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw BridgeError.decoding("fs/read")
        }
        return payload.content
    }

    func writeFile(_ path: String, content: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["path": path, "content": content])
        let req = try request(Route.fsWrite, method: "POST", body: body, timeout: 60)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BridgeError.http(status: (response as? HTTPURLResponse)?.statusCode ?? -1,
                                   body: String(data: data, encoding: .utf8) ?? "")
        }
    }

    func listDirectory(_ path: String) async throws -> [String] {
        let req = try request(Route.fsList, query: ["path": path])
        let (data, _) = try await session.data(for: req)
        struct Payload: Decodable { let entries: [String] }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw BridgeError.decoding("fs/list")
        }
        return payload.entries
    }

    // MARK: - Terminal socket

    func terminalSocket() throws -> URLSessionWebSocketTask {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw BridgeError.badURL(baseURL.absoluteString)
        }
        components.scheme = (components.scheme == "https") ? "wss" : "ws"
        components.path = Route.term
        guard let url = components.url else { throw BridgeError.badURL(Route.term) }
        // No subprotocol: the Go handler upgrades plain, and negotiating a
        // subprotocol iOS does not know makes URLSession fail the handshake.
        return session.webSocketTask(with: url)
    }
}
