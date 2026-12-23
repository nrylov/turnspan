import Foundation

public struct ProjectSessionSearch: Codable, Sendable {
    public let folders: [String]
    public let sessions: [RecentSession]
    public let issues: [String: String]
    public let limitedAccounts: Set<String>

    public static func includes(_ directory: String, in folders: [String]) -> Bool {
        guard directory.hasPrefix("/") else { return false }
        return ProjectSessionScope.includes(URL(fileURLWithPath: directory).standardizedFileURL.path, in: folders)
    }
}

struct ProjectSessionScope: Sendable {
    let folders: [String]

    init(project: WorkspaceProject) {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        var folders = [project.path]
        // Only a selected checkout root expands to its other worktrees.
        if FileManager.default.fileExists(atPath: root.appending(path: ".git").path),
           let list = try? Commands.run("/usr/bin/git", ["worktree", "list", "--porcelain", "-z"],
                                       account: .standard(.codex), directory: root, timeout: 4) {
            for field in list.split(separator: "\0") where field.hasPrefix("worktree ") {
                if let path = WorkspaceProject(path: String(field.dropFirst("worktree ".count)))?.path,
                   !folders.contains(path) {
                    folders.append(path)
                }
            }
        }
        self.folders = folders
    }

    func includes(_ directory: String) -> Bool {
        guard let path = WorkspaceProject(path: directory)?.path else { return false }
        return Self.includes(path, in: folders)
    }

    static func includes(_ path: String, in folders: [String]) -> Bool {
        folders.contains { root in path == root || path.hasPrefix(root == "/" ? "/" : root + "/") }
    }
}

extension Sessions {
    static func projectSearch(_ project: WorkspaceProject, accounts: [Account]) async -> ProjectSessionSearch {
        let scope = ProjectSessionScope(project: project)
        let inventory = ClaudeDesktopInventory(accounts: accounts)
        return await withTaskGroup(of: (String, [RecentSession], Bool, String?).self) { group in
            for account in accounts where account.enabled {
                group.addTask {
                    do {
                        let rows: [RecentSession]
                        var limited = false
                        switch account.provider {
                        case .codex, .muse: (rows, limited) = try await projectProviderSessions(account, scope: scope)
                        case .claude: rows = try claude(account, inventory: inventory, scope: scope)
                        case .antigravity: rows = try antigravity(account, scope: scope)
                        case .grok: rows = grok(account, scope: scope)
                        }
                        return (account.id, rows, limited, nil)
                    } catch {
                        return (account.id, [], false, error.localizedDescription)
                    }
                }
            }
            var sessions: [RecentSession] = []
            var issues: [String: String] = [:]
            var limitedAccounts: Set<String> = []
            for await (id, rows, limited, issue) in group {
                sessions += rows
                issues[id] = issue
                if limited { limitedAccounts.insert(id) }
            }
            return ProjectSessionSearch(folders: scope.folders, sessions: distinct(sessions),
                                        issues: issues, limitedAccounts: limitedAccounts)
        }
    }

    @MainActor
    private static func projectProviderSessions(_ account: Account, scope: ProjectSessionScope) async throws -> ([RecentSession], Bool) {
        let codex = account.provider == .codex
        let client = try ProviderRPC(account: account, arguments: codex ? ["app-server", "--listen", "stdio://"] : ["serve"],
                                     directory: FileManager.default.temporaryDirectory.path)
        defer { client.close() }
        _ = try await client.request("initialize", ["clientInfo": ["name": "turnspan", "version": "0.18.0"]], timeout: 8)
        try client.notify("initialized")
        var base: Usage.Object = ["limit": 150]
        if codex {
            base["sortKey"] = "updated_at"
            base["useStateDbOnly"] = true
        }
        let method = codex ? "thread/list" : "session/list"
        func read(_ parameters: Usage.Object) async throws -> Usage.Object {
            try await client.request(method, base.merging(parameters) { _, value in value }, timeout: 6)
        }
        func matches(_ result: Usage.Object) -> [RecentSession] {
            let rows = result[codex ? "data" : "sessions"] as? [Usage.Object] ?? []
            return rows.compactMap { row in
                let parsed = codex ? codexSession(row, account: account) : museSession(row, account: account)
                guard let session = parsed, ([session.directory] + (session.workspaceDirectories ?? [])).contains(where: scope.includes)
                else { return nil }
                return session
            }
        }

        var rows: [RecentSession] = []
        // Exact-folder queries let long-running projects surface older sessions past the recent pages.
        if codex {
            rows += matches(try await read(["cwd": scope.folders]))
        } else {
            for folder in scope.folders.prefix(8) {
                try Task.checkCancellation()
                rows += matches(try await read(["workspaceRoot": folder]))
            }
        }
        // Neither API accepts a recursive directory filter. Page across the catalog for nested folders.
        var cursor: String?
        var seen = Set<String>()
        for _ in 0..<8 {
            try Task.checkCancellation()
            let result = try await read(cursor.map { ["cursor": $0] } ?? [:])
            rows += matches(result)
            guard let next = result["nextCursor"] as? String, !next.isEmpty else { return (distinct(rows), false) }
            guard seen.insert(next).inserted else { break }
            cursor = next
        }
        return (distinct(rows), true)
    }
}
