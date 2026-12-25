import Foundation

public struct SessionCommand: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case prompt, native, compact }

    public var id: String { name }
    public let name: String
    public let detail: String
    public let kind: Kind
    public let prompt: String?

    private init(_ name: String, _ detail: String, _ kind: Kind = .native, prompt: String? = nil) {
        self.name = "/" + name
        self.detail = detail
        self.kind = kind
        self.prompt = prompt
    }

    public static func list(for provider: Provider, conversation: Bool) -> [Self] {
        let common = [
            Self("summarize", "Summarize this conversation", .prompt, prompt: "Summarize the key points and any unresolved questions in this conversation."),
            conversation
                ? Self("brainstorm", "Explore a few options", .prompt, prompt: "Brainstorm a few distinct options for what we’re discussing and explain the trade-offs.")
                : Self("plan-work", "Draft a plan for this project", .prompt, prompt: "Draft a step-by-step plan for the work we’re discussing. Wait for feedback before making changes.")
        ]
        let native: [Self]
        switch provider {
        case .codex:
            native = [Self("compact", "Reduce conversation context", .compact), Self("model", "Choose a model"),
                      Self("status", "Inspect session and usage")] + (conversation ? [] : [Self("review", "Review code changes"), Self("diff", "Show changes")])
        case .claude:
            native = [Self("model", "Choose a model"), Self("compact", "Reduce conversation context"),
                      Self("context", "Inspect context usage")] + (conversation ? [] : [Self("permissions", "Manage tool permissions")])
        case .muse:
            native = [Self("help", "Show the installed command list"), Self("model", "Choose a model"),
                      Self("compact", "Reduce conversation context", .compact), Self("usage", "Inspect usage")] +
                (conversation ? [] : [Self("tasks", "Show background tasks")])
        case .antigravity:
            native = [Self("help", "Show the installed command list"), Self("model", "Choose a model"),
                      Self("context", "Inspect context usage"), Self("compact", "Reduce conversation context")] +
                (conversation ? [] : [Self("grill-me", "Clarify requirements before coding")])
        case .grok:
            native = [Self("help", "Show the installed command list"), Self("model", "Choose a model"),
                      Self("usage", "Inspect credit usage"), Self("context", "Inspect context usage")]
        }
        return common + native
    }

    public static func query(_ draft: String) -> String? {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return nil }
        return text.lowercased()
    }

    public static func resolve(_ text: String, session: Handoff) -> Self? {
        guard let word = text.split(whereSeparator: \.isWhitespace).first?.lowercased(), word.hasPrefix("/") else { return nil }
        return list(for: session.account.provider, conversation: session.isConversation == true).first { $0.name == word }
    }

    static func compact(_ session: Handoff) async throws {
        guard let id = ActivityReader.identifier(session.sessionID),
              [.codex, .muse].contains(session.account.provider) else {
            throw DeckError("Open a Codex or Muse session before compacting it.")
        }
        if session.account.provider == .muse {
            try await compactMuse(session.account, id: id)
        } else {
            _ = try await Task.detached {
                try Commands.rpc(session.account, arguments: ["app-server", "proxy"], method: "thread/compact/start",
                                 params: ["threadId": id])
            }.value
        }
    }

    @MainActor
    private static func compactMuse(_ account: Account, id: String) async throws {
        guard try await Task.detached(operation: { try MuseClient.attachability(account, sessionID: id) }).value == true else {
            throw DeckError("Open this Muse session in its shared runtime before compacting it.")
        }
        let client = try MuseClient(account: account, sessionID: id)
        defer { client.close() }
        _ = try await client.initialize()
        let result = try await client.request("session/compact", ["sessionId": id, "commandId": MuseClient.newID()])
        guard ["accepted", "noop"].contains(result["status"] as? String ?? "") else {
            throw DeckError("Muse didn’t accept the compact request.")
        }
    }
}
