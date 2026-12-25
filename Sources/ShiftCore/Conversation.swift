import Darwin
import Foundation

public enum Conversation {
    public static let instruction = "Answer conversationally. This is a general conversation, so do not inspect repositories, modify files, or run commands. Answer from the conversation and ask if you need more information."

    public static func workspace(in store: Store) throws -> WorkspaceProject {
        let root = store.directory.appending(path: "Conversations", directoryHint: .isDirectory)
        let url = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard let project = WorkspaceProject(path: url.path) else { throw DeckError("Couldn’t create the conversation workspace.") }
        return project
    }

    public static func firstMessage(_ text: String) -> String { instruction + "\n\n" + text }

    static func start(accountID: String, text: String, store: Store) async throws -> (Handoff, String?) {
        guard let account = try store.read().accounts.first(where: { $0.id == accountID && $0.enabled }) else {
            throw DeckError("Choose an enabled account on the Mac.")
        }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\u{0}"), text.utf8.count < 32 * 1024 else {
            throw DeckError("Enter a first message under 32 KB.")
        }
        let project = try workspace(in: store)
        let title = String(text.split(whereSeparator: \.isWhitespace).prefix(10).joined(separator: " ").prefix(100))
        var session = Handoff(account: account, role: .implementer, title: title, directory: project.path, desktop: false)
        session.isConversation = true
        let prompt = firstMessage(text)
        var notice: String?
        switch account.provider {
        case .claude:
            let draft = session
            session = try await Task.detached { try ClaudeBackground.start(draft, prompt: prompt) }.value
        case .muse:
            session.sessionID = MuseClient.newID()
            session.attachInTerminal = true
            let result = try await MuseClient.startHosted(session, prompt: prompt)
            session = result.session
            notice = result.issue
        case .codex:
            let result = try await startCodex(session, prompt: prompt)
            session = result.0
            notice = result.1
        case .antigravity, .grok:
            session.hostedConversationTurns = true
            let result = try await startACP(session, prompt: prompt)
            session = result.0
            notice = result.1
        }
        let record = session
        try store.update { $0.handoffs.append(record) }
        return (session, notice)
    }

    @MainActor
    private static func startCodex(_ draft: Handoff, prompt: String) async throws -> (Handoff, String?) {
        let client: ProviderRPC
        do { client = try await codexClient(draft.account) }
        catch {
            let account = draft.account
            _ = try await Task.detached {
                try Commands.run(Commands.binary(account), ["app-server", "daemon", "start"], account: account, timeout: 15)
            }.value
            client = try await codexClient(account)
        }
        defer { client.close() }
        let result = try await client.request("thread/start", [
            "cwd": draft.directory, "sandbox": "read-only", "approvalPolicy": "never"
        ])
        guard let thread = result["thread"] as? ProviderRPC.Object, let id = thread["id"] as? String,
              UUID(uuidString: id) != nil else { throw DeckError("Codex didn’t confirm a new thread.") }
        var session = draft
        session.sessionID = id
        do {
            _ = try await client.request("turn/start", [
                "threadId": id, "input": [["type": "text", "text": prompt, "text_elements": [ProviderRPC.Object]()]]
            ])
            return (session, nil)
        } catch {
            return (session, "The thread opened. Check it before retrying the first message.")
        }
    }

    @MainActor
    private static func codexClient(_ account: Account) async throws -> ProviderRPC {
        let client = try ProviderRPC(account: account, arguments: ["app-server", "proxy"])
        do {
            _ = try await client.request("initialize", ["clientInfo": ["name": "turnspan", "version": "1"]], timeout: 8)
            try client.notify("initialized")
            return client
        } catch {
            client.close()
            throw error
        }
    }

    @MainActor
    private static func acp(_ session: Handoff) async throws -> ProviderRPC {
        let arguments = session.account.provider == .grok ? try SessionOptions().grokACPArguments() : ["acp"]
        let client = try ProviderRPC(account: session.account, arguments: arguments, directory: session.directory)
        client.onRequest = { [weak client] method, _, id in
            if method == "session/request_permission" {
                try? client?.reply(to: id, result: ["outcome": ["outcome": "cancelled"]])
            }
        }
        do {
            let initialization = try await client.request("initialize", [
                "protocolVersion": 1, "clientCapabilities": ProviderRPC.Object(),
                "clientInfo": ["name": "turnspan", "version": "1"]
            ], timeout: 10)
            guard initialization["protocolVersion"] as? Int == 1,
                  (initialization["agentCapabilities"] as? ProviderRPC.Object)?["loadSession"] as? Bool == true else {
                throw DeckError("This provider CLI doesn’t support reconnecting to conversations over ACP.")
            }
            return client
        } catch {
            client.close()
            throw error
        }
    }

    @MainActor
    private static func startACP(_ draft: Handoff, prompt: String) async throws -> (Handoff, String?) {
        let client = try await acp(draft)
        defer { client.close() }
        let result = try await client.request("session/new", [
            "cwd": draft.directory, "mcpServers": [ProviderRPC.Object]()
        ], timeout: 20)
        guard let id = result["sessionId"] as? String, UUID(uuidString: id) != nil else {
            throw DeckError("The provider didn’t confirm a conversation ID.")
        }
        var session = draft
        session.sessionID = id
        do { try await acpPrompt(client, session: session, text: prompt) }
        catch { return (session, "The conversation opened. Check it before retrying the first message.") }
        return (session, nil)
    }

    public static func usesACP(_ session: Handoff) -> Bool {
        session.hostedConversationTurns == true && session.isConversation == true && !session.desktop && [.antigravity, .grok].contains(session.account.provider)
    }

    @MainActor
    static func replyACP(_ session: Handoff, text: String) async throws {
        let lock = open(URL(fileURLWithPath: session.directory).appending(path: ".turnspan-reply.lock").path,
                        O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw DeckError("Couldn’t open the conversation lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw DeckError("A reply is already in progress.")
        }
        let client = try await acp(session)
        defer { client.close() }
        _ = try await client.request("session/load", [
            "sessionId": session.sessionID, "cwd": session.directory, "mcpServers": [ProviderRPC.Object]()
        ], timeout: 20)
        try await acpPrompt(client, session: session, text: text)
    }

    private static func transcriptFile(_ session: Handoff) -> URL {
        URL(fileURLWithPath: session.directory, isDirectory: true)
            .deletingLastPathComponent().appending(path: "Transcript-" + session.id.uuidString + ".json")
    }

    static func transcript(_ session: Handoff) -> [SessionMessage] {
        guard usesACP(session), let data = try? Data(contentsOf: transcriptFile(session)) else { return [] }
        return (try? JSONDecoder().decode([SessionMessage].self, from: data)) ?? []
    }

    @MainActor
    private static func acpPrompt(_ client: ProviderRPC, session: Handoff, text: String) async throws {
        var answer = ""
        client.onEvent = { method, params in
            guard method == "session/update", params["sessionId"] as? String == session.sessionID,
                  let update = params["update"] as? ProviderRPC.Object, update["sessionUpdate"] as? String == "agent_message_chunk",
                  let content = update["content"] as? ProviderRPC.Object, let chunk = content["text"] as? String,
                  answer.utf8.count < 24_000 else { return }
            answer += chunk.prefix(24_000)
        }
        defer { client.onEvent = nil }
        _ = try await client.request("session/prompt", [
            "sessionId": session.sessionID, "prompt": [["type": "text", "text": text]]
        ], timeout: 75)
        var messages = transcript(session)
        let display = text.hasPrefix(instruction + "\n\n") ? String(text.dropFirst(instruction.count + 2)) : text
        messages.append(SessionMessage(id: UUID().uuidString, author: "You", text: display, date: .now))
        if !answer.isEmpty { messages.append(SessionMessage(id: UUID().uuidString, author: session.account.provider.name, text: answer, date: .now)) }
        let file = transcriptFile(session)
        try JSONEncoder().encode(Array(messages.suffix(90))).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
