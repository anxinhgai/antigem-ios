// Swift 5 · iOS 15.0+ · Native agent runtime
//
// THE SUBSTITUTION. On Android, AntiGem drives `claude`, `codex`, `opencode`
// and `agy` as real child processes inside Termux/PRoot. iOS will not fork/exec
// a Linux ELF, so the agent loop is rebuilt natively: the model API is called
// directly from the app, and tool calls are executed against the unsandboxed
// filesystem and the bridge. Same producer, different plumbing: instead of a
// CLI printing ANSI to a pty, we get structured tool_use blocks and run them.

import Foundation

@MainActor
final class AgentRuntime: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isRunning = false
    @Published var conversationID: String?

    private weak var bridge: BridgeClient?
    private var settings: AppSettings?
    private var runTask: Task<Void, Never>?

    private let maxToolRounds = 12
    private let toolRegistry = ToolRegistry()

    func attach(bridge: BridgeClient, settings: AppSettings) {
        self.bridge = bridge
        self.settings = settings
        toolRegistry.workspaceRoot = settings.workspacePath
    }

    var workspaceRoot: String { settings?.workspacePath ?? NSHomeDirectory() }

    // MARK: - Public

    func send(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning else { return }

        messages.append(ChatMessage(role: .user, text: trimmed))
        let assistantIndex = messages.count
        messages.append(ChatMessage(role: .assistant, text: "", isStreaming: true))
        isRunning = true

        runTask = Task { [weak self] in
            guard let self = self else { return }
            do {
                try await self.runAgentLoop(assistantIndex: assistantIndex)
            } catch is CancellationError {
                self.patch(assistantIndex) { $0.isStreaming = false }
            } catch {
                self.patch(assistantIndex) {
                    $0.isStreaming = false
                    if $0.text.isEmpty { $0.text = "⚠︎ \(error.localizedDescription)" }
                }
            }
            self.isRunning = false
        }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        Task { await bridge?.abort() }
    }

    func newConversation() {
        stop()
        messages.removeAll()
        conversationID = nil
    }

    // MARK: - Loop

    private func runAgentLoop(assistantIndex: Int) async throws {
        guard let settings = settings else { return }

        var rounds = 0
        while rounds < maxToolRounds {
            rounds += 1
            try Task.checkCancellation()

            let provider = LLMProvider(rawValue: settings.provider) ?? .anthropic
            let key = Keychain.get(provider == .anthropic ? KeychainAccount.anthropic
                                                          : KeychainAccount.openaiCompatible) ?? ""
            guard !key.isEmpty else {
                throw NSError(domain: "AntiGem", code: 401, userInfo: [
                    NSLocalizedDescriptionKey: "No API key for \(provider.rawValue). Add it in Setup."
                ])
            }

            // 1. Ask the model, streaming text into the bubble.
            let client = LLMClient(provider: provider, apiKey: key, model: settings.modelID)
            let turn = try await client.stream(
                messages: apiMessages(),
                tools: toolRegistry.schemas
            ) { [weak self] delta in
                self?.append(delta, at: assistantIndex)
            }

            // 2. No tool calls: the turn is done.
            if turn.toolCalls.isEmpty {
                patch(assistantIndex) { $0.isStreaming = false }
                return
            }

            // 3. Execute each tool call, log a step card per call, loop.
            for call in turn.toolCalls {
                try Task.checkCancellation()
                addStep(AgentStep(kind: .tool,
                                  title: "\(call.name)(\(call.shortArgument))",
                                  detail: "running"),
                        at: assistantIndex)
                let result = await toolRegistry.execute(call)
                addStep(AgentStep(kind: call.name.hasPrefix("write") ? .edit : .result,
                                  title: call.name,
                                  detail: String(result.prefix(240))),
                        at: assistantIndex)
                toolResults.append((call.id, result))
            }
        }

        patch(assistantIndex) { $0.isStreaming = false }
    }

    // Conversation history flattened for the provider request. Tool results are
    // attached to the pending round so the model sees what its calls returned.
    private var toolResults: [(id: String, output: String)] = []

    private func apiMessages() -> [LLMMessage] {
        var out: [LLMMessage] = messages
            .filter { !$0.text.isEmpty }
            .map { LLMMessage(role: $0.role == .user ? .user : .assistant, text: $0.text) }
        for result in toolResults {
            out.append(LLMMessage(role: .tool, text: result.output, toolUseID: result.id))
        }
        return out
    }

    // MARK: - Message mutation

    private func append(_ delta: String, at index: Int) {
        guard messages.indices.contains(index) else { return }
        messages[index].text += delta
    }

    private func patch(_ index: Int, _ change: (inout ChatMessage) -> Void) {
        guard messages.indices.contains(index) else { return }
        change(&messages[index])
    }

    private func addStep(_ step: AgentStep, at index: Int) {
        guard messages.indices.contains(index) else { return }
        messages[index].steps.append(step)
    }
}

// MARK: - Provider plumbing

enum LLMProvider: String, CaseIterable, Identifiable {
    case anthropic
    case openaiCompatible
    var id: String { rawValue }
    var label: String {
        switch self {
        case .anthropic: return "Anthropic (Claude)"
        case .openaiCompatible: return "OpenAI-compatible (DeepSeek, OpenCode, local)"
        }
    }
}

struct LLMMessage {
    enum Role { case user, assistant, tool }
    let role: Role
    let text: String
    var toolUseID: String? = nil
}

struct ToolCall {
    let id: String
    let name: String
    let arguments: [String: Any]

    var shortArgument: String {
        if let path = arguments["path"] as? String { return path }
        if let cmd = arguments["command"] as? String { return String(cmd.prefix(40)) }
        return ""
    }
}

struct LLMTurn {
    let text: String
    let toolCalls: [ToolCall]
}

enum LLMError: LocalizedError {
    case http(Int, String)
    case malformed(String)
    var errorDescription: String? {
        switch self {
        case .http(let s, let b): return "Model HTTP \(s): \(b.prefix(300))"
        case .malformed(let m): return "Model stream malformed: \(m)"
        }
    }
}

/// Minimal streaming client. Two wire formats, one interface: Anthropic
/// Messages (`/v1/messages`) and the OpenAI chat-completions shape most
/// self-hosted and Chinese providers speak (`/v1/chat/completions`).
struct LLMClient {
    let provider: LLMProvider
    let apiKey: String
    let model: String
    var endpointOverride: URL?
    var session: URLSession = .shared

    private static let anthropicDefault = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let openAIDefault = URL(string: "https://api.openai.com/v1/chat/completions")!

    func stream(messages: [LLMMessage],
                tools: [[String: Any]],
                onDelta: @escaping (String) -> Void) async throws -> LLMTurn {
        let url = endpointOverride ?? (provider == .anthropic ? Self.anthropicDefault : Self.openAIDefault)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        switch provider {
        case .anthropic:
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openaiCompatible:
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        req.httpBody = try JSONSerialization.data(
            withJSONObject: body(messages: messages, tools: tools)
        )

        let (bytes, response) = try await session.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines { body += line }
            throw LLMError.http(http.statusCode, body)
        }

        var accumulator = TurnAccumulator()
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            guard line.hasPrefix("data:") else { continue }
            let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if raw.isEmpty || raw == "[DONE]" { continue }
            guard let data = raw.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            switch provider {
            case .anthropic:
                accumulator.ingestAnthropic(event, onDelta: onDelta)
            case .openaiCompatible:
                accumulator.ingestOpenAI(event, onDelta: onDelta)
            }
        }
        return accumulator.finish()
    }

    private func body(messages: [LLMMessage], tools: [[String: Any]]) -> [String: Any] {
        switch provider {
        case .anthropic:
            let mapped: [[String: Any]] = messages.map { message in
                switch message.role {
                case .user:
                    return ["role": "user", "content": [["type": "text", "text": message.text]]]
                case .assistant:
                    return ["role": "assistant", "content": [["type": "text", "text": message.text]]]
                case .tool:
                    return ["role": "user", "content": [[
                        "type": "tool_result",
                        "tool_use_id": message.toolUseID ?? "",
                        "content": message.text
                    ]]]
                }
            }
            var payload: [String: Any] = [
                "model": model,
                "max_tokens": 8192,
                "stream": true,
                "messages": mapped
            ]
            if !tools.isEmpty {
                payload["tools"] = tools.map { schema in
                    [
                        "name": schema["name"] ?? "",
                        "description": schema["description"] ?? "",
                        "input_schema": schema["input_schema"] ?? ["type": "object", "properties": [:]]
                    ]
                }
            }
            return payload

        case .openaiCompatible:
            let mapped: [[String: Any]] = messages.map { message in
                switch message.role {
                case .user: return ["role": "user", "content": message.text]
                case .assistant: return ["role": "assistant", "content": message.text]
                case .tool: return ["role": "tool", "tool_call_id": message.toolUseID ?? "", "content": message.text]
                }
            }
            var payload: [String: Any] = [
                "model": model,
                "stream": true,
                "messages": mapped
            ]
            if !tools.isEmpty {
                payload["tools"] = tools.map { schema in
                    [
                        "type": "function",
                        "function": [
                            "name": schema["name"] ?? "",
                            "description": schema["description"] ?? "",
                            "parameters": schema["input_schema"] ?? ["type": "object", "properties": [:]]
                        ]
                    ]
                }
            }
            return payload
        }
    }
}

/// Folds incremental SSE events into a finished turn. Both providers split
/// tool arguments across many deltas, so arguments are concatenated as strings
/// and only parsed once the block closes.
struct TurnAccumulator {
    private var text = ""
    private var toolBlocks: [Int: (id: String, name: String, json: String)] = [:]
    private var openAIToolArgs: [Int: (id: String, name: String, json: String)] = [:]

    mutating func ingestAnthropic(_ event: [String: Any], onDelta: (String) -> Void) {
        guard let type = event["type"] as? String else { return }
        switch type {
        case "content_block_start":
            guard let index = event["index"] as? Int,
                  let block = event["content_block"] as? [String: Any],
                  block["type"] as? String == "tool_use" else { return }
            toolBlocks[index] = (block["id"] as? String ?? UUID().uuidString,
                                 block["name"] as? String ?? "",
                                 "")
        case "content_block_delta":
            guard let index = event["index"] as? Int,
                  let delta = event["delta"] as? [String: Any] else { return }
            if let piece = delta["text"] as? String {
                text += piece
                onDelta(piece)
            } else if let json = delta["partial_json"] as? String, var block = toolBlocks[index] {
                block.json += json
                toolBlocks[index] = block
            }
        default:
            return
        }
    }

    mutating func ingestOpenAI(_ event: [String: Any], onDelta: (String) -> Void) {
        guard let choices = event["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any] else { return }
        if let piece = delta["content"] as? String, !piece.isEmpty {
            text += piece
            onDelta(piece)
        }
        guard let calls = delta["tool_calls"] as? [[String: Any]] else { return }
        for call in calls {
            let index = call["index"] as? Int ?? 0
            var entry = openAIToolArgs[index] ?? (call["id"] as? String ?? UUID().uuidString, "", "")
            if let function = call["function"] as? [String: Any] {
                if let name = function["name"] as? String, !name.isEmpty { entry.name = name }
                if let args = function["arguments"] as? String { entry.json += args }
            }
            openAIToolArgs[index] = entry
        }
    }

    func finish() -> LLMTurn {
        var calls: [ToolCall] = []
        let collected = toolBlocks.isEmpty
            ? openAIToolArgs
            : toolBlocks
        for (_, block) in collected.sorted(by: { $0.key < $1.key }) {
            guard !block.name.isEmpty else { continue }
            let arguments = (try? JSONSerialization.jsonObject(with: Data(block.json.utf8))) as? [String: Any] ?? [:]
            calls.append(ToolCall(id: block.id, name: block.name, arguments: arguments))
        }
        return LLMTurn(text: text, toolCalls: calls)
    }
}
