// Swift 5 · iOS 15.0+ · Wire models
// Mirrors the JSON the Go bridge (agy_ide_bridge) already emits, plus the
// Apple-only shapes the new /api/ios/* routes return. Field names are snake_case
// on the wire and mapped with CodingKeys — no global keyDecodingStrategy games.

import Foundation

struct BridgeHealth: Codable, Equatable {
    let ok: Bool
    let version: String?
    let platform: String?
    let workspace: String?

    enum CodingKeys: String, CodingKey {
        case ok, version, platform, workspace
    }
}

struct ConversationSummary: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let updatedAt: Double?
    let messageCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, title
        case updatedAt = "updated_at"
        case messageCount = "message_count"
    }
}

enum MessageRole: String, Codable {
    case user, assistant, system, tool
}

struct ChatMessage: Identifiable, Hashable {
    let id: String
    var role: MessageRole
    var text: String
    var isStreaming: Bool
    var createdAt: Date
    /// Tool steps the runtime executed while producing this message — the iOS
    /// equivalent of Android's tool cards in chat_agent_working.
    var steps: [AgentStep]

    init(id: String = UUID().uuidString,
         role: MessageRole,
         text: String,
         isStreaming: Bool = false,
         createdAt: Date = Date(),
         steps: [AgentStep] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.isStreaming = isStreaming
        self.createdAt = createdAt
        self.steps = steps
    }
}

struct AgentStep: Identifiable, Hashable {
    enum Kind: String, Hashable { case thinking, tool, edit, result }
    let id: String
    let kind: Kind
    let title: String
    let detail: String

    init(id: String = UUID().uuidString, kind: Kind, title: String, detail: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

/// One decoded server-sent event from /api/ios/chat/stream or the Anthropic
/// Messages stream. Everything unknown decodes to `.ignored` so a bridge
/// upgrade can add event types without breaking an installed IPA.
enum StreamEvent {
    case text(String)
    case step(AgentStep)
    case error(String)
    case done(String?)
    case ignored
}
