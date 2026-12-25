import Foundation

/// A provider-owned Claude Code job. It continues when Turnspan or its SSH client closes.
enum ClaudeBackground {
    struct Job: Decodable, Sendable {
        let id: String?
        let sessionId: String?
        let cwd: String
        let kind: String
        let state: String?
        let status: String?
        let pid: Int?
        let waitingFor: String?

        var conversationID: String? {
            sessionId.flatMap { UUID(uuidString: $0)?.uuidString.lowercased() }
        }

        var canQueue: Bool {
            pid != nil && waitingFor == nil && state != "failed" && state != "stopped" && conversationID != nil
        }

        var summary: String {
            if let waitingFor { return "Awaiting input · " + waitingFor }
            switch (status, state) {
            case ("busy", _), (_, "working"): return "Working in Claude Code"
            case (_, "failed"): return "Claude Code reported a background error"
            case (_, "stopped"): return "Claude Code session stopped"
            case (_, "blocked"): return "Awaiting input in Claude Code"
            case ("idle", _), (_, "done"): return "Ready"
            default: return "Claude Code background session"
            }
        }
    }

    static func start(_ record: Handoff, prompt: String) throws -> Handoff {
        guard record.account.provider == .claude,
              let project = WorkspaceProject(path: record.directory),
              (try? URL(fileURLWithPath: project.path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !prompt.contains("\u{0}"), prompt.utf8.count < 80_000 else {
            throw DeckError("Choose a project and enter a Claude prompt under 80 KB.")
        }
        let account = record.account
        let binary = try Commands.binary(account)
        let options = try (record.options ?? .init()).arguments(for: .claude, prompt: prompt)
        let arguments = ["--bg", "--name", record.title] + (record.isConversation == true ? ["--tools", ""] : []) + options
        let directory = URL(fileURLWithPath: project.path, isDirectory: true)
        let output = try Commands.run(binary, arguments, account: account, directory: directory,
                                      timeout: 35, acceptOutputOnError: true, includeStderr: true)
        let acknowledgement = output.split(whereSeparator: \.isNewline).first {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("backgrounded · ")
        }
        guard let shortID = acknowledgement?.split(separator: "·").dropFirst().first?
            .trimmingCharacters(in: .whitespaces), validJobID(shortID) else {
            if output.localizedCaseInsensitiveContains("not trusted") {
                throw DeckError("Claude Code requires you to trust this workspace in the selected profile before starting a background session.")
            }
            throw DeckError("Claude Code didn’t confirm the background launch. Check the selected profile and update its CLI if needed. Scan sessions before retrying.")
        }
        // The provider can assign a conversation UUID after acknowledging the background job.
        var session = record
        session.claudeBackgroundJob = shortID
        session.sessionID = pendingReference(shortID)
        if let id = job(for: session)?.conversationID { session.sessionID = id }
        return session
    }

    static func queue(_ text: String, in session: Handoff) throws {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.hasPrefix("/"), !prompt.hasPrefix("!"),
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else {
            throw DeckError("Enter a plain-text follow-up. Open Claude Code for slash commands or shell input.")
        }
        guard let active = job(for: session), active.canQueue,
              let ref = active.conversationID, let shortID = active.id,
              let directory = WorkspaceProject(path: active.cwd) else {
            throw DeckError("The Claude background session isn’t ready to receive a follow-up. Check its status first.")
        }
        let binary = try Commands.binary(session.account)
        let acknowledgement = "Sent your prompt to the background session (\(shortID))"
        // Claude documents this command as queuing the prompt before attaching. It requires
        // a terminal. Closing the temporary client after the acknowledgement leaves the job running.
        let output = try Commands.run("/usr/bin/script",
            ["-q", "/dev/null", binary, "--resume", ref, "--", text],
            account: session.account, directory: URL(fileURLWithPath: directory.path, isDirectory: true),
            timeout: 10, finished: { $0.contains(acknowledgement) })
        guard output.contains(acknowledgement) else {
            throw DeckError("Claude Code didn’t confirm the follow-up. Check the conversation before retrying.")
        }
    }

    static func jobs(for account: Account) -> [Job] {
        guard let binary = try? Commands.binary(account),
              let output = try? Commands.run(binary, ["agents", "--json", "--all"], account: account, timeout: 4),
              let jobs = try? JSONDecoder().decode([Job].self, from: Data(output.utf8)) else { return [] }
        return jobs
    }

    static func job(for session: Handoff, in jobs: [Job]? = nil) -> Job? {
        guard session.account.provider == .claude else { return nil }
        let jobID = session.claudeBackgroundJob
        let conversation = UUID(uuidString: session.sessionID)?.uuidString.lowercased()
        let pending = jobID.map { session.sessionID == pendingReference($0) } == true
        guard conversation != nil || pending else { return nil }
        let candidates = (jobs ?? self.jobs(for: session.account)).filter { job in
            guard job.kind == "background", let id = job.id, validJobID(id),
                  jobID == nil || jobID == id else { return false }
            return pending || job.conversationID == conversation
        }
        if candidates.count == 1 { return candidates.first }
        let running = candidates.filter(\.canQueue)
        return running.count == 1 ? running.first : nil
    }

    static func awaitingConversationID(_ session: Handoff) -> Bool {
        guard let id = session.claudeBackgroundJob else { return false }
        return session.sessionID == pendingReference(id)
    }

    private static func pendingReference(_ id: String) -> String { "claude-job:" + id }

    static func validJobID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-fA-F0-9]{8,36}/#) != nil
    }

}
