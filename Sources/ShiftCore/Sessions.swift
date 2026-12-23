import Foundation

public struct RecentSession: Codable, Identifiable, Sendable {
    public let accountID: String
    public let reference: String
    public let title: String
    public let directory: String
    public let updated: Date?
    public let desktop: Bool
    public var attachInTerminal: Bool? = nil
    public var workspaceDirectories: [String]? = nil
    public var id: String { Sessions.identity(accountID: accountID, reference: reference) }

    public func handoff(for account: Account, reference override: String? = nil) -> Handoff {
        var value = Handoff(account: account, role: .implementer, title: title, directory: directory, desktop: desktop)
        value.date = updated ?? .now
        value.sessionID = override ?? reference
        value.attachInTerminal = attachInTerminal
        return value
    }
}

public struct RecentSessionGroup: Identifiable, Sendable {
    public let latest: RecentSession
    public var earlier: [RecentSession] = []
    public var id: String { latest.id }
}

public enum Sessions {
    public static func scan(_ account: Account) throws -> [RecentSession] {
        let rows: [RecentSession]
        switch account.provider {
        case .codex: rows = try codex(account)
        case .claude: rows = try claude(account)
        case .muse: rows = try muse(account)
        case .antigravity: rows = try antigravity(account)
        case .grok: rows = grok(account)
        }
        return distinct(rows)
    }

    public static func identity(accountID: String, reference: String) -> String {
        var providerID = reference
        if let url = URL(string: reference), url.scheme == "codex", url.host == "threads" {
            providerID = url.lastPathComponent
        }
        return "\(accountID):" + (UUID(uuidString: providerID)?.uuidString.lowercased() ?? reference)
    }

    public static func distinct(_ rows: [RecentSession]) -> [RecentSession] {
        var seen = Set<String>()
        return sorted(rows).filter { seen.insert($0.id).inserted }
    }

    public static func grouped(_ rows: [RecentSession]) -> [RecentSessionGroup] {
        struct Key: Hashable {
            let accountID: String
            let directory: String
            let title: String
        }
        var indices: [Key: Int] = [:]
        var groups: [RecentSessionGroup] = []
        for row in distinct(rows) {
            let key = Key(accountID: row.accountID, directory: row.directory, title: row.title)
            if !row.directory.isEmpty, let index = indices[key] {
                groups[index].earlier.append(row)
            } else {
                indices[key] = groups.count
                groups.append(RecentSessionGroup(latest: row))
            }
        }
        return groups
    }

    private static func grokFolders(home: URL) -> [URL] {
        let root = home.appending(path: ".grok/sessions")
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.flatMap { parent in
            (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }.filter { UUID(uuidString: $0.lastPathComponent) != nil }
    }

    static func grokDirectory(id: String, home: URL) -> URL? {
        grokFolders(home: home).first { $0.lastPathComponent.lowercased() == id.lowercased() }
    }

    static func grok(_ account: Account, home: URL = .homeDirectory, scope: ProjectSessionScope? = nil) -> [RecentSession] {
        let sessions = grokFolders(home: home).compactMap { folder -> RecentSession? in
            let summary = folder.appending(path: "summary.json")
            guard let size = (try? summary.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 512_000,
                  let data = try? Data(contentsOf: summary),
                  let row = Usage.json(String(decoding: data, as: UTF8.self)),
                  let info = row["info"] as? Usage.Object, let id = uuid(info["id"]),
                  id.lowercased() == folder.lastPathComponent.lowercased(), row["session_kind"] as? String != "subagent" else { return nil }
            let directory = info["cwd"] as? String ?? ""
            guard scope?.includes(directory) != false else { return nil }
            return RecentSession(accountID: account.id, reference: id,
                title: title(row["generated_title"], row["session_summary"], fallback: "Grok session"),
                directory: directory,
                updated: isoDate((row["last_active_at"] ?? row["updated_at"]) as? String), desktop: false)
        }
        return scope == nil ? Array(sorted(sessions).prefix(30)) : sorted(sessions)
    }

    private static func codex(_ account: Account) throws -> [RecentSession] {
        let result = try Commands.rpc(account, arguments: ["app-server", "--listen", "stdio://"],
                                      method: "thread/list", params: ["limit": 40, "sortKey": "updated_at", "useStateDbOnly": true])
        guard let rows = result["data"] as? [Usage.Object] else { return [] }
        return rows.compactMap { codexSession($0, account: account) }
    }

    static func codexSession(_ row: Usage.Object, account: Account) -> RecentSession? {
        guard let id = uuid(row["id"]), row["ephemeral"] as? Bool != true else { return nil }
        let useDesktop = account.supportsDesktop
        return RecentSession(accountID: account.id, reference: useDesktop ? "codex://threads/\(id)" : id,
                             title: title(row["name"], row["preview"], fallback: "Codex session"),
                             directory: row["cwd"] as? String ?? "", updated: date(row["updatedAt"]), desktop: useDesktop)
    }

    static func muse(_ account: Account) throws -> [RecentSession] {
        let result = try Commands.rpc(account, arguments: ["serve"],
                                      method: "session/list", params: ["limit": 30])
        let registry = try? Commands.run(try Commands.binary(account), ["sessions", "--json"], account: account, timeout: 5)
        let running = registry.flatMap(Usage.json)?["sessions"] as? [Usage.Object] ?? []
        let attachable = Set(running.compactMap { $0["attachable"] as? Bool == true ? uuid($0["sessionId"]) : nil })
        let rows = result["sessions"] as? [Usage.Object] ?? []
        var sessions = rows.compactMap { row -> RecentSession? in
            guard var session = museSession(row, account: account) else { return nil }
            session.attachInTerminal = attachable.contains(session.reference)
            return session
        }
        let listed = Set(sessions.map(\.reference))
        sessions += running.compactMap { row in
            guard let id = uuid(row["sessionId"]), !listed.contains(id) else { return nil }
            return RecentSession(accountID: account.id, reference: id,
                       title: museTitle(row, folder: row["workspaceLabel"] as? String),
                       directory: "", updated: .now, desktop: false, attachInTerminal: attachable.contains(id))
        }
        return Array(sorted(sessions).prefix(30))
    }

    static func museSession(_ row: Usage.Object, account: Account) -> RecentSession? {
        guard let id = uuid(row["sessionId"]) else { return nil }
        return RecentSession(accountID: account.id, reference: id,
                   title: museTitle(row, folder: row["workspaceRoot"] as? String),
                   directory: row["workspaceRoot"] as? String ?? "",
                   updated: isoDate(row["lastActivityAt"] as? String ?? row["updatedAt"] as? String), desktop: false,
                   workspaceDirectories: row["workspaceRoots"] as? [String])
    }

    static func museTitle(_ row: Usage.Object, folder: String?) -> String {
        if row["nameOrigin"] as? String == "custom", let name = row["name"] as? String, !name.isEmpty { return name }
        for field in ["title", "name", "generatedName"] {
            let value = title(row[field], nil, fallback: "")
            if !value.isEmpty, UUID(uuidString: value) == nil,
               value.range(of: #"^[a-z]+-[a-z]+$"#, options: .regularExpression) == nil {
                return value
            }
        }
        if let prompt = row["firstUserPrompt"] as? String {
            let handoffTask = prompt.range(of: "\n## Next task\n").map { prompt[$0.upperBound...] }
            let lines = (handoffTask ?? prompt[...]).split(whereSeparator: \.isNewline)
            let first = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first {
                !$0.isEmpty && !$0.hasPrefix("Role:") && !$0.hasPrefix("<") && !$0.hasPrefix("```")
            }
            if let first {
                let cleaned = first.trimmingCharacters(in: CharacterSet(charactersIn: "#* "))
                if !cleaned.isEmpty { return String(cleaned.prefix(112)) + (cleaned.count > 112 ? "…" : "") }
            }
        }
        if let folder, !folder.isEmpty {
            return URL(fileURLWithPath: folder).lastPathComponent + " · Muse"
        }
        return "Muse session"
    }

    static func antigravity(_ account: Account, home: URL = .homeDirectory,
                            scope: ProjectSessionScope? = nil) throws -> [RecentSession] {
        var results: [RecentSession] = []
        var failed: Error?
        var readIndex = false
        for (folder, desktop) in [("antigravity", true), ("antigravity-cli", false)] {
            let db = home.appending(path: ".gemini/\(folder)/conversation_summaries.db")
            if !FileManager.default.fileExists(atPath: db.path) { continue }
            let query = """
            SELECT conversation_id, title, preview, workspace_uris, last_modified_time
            FROM conversation_summaries
            WHERE parent_conversation_id = '' AND step_count > 0
              AND (source != 'CORTEX_TRAJECTORY_SOURCE_CLI' OR \(desktop ? 0 : 1))
            ORDER BY last_modified_time DESC \(scope == nil ? "LIMIT 30" : "")
            """
            do {
                let rows = try summaryRows(db: db, query: query, account: account)
                readIndex = true
                results += rows.compactMap { row in
                    guard let id = uuid(row["conversation_id"]) else { return nil }
                    let data = Data((row["workspace_uris"] as? String ?? "").utf8)
                    let uris = (try? JSONSerialization.jsonObject(with: data)) as? [String] ?? []
                    let folders = uris.compactMap(URL.init(string:)).filter(\.isFileURL).map(\.path)
                    if let scope, !folders.contains(where: scope.includes) { return nil }
                    return RecentSession(accountID: account.id, reference: id,
                             title: title(row["title"], row["preview"], fallback: "Antigravity session"),
                             directory: folders.first ?? "", updated: isoDate(row["last_modified_time"] as? String), desktop: desktop,
                             workspaceDirectories: folders.count > 1 ? folders : nil)
                }
            } catch { failed = error }
        }
        if results.isEmpty {
            if scope != nil {
                if !readIndex, let failed { throw failed }
                if !readIndex { throw DeckError("No local Antigravity workspace index is available.") }
                return []
            }
            do {
                let binary = try Commands.binary(account)
                let help = try Commands.run(binary, ["conversations", "list", "--help"], account: account, timeout: 5)
                guard help.contains("--limit") else { throw DeckError("Update agy for saved conversations.") }
                let output = try Commands.run(binary, ["conversations", "list", "--limit", "0"], account: account)
                return antigravityRows(output, account: account)
            } catch { throw failed ?? error }
        }
        var seen: Set<String> = []
        let distinct = sorted(results).filter { seen.insert($0.reference).inserted }
        return scope == nil ? Array(distinct.prefix(40)) : distinct
    }

    static func summaryRows(db: URL, query: String, account: Account) throws -> [Usage.Object] {
        guard FileManager.default.fileExists(atPath: db.path) else { return [] }
        let arguments = ["-readonly", "-json"]
        let output: String
        do {
            output = try Commands.run("/usr/bin/sqlite3", arguments + [db.path, query], account: account, timeout: 5)
        } catch {
            // A stopped Electron app can leave WAL mode configured without a WAL file.
            // Never ignore WAL data from an active writer.
            guard !FileManager.default.fileExists(atPath: db.path + "-wal") else { throw error }
            output = try Commands.run("/usr/bin/sqlite3",
                                      arguments + [db.absoluteString + "?immutable=1", query], account: account, timeout: 5)
        }
        return (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [Usage.Object] ?? []
    }

    static func isoDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions.insert(.withFractionalSeconds)
        if let date = iso.date(from: value) { return date }
        iso.formatOptions.remove(.withFractionalSeconds)
        if let date = iso.date(from: value) { return date }
        for format in ["yyyy-MM-dd HH:mm:ss.SSSSSSSSSXXXXX", "yyyy-MM-dd HH:mm:ssXXXXX", "yyyy-MM-dd HH:mm:ss"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .gmt
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    static func claudeIndex(_ account: Account, home: URL = .homeDirectory) -> URL? {
        if let custom = account.desktopDataDirectory, !custom.isEmpty {
            return URL(fileURLWithPath: AccountProfiles.expand(custom, home: home))
                .appending(path: "claude-code-sessions", directoryHint: .isDirectory)
        }
        guard account.configDirectory.isEmpty else { return nil }
        return home.appending(path: "Library/Application Support/Claude/claude-code-sessions", directoryHint: .isDirectory)
    }

    struct ClaudeDesktopSession: Sendable {
        let session: RecentSession
        let cliID: String?
        let archived: Bool
    }

    struct ClaudeDesktopInventory: Sendable {
        let sessions: [String: Result<[ClaudeDesktopSession], Error>]
        let transcriptIDs: Set<String>

        init(accounts: [Account], home: URL = .homeDirectory) {
            var sessions: [String: Result<[ClaudeDesktopSession], Error>] = [:]
            var ids = Set<String>()
            for account in accounts where account.provider == .claude {
                let result = Result { try claudeDesktop(account, home: home) }
                sessions[account.id] = result
                if case .success(let rows) = result { ids.formUnion(rows.compactMap(\.cliID)) }
            }
            self.sessions = sessions
            transcriptIDs = ids
        }
    }

    static func claude(_ account: Account, home: URL = .homeDirectory,
                       inventory: ClaudeDesktopInventory? = nil, scope: ProjectSessionScope? = nil) throws -> [RecentSession] {
        let inventory = inventory ?? ClaudeDesktopInventory(accounts: [account], home: home)
        let desktop = try inventory.sessions[account.id]?.get() ?? []
        let profile = AccountProfiles.profileKey(account, home: home) ?? home.appending(path: ".claude").path
        let projects = URL(fileURLWithPath: profile).appending(path: "projects")
        let fm = FileManager.default
        var cli: [(file: URL, id: String, date: Date)] = []
        if let entries = fm.enumerator(at: projects, includingPropertiesForKeys: [.contentModificationDateKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let file as URL in entries {
                if entries.level == 2 { entries.skipDescendants() }
                guard entries.level == 2, file.pathExtension == "jsonl",
                      let id = uuid(file.deletingPathExtension().lastPathComponent), !inventory.transcriptIDs.contains(id.lowercased()),
                      let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
                cli.append((file, id, date))
            }
        }
        let sortedCLI = cli.sorted { $0.date > $1.date }
        let recent = (scope == nil ? sortedCLI.prefix(24) : sortedCLI[...]).compactMap { session -> RecentSession? in
            guard let handle = try? FileHandle(forReadingFrom: session.file) else { return nil }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
            let rows = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Usage.json(String($0)) }
            let cwd = rows.lazy.compactMap { $0["cwd"] as? String }.first ?? ""
            guard scope?.includes(cwd) != false else { return nil }
            let firstPrompt = rows.lazy.filter { $0["type"] as? String == "user" && $0["isMeta"] as? Bool != true }
                .compactMap { row -> String? in
                    let content = (row["message"] as? Usage.Object)?["content"]
                    if let text = content as? String { return text }
                    return (content as? [Usage.Object])?.first { $0["type"] as? String == "text" }?["text"] as? String
                }
                .first { !$0.hasPrefix("<") }
            return RecentSession(accountID: account.id, reference: session.id,
                title: title(firstPrompt, nil, fallback: "Claude Code session"),
                directory: cwd, updated: session.date, desktop: false)
        }
        let combined = distinct(desktop.filter { !$0.archived && scope?.includes($0.session.directory) != false }.map(\.session) + recent)
        return scope == nil ? Array(combined.prefix(30)) : combined
    }

    private static func claudeDesktop(_ account: Account, home: URL) throws -> [ClaudeDesktopSession] {
        guard let index = claudeIndex(account, home: home), FileManager.default.fileExists(atPath: index.path) else { return [] }
        guard let entries = FileManager.default.enumerator(at: index, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw DeckError("Claude’s desktop session index is unavailable.")
        }
        return entries.compactMap { entry in
            guard entries.level == 3, let file = entry as? URL, file.lastPathComponent.hasPrefix("local_"),
                  file.pathExtension == "json", let props = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  props.isRegularFile == true, (props.fileSize ?? Int.max) < 1_000_000,
                  let data = try? Data(contentsOf: file),
                  let row = (try? JSONSerialization.jsonObject(with: data)) as? Usage.Object,
                  let identifier = row["sessionId"] as? String,
                  identifier.hasPrefix("local_"), uuid(String(identifier.dropFirst(6))) != nil else { return nil }
            let session = RecentSession(accountID: account.id, reference: "claude://claude.ai/epitaxy/\(identifier)",
                                 title: title(row["title"], nil, fallback: "Claude Code session"),
                                 directory: row["cwd"] as? String ?? "",
                                 updated: date(row["lastActivityAt"] ?? row["createdAt"]), desktop: true)
            return ClaudeDesktopSession(session: session, cliID: uuid(row["cliSessionId"])?.lowercased(),
                                        archived: row["isArchived"] as? Bool == true)
        }
    }

    static func antigravityRows(_ output: String, account: Account) -> [RecentSession] {
        let regex = #/^([a-fA-F0-9-]{36})\s+\S+\s+\S+\s+(\d{4}-\d{2}-\d{2} \d{2}:\d{2})\s+(active|idle)\s+(.*)$/#
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm"
        let rows = output.split(whereSeparator: \.isNewline).compactMap { line -> RecentSession? in
            guard let match = String(line).firstMatch(of: regex) else { return nil }
            return RecentSession(accountID: account.id, reference: String(match.1), title: String(match.4),
                                 directory: "", updated: date.date(from: String(match.2)), desktop: false)
        }
        return Array(sorted(rows).prefix(30))
    }

    public static func sorted(_ rows: [RecentSession]) -> [RecentSession] {
        rows.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    private static func uuid(_ value: Any?) -> String? {
        guard let id = value as? String, UUID(uuidString: id) != nil else { return nil }
        return id
    }

    private static func title(_ primary: Any?, _ alternate: Any?, fallback: String) -> String {
        for value in [primary, alternate] {
            if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
            }
        }
        return fallback
    }

    private static func date(_ value: Any?) -> Date? {
        guard let stamp = (value as? NSNumber)?.doubleValue, stamp.isFinite, stamp > 0 else { return nil }
        return Date(timeIntervalSince1970: stamp > 100_000_000_000 ? stamp / 1000 : stamp)
    }
}
