import AppKit
import ShiftCore
import SwiftUI

struct MuseSessionView: View {
    @ObservedObject var conversation: MuseConversation
    let demo: Bool
    let back: () -> Void
    let renamed: (String) -> Void
    let handoff: () -> Void
    @State private var showActivity = false
    @State private var follow = true
    @State private var providerModels: [AgentModel] = []
    @State private var editingName = false
    @State private var editingGoal = false
    @State private var clearingGoal = false
    @State private var showQueue = false
    @State private var name = ""
    @State private var objective = ""
    @State private var confirmResume = false
    @State private var confirmTerminalRetry = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                transcript
                if showActivity {
                    Divider()
                    sidebar
                }
            }
            Divider()
            if conversation.connected, let goal = conversation.goal { goalBar(goal) }
            if conversation.connected && !conversation.queued.isEmpty { queue }
            SessionProgressView(items: conversation.checklist, work: conversation.progressWork)
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rail)
        .alert("Rename session", isPresented: $editingName) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { if let saved = await conversation.rename(name) { renamed(saved) } } }
        }
        .confirmationDialog("Clear the current goal?", isPresented: $clearingGoal, titleVisibility: .visible) {
            Button("Clear goal", role: .destructive) { Task { await conversation.changeGoal("clear") } }
        }
        .confirmationDialog("Resume this saved Muse session?", isPresented: $confirmResume, titleVisibility: .visible) {
            Button("Resume saved session") { connect(liveOnly: false) }
        } message: {
            Text("Resume only after the original session has stopped.")
        }
        .confirmationDialog("Send another session message?", isPresented: $confirmTerminalRetry, titleVisibility: .visible) {
            Button("Send again") { Task { await conversation.sendTerminalMessage() } }
        } message: {
            Text("Check the original terminal for the previous message or a pending approval before retrying.")
        }
        .sheet(isPresented: $editingGoal) {
            SheetFrame(title: "Muse goal", subtitle: "Muse will work toward this objective in the current project.") {
                TextEditor(text: $objective).frame(height: 120).accessibilityLabel("Goal objective")
                HStack {
                    Button("Cancel", role: .cancel) { editingGoal = false }
                    Spacer()
                    Button(conversation.goal == nil ? "Start goal" : "Update goal") {
                        editingGoal = false
                        Task { await conversation.changeGoal(conversation.goal == nil ? "set" : "edit", objective: objective) }
                    }.buttonStyle(DeckPrimaryButton())
                        .disabled(objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task {
            guard !demo else { return }
            while !Task.isCancelled {
                if !conversation.connected { await conversation.inspectSaved() }
                try? await Task.sleep(for: .seconds(conversation.host.remote == nil ? 3 : 6))
            }
        }
    }

    private var subtitle: String {
        let metadata = [conversation.currentModel, conversation.session.directory]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return metadata.isEmpty ? "Muse Code" : metadata.joined(separator: " · ")
    }

    private var header: some View {
        HStack(spacing: 10) {
            SessionBackButton(action: back)
            ProviderGlyph(provider: .muse, size: 31)
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.session.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    if conversation.connected {
                        SessionLinkBadge(title: conversation.canDrive ? "Live controls" : "Live view",
                                         icon: conversation.canDrive ? "bolt.fill" : "eye", tint: mint)
                    } else if conversation.watchProblem != nil {
                        SessionLinkBadge(title: "Reconnecting", icon: "arrow.clockwise", tint: .orange)
                    } else if !demo && !conversation.connecting {
                        SessionLinkBadge(title: "Following", icon: "eye")
                    }
                    Text(subtitle).font(.caption).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if !conversation.terminalOnly {
                Button {
                    Task {
                        do {
                            var session = conversation.session
                            session.attachInTerminal = conversation.connected || session.attachInTerminal == true
                            try await conversation.host.perform(.reopen(session))
                        } catch { conversation.error = error.localizedDescription }
                    }
                } label: { Label(conversation.host.remote == nil ? "Open in Terminal" : "Open on host", systemImage: "terminal") }.disabled(demo)
            }
            Button("Handoff…", action: handoff)
            Button { showActivity.toggle() } label: { Label("Activity", systemImage: "sidebar.right") }
            if conversation.connected && conversation.canDrive {
                Menu {
                    Button("Rename…") { name = conversation.session.title; editingName = true }
                    Button(conversation.goal == nil ? "Set goal…" : "Edit goal…") {
                        objective = conversation.goal?.objective ?? ""
                        editingGoal = true
                    }
                    if conversation.goal != nil { Button("Clear goal…") { clearingGoal = true } }
                    Button("Compact context") { Task { await conversation.compact() } }
                        .disabled(conversation.turnID != nil || !conversation.queued.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Muse session actions")
                    .disabled(conversation.updatingSession)
            }
        }.padding(.horizontal, 16).padding(.vertical, 11)
    }

    private var transcript: some View {
        let useSavedHistory = conversation.items.isEmpty || (!conversation.connected && !conversation.history.isEmpty)
        let events = useSavedHistory
            ? TimelineEvent.history(conversation.history, conversation.historyWork)
            : conversation.items.compactMap { item -> TimelineEvent? in
                if let activity = item.activity { return TimelineEvent(activity) }
                guard item.isMessage else { return nil }
                return TimelineEvent(SessionMessage(id: item.id, author: item.kind == "userMessage" ? "You" : "Muse",
                                                    text: item.text, date: item.date))
            }
        return SessionTimeline(events: events, tint: Provider.muse.tint,
            emptyLabel: conversation.connecting ? "Connecting to Muse…" : "No messages yet.",
            loading: conversation.connecting, follow: $follow, outputLoader: { id in
                guard let item = conversation.items.first(where: { $0.id == id }) else { return "" }
                return try await conversation.output(for: item)
            }, hasOutput: { id in
                conversation.connected && conversation.items.contains { $0.id == id && $0.outputReference != nil }
            })
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text("Session").font(.headline)
                Text(conversation.connecting ? "Connecting…" : conversation.status)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(mint)
                if conversation.connected && conversation.canDrive {
                    Menu(conversation.currentModel ?? "Change model") {
                        ForEach(providerModels.isEmpty ? AgentModel.presets(for: .muse) : providerModels) { model in
                            Button(model.name) { Task { await conversation.changeModel(model.id) } }
                        }
                    }.disabled(conversation.turnID != nil).task {
                        let account = conversation.session.account
                        if let models = try? await conversation.host.call(.models(account), as: [AgentModel].self) {
                            providerModels = models
                        }
                    }
                    Picker("Effort", selection: $conversation.effort) {
                        Text("Provider default").tag(nil as Effort?)
                        ForEach(Effort.supported(by: .muse), id: \.self) { effort in
                            Text(effort.label).tag(Optional(effort))
                        }
                    }
                }
                Toggle("Follow replies", isOn: $follow).toggleStyle(.switch).controlSize(.small)
                if let context = conversation.context {
                    Label(context, systemImage: "gauge.with.dots.needle.50percent").font(.caption).foregroundStyle(muted)
                }
                if !conversation.workers.isEmpty {
                    Text("Subagents").font(.subheadline.weight(.semibold))
                    ForEach(conversation.workers.prefix(24)) { worker in
                        DisclosureGroup {
                            if let objective = worker.objective {
                                Text(objective).font(.caption).textSelection(.enabled)
                            }
                            if worker.active && conversation.canDrive {
                                Button("Interrupt subagent") { Task { await conversation.interruptWorker(worker.id) } }
                                    .disabled(conversation.updatingSession)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(worker.name).font(.caption.weight(.semibold)).lineLimit(2)
                                Text(worker.status == "resultReady" ? "Result ready" : worker.status.capitalized)
                                    .font(.caption2).foregroundStyle(worker.active ? mint : muted)
                            }
                        }
                    }
                }
                if !conversation.liveTasks.isEmpty {
                    Text("Tasks").font(.subheadline.weight(.semibold))
                    ForEach(conversation.liveTasks.prefix(24)) { task in
                        HStack {
                            Text(task.title).font(.caption).lineLimit(2).help(task.title)
                            Spacer()
                            if task.kind == "Task" && conversation.canDrive {
                                Button { Task { await conversation.stopTask(task.id) } } label: { Image(systemName: "stop.circle") }
                                    .buttonStyle(.borderless).help("Stop background task")
                                    .accessibilityLabel("Stop \(task.title)").disabled(conversation.updatingSession)
                            }
                        }
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(width: 218)
    }

    private func goalBar(_ goal: MuseGoal) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "target").foregroundStyle(mint)
            VStack(alignment: .leading, spacing: 3) {
                Text(goal.objective).font(.caption.weight(.semibold)).lineLimit(1).help(goal.objective)
                Text([goal.status.capitalized, goal.currentWork].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(muted).lineLimit(1)
            }
            Spacer()
            ProgressView(value: Double(goal.percent), total: 100).frame(width: 62)
                .accessibilityLabel("Goal progress").accessibilityValue("\(goal.percent)%")
            if goal.status.lowercased() == "paused" {
                Button("Resume") { Task { await conversation.changeGoal("resume") } }
                    .disabled(conversation.updatingSession || !conversation.canDrive)
            } else if ["active", "running", "in_progress", "inprogress"].contains(goal.status.lowercased()) {
                Button("Pause") { Task { await conversation.changeGoal("pause") } }
                    .disabled(conversation.updatingSession || !conversation.canDrive)
            }
        }.padding(.horizontal, 15).padding(.top, 10)
    }

    private var queue: some View {
        DisclosureGroup("\(conversation.queued.count) queued", isExpanded: $showQueue) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(conversation.queued) { item in
                        HStack {
                            Text(item.preview).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            if item.draft != nil {
                                Button("Edit") { Task { await conversation.reclaim(item, restoreDraft: true) } }
                                    .disabled(!conversation.canDrive || conversation.updatingSession || !conversation.draft.isEmpty || !conversation.images.isEmpty)
                            }
                            Button("Remove") { Task { await conversation.reclaim(item, restoreDraft: false) } }
                                .disabled(!conversation.canDrive || conversation.updatingSession)
                        }
                    }
                }
            }.frame(maxHeight: 125).padding(.top, 6)
        }.font(.caption).padding(.horizontal, 15).padding(.top, 8)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let problem = conversation.error { Text(problem).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if conversation.connected {
                if conversation.canDrive && (!conversation.approvals.isEmpty || !conversation.questions.isEmpty) {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(conversation.approvals) { approval in
                                MuseApprovalCard(approval: approval) { choice in
                                    await conversation.decide(approval, choice: choice)
                                }
                            }
                            ForEach(conversation.questions) { question in
                                MuseQuestionCard(request: question) { answers in
                                    await conversation.answer(question, values: answers)
                                }
                            }
                        }
                    }.frame(maxHeight: 240)
                }
                if conversation.canDrive || !conversation.draft.isEmpty || !conversation.images.isEmpty {
                    SessionComposer(session: conversation.session, draft: $conversation.draft, images: $conversation.images,
                        canAttachImages: true, running: conversation.turnID != nil, submitting: conversation.working,
                        queueLabel: "Queue", stop: { Task { await conversation.interrupt() } },
                        steer: { Task { await conversation.send(steer: true) } },
                        compact: { Task { await conversation.compact() } },
                        send: { Task { await conversation.send() } })
                        .disabled(conversation.updatingSession || !conversation.canDrive)
                }
                if !conversation.canDrive {
                    HStack {
                        Text(conversation.supportsDriveRequest
                            ? "Watching live. Request controls to send messages from Turnspan."
                            : "Watching live. Send messages in the original Muse client.")
                            .font(.caption).foregroundStyle(muted)
                        Spacer()
                        if conversation.supportsDriveRequest {
                            Button(conversation.updatingSession ? "Requesting…" : "Request controls") {
                                Task { await conversation.requestControls() }
                            }.buttonStyle(DeckPrimaryButton()).disabled(conversation.updatingSession)
                        }
                    }
                }
            } else {
                if conversation.terminalOnly {
                    HStack(alignment: .bottom, spacing: 10) {
                        TextEditor(text: $conversation.draft)
                            .font(.body).frame(height: 55).padding(4)
                            .background(ink, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("Message the running Muse terminal")
                        Button("Copy for terminal") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(conversation.draft, forType: .string)
                        }
                        .disabled(conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if conversation.canMessageTerminal {
                            Button(conversation.working ? "Sending…" : "Send message") {
                                if conversation.terminalMessageUnconfirmed { confirmTerminalRetry = true }
                                else { Task { await conversation.sendTerminalMessage() } }
                            }
                            .buttonStyle(DeckPrimaryButton())
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(conversation.working || conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                      || conversation.draft.utf8.count > 8_192 || conversation.draft.contains("\0"))
                        }
                    }
                    if let status = conversation.terminalMessageStatus {
                        Text(status).font(.caption).foregroundStyle(mint)
                    }
                }
                HStack {
                    Text(conversation.terminalOnly
                        ? conversation.canMessageTerminal
                            ? "Full controls stay in the original terminal. Muse may ask for approval before delivering a message."
                            : "Following the running transcript. Paste drafts into the original terminal to send them."
                        : conversation.attachability == true
                            ? "Join the running Muse session from Turnspan."
                            : "Resume a saved conversation to send messages.")
                        .font(.caption).foregroundStyle(muted)
                    Spacer()
                    if !conversation.terminalOnly {
                        if conversation.attachability == true {
                            Button(conversation.connecting ? "Connecting…" : "Connect live") { connect(liveOnly: true) }
                                .buttonStyle(DeckPrimaryButton()).disabled(demo || conversation.connecting)
                        } else {
                            Button(conversation.connecting ? "Connecting…" : "Resume saved…") { confirmResume = true }
                                .disabled(demo || conversation.connecting || conversation.watchProblem != nil)
                        }
                    }
                }
                if let problem = conversation.watchProblem {
                    Text(problem).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
            }
        }.padding(14)
    }

    private func connect(liveOnly: Bool) {
        Task {
            do { try await conversation.connect(liveOnly: liveOnly) }
            catch { conversation.error = error.localizedDescription }
        }
    }
}

private struct MuseApprovalCard: View {
    let approval: MuseApproval
    let choose: (MuseApproval.Choice) async -> Void
    @State private var waiting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Muse requests approval", systemImage: "hand.raised").font(.headline).foregroundStyle(.orange)
            Text(approval.label).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            if !approval.details.isEmpty {
                DisclosureGroup("Request details") {
                    Text(approval.details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.font(.caption)
            }
            HStack {
                ForEach(approval.choices) { choice in
                    Button(choice.label) {
                        waiting = true
                        Task { await choose(choice); waiting = false }
                    }.disabled(waiting)
                }
            }
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MuseQuestionCard: View {
    let request: MuseQuestionRequest
    let submit: ([MuseClient.Object]) async -> Void
    @State private var selections: [String: Set<String>] = [:]
    @State private var replies: [String: String] = [:]
    @State private var waiting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Muse requests input", systemImage: "questionmark.bubble").font(.headline)
            ForEach(request.questions) { question in
                Text(question.title).font(.subheadline)
                if question.options.isEmpty {
                    TextField("Answer", text: Binding(get: { replies[question.id, default: ""] },
                                                       set: { replies[question.id] = $0 })).textFieldStyle(.roundedBorder)
                } else {
                    ForEach(question.options, id: \.self) { label in
                        Toggle(label, isOn: Binding(get: { selections[question.id, default: []].contains(label) },
                                                     set: { selected in change(question, label, selected: selected) }))
                    }
                }
            }
            Button("Answer") {
                waiting = true
                Task { await submit(answers); waiting = false }
            }.disabled(waiting || !complete)
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private var complete: Bool {
        request.questions.allSatisfy { question in
            if question.options.isEmpty { return !replies[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let count = selections[question.id, default: []].count
            return count >= question.minSelections && count <= question.maxSelections
        }
    }

    private var answers: [MuseClient.Object] {
        request.questions.map { question in
            var value: MuseClient.Object = ["questionId": question.id]
            let selected = question.options.filter { selections[question.id, default: []].contains($0) }
            if question.options.isEmpty { value["freeText"] = replies[question.id] }
            else if question.multiple { value["selectedLabels"] = selected }
            else { value["selectedLabel"] = selected.first }
            return value
        }
    }

    private func change(_ question: MuseQuestionRequest.Question, _ label: String, selected: Bool) {
        if !selected { selections[question.id, default: []].remove(label) }
        else if !question.multiple { selections[question.id] = [label] }
        else if selections[question.id, default: []].count < question.maxSelections { selections[question.id, default: []].insert(label) }
    }
}
