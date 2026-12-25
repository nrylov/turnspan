import ShiftCore
import SwiftUI

struct SessionBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("Back", systemImage: "chevron.left") }
            .keyboardShortcut("[", modifiers: .command)
            .help("Return to the previous view")
    }
}

struct SessionLinkBadge: View {
    let title: String
    let icon: String
    var tint = muted

    var body: some View {
        Label(title, systemImage: icon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
            .fixedSize()
    }
}

struct SessionInspector: View {
    @ObservedObject var controls: SessionControls
    let demo: Bool
    let back: () -> Void
    let handoff: () -> Void
    private var session: Handoff { controls.session }
    @State private var showActivity = false
    @State private var reader: ActivityReader?
    @State private var remoteCanReply = false
    @State private var remoteQueuesReply: Bool?
    @State private var activity = SessionActivity()
    @State private var connecting = true
    @State private var relaunch = 0
    @State private var sending = false
    @State private var followLatest = true
    @State private var message: String?
    @State private var problem: String?
    @State private var watchProblem: String?
    @State private var confirmResume = false
    @State private var confirmRetry = false
    @State private var deliveryUnconfirmed = false
    @State private var checkedAt: Date?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                transcript
                if showActivity {
                    Divider()
                    activityRail
                }
            }
            Divider()
            SessionProgressView(items: controls.checklist ?? activity.checklist ?? [],
                                note: controls.checklist == nil ? activity.planNote : controls.planNote,
                                work: mergedWork)
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rail)
        .confirmationDialog("Resume this saved session?", isPresented: $confirmResume, titleVisibility: .visible) {
            Button("Resume saved session") { connectControls(liveOnly: false) }
        } message: {
            Text("Resume only after the original session has stopped. To keep following a running session, close this dialog.")
        }
        .confirmationDialog("Send another follow-up?", isPresented: $confirmRetry, titleVisibility: .visible) {
            Button("Send again") { send(retrying: true) }
        } message: {
            Text("The previous delivery was unconfirmed. Check the native session before sending again.")
        }
        .task(id: relaunch) {
            if demo { connecting = false; return }
            await connect()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            SessionBackButton(action: back)
            ProviderGlyph(provider: session.account.provider, size: 31)
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(session.title)
                HStack(spacing: 6) {
                    if controls.connected {
                        SessionLinkBadge(title: controls.working ? "Running" : "Live", icon: "bolt.fill", tint: mint)
                    } else if watchProblem != nil {
                        SessionLinkBadge(title: "Reconnecting", icon: "arrow.clockwise", tint: .orange)
                    } else if !demo && !connecting {
                        SessionLinkBadge(title: "Following", icon: "eye")
                    }
                    Text([session.account.name, session.isConversation == true ? "Conversation" : session.directory].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(muted).font(.caption)
                }
            }
            Spacer()
            Button {
                Task {
                    do { try await controls.host.perform(.reopen(session)) }
                    catch { problem = error.localizedDescription }
                }
            } label: {
                Label(openLabel, systemImage: "arrow.up.right.square")
            }.disabled(demo)
            Button("Handoff…", action: handoff)
            Button {
                showActivity.toggle()
            } label: { Label("Activity", systemImage: "sidebar.right") }
            if controls.connected {
                Menu {
                    Button("Disconnect from session") { Task { await controls.release(); relaunch += 1 } }
                        .disabled(controls.working || !controls.permissions.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Session options")
            }
        }.padding(.horizontal, 16).padding(.vertical, 11)
    }

    private var openLabel: String {
        if controls.host.remote != nil { return "Open on host" }
        if session.claudeBackgroundJob != nil { return "Open in Terminal" }
        if session.account.provider == .codex && session.account.configDirectory.isEmpty { return "Open in Codex" }
        if session.account.provider == .claude && Launch.desktopApplication(for: session.account) != nil {
            return "Open profile"
        }
        if session.account.provider == .antigravity && session.desktop { return "Open Antigravity" }
        return session.desktop ? "Open in \(session.account.provider.name)" : "Open in Terminal"
    }

    private var transcript: some View {
        let history = controls.connected ? controls.history : activity.messages
        let work = controls.connected ? controls.historyWork : activity.work
        let liveIDs = Set(controls.tools.map(\.id))
        let historical = TimelineEvent.history(history, work.filter { !liveIDs.contains($0.id) })
        let live = controls.connected ? TimelineEvent.history(
            controls.messages.map { SessionMessage(id: $0.id, author: $0.author, text: $0.text, date: $0.date) },
            controls.tools
        ) : []
        let loading = connecting && !controls.connected
        return SessionTimeline(events: historical + live, tint: session.account.provider.tint,
            emptyLabel: loading ? "Reading session…" : demo ? "Use live data to open a session." : "No local messages available for this session.",
            loading: loading, follow: $followLatest)
    }

    private var mergedWork: [SessionWork] {
        let live = controls.connected ? controls.tools : []
        let ids = Set(live.map(\.id))
        return live + activity.work.filter { !ids.contains($0.id) }
    }

    private var activityRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Activity").font(.headline)
                    Spacer()
                    Button { relaunch += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(demo || connecting).help("Reconnect and refresh")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(controls.connected ? (controls.working ? "Running" : "Ready") : connecting ? "Connecting…" : activity.status).font(.subheadline.weight(.semibold))
                    if let updated = activity.updated {
                        Text(updated, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption).foregroundStyle(muted)
                    }
                    if !controls.connected, let checkedAt {
                        Text("Last checked " + checkedAt.formatted(date: .omitted, time: .standard))
                            .font(.caption2).foregroundStyle(muted)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 8))
                Toggle("Follow latest message", isOn: $followLatest).toggleStyle(.switch).controlSize(.small)
                let children = mergedWork.filter { $0.kind == "Subagent" }
                let tasks = mergedWork.filter { $0.kind != "Subagent" }
                if !children.isEmpty { workList("Subagents", children) }
                if !tasks.isEmpty { workList("Tasks and tools", tasks) }
                if !connecting && mergedWork.isEmpty {
                    Text("No task activity in the available records.").font(.caption).foregroundStyle(muted)
                }
            }.padding(15)
        }.frame(width: 248)
    }

    private func workList(_ title: String, _ items: [SessionWork]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(items.prefix(30)) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.caption.weight(.medium)).lineLimit(3).help(item.title)
                    Text(item.state).font(.caption2)
                        .foregroundStyle(item.isActive ? mint : muted)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = controls.error ?? problem { Text(issue).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            if !controls.connected, let watchProblem {
                HStack {
                    Text(watchProblem).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    Spacer()
                    Button("Retry now") { relaunch += 1 }
                }
            }
            if let message { Text(message).foregroundStyle(mint).font(.caption) }
            if controls.connected {
                if !controls.permissions.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(controls.permissions) { permission in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(permission.title).font(.subheadline.weight(.semibold))
                                    if !permission.details.isEmpty {
                                        Text(permission.details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                    }
                                    HStack {
                                        ForEach(permission.choices) { choice in
                                            Button(choice.title) { controls.decide(permission, choice: choice) }
                                        }
                                    }
                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(panel, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.frame(maxHeight: 175)
                }
                SessionComposer(session: session, draft: $controls.draft, images: $controls.images,
                    canAttachImages: controls.supportsImages, running: controls.working, submitting: false,
                    stop: controls.working && (session.account.provider != .codex || controls.turnID != nil)
                        ? { Task { await controls.stop() } } : nil,
                    steer: controls.turnID != nil ? { Task { await controls.send(steer: true) } } : nil,
                    compact: session.account.provider == .codex ? { Task { await controls.compact() } } : nil,
                    send: { Task { await controls.send() } })
            } else if !connecting || controls.available {
                if reader?.reply != nil || remoteCanReply || !draftEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .bottom, spacing: 10) {
                            draftEditor()
                            ComposerCommandPicker(provider: session.account.provider, conversation: session.isConversation == true,
                                                  draft: $controls.draft)
                            Button(sending ? "Sending…" : queuesFollowUps ? "Queue follow-up" : "Send follow-up") { send() }
                                .buttonStyle(DeckPrimaryButton())
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(sending || draftEmpty || watchProblem != nil || (reader?.reply == nil && !remoteCanReply))
                        }
                        Label("Sends to the existing session", systemImage: "arrow.turn.down.right")
                            .font(.caption2).foregroundStyle(muted)
                    }
                }
                if controls.available && !demo {
                    HStack {
                        Text(controls.canConnectLive
                             ? "Connect live to a thread loaded in the shared Codex daemon."
                             : "Follow updates here. Open the provider for controls on a running session.")
                            .font(.caption).foregroundStyle(muted)
                        Spacer()
                        Button("Resume saved…") { confirmResume = true }
                            .disabled(controls.connecting || sending)
                        if controls.canConnectLive {
                            Button(controls.connecting ? "Connecting…" : "Connect live") { connectControls(liveOnly: true) }
                                .disabled(controls.connecting || sending).buttonStyle(DeckPrimaryButton())
                        }
                    }
                } else if reader?.reply == nil && !remoteCanReply && watchProblem == nil {
                    Text(session.account.provider == .claude && session.desktop
                         ? "This session can receive follow-ups here when Claude Remote Control is available."
                         : "Use \(openLabel) to send messages and review approvals for this session.")
                        .font(.caption).foregroundStyle(muted)
                }
            }

        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var queuesFollowUps: Bool {
        reader?.reply?.queuesFollowUp ?? remoteQueuesReply
            ?? (session.account.provider == .codex || session.claudeBackgroundJob != nil)
    }

    private func connectControls(liveOnly: Bool) {
        controls.history = session.account.provider == .codex ? activity.messages : []
        controls.historyWork = session.account.provider == .codex ? activity.work : []
        Task {
            do { try await controls.connect(liveOnly: liveOnly) }
            catch { controls.error = error.localizedDescription }
        }
    }

    private var draftEmpty: Bool { controls.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func draftEditor() -> some View {
        TextEditor(text: $controls.draft).font(.body).frame(height: 58)
            .padding(4).background(ink, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("Message \(session.account.provider.name)")
    }

    private func applySnapshot(_ incoming: SessionActivity) {
        var updated = incoming
        if incoming.checklist == nil {
            updated.checklist = activity.checklist
            updated.planNote = activity.planNote
        }
        activity = updated
    }

    private func connect() async {
        connecting = checkedAt == nil
        let session = self.session
        var source: ActivityReader?
        var resolvedAt = Date.distantPast
        var failures = 0
        while !Task.isCancelled {
            do {
                if controls.host.remote != nil {
                    let remote: HostActivity = try await controls.host.call(.activity(session))
                    guard !Task.isCancelled else { return }
                    applySnapshot(remote.activity)
                    remoteCanReply = remote.canReply
                    remoteQueuesReply = remote.queuesReply
                } else {
                    if source == nil || (session.account.provider == .claude && Date.now.timeIntervalSince(resolvedAt) >= 6) {
                        source = try await Task.detached { try ActivityReader.connect(session) }.value
                        resolvedAt = .now
                    }
                    guard let source else { return }
                    let snapshot = try await Task.detached { try source.read() }.value
                    guard !Task.isCancelled else { return }
                    reader = source
                    remoteCanReply = Conversation.usesACP(session)
                    applySnapshot(snapshot)
                }
                checkedAt = .now
                watchProblem = nil
                failures = 0
            } catch {
                guard !Task.isCancelled else { return }
                watchProblem = error.localizedDescription
                source = nil
                failures = min(failures + 1, 4)
            }
            connecting = false
            let interval = failures == 0 ? (controls.host.remote == nil ? 2 : 5) : (2 << failures)
            do { try await Task.sleep(for: .seconds(interval)) }
            catch { return }
        }
    }

    private func send(retrying: Bool = false) {
        guard !sending, !draftEmpty, watchProblem == nil, reader?.reply != nil || remoteCanReply else { return }
        if deliveryUnconfirmed && !retrying {
            confirmRetry = true
            return
        }
        let command = SessionCommand.resolve(controls.draft, session: session)
        if let command, command.kind != .prompt {
            problem = "Use \(command.name) in the provider app or CLI."
            return
        }
        let outgoing = command?.prompt ?? controls.draft
        let text = controls.draft
        sending = true
        problem = nil
        message = nil
        Task {
            defer { sending = false }
            do {
                try await controls.host.perform(.reply(session, text: outgoing))
                if controls.draft == text { controls.draft = "" }
                deliveryUnconfirmed = false
                message = queuesFollowUps ? "Follow-up queued." : "Follow-up sent."
            } catch {
                problem = error.localizedDescription
                deliveryUnconfirmed = true
            }
        }
    }
}
