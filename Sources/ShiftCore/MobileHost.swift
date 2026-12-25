import Foundation

/// The forced SSH command for a mobile key. This interface accepts session references,
/// never a caller-supplied account, executable, filesystem path, or shell command.
public enum MobileHost {
    private struct Request: Decodable {
        let version: Int
        let action: String
        let accountID: String?
        let reference: String?
        let text: String?
    }

    private struct Response: Encodable {
        var value: Data?
        var error: String?
    }

    private struct StartedConversation: Encodable {
        let session: Session
        let notice: String?
    }

    private struct Snapshot: Encodable {
        let host: String
        let accounts: [Subscription]
        let sessions: [Session]
        let canStartConversation: Bool
    }

    private struct Subscription: Encodable {
        let id: String
        let name: String
        let provider: String
        let plan: String
        let quotas: [Quota]
        let usageError: String?
        let commands: [SessionCommand]
    }

    private struct Session: Encodable {
        let accountID: String
        let reference: String
        let title: String
        let project: String
        let updated: Date
        let bookmarked: Bool
        let isConversation: Bool

        init(_ item: Handoff, bookmarked: Bool) {
            accountID = item.account.id
            reference = item.sessionID
            title = String(item.title.prefix(256))
            project = item.isConversation == true ? "" : (item.directory as NSString).lastPathComponent
            updated = item.date
            self.bookmarked = bookmarked
            isConversation = item.isConversation == true
        }
    }

    private struct ActivityResponse: Encodable {
        let session: Session
        let status: String
        let messages: [SessionMessage]
        let checklist: [SessionChecklistItem]
        let work: [WorkSummary]
        let canReply: Bool
        let commands: [SessionCommand]
    }

    private struct WorkSummary: Encodable {
        let title: String
        let kind: String
        let state: String
    }

    public static func serve(store: Store = Store()) async throws {
        let input = FileHandle.standardInput
        var data = Data()
        while let part = try input.read(upToCount: 16 * 1024), !part.isEmpty {
            data.append(part)
            guard data.count <= 96 * 1024 else { throw DeckError("Mobile request is too large.") }
        }
        let response = await respond(to: data, store: store)
        try FileHandle.standardOutput.write(contentsOf: response)
    }

    static func respond(to data: Data, store: Store) async -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let response: Response
        do {
            let request = try JSONDecoder().decode(Request.self, from: data)
            guard request.version == 1 else { throw DeckError("Update Turnspan on the Mac and phone to connect.") }
            let value = try await perform(request, store: store, encoder: encoder)
            response = Response(value: value)
        } catch is DecodingError {
            response = Response(error: "Invalid mobile request.")
        } catch {
            response = Response(error: error.localizedDescription)
        }
        return (try? encoder.encode(response)) ?? Data()
    }

    private static func perform(_ request: Request, store: Store, encoder: JSONEncoder) async throws -> Data {
        switch request.action {
        case "snapshot", "scan", "refresh-usage":
            let deck = switch request.action {
            case "scan": try await store.refreshSessions()
            case "refresh-usage": try await store.refresh(force: true, includeSessions: false)
            default: try store.read()
            }
            let accounts = deck.accounts.filter(\.enabled).map { account in
                let usageError = switch deck.errors[account.id] {
                case nil: nil as String?
                case ClaudeConnection.signInRequired: "Sign in to this Claude Code profile on the Mac to read its plan and usage."
                default: "Usage check failed. Open Accounts on the Mac to check this profile."
                }
                return Subscription(id: account.id, name: account.name, provider: account.provider.name,
                                    plan: deck.detectedPlans?[account.id]?.name ?? account.plan,
                                    quotas: deck.latest(account.id)?.quotas ?? [], usageError: usageError,
                                    commands: SessionCommand.list(for: account.provider, conversation: true))
            }
            return try encoder.encode(Snapshot(host: Host.current().localizedName ?? "Turnspan host",
                                               accounts: accounts, sessions: entries(in: deck).prefix(200).map {
                                                   Session($0.item, bookmarked: $0.bookmarked)
                                               }, canStartConversation: true))
        case "start-conversation":
            guard let accountID = request.accountID, let text = request.text else { throw DeckError("Choose an account and enter a message.") }
            let (session, notice) = try await Conversation.start(accountID: accountID, text: text, store: store)
            return try encoder.encode(StartedConversation(session: Session(session, bookmarked: false), notice: notice))
        case "activity", "reply":
            let deck = try store.read()
            guard let accountID = request.accountID, let reference = request.reference,
                  let entry = entries(in: deck).first(where: { $0.item.account.id == accountID && $0.item.sessionID == reference })
            else { throw DeckError("This session is unavailable. Refresh the session list.") }
            if request.action == "reply" {
                guard let text = request.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.utf8.count < 32 * 1024, !text.contains("\0") else {
                    throw DeckError("Enter a follow-up under 32 KB.")
                }
                if let command = SessionCommand.resolve(text, session: entry.item), command.kind != .prompt {
                    guard command.kind == .compact, text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == command.name else {
                        throw DeckError("Run \(command.name) in the provider’s own interface.")
                    }
                    try await Task.detached { try SessionCommand.compact(entry.item) }.value
                } else {
                    let message = SessionCommand.resolve(text, session: entry.item)?.prompt ?? text
                    if Conversation.usesACP(entry.item) { try await Conversation.replyACP(entry.item, text: message) }
                    else { try await Task.detached { try ActivityReader.connect(entry.item).send(message) }.value }
                }
                return try encoder.encode(true)
            }
            let result = try await Task.detached { () -> ActivityResponse in
                let reader = try ActivityReader.connect(entry.item)
                let activity = try reader.read()
                return ActivityResponse(session: Session(entry.item, bookmarked: entry.bookmarked),
                                    status: activity.status, messages: activity.messages.suffix(90).map {
                                        SessionMessage(id: $0.id, author: $0.author, text: String(decoding: $0.text.utf8.prefix(4_000), as: UTF8.self), date: $0.date)
                                    }, checklist: (activity.checklist ?? []).prefix(24).map {
                                        SessionChecklistItem(text: String($0.text.prefix(300)), status: $0.status)
                                    },
                                    work: activity.work.suffix(24).map {
                                        WorkSummary(title: String($0.title.prefix(300)), kind: $0.kind, state: $0.state)
                                    }, canReply: reader.reply != nil || Conversation.usesACP(entry.item),
                                    commands: SessionCommand.list(for: entry.item.account.provider, conversation: entry.item.isConversation == true))
            }.value
            return try encoder.encode(result)
        default:
            throw DeckError("This action is unavailable to mobile clients.")
        }
    }

    private static func entries(in deck: Deck) -> [(item: Handoff, bookmarked: Bool)] {
        let accounts = Dictionary(deck.accounts.filter(\.enabled).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recent = Sessions.distinct((deck.recentSessions ?? [:]).values.flatMap { $0 })
        let recentByID = Dictionary(uniqueKeysWithValues: recent.map { ($0.id, $0) })
        var seen = Set<String>()
        let saved = deck.handoffs.reversed().compactMap { item -> (Handoff, Bool)? in
            guard let account = accounts[item.account.id], !item.sessionID.isEmpty else { return nil }
            let key = Sessions.identity(accountID: account.id, reference: item.sessionID)
            guard seen.insert(key).inserted else { return nil }
            var record = item
            record.account = account
            if let current = recentByID[key] {
                record.date = max(record.date, current.updated ?? record.date)
                if record.directory.isEmpty { record.directory = current.directory }
            }
            return (record, record.isConversation != true)
        }
        let discovered = recent.compactMap { item -> (Handoff, Bool)? in
            guard let account = accounts[item.accountID], !item.reference.isEmpty, seen.insert(item.id).inserted else { return nil }
            return (item.handoff(for: account), false)
        }
        return (saved + discovered).sorted { $0.0.date > $1.0.date }
    }
}
