import Foundation

@MainActor
public final class MuseClient {
    public typealias Object = ProviderRPC.Object
    private let rpc: ProviderRPC
    public var onEvent: ((String, Object) -> Void)?
    public var onDisconnect: (() -> Void)? {
        get { rpc.onDisconnect }
        set { rpc.onDisconnect = newValue }
    }

    public init(account: Account, sessionID: String, remote: SSHHost? = nil) throws {
        guard account.provider == .muse, UUID(uuidString: sessionID) != nil else {
            throw DeckError("Choose an existing Muse session ID.")
        }
        rpc = try ProviderRPC(account: account, arguments: ["attach", "--stdio", sessionID], remote: remote)
        rpc.onEvent = { [weak self] in self?.onEvent?($0, $1) }
        rpc.onRequest = { [weak self] method, params, id in
            guard let self else { return }
            if method == "approval/request" || method == "userInput/request" {
                // A receipt acknowledges delivery. Decisions are separate commands.
                try? self.rpc.reply(to: id, result: [:])
                self.onEvent?(method, params)
            } else {
                self.rpc.reject(id)
            }
        }
    }

    public func initialize() async throws -> Bool {
        let response = try await rpc.request("initialize", [
            "clientInfo": ["name": "turnspan", "version": "0.17.0"],
            "capabilities": ["userInputDialogs": true, "experimentalApi": true]
        ])
        try rpc.notify("initialized")
        return response["experimentalApi"] as? Bool == true
    }

    public func request(_ method: String, _ params: Object, timeout: Double = 20) async throws -> Object {
        try await rpc.request(method, params, timeout: timeout)
    }

    public func close() { rpc.close() }

    public static func startHosted(_ session: Handoff, prompt: String) async throws -> (session: Handoff, issue: String?) {
        let id = session.sessionID
        guard let project = WorkspaceProject(path: session.directory),
              (try? URL(fileURLWithPath: project.path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw DeckError("Choose an existing Muse project folder.")
        }
        let connection = try MuseClient(account: session.account, sessionID: id)
        defer { connection.close() }
        _ = try await connection.initialize()
        let response = try await connection.request("session/start", [
            "sessionId": id, "commandId": newID(), "workspaceRoot": project.path, "approvalMode": "onRequest"
        ], timeout: 35)
        guard let native = response["session"] as? Object, (native["sessionId"] as? String)?.lowercased() == id.lowercased() else {
            throw DeckError("Muse did not confirm the session ID. Scan sessions before retrying.")
        }
        do {
            let turn = try await connection.request("turn/start", [
                "sessionId": id, "commandId": newID(), "ifBusy": "queue",
                "input": [["type": "text", "text": prompt]]
            ])
            guard turn["status"] as? String == "accepted" else {
                return (session, "The session started. Muse did not confirm the first message.")
            }
            return (session, nil)
        } catch {
            return (session, "The session started. Check it before retrying the first message.")
        }
    }

    nonisolated public static func newID() -> String {
        var bytes = UUID().uuid
        let ms = UInt64(Date.now.timeIntervalSince1970 * 1000)
        bytes.0 = UInt8(truncatingIfNeeded: ms >> 40)
        bytes.1 = UInt8(truncatingIfNeeded: ms >> 32)
        bytes.2 = UInt8(truncatingIfNeeded: ms >> 24)
        bytes.3 = UInt8(truncatingIfNeeded: ms >> 16)
        bytes.4 = UInt8(truncatingIfNeeded: ms >> 8)
        bytes.5 = UInt8(truncatingIfNeeded: ms)
        bytes.6 = (bytes.6 & 0x0f) | 0x70
        return UUID(uuid: bytes).uuidString.lowercased()
    }

    nonisolated public static func isTerminalOnly(_ account: Account, sessionID: String) throws -> Bool {
        try attachability(account, sessionID: sessionID) == false
    }

    nonisolated public static func attachability(_ account: Account, sessionID: String) throws -> Bool? {
        let output = try Commands.run(try Commands.binary(account), ["sessions", "--json"], account: account, timeout: 6)
        let rows = Usage.json(output)?["sessions"] as? [Object] ?? []
        let row = rows.first { ($0["sessionId"] as? String)?.lowercased() == sessionID.lowercased() }
        return row?["attachable"] as? Bool
    }

    nonisolated static func canMessage(_ account: Account, sessionID: String) -> Bool {
        guard account.provider == .muse, UUID(uuidString: sessionID) != nil,
              let output = try? Commands.run(try Commands.binary(account), ["session-message", "list", "--json"],
                                              account: account, timeout: 5),
              let rows = Usage.json(output)?["sessions"] as? [Object] else { return false }
        return rows.contains { ($0["session_id"] as? String)?.lowercased() == sessionID.lowercased() }
    }

    nonisolated static func message(_ text: String, account: Account, sessionID: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.contains("\0"),
              text.utf8.count <= 8_192 else { throw DeckError("Enter a Muse session message under 8 KB.") }
        guard canMessage(account, sessionID: sessionID) else {
            throw DeckError("Muse does not currently list this session as reachable for messages.")
        }
        let output: String
        do {
            output = try Commands.run(try Commands.binary(account), ["session-message", "send", "--target", sessionID, "--json"],
                                      account: account, input: text, timeout: 40, acceptOutputOnError: true)
        } catch {
            throw DeckError("Muse didn’t confirm delivery. Check the original session before retrying.")
        }
        try confirmMessage(output)
    }

    nonisolated static func confirmMessage(_ output: String) throws {
        let result = Usage.json(output)
        switch result?["status"] as? String {
        case "accepted", "delivered", "queued": return
        case "target_gone": throw DeckError("The Muse session is no longer reachable.")
        default:
            if result?["error_code"] as? String == "sender_unverified" {
                throw DeckError("Muse couldn’t verify the sender. Check the original terminal for an approval before retrying.")
            }
            throw DeckError("Muse didn’t confirm delivery. Check the original session before retrying.")
        }
    }
}
