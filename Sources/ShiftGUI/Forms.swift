import AppKit
import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

struct SheetFrame<Content: View>: View {
    let title: String
    let subtitle: String
    var width: CGFloat = 550
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heading(title, subtitle)
                content
            }.padding(24)
        }.frame(width: width)
            .frame(minHeight: 300, idealHeight: width > 600 ? 640 : 420, maxHeight: 730)
            .background(rail)
    }
}

@MainActor
final class ComposeDraft: ObservableObject {
    struct Key: Hashable {
        let prior: UUID?
        let task: UUID?
        let rotating: Bool
        let leadGoal: String?
    }

    let prior: Handoff?
    let queuedTask: DevelopmentTask?
    let initialProject: String
    let rotating: Bool
    let leadGoal: String?
    let key: Key
    var initialized = false

    @Published var showOptions = false
    @Published var conversation = false
    @Published var role: Role = .implementer
    @Published var author: Provider?
    @Published var title = ""
    @Published var folder = ""
    @Published var task = ""
    @Published var notes = ""
    @Published var notesFile: URL?
    @Published var showHandoff = false
    @Published var choice = ""
    @Published var forceSwitch = false
    @Published var surface = "preferred"
    @Published var modelID = ""
    @Published var effort: Effort?
    @Published var working = false
    @Published var error: String?

    init(prior: Handoff?, queuedTask: DevelopmentTask?, initialProject: String, key: Key) {
        self.prior = prior
        self.queuedTask = queuedTask
        self.initialProject = initialProject
        self.rotating = key.rotating
        self.leadGoal = key.leadGoal
        self.key = key
    }

    var direct: Bool { prior == nil && queuedTask == nil && leadGoal == nil && !rotating }
}

struct Compose: View {
    @ObservedObject var model: Dashboard
    @ObservedObject var draft: ComposeDraft
    let coordinate: (String, String) -> Void
    let back: () -> Void
    let finish: (Handoff?) -> Void
    @FocusState private var promptFocused: Bool
    @State private var browsingNotes = false
    @State private var desktopApp: String?
    @State private var copied = false
    @State private var confirmDiscard = false

    private var prior: Handoff? { draft.prior }
    private var queuedTask: DevelopmentTask? { draft.queuedTask }
    private var rotating: Bool { draft.rotating }
    private var leadGoal: String? { draft.leadGoal }
    private var direct: Bool { draft.direct }

    private var accountPreferenceKey: String {
        "newSessionAccount." + (model.remote?.destination ?? "local")
    }

    private var eligibleAccounts: [Account] {
        model.deck.accounts.filter {
            $0.enabled && $0.provider != excludedAuthor && (!rotating || $0.id != prior?.account.id)
        }
    }

    private var recommendation: Route? {
        if !rotating, let queuedTask, draft.role == queuedTask.role, draft.author == nil {
            return model.deck.taskAssignments()[queuedTask.id]
        }
        return model.deck.route(draft.role, avoiding: excludedAuthor, keeping: prior?.account.id, forceSwitch: rotating || draft.forceSwitch)
    }

    private var excludedAuthor: Provider? {
        if draft.role != .reviewer { return nil }
        return draft.author ?? queuedTask.flatMap { model.deck.authorProvider(for: $0) }
    }

    private var account: Account? {
        if direct || !draft.choice.isEmpty { return eligibleAccounts.first { $0.id == draft.choice } }
        return recommendation?.account
    }

    private var prompt: String {
        if prior != nil || !draft.notes.isEmpty {
            return Continuation.prompt(task: draft.task, handoff: draft.notes, previousSession: prior?.sessionID ?? "")
        }
        return draft.task
    }

    private var options: SessionOptions { SessionOptions(model: draft.modelID, effort: draft.effort) }

    private var supportsTurnspan: Bool {
        account.map { [.claude, .muse, .codex, .antigravity, .grok].contains($0.provider) } ?? false
    }

    private var inTurnspan: Bool { supportsTurnspan && (draft.conversation || draft.surface == "in-app" || draft.surface == "preferred") }

    private var usesProfileLauncher: Bool { account?.desktopAppPath?.isEmpty == false }

    private var desktop: Bool {
        guard let account else { return false }
        return !inTurnspan && account.supportsDesktop && draft.surface != "terminal"
            && (draft.surface == "desktop" || (!options.isConfigured
                && (account.configDirectory.isEmpty || usesProfileLauncher)))
    }

    private var screenTitle: String {
        if rotating { return "Rotate task" }
        if prior != nil { return "Hand off work" }
        if draft.conversation { return "New conversation" }
        return leadGoal == nil ? "New session" : "Start a lead session"
    }

    private var actionTitle: String {
        if draft.working { return "Opening…" }
        if draft.conversation { return "Start conversation" }
        if account == nil { return "Start session" }
        if desktop { return account?.provider == .claude ? "Open in Claude Desktop" : "Open in \(account?.provider.name ?? "Desktop")" }
        if !inTurnspan { return "Start in Terminal" }
        if leadGoal != nil { return "Start lead session" }
        if account?.provider == .claude { return "Start Claude session" }
        return direct ? "Start session" : "Open session draft"
    }

    private var hasPrompt: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Button(action: back) { Label("Back", systemImage: "chevron.left") }
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        if direct {
                            Button { coordinate(draft.task, draft.folder) } label: {
                                Label("Coordinator", systemImage: "point.3.connected.trianglepath.dotted")
                            }
                            .help("Run a long goal with a lead agent or delegate across accounts")
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(muted)
                    .padding(.bottom, 12)

                    Text(screenTitle).font(.system(size: 30, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let prior {
                        Text("From \(prior.title) · \(prior.account.name)").foregroundStyle(muted)
                    }
                    if direct {
                        Picker("Session mode", selection: $draft.conversation) {
                            Text("Coding").tag(false)
                            Text("Conversation").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 250)
                    }
                    if !draft.conversation {
                        ProjectInput(model: model, path: $draft.folder, compact: true).disabled(rotating)
                    }
                    composer
                    if desktop, let account {
                        Text(detail(account)).font(.caption).foregroundStyle(muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let error = draft.error { Text(error).foregroundStyle(.orange).font(.callout) }
                    if draft.showOptions {
                        if draft.conversation, let account {
                            AgentModelPicker(account: account, demo: model.demo, host: model.host, modelID: $draft.modelID, effort: $draft.effort)
                                .id(account.id)
                        } else { advancedOptions }
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 28)
                .safeAreaPadding(.top, direct ? min(max((geometry.size.height - 530) * 0.35, 0), 72) : 0)
                .frame(maxWidth: .infinity)
                .disabled(draft.working)
            }
        }
        .background(ink)
        .confirmationDialog("Discard this draft?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard draft", role: .destructive) { finish(nil) }
        }
        .onAppear {
            if direct { promptFocused = true }
            guard !draft.initialized else { return }
            draft.initialized = true
            draft.showOptions = !direct
            if let prior {
                draft.role = prior.role
                draft.title = prior.title
                draft.folder = prior.directory
                if rotating, let queuedTask { draft.task = queuedTask.prompt }
                if account?.provider == prior.account.provider {
                    draft.modelID = prior.options?.model ?? ""
                    draft.effort = prior.options?.effort
                }
                draft.showHandoff = true
            } else if let queuedTask {
                draft.title = queuedTask.title
                draft.task = queuedTask.prompt
                draft.folder = queuedTask.project.path
                draft.role = queuedTask.role
            } else {
                draft.folder = draft.initialProject
                if direct {
                    let previous = UserDefaults.standard.string(forKey: accountPreferenceKey)
                    if let previous, eligibleAccounts.contains(where: { $0.id == previous }) {
                        draft.choice = previous
                    } else if eligibleAccounts.count == 1 {
                        draft.choice = eligibleAccounts[0].id
                    }
                }
                if let leadGoal {
                    draft.role = .coordinator
                    draft.title = String(leadGoal.split(whereSeparator: \.isNewline).first?.prefix(100) ?? "")
                    draft.task = """
                    Own this goal in a long-running development session:

                    \(leadGoal)

                    Inspect the workspace, break the goal into concrete subtasks, and order them by dependencies. Keep a running checklist and work through it, delegating independent parts to the agent’s available subagents when useful. Verify each milestone and update the checklist as work completes. Continue through the agreed scope. Pause for decisions that need the user. Keep a checkpoint with completed work, validation results, blockers, and the next action so the work can be handed off and resumed.
                    """
                }
            }
        }
        .task(id: draft.folder) { await findNotes() }
        .task(id: account?.id) {
            desktopApp = nil
            if let account {
                let path = try? await model.host.call(.desktopApp(account), as: String?.self)
                if !Task.isCancelled { desktopApp = path }
            }
        }
        .sheet(isPresented: $browsingNotes) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: draft.folder, mode: .markdown) { path in
                Task {
                    do {
                        draft.notes = try await model.host.call(.readNotes(path))
                        draft.notesFile = URL(fileURLWithPath: path)
                    } catch { draft.error = error.localizedDescription }
                }
            }
        }
        .onChange(of: draft.role) { _, newRole in
            if !direct { draft.choice = "" }
            if newRole == .reviewer && queuedTask == nil { draft.author = prior?.account.provider ?? model.deck.route(.implementer)?.account.provider }
        }
        .onChange(of: draft.author) { _, _ in if !direct { draft.choice = "" } }
        .onChange(of: account?.provider) { previous, next in
            if (draft.surface == "in-app" && !supportsTurnspan) || (draft.surface == "desktop" && next?.desktop != true) {
                draft.surface = "preferred"
            }
            if previous != nil && previous != next {
                draft.modelID = ""
                draft.effort = nil
            }
        }
        .onChange(of: draft.forceSwitch) { _, _ in draft.choice = "" }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft.task)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($promptFocused)
                    .accessibilityLabel(prior == nil ? "Prompt" : "Next task")
                if draft.task.isEmpty {
                    Text(draft.conversation ? "Ask a question or start a discussion…" :
                            prior == nil ? "Describe what you want to do…" : "What should the next session do?")
                        .foregroundStyle(muted)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: direct ? 108 : 126)
            .padding(13)
            Divider().overlay(rule)
            HStack(spacing: 10) {
                Picker("Account", selection: $draft.choice) {
                    if direct {
                        Text("Choose account").tag("")
                    } else {
                        Text(recommendation.map { "Auto · \($0.account.name)" } ?? "Auto · no eligible account").tag("")
                    }
                    ForEach(eligibleAccounts) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 218, alignment: .leading)
                .help("Subscription account used for this session")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { draft.showOptions.toggle() }
                } label: {
                    Label(draft.showOptions ? "Hide options" : "Options", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("Model, effort, launch location, and handoff notes")

                if let account {
                    ComposerCommandPicker(provider: account.provider, conversation: draft.conversation, draft: $draft.task)
                }
                Spacer(minLength: 6)
                Button(actionTitle, systemImage: desktop ? "arrow.up.right" : "arrow.up") { launch() }
                    .buttonStyle(DeckPrimaryButton())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(account == nil || draft.working || (!draft.conversation && draft.folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                              || (!hasPrompt && (direct || !inTurnspan || account?.provider == .claude)))
            }
            .padding(10)
        }
        .background(panel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(promptFocused ? mint.opacity(0.35) : rule, lineWidth: 1).allowsHitTesting(false) }
    }

    private var advancedOptions: some View {
        VStack(alignment: .leading, spacing: 13) {
            TextField("Session title (optional)", text: $draft.title).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Session title")
            HStack(spacing: 14) {
                if !direct {
                    Picker("Role", selection: $draft.role) {
                        ForEach(Role.allCases) { Text($0.rawValue).tag($0) }
                    }.fixedSize().disabled(rotating)
                    if draft.role == .reviewer && !rotating {
                        Picker("Author", selection: $draft.author) {
                            Text("Any provider").tag(nil as Provider?)
                            ForEach(Provider.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                        }
                    }
                }
                Picker("Open in", selection: $draft.surface) {
                    Text("Preferred").tag("preferred")
                    if supportsTurnspan { Text("Turnspan").tag("in-app") }
                    if account?.supportsDesktop == true { Text("Desktop").tag("desktop") }
                    Text("Terminal").tag("terminal")
                }.fixedSize()
                Spacer()
                if prior != nil && !rotating { Toggle("Switch now", isOn: $draft.forceSwitch).toggleStyle(.switch) }
            }
            if let account {
                AgentModelPicker(account: account, demo: model.demo, host: model.host, modelID: $draft.modelID, effort: $draft.effort)
                    .id(account.id)
            }
            if let account, !desktop, !direct || options.isConfigured {
                let description = detail(account)
                if !description.isEmpty {
                    Text(description).font(.caption).foregroundStyle(muted)
                }
            }
            handoffOptions
            HStack {
                Button(copied ? "Copied" : "Copy prompt") { copy(prompt); copied = true }
                    .disabled(draft.task.isEmpty && draft.notes.isEmpty)
                if direct && inTurnspan && account?.provider != .claude {
                    Button("Open blank session") { launch() }
                        .disabled(hasPrompt || draft.working || draft.folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Spacer()
                Button("Discard draft", role: .destructive) { confirmDiscard = true }
            }
        }
        .padding(14)
        .background(panel, in: RoundedRectangle(cornerRadius: 11))
    }

    private var handoffOptions: some View {
        DisclosureGroup("Handoff notes", isExpanded: $draft.showHandoff) {
            HStack {
                Spacer()
                Button("Copy wrap-up request") {
                    copy("Write a concise Markdown handoff covering these sections. Include exact file paths, decisions, verification results, and the first pending step.\n\n" + Continuation.template)
                }
                Button("Load Markdown…") {
                    if model.remote != nil { browsingNotes = true; return }
                    let picker = NSOpenPanel()
                    picker.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
                    if picker.runModal() == .OK, let url = picker.url {
                        do { draft.notes = try Continuation.readNotes(at: url); draft.notesFile = url }
                        catch { draft.error = error.localizedDescription }
                    }
                }
            }
            TextEditor(text: $draft.notes).font(.system(.body, design: .monospaced)).frame(height: 92).padding(3)
                .accessibilityLabel("Handoff notes")
                .background(ink, in: RoundedRectangle(cornerRadius: 7))
            if let notesFile = draft.notesFile {
                Text("Loaded from \(notesFile.lastPathComponent)").font(.caption).foregroundStyle(muted)
                    .help(notesFile.path)
            }
        }
    }

    private func findNotes() async {
        guard prior != nil, draft.notes.isEmpty else { return }
        if let content = try? await model.host.call(.handoff(draft.folder), as: String?.self), !Task.isCancelled && draft.notes.isEmpty {
            draft.notes = content
        }
    }

    private func detail(_ account: Account) -> String {
        var notes = direct ? [] : [draft.choice.isEmpty ? recommendation?.reason ?? "" : "Manual account selection"]
        if inTurnspan {
            if account.provider == .claude { notes.append("Runs on \(model.hostName) in Claude Code’s background agent.") }
            else if !direct && leadGoal == nil { notes.append("Review the draft and send it in Turnspan.") }
        } else if desktop {
            notes.append("Opens a draft in the provider app. Send it there to create the session.")
            if options.isConfigured { notes.append("Set the selected model and effort in the desktop composer.") }
            if let desktopApp {
                notes.append("Opens \(URL(fileURLWithPath: desktopApp).deletingPathExtension().lastPathComponent). Select the workspace in its Code tab.")
            } else if account.provider == .antigravity {
                notes.append("Select the workspace in Antigravity.")
            }
            if usesClipboard {
                notes.append(model.remote == nil ? "The prompt will be copied for you to paste."
                    : "The prompt will be copied to the host’s clipboard.")
            }
        } else if options.isConfigured {
            notes.append("Terminal applies the selected model and effort.")
        } else if !account.supportsDesktop && draft.surface == "desktop" {
            notes.append("\(account.provider.name) opens in Terminal.")
        }
        return notes.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    private var outgoingPrompt: String { direct ? prompt : "Role: \(draft.role.rawValue)\n\n" + prompt }

    private var usesClipboard: Bool {
        desktop && (usesProfileLauncher || prompt.utf8.count > 7_000)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func launch() {
        guard let account, !draft.working else { return }
        if model.demo { draft.error = "Switch to live data to launch a real session."; return }
        let inTurnspan = inTurnspan
        let desktop = desktop
        let clipboard = usesClipboard
        let rawPrompt = self.prompt
        let commandWord = rawPrompt.split(whereSeparator: \.isWhitespace).first?.lowercased()
        let command = SessionCommand.list(for: account.provider, conversation: draft.conversation)
            .first { commandWord == $0.name }
        let prompt = command?.prompt ?? rawPrompt
        let outgoingPrompt = command?.prompt ?? self.outgoingPrompt
        let hasPrompt = hasPrompt
        let title = draft.title
        let task = draft.task
        let role = draft.role
        let folder = draft.folder
        let options = options
        let conversation = draft.conversation
        if let command, command.kind != .prompt {
            draft.error = "Open an existing session or use the command in the provider interface."
            return
        }
        draft.working = true
        draft.error = nil
        Task {
            defer { draft.working = false }
            let rotationToken = UUID()
            var claimed = false
            var openedSession: Handoff?
            do {
                if let queuedTask {
                    try await model.write {
                        if rotating, let prior {
                            try $0.claimRotation(queuedTask.id, from: prior.id, to: account.id, token: rotationToken)
                        } else {
                            try $0.claim(queuedTask.id, accountID: account.id, role: role)
                        }
                    }
                    claimed = true
                }
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let firstWords = String(task.split(whereSeparator: \.isWhitespace).prefix(9).joined(separator: " ").prefix(100))
                let sessionName = name.isEmpty ? (firstWords.isEmpty ? "Untitled session" : firstWords) : name
                let session: Handoff
                if inTurnspan {
                    let project: WorkspaceProject = try await model.host.call(conversation ? .conversationWorkspace : .project(folder))
                    let path = project.path
                    _ = try options.arguments(for: account.provider, prompt: prompt)
                    var record = Handoff(account: account, role: role, title: sessionName, directory: path, desktop: false)
                    record.options = options
                    record.isConversation = conversation ? true : nil
                    let initialMessage = conversation ? Conversation.firstMessage(outgoingPrompt) : (hasPrompt ? outgoingPrompt : "")
                    if account.provider == .claude {
                        session = try await model.host.call(.startClaude(record, text: initialMessage))
                    } else if account.provider == .muse {
                        record.sessionID = MuseClient.newID()
                        record.attachInTerminal = true
                        try await model.newMuse(record, draft: initialMessage)
                        session = record
                    } else {
                        session = try await model.newProvider(record, draft: initialMessage)
                    }
                } else {
                    session = try await model.host.call(.launch(account, role, title: sessionName, prompt: prompt,
                        directory: folder, desktop: desktop, pasteManually: clipboard, options: options, plainPrompt: direct ? true : nil))
                }
                openedSession = session
                if clipboard && model.remote == nil { copy(outgoingPrompt) }
                try await model.write { deck in
                    if !conversation { deck.remember(session.directory) }
                    if !desktop || !session.sessionID.isEmpty || queuedTask != nil { deck.handoffs.append(session) }
                    if let queuedTask, rotating {
                        try deck.finishRotation(queuedTask.id, token: rotationToken, session: session)
                    } else if let queuedTask {
                        deck.updateTask(queuedTask.id) {
                            $0.phase = .opened
                            $0.launchedSession = session.id
                            $0.title = session.title
                            $0.role = session.role
                            $0.prompt = task
                            if let project = WorkspaceProject(path: session.directory) { $0.project = project }
                        }
                    }
                }
                if direct { UserDefaults.standard.set(account.id, forKey: accountPreferenceKey) }
                let send = inTurnspan && hasPrompt && (leadGoal != nil || direct)
                if send && account.provider != .claude { model.sendInitialPrompt(session) }
                if desktop {
                    model.notice = clipboard ? "Desktop draft opened · prompt copied" : "Desktop draft opened · send it to start the session"
                } else {
                    model.notice = inTurnspan && !send && hasPrompt && account.provider != .claude ? "Session draft opened" : "Session opened"
                }
                finish(inTurnspan ? session : nil)
            } catch {
                if claimed && openedSession == nil, let queuedTask {
                    model.save {
                        if rotating { $0.cancelRotation(queuedTask.id, token: rotationToken) }
                        else { $0.updateTask(queuedTask.id) { $0.phase = .queued; $0.accountID = nil } }
                    }
                }
                draft.error = openedSession != nil ? "The provider opened the session, but Turnspan couldn’t save its record." : error.localizedDescription
                if let openedSession, inTurnspan {
                    model.problem = draft.error
                    finish(openedSession)
                }
            }
        }
    }

}

struct AccountForm: View {
    @ObservedObject var model: Dashboard
    @State var account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var status: AccountSetupStatus?
    @State private var emailHint = ""
    @State private var openedSignIn = false
    @State private var checking = false
    @State private var saving = false
    @State private var details = false
    @State private var browsingApp = false
    @State private var browsingProfile = false
    @State private var desktopApp: String?

    private var isNew: Bool { !model.deck.accounts.contains { $0.id == account.id } }

    var body: some View {
        SheetFrame(title: isNew ? "Add \(account.provider.name)" : account.name,
                   subtitle: "The client and sign-in are on \(model.hostName).") {
            TextField("Display name", text: $account.name).textFieldStyle(.roundedBorder)
            setup
            if account.provider.profileVariable != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CLI profile").font(.subheadline.weight(.semibold))
                    HStack {
                        TextField("Default profile", text: $account.configDirectory).textFieldStyle(.roundedBorder)
                        Button("Choose…") { browseProfile() }
                    }
                    if !account.configDirectory.isEmpty {
                        Text("This directory keeps this account’s CLI sign-in and sessions separate.")
                            .font(.caption).foregroundStyle(muted)
                    }
                }
            }
            DisclosureGroup("Provider settings", isExpanded: $details) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("CLI path (automatic if empty)", text: $account.binary).textFieldStyle(.roundedBorder)
                    TextField("Fallback plan label", text: $account.plan).textFieldStyle(.roundedBorder)
                    if account.provider == .claude { claudeDesktop }
                    Stepper("Stop routing at \(account.ceiling)% used", value: Binding(get: { account.ceiling },
                        set: { account.stopAt = $0 }), in: 1...100)
                }.padding(.top, 8)
            }
            if let error { Text(error).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button(isNew ? "Add account" : "Save") { Task { await saveAndClose() } }
                    .buttonStyle(DeckPrimaryButton()).disabled(saving || invalidName || model.demo)
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: account.desktopAppPath) {
            desktopApp = try? await model.host.call(.desktopApp(account), as: String?.self)
        }
        .task { await checkConnection() }
        .onChange(of: account.configDirectory) { _, _ in status = nil }
        .onChange(of: account.binary) { _, _ in status = nil }
        .sheet(isPresented: $browsingApp) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: "/Applications", mode: .application) {
                account.desktopAppPath = $0
            }
        }
        .sheet(isPresented: $browsingProfile) {
            HostFilePicker(host: model.host, hostName: model.hostName, initialPath: account.configDirectory, mode: .directory) {
                account.configDirectory = $0
            }
        }
    }

    private var invalidName: Bool { account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(account.provider == .claude ? "Claude Code sign-in" : "Provider sign-in").font(.headline)
                Spacer()
                Button(checking ? "Checking…" : "Check setup") { Task { await checkConnection() } }
                    .disabled(checking || saving || model.demo)
            }
            if let status {
                if let binary = status.binary {
                    let summary = [status.email, status.plan].compactMap { $0 }.joined(separator: " · ")
                    Label(status.signedIn == false ? "Sign-in needed" : status.signedIn == true
                          ? (summary.isEmpty ? "Signed in" : summary) : "CLI found", systemImage: "terminal")
                        .font(.caption).foregroundStyle(status.signedIn == true ? mint : muted).help(binary)
                } else {
                    Label("Install the \(account.provider.name) CLI on \(model.hostName) or choose its path below.",
                          systemImage: "arrow.down.circle").font(.caption).foregroundStyle(muted)
                }
                if let duplicate = status.duplicateOf {
                    Text("This profile is signed in to the same account as \(duplicate).")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if openedSignIn {
                Text("Finish signing in, then choose Check setup.")
                    .font(.caption).foregroundStyle(muted)
            }
            if account.provider == .claude {
                if account.desktopDataDirectory != nil, status?.signedIn != true {
                    Text("Desktop sessions are linked. Connect the same account in Claude Code to see its plan and usage.")
                        .font(.caption).foregroundStyle(muted)
                }
                if model.remote != nil, let command = status?.signInCommand {
                    Button("Copy sign-in command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        openedSignIn = true
                    }
                    Text("Run this command in an SSH terminal on \(model.hostName).")
                        .font(.caption).foregroundStyle(muted)
                }
                TextField("Email for browser sign-in (optional)", text: $emailHint).textFieldStyle(.roundedBorder)
            }
            HStack {
                Link("Setup guide", destination: setupURL)
                Spacer()
                Button(account.provider == .claude ? "Open Claude Code sign-in…" : "Open provider sign-in…") {
                    Task { await signIn() }
                }.disabled(model.demo || saving || invalidName || status?.binary == nil)
            }
        }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private var setupURL: URL {
        let link: String
        switch account.provider {
        case .codex: link = "https://learn.chatgpt.com/docs/cli"
        case .claude: link = "https://code.claude.com/docs/en/quickstart"
        case .antigravity: link = "https://antigravity.google/docs/install/?tab=cli"
        case .muse: link = "https://dev.meta.ai/docs/muse-code"
        case .grok: link = "https://grok.com/build"
        }
        return URL(string: link)!
    }

    private var claudeDesktop: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(desktopApp ?? "Desktop app path (optional)",
                          text: Binding(get: { account.desktopAppPath ?? "" }, set: { account.desktopAppPath = $0 }))
                    .textFieldStyle(.roundedBorder)
                Button("Choose app…") {
                    if model.remote != nil { browsingApp = true; return }
                    let picker = NSOpenPanel()
                    picker.allowedContentTypes = [.applicationBundle]
                    if picker.runModal() == .OK { account.desktopAppPath = picker.url?.path }
                }
            }
            TextField("Desktop data directory (optional)", text: Binding(get: { account.desktopDataDirectory ?? "" },
                      set: { account.desktopDataDirectory = $0 })).textFieldStyle(.roundedBorder)
            Text("Link a Claude launcher and its Application Support folder to see that profile’s desktop sessions.")
                .font(.caption).foregroundStyle(muted)
        }
    }

    private func browseProfile() {
        if model.remote != nil { browsingProfile = true; return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        if picker.runModal() == .OK { account.configDirectory = picker.url?.path ?? account.configDirectory }
    }

    private func checkConnection() async {
        guard !model.demo, !checking else { return }
        let current = account
        checking = true
        defer { checking = false }
        do {
            let checked: AccountSetupStatus = try await model.host.call(.accountSetupStatus(current))
            guard current.configDirectory == account.configDirectory && current.binary == account.binary else { return }
            status = checked
            if openedSignIn, checked.signedIn == true, checked.duplicateOf == nil,
               model.deck.accounts.contains(where: { $0.id == current.id && $0.configDirectory == current.configDirectory
                   && $0.binary == current.binary }) {
                openedSignIn = false
                await model.refresh()
            }
        } catch { self.error = error.localizedDescription }
    }

    private func saveAndClose() async {
        saving = true
        defer { saving = false }
        do {
            try await model.storeAccount(account)
            dismiss()
            Task { await model.refresh() }
        } catch { self.error = error.localizedDescription }
    }

    private func signIn() async {
        saving = true
        defer { saving = false }
        do {
            try await model.storeAccount(account)
            try await model.host.perform(.signIn(account, email: emailHint.trimmingCharacters(in: .whitespacesAndNewlines)))
            openedSignIn = true
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct ReadingForm: View {
    @ObservedObject var model: Dashboard
    let account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var label = "Weekly"
    @State private var used = 0
    @State private var hasReset = true
    @State private var reset = Date.now.addingTimeInterval(3600)

    var body: some View {
        SheetFrame(title: "Enter usage", subtitle: account.name) {
            TextField("Quota window", text: $label).textFieldStyle(.roundedBorder)
            Stepper("\(used)% used", value: $used, in: 0...100)
            Toggle("Reset time known", isOn: $hasReset)
            if hasReset { DatePicker("Resets", selection: $reset, in: Date.now...) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save reading") {
                    model.save { deck in
                        deck.recordManual(account.id, quota: Quota(label, used: Double(used), resets: hasReset ? reset : nil))
                    }
                    dismiss()
                }.buttonStyle(.borderedProminent).tint(mint)
                    .disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

struct BookmarkForm: View {
    @ObservedObject var model: Dashboard
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var link = ""
    @State private var error: String?
    @State private var accountID = ""

    private var candidates: [Account] {
        guard let provider = try? Launch.bookmark(link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return [] }
        return model.deck.accounts.filter { $0.provider == provider }
    }

    var body: some View {
        SheetFrame(title: "Bookmark a session", subtitle: "Paste a provider link to reopen the same session later.") {
            TextField("Session title", text: $title).textFieldStyle(.roundedBorder)
            TextField("Session URL", text: $link).textFieldStyle(.roundedBorder)
            if candidates.count > 1 {
                Picker("Account", selection: $accountID) {
                    Text("Choose an account").tag("")
                    ForEach(candidates) { Text($0.name).tag($0.id) }
                }
            }
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save bookmark") {
                    do {
                        let value = link.trimmingCharacters(in: .whitespacesAndNewlines)
                        let provider = try Launch.bookmark(value)
                        let matching = candidates
                        guard let account = matching.count == 1 ? matching.first : matching.first(where: { $0.id == accountID }) else {
                            throw DeckError(matching.isEmpty ? "Add a \(provider.name) account first." : "Choose the account that owns this session.")
                        }
                        var session = Handoff(account: account, role: .implementer, title: title, directory: "", desktop: true)
                        session.sessionID = value
                        model.save { $0.handoffs.append(session) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).tint(mint).disabled(title.isEmpty || link.isEmpty)
            }
        }
        .onChange(of: candidates.map(\.id)) { _, _ in accountID = "" }
    }
}

struct SessionReferenceForm: View {
    @ObservedObject var model: Dashboard
    @State var session: Handoff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: "Session reference", subtitle: session.title) {
            TextField("Provider session link or ID", text: $session.sessionID).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save") {
                    model.save {
                        if let index = $0.handoffs.firstIndex(where: { $0.id == session.id }) { $0.handoffs[index] = session }
                    }
                    dismiss()
                }.buttonStyle(.borderedProminent).tint(mint)
            }
        }
    }
}
