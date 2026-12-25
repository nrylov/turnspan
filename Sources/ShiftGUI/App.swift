import AppKit
import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

let ink = Color(red: 0.070, green: 0.077, blue: 0.083)
let rail = Color(red: 0.093, green: 0.102, blue: 0.110)
let panel = Color(red: 0.113, green: 0.125, blue: 0.133)
let rule = Color.white.opacity(0.09)
let muted = Color(red: 0.65, green: 0.69, blue: 0.72)
let mint = Color(red: 0.51, green: 0.92, blue: 0.75)

extension Provider {
    var tint: Color {
        switch self {
        case .codex: Color(red: 0.62, green: 0.65, blue: 1)
        case .claude: Color(red: 1, green: 0.66, blue: 0.50)
        case .antigravity: Color(red: 0.45, green: 0.72, blue: 1)
        case .muse: Color(red: 0.96, green: 0.54, blue: 0.75)
        case .grok: Color(red: 0.78, green: 0.81, blue: 0.86)
        }
    }

    var icon: String {
        switch self {
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .claude: "sun.max"
        case .antigravity: "triangle"
        case .muse: "infinity"
        case .grok: "bolt"
        }
    }
}

private extension Handoff {
    var sidebarID: String { id.uuidString }
}

private extension RecentSessionGroup {
    var sidebarID: String {
        let path = latest.directory
        return path.isEmpty ? latest.id : "\(path.utf8.count):\(path)\(latest.title)"
    }
}

@MainActor
enum SessionPage {
    case muse(MuseConversation)
    case provider(SessionControls)

    var record: Handoff {
        switch self {
        case .muse(let conversation): conversation.session
        case .provider(let controls): controls.session
        }
    }

    var id: String {
        switch self {
        case .muse(let conversation): "muse:" + conversation.session.sessionID
        case .provider(let controls): controls.session.account.id + ":" + controls.session.sessionID
        }
    }
}

@MainActor
final class Dashboard: ObservableObject {
    let store = Store()
    let host: HostAccess
    let hostName: String
    var remote: SSHHost? { host.remote }
    @Published var demo = CommandLine.arguments.contains("--demo")
    @Published var scanning = false
    @Published var deck = Deck()
    @Published var refreshing = false
    @Published var problem: String?
    @Published var notice: String?
    @Published var connectionIssue: String?
    @Published var sessionPage: SessionPage?
    @Published private(set) var accountTogglesInFlight: Set<String> = []
    private var museConversations: [String: MuseConversation] = [:]
    private var providerSessions: [String: SessionControls] = [:]
    var drafts: [ComposeDraft.Key: ComposeDraft] = [:]
    private var dispatching = false

    init(host: HostAccess = HostAccess(), snapshot: HostSnapshot? = nil) {
        self.host = host
        hostName = snapshot?.name ?? Host.current().localizedName ?? "This Mac"
        if let snapshot {
            demo = false
            deck = snapshot.deck
        } else {
            do { deck = demo ? .demo() : try store.read() }
            catch { problem = error.localizedDescription }
        }
    }

    func write(_ change: (inout Deck) throws -> Void) async throws {
        if demo {
            try change(&deck)
        } else if remote == nil {
            deck = try store.update(change)
        } else {
            var current: HostSnapshot = try await host.call(.snapshot)
            for _ in 0..<4 {
                var replacement = current.deck
                try change(&replacement)
                let commit: HostCommit = try await host.call(.commit(revision: current.revision, deck: replacement))
                current = commit.snapshot
                deck = current.deck
                if commit.applied { return }
            }
            throw DeckError("The remote Mac changed this data during your edit. Try saving again.")
        }
    }

    func save(_ change: @escaping (inout Deck) throws -> Void) {
        Task {
            do { try await write(change) }
            catch { problem = error.localizedDescription }
        }
    }

    func setAccountEnabled(_ enabled: Bool, id: String) {
        guard accountTogglesInFlight.insert(id).inserted else { return }
        Task {
            defer { accountTogglesInFlight.remove(id) }
            do {
                try await write { deck in
                    guard let index = deck.accounts.firstIndex(where: { $0.id == id }) else {
                        throw DeckError("This account is no longer on the selected Mac.")
                    }
                    guard deck.accounts[index].enabled != enabled else { return }
                    deck.accounts[index].enabled = enabled
                    if enabled { deck.lastRefresh = nil }
                }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func discoverAccounts() async {
        guard !demo else { return }
        do {
            deck = try await host.call(.discoverAccounts)
            await scan()
        } catch { problem = error.localizedDescription }
    }

    func storeAccount(_ account: Account) async throws {
        guard !demo else { throw DeckError("Use live data to configure accounts.") }
        deck = try await host.call(.saveAccount(account))
    }

    func refresh(force: Bool = true) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            if demo { deck = .demo() }
            else if remote == nil { deck = try await store.refresh(force: force) }
            else {
                let snapshot: HostSnapshot = try await host.call(.refresh(force: force))
                deck = snapshot.deck
                connectionIssue = nil
            }
        } catch {
            if remote != nil { connectionIssue = error.localizedDescription }
            else if force { problem = error.localizedDescription }
        }
    }

    func useLiveData() async {
        demo = false
        do { deck = try store.read() }
        catch { problem = error.localizedDescription }
        await refresh()
    }

    func addProject(_ path: String, didAdd: @escaping (WorkspaceProject) -> Void) {
        Task {
            do {
                let project: WorkspaceProject = try await host.call(.project(path))
                try await write { $0.addProject(project) }
                didAdd(project)
            } catch { problem = error.localizedDescription }
        }
    }

    func scan() async {
        guard !demo, !scanning, !refreshing else { return }
        scanning = true
        defer { scanning = false }
        do {
            if remote == nil { deck = try await store.refreshSessions() }
            else {
                let snapshot: HostSnapshot = try await host.call(.scan)
                deck = snapshot.deck
            }
        } catch { problem = error.localizedDescription }
    }

    @discardableResult
    func newMuse(_ session: Handoff, draft: String) async throws -> MuseConversation {
        let conversation = MuseConversation(session: session, draft: draft, host: host)
        try await conversation.connect(isNew: true)
        museConversations[session.sessionID.lowercased()] = conversation
        return conversation
    }

    func newProvider(_ session: Handoff, draft: String) async throws -> Handoff {
        let controls = SessionControls(session: session, draft: draft, host: host)
        try await controls.connect(new: true)
        providerSessions[sessionKey(controls.session)] = controls
        return controls.session
    }

    func sendInitialPrompt(_ session: Handoff) {
        if let conversation = museConversations[session.sessionID.lowercased()], session.account.provider == .muse {
            Task { await conversation.send() }
        } else if let controls = providerSessions[sessionKey(session)] {
            Task { await controls.send() }
        }
    }

    func dispatchApprovedWork() async {
        guard !demo, !dispatching, connectionIssue == nil else { return }
        dispatching = true
        defer { dispatching = false }
        let candidates = deck.dispatchCandidates(automaticOnly: true)
        for task in candidates {
            guard !Task.isCancelled else { return }
            do {
                try await dispatch(task, automatic: true)
            } catch {
                problem = "\(task.title) · \(error.localizedDescription)"
            }
        }
    }

    func dispatch(_ task: DevelopmentTask, automatic: Bool = false, expectedAccount: String? = nil) async throws {
        // Recompute on the host snapshot used to claim the task so two clients cannot launch it.
        var selected: Account?
        try await write { deck in
            guard deck.dispatchCandidates(project: task.project.path, automaticOnly: automatic).contains(where: { $0.id == task.id }),
                  let account = deck.taskAssignments()[task.id]?.account,
                  expectedAccount == nil || expectedAccount == account.id else {
                throw DeckError("Readiness or assignment changed. Review the current queue.")
            }
            try deck.claim(task.id, accountID: account.id)
            selected = account
        }
        guard let account = selected else { throw DeckError("The task has no available account.") }

        let session: Handoff
        let inApp = [Provider.codex, .muse, .antigravity].contains(account.provider)
        do {
            if inApp {
                let draft = "Role: \(task.role.rawValue)\n\n" + task.prompt
                var record = Handoff(account: account, role: task.role, title: task.title,
                                     directory: task.project.path, desktop: false)
                if account.provider == .muse {
                    record.sessionID = MuseClient.newID()
                    record.attachInTerminal = true
                    try await newMuse(record, draft: draft)
                    session = record
                } else {
                    session = try await newProvider(record, draft: draft)
                }
            } else {
                session = try await host.call(.launch(account, task.role, title: task.title, prompt: task.prompt,
                    directory: task.project.path, desktop: false, pasteManually: false, options: .init()))
            }
        } catch {
            // Leave the claim visible so an ambiguous launch cannot be repeated automatically.
            throw DeckError("Couldn’t confirm the launch. Review the task before returning it to the queue. \(error.localizedDescription)")
        }
        do {
            try await write { deck in
                deck.handoffs.append(session)
                deck.updateTask(task.id) { $0.phase = .opened; $0.launchedSession = session.id }
            }
        } catch {
            throw DeckError("The session opened, but Turnspan couldn’t save its record. \(error.localizedDescription)")
        }
        if inApp { sendInitialPrompt(session) }
    }

    private func sessionKey(_ session: Handoff) -> String {
        let reference = URL(string: session.sessionID)?.lastPathComponent ?? session.sessionID
        return session.account.id + ":" + reference.lowercased()
    }

    func openSession(_ original: Handoff) {
        let session = configuredSession(original)
        let key = sessionKey(session)
        if session.account.provider == .muse {
            let museKey = session.sessionID.lowercased()
            let conversation = museConversations[museKey] ?? MuseConversation(session: session, host: host)
            museConversations[museKey] = conversation
            sessionPage = .muse(conversation)
        } else {
            let controls = providerSessions[key] ?? SessionControls(session: session, host: host)
            providerSessions[key] = controls
            sessionPage = .provider(controls)
        }
    }

    private func configuredSession(_ session: Handoff) -> Handoff {
        var configured = session
        if let account = deck.accounts.first(where: { $0.id == session.account.id }) { configured.account = account }
        return configured
    }

    func reopen(_ session: Handoff) {
        Task {
            do { try await host.perform(.reopen(configuredSession(session))) }
            catch { problem = error.localizedDescription }
        }
    }
}

enum Page: String, CaseIterable {
    case sessions = "Workspace", coordinator = "Coordinator", overview = "Subscriptions", analytics = "Analytics", accounts = "Accounts", routing = "Routing"
    var icon: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .analytics: "chart.xyaxis.line"
        case .sessions: "rectangle.stack"
        case .coordinator: "point.3.connected.trianglepath.dotted"
        case .accounts: "person.crop.circle"
        case .routing: "arrow.triangle.branch"
        }
    }
}

private struct ActiveDashboardKey: FocusedValueKey {
    typealias Value = Dashboard
}

extension FocusedValues {
    var activeDashboard: Dashboard? {
        get { self[ActiveDashboardKey.self] }
        set { self[ActiveDashboardKey.self] = newValue }
    }
}

@main
struct TurnspanApp: App {
    @StateObject private var model = Dashboard()
    @FocusedValue(\.activeDashboard) private var activeDashboard

    var body: some Scene {
        WindowGroup("Turnspan") {
            HostWorkspace(local: model)
                .frame(minWidth: 850, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1210, height: 810)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Refresh Usage") { Task { await (activeDashboard ?? model).refresh() } }.keyboardShortcut("r")
            }
        }
    }
}

struct DashboardView: View {
    private static let brandIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    @ObservedObject var model: Dashboard
    let switchHost: () -> Void
    @State private var page: Page = .sessions
    @State private var activeDraft: ComposeDraft?
    @State private var bookmark = false
    @State private var pairingPhone = false
    @State private var editing: Account?
    @State private var manual: Account?
    @State private var reference: Handoff?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sessionSearch = ""
    @FocusState private var searchFocused: Bool
    @AppStorage("showSessionHistory") private var showSessionHistory = true
    @AppStorage("sessionSidebarOrder") private var sidebarOrderData = Data()
    @State private var collapsedProviders: Set<Provider> = []
    @State private var expandedHistoryAccounts: Set<String> = []
    @State private var sessionAccount = ""
    @State private var project = ""
    @State private var projectSearchPath = ""
    @State private var projectSearch: ProjectSessionSearch?
    @State private var projectSearchIssue: String?
    @State private var projectSearching = false
    @State private var projectScan = 0
    @State private var addingProject = false
    @State private var coordinatorGoal = ""
    @State private var coordinatorWorkspace = ""

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(rule).frame(width: 1)
            VStack(spacing: 0) {
                toolbar
                if model.demo {
                    HStack {
                        Label("Demo mode · sample quota readings", systemImage: "eye")
                        Spacer()
                        Button("Use live data") { Task { await model.useLiveData() } }
                    }.font(.caption.weight(.semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 28).padding(.vertical, 6).background(mint)
                }
                if let issue = model.connectionIssue {
                    HStack {
                        Label("Connection to \(model.hostName) interrupted", systemImage: "wifi.exclamationmark")
                            .font(.caption.weight(.semibold)).help(issue)
                        Spacer()
                        Button("Retry") { Task { await model.refresh() } }.disabled(model.refreshing)
                    }
                    .padding(.horizontal, 28).padding(.vertical, 6)
                    .foregroundStyle(.orange).background(Color.orange.opacity(0.09))
                }
                Divider().overlay(rule)
                workspaceContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(ink)
        .task {
            while !Task.isCancelled {
                await model.refresh(force: false)
                await model.dispatchApprovedWork()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task { await model.scan() }
        .task(id: projectSearchRequest) { await searchProject() }
        .onChange(of: page) { _, value in
            if value == .sessions && project.isEmpty { Task { await model.scan() } }
        }
        .sheet(isPresented: $bookmark) { BookmarkForm(model: model) }
        .sheet(isPresented: $pairingPhone) { MobilePairingView(host: model.host, hostName: model.hostName) }
        .sheet(item: $editing) { AccountForm(model: model, account: $0) }
        .sheet(item: $manual) { ReadingForm(model: model, account: $0) }
        .sheet(item: $reference) { SessionReferenceForm(model: model, session: $0) }
        .alert("Turnspan", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") { model.problem = nil }
        } message: { Text(model.problem ?? "") }
    }

    private var hasSessionHistory: Bool { page == .sessions || activeDraft != nil || model.sessionPage != nil }
    private var historyVisible: Bool { hasSessionHistory && showSessionHistory }
    private var projectSearchRequest: String? {
        !model.demo && page == .sessions && !project.isEmpty ? "\(projectScan):\(project)" : nil
    }
    private var selectedProjectSearch: ProjectSessionSearch? { projectSearchPath == project ? projectSearch : nil }

    private func searchProject() async {
        guard projectSearchRequest != nil else { projectSearching = false; return }
        let path = project
        if projectSearchPath != path { projectSearch = nil }
        projectSearchPath = path
        projectSearchIssue = nil
        projectSearching = true
        do {
            let result: ProjectSessionSearch = try await model.host.call(.projectSessions(path))
            guard !Task.isCancelled else { return }
            projectSearch = result
        } catch {
            guard !Task.isCancelled else { return }
            projectSearchIssue = error.localizedDescription
        }
        projectSearching = false
    }

    private var workspaceContent: some View {
        ZStack {
            if page == .sessions && activeDraft == nil && model.sessionPage == nil {
                workspaceLanding
            } else if page != .sessions {
                ScrollView {
                    VStack(alignment: .leading, spacing: 25) {
                        switch page {
                        case .overview: overview
                        case .analytics: AnalyticsView(model: model)
                        case .sessions: EmptyView()
                        case .coordinator:
                            CoordinatorView(model: model, project: $project, workspace: $coordinatorWorkspace,
                                            goal: $coordinatorGoal, open: { item in
                                beginCompose(task: item)
                            }, rotate: { item, session in
                                beginCompose(from: session, task: item, rotate: true)
                            }, lead: { goal, path in
                                project = path
                                beginCompose(goal: goal)
                            })
                        case .accounts: accounts
                        case .routing: routing
                        }
                    }
                    .frame(maxWidth: 1250, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
                .allowsHitTesting(model.sessionPage == nil && activeDraft == nil)
                .accessibilityHidden(model.sessionPage != nil || activeDraft != nil)
                .opacity(model.sessionPage == nil && activeDraft == nil ? 1 : 0)
            }

            if let draft = activeDraft {
                Compose(model: model, draft: draft, coordinate: { goal, path in
                    if !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { coordinatorGoal = goal }
                    if !path.isEmpty { coordinatorWorkspace = path }
                    activeDraft = nil
                    closeSession()
                    page = .coordinator
                }, back: {
                    activeDraft = nil
                }, finish: { session in
                    model.drafts[draft.key] = nil
                    guard activeDraft === draft else { return }
                    activeDraft = nil
                    if let session { model.openSession(session) }
                })
                .id(draft.key)
                .transition(.opacity)
            } else if let session = model.sessionPage {
                Group {
                    switch session {
                    case .muse(let conversation):
                        MuseSessionView(conversation: conversation, demo: model.demo, back: closeSession, renamed: { title in
                            model.save { deck in
                                for index in deck.handoffs.indices where deck.handoffs[index].account.id == conversation.session.account.id
                                    && deck.handoffs[index].sessionID.lowercased() == conversation.session.sessionID.lowercased() {
                                    deck.handoffs[index].title = title
                                }
                            }
                            Task { await model.scan() }
                        }) {
                            beginCompose(from: conversation.session)
                        }
                    case .provider(let controls):
                        SessionInspector(controls: controls, demo: model.demo, back: closeSession) {
                            beginCompose(from: controls.session)
                        }
                    }
                }
                .modifier(SessionLinkPreview(host: model.host, workspace: session.record.directory))
                .id(session.id)
                .transition(reduceMotion ? .opacity : .offset(x: 24).combined(with: .opacity))
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.sessionPage?.id)
    }

    private func beginCompose(from session: Handoff? = nil, task: DevelopmentTask? = nil, rotate: Bool = false, goal: String? = nil) {
        let key = ComposeDraft.Key(prior: session?.id, task: task?.id, rotating: rotate, leadGoal: goal)
        if let draft = model.drafts[key] {
            activeDraft = draft
        } else {
            let draft = ComposeDraft(prior: session, queuedTask: task, initialProject: project, key: key)
            model.drafts[key] = draft
            activeDraft = draft
        }
    }

    private func openSession(_ session: Handoff) {
        activeDraft = nil
        model.openSession(session)
    }

    private func closeSession() { model.sessionPage = nil }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Group {
                    if let icon = Self.brandIcon {
                        Image(nsImage: icon).resizable().scaledToFit()
                    } else {
                        Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(mint)
                    }
                }.frame(width: 27, height: 27).accessibilityHidden(true)
                Text("Turnspan").font(.system(size: 17, weight: .semibold))
            }.padding(.horizontal, 6)

            Button { beginCompose() } label: {
                Label("New session", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(DeckPrimaryButton()).keyboardShortcut("n", modifiers: [.command, .shift])

            VStack(spacing: 2) {
                navigationRow(.sessions)
                navigationRow(.coordinator)
            }
            Divider().overlay(rule)
            projectsSidebar
            if historyVisible {
                Divider().overlay(rule)
                sessionHistory
            } else {
                Spacer(minLength: 0)
            }
            Divider().overlay(rule)
            VStack(spacing: 2) {
                navigationRow(.overview)
                navigationRow(.analytics)
                navigationRow(.accounts)
                navigationRow(.routing)
            }
        }
        .padding(.horizontal, 13).padding(.top, 43).padding(.bottom, 14)
        .frame(width: historyVisible ? 288 : 208)
        .background(rail)
        .modifier(ProjectBrowser(model: model, initialPath: project, presented: $addingProject) { openProject($0.path) })
    }

    private var projectsSidebar: some View {
        let projects = model.deck.addedProjects ?? []
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Projects").font(.caption.weight(.semibold)).foregroundStyle(muted)
                Spacer()
                Button { addingProject = true } label: {
                    Image(systemName: "plus").frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Add project")
                .help("Add a folder to Projects")
            }.padding(.leading, 7)
            if !projects.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(projects) { projectRow($0) }
                    }
                }
                .frame(height: historyVisible ? CGFloat(min(projects.count, 3)) * 29 : nil)
            }
        }
    }

    private func openProject(_ path: String) {
        activeDraft = nil
        closeSession()
        project = path
        page = .sessions
        sessionSearch = ""
        sessionAccount = ""
    }

    private func navigationRow(_ item: Page) -> some View {
        let selected = activeDraft == nil && page == item && (item != .sessions || project.isEmpty)
        return Button {
            activeDraft = nil
            closeSession()
            page = item
            if item == .sessions { showAllSessions() }
        } label: {
            Label(item.rawValue, systemImage: item.icon)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? mint : .primary.opacity(0.84))
                .frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(WorkspaceRowButton(selected: selected))
    }

    private func projectRow(_ item: WorkspaceProject) -> some View {
        let selected = page == .sessions && item.path == (model.sessionPage?.record.directory ?? project)
        return Button { openProject(item.path) } label: {
            HStack(spacing: 7) {
                Image(systemName: selected ? "folder.fill" : "folder").foregroundStyle(selected ? mint : muted)
                Text(item.name).lineLimit(1)
                Spacer(minLength: 0)
            }.font(.system(size: 12, weight: selected ? .semibold : .regular))
        }
        .buttonStyle(WorkspaceRowButton(selected: selected)).help(item.path)
        .contextMenu {
            Button("Remove from Projects") { model.save { $0.removeProject(item) } }
        }
    }

    private func showAllSessions() {
        project = ""
        sessionSearch = ""
        sessionAccount = ""
    }

    var toolbar: some View {
        HStack(spacing: 8) {
            Image(systemName: page.icon).font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
            if activeDraft != nil {
                Button(page.rawValue) { activeDraft = nil }
                    .buttonStyle(.borderless)
                    .font(.subheadline.weight(.semibold))
                    .help("Back to \(page.rawValue)")
            } else {
                Text(page.rawValue).font(.subheadline.weight(.semibold))
            }
            if activeDraft != nil || model.sessionPage != nil || (page == .sessions && !project.isEmpty) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(muted)
                Text(activeDraft != nil ? "Draft" : model.sessionPage != nil ? "Session" : URL(fileURLWithPath: project).lastPathComponent)
                    .font(.caption).foregroundStyle(muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(mint).lineLimit(1) }
            if hasSessionHistory {
                Button {
                    showSessionHistory.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .foregroundStyle(showSessionHistory ? mint : muted)
                }
                .accessibilityLabel(showSessionHistory ? "Hide session history" : "Show session history")
                .help(showSessionHistory ? "Hide session history" : "Show session history")
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            Button(action: switchHost) {
                Label(model.remote == nil ? "This Mac" : model.hostName,
                      systemImage: model.remote == nil ? "desktopcomputer" : "network")
            }.help("Choose the Mac that runs your sessions")
            Button { pairingPhone = true } label: { Image(systemName: "iphone") }
                .help("Pair a phone").accessibilityLabel("Pair a phone").disabled(model.demo)
            Button {
                Task { await model.refresh() }
            } label: {
                if model.refreshing { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .disabled(model.refreshing).accessibilityLabel("Refresh usage")
            .help(model.deck.lastRefresh.map { "Last checked " + $0.formatted(date: .abbreviated, time: .shortened) }
                  ?? "Refresh provider usage")
        }.padding(.horizontal, 22).padding(.top, 25).padding(.bottom, 10)
        .frame(minHeight: 61)
        .background(rail)
    }

    var overview: some View {
        VStack(alignment: .leading, spacing: 24) {
            heading("Subscription headroom", "Track reset windows and see where the next task should run.")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 155), spacing: 14), count: 3), spacing: 14) {
                ForEach(model.deck.accounts) { account in
                    AccountCard(account: account, deck: model.deck, enabled: accountEnabled(account),
                                updating: model.accountTogglesInFlight.contains(account.id),
                                manual: { manual = account }, setup: { editing = account })
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Next assignments").font(.system(size: 19, weight: .semibold))
                VStack(spacing: 0) {
                    ForEach(Role.allCases) { role in
                        let route = model.deck.assignment(role)
                        HStack(spacing: 12) {
                            Text(role.rawValue).fontWeight(.medium).frame(width: 165, alignment: .leading)
                            if let route {
                                ProviderGlyph(provider: route.account.provider, size: 25)
                                Text(route.account.name).frame(minWidth: 105, alignment: .leading)
                                Spacer()
                                Text(route.reason).foregroundStyle(muted)
                            } else {
                                Text("Waiting for a usable reading").foregroundStyle(muted)
                                Spacer()
                            }
                        }.font(.system(size: 12))
                        .padding(.horizontal, 15).frame(minHeight: 42)
                        if role != Role.allCases.last { Divider().overlay(rule) }
                    }
                }.background(panel, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule))
            }
        }
    }

    private var workspaceLanding: some View {
        VStack(spacing: 19) {
            Image(systemName: project.isEmpty ? "bubble.left.and.text.bubble.right" : "folder")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(mint)
                .frame(width: 64, height: 64)
                .background(mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 17))
                .accessibilityHidden(true)
            Text(project.isEmpty ? "Workspace" : (project as NSString).lastPathComponent)
                .font(.system(size: 30, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if !project.isEmpty && !model.demo {
                if projectSearching {
                    Label("Finding sessions across providers…", systemImage: "magnifyingglass")
                        .font(.subheadline).foregroundStyle(muted)
                } else if let result = selectedProjectSearch, !result.sessions.isEmpty {
                    let count = result.sessions.count
                    Text(count == 1 ? "1 session found" : "\(count) sessions found")
                        .font(.subheadline).foregroundStyle(muted)
                }
            }
            HStack(spacing: 9) {
                Button("New session", systemImage: "plus") { beginCompose() }
                    .buttonStyle(DeckPrimaryButton())
                Button("Coordinate", systemImage: "point.3.connected.trianglepath.dotted") { page = .coordinator }
            }
            if !showSessionHistory {
                Button("Show session history", systemImage: "sidebar.left") { showSessionHistory = true }
                    .buttonStyle(.link)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sessionHistory: some View {
        let accounts = model.deck.accounts
        let enabled = Set(accounts.filter(\.enabled).map(\.id))
        let cached = Sessions.distinct(
            (model.deck.recentSessions ?? [:]).values.flatMap { $0 }
        )
        let result = selectedProjectSearch
        let confirmed = Set(result?.sessions.map(\.id) ?? [])
        let recentByID = Dictionary(uniqueKeysWithValues: Sessions.distinct((result?.sessions ?? []) + cached).map { ($0.id, $0) })
        let bookmarks = model.deck.handoffs.reversed().compactMap { bookmark -> Handoff? in
            let identity = Sessions.identity(accountID: bookmark.account.id, reference: bookmark.sessionID)
            var row = bookmark
            if row.directory.isEmpty { row.directory = recentByID[identity]?.directory ?? "" }
            if let account = accounts.first(where: { $0.id == row.account.id }) { row.account = account }
            return matches(row.title, directory: row.directory, accountID: row.account.id,
                           confirmedProject: confirmed.contains(identity)) ? row : nil
        }
        let bookmarkIDs = Set(bookmarks.filter { !$0.sessionID.isEmpty }.map {
            Sessions.identity(accountID: $0.account.id, reference: $0.sessionID)
        })
        let recent = Sessions.grouped(recentByID.values.filter {
            enabled.contains($0.accountID) && !bookmarkIDs.contains($0.id)
                && matches($0.title, directory: $0.directory, accountID: $0.accountID,
                           confirmedProject: confirmed.contains($0.id) || ($0.workspaceDirectories ?? []).contains {
                               ProjectSessionSearch.includes($0, in: result?.folders ?? [project])
                           })
        })
        let byAccount = Dictionary(grouping: recent, by: \.latest.accountID)
        let issues = project.isEmpty ? model.deck.sessionErrors ?? [:] : result?.issues ?? [:]
        let accountsWithErrors = accounts.filter {
            $0.enabled && (sessionAccount.isEmpty || sessionAccount == $0.id) && issues[$0.id] != nil
        }
        let providers = sidebarOrder.sorted(Provider.allCases, in: sidebarGroup("providers"), by: \.rawValue)
            .filter { provider in accounts.contains { $0.provider == provider && byAccount[$0.id] != nil } }
        let orderedBookmarks = sidebarOrder.sorted(bookmarks, in: sidebarGroup("bookmarks"), by: \.sidebarID)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Sessions").font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { bookmark = true } label: { Image(systemName: "bookmark") }
                    .help("Bookmark a session link").accessibilityLabel("Bookmark link")
                Button {
                    if project.isEmpty { Task { await model.scan() } }
                    else { projectScan += 1 }
                } label: {
                    if project.isEmpty ? model.scanning : projectSearching { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .help("Scan for sessions").accessibilityLabel("Scan for sessions")
                .disabled(model.demo || (project.isEmpty ? model.scanning || model.refreshing : projectSearching))
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 6).padding(.bottom, 8)
            sessionFilters.padding(.horizontal, 4).padding(.bottom, 8)
            Divider().overlay(rule)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !bookmarks.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Label("Bookmarks and handoffs", systemImage: "bookmark")
                                .font(.caption.weight(.semibold)).foregroundStyle(muted)
                                .padding(.leading, 6).accessibilityAddTraits(.isHeader)
                            ForEach(orderedBookmarks) { session in
                                let item = reorderItem("bookmarks", id: session.sidebarID, siblings: orderedBookmarks.map(\.sidebarID))
                                sessionRow(session, recent: false, reorder: item)
                                    .modifier(SidebarReorderItem.Target(item: item))
                            }
                        }
                    }
                    ForEach(providers, id: \.self) { provider in
                        let providerAccounts = accounts.filter { $0.provider == provider && byAccount[$0.id] != nil }
                        let item = reorderItem("providers", id: provider.rawValue, siblings: providers.map(\.rawValue))
                        providerHistory(provider, accounts: providerAccounts, groups: byAccount, reorder: item)
                    }
                    if recent.isEmpty && bookmarks.isEmpty {
                        Text(model.demo ? "Switch to live data to find your sessions."
                             : projectSearching ? "Looking through provider history…" : "No matching sessions.")
                            .font(.caption).foregroundStyle(muted).padding(6)
                    }
                    if !project.isEmpty, let projectSearchIssue {
                        Text(projectSearchIssue).font(.caption).foregroundStyle(.orange).padding(6)
                    }
                    if let result, !result.limitedAccounts.isEmpty {
                        Text("Showing the matches found within each provider’s search limit.")
                            .font(.caption2).foregroundStyle(muted).padding(6)
                    }
                    if !accountsWithErrors.isEmpty {
                        DisclosureGroup("Provider scan details") {
                            ForEach(accountsWithErrors) { account in
                                if let problem = issues[account.id] {
                                    Text("\(account.name) · \(problem)").font(.caption).padding(.vertical, 3)
                                }
                            }
                        }.font(.caption).foregroundStyle(muted).padding(6)
                    }
                }
                .padding(.horizontal, 2).padding(.vertical, 8)
            }
        }
    }

    private var sidebarOrder: SidebarOrder {
        (try? JSONDecoder().decode(SidebarOrder.self, from: sidebarOrderData)) ?? SidebarOrder()
    }

    private func sidebarGroup(_ group: String) -> String {
        (model.remote.map { "host:" + $0.destination } ?? "local") + "/" + group
    }

    private func reorderItem(_ scope: String, id: String, siblings: [String]) -> SidebarReorderItem {
        let group = sidebarGroup(scope)
        return SidebarReorderItem(group: group, id: id, siblings: siblings) { source, target in
            var order = sidebarOrder
            if order.move(source, onto: target, in: group, visible: siblings),
               let encoded = try? JSONEncoder().encode(order) {
                sidebarOrderData = encoded
            }
        }
    }

    private func providerHistory(_ provider: Provider, accounts: [Account],
                                 groups: [String: [RecentSessionGroup]], reorder: SidebarReorderItem) -> some View {
        let expanded = Binding(
            get: { !collapsedProviders.contains(provider) },
            set: { if $0 { collapsedProviders.remove(provider) } else { collapsedProviders.insert(provider) } }
        )
        let hasMultipleAccounts = model.deck.accounts.filter { $0.provider == provider && $0.enabled }.count > 1
        return DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(accounts) { account in
                    let scope = "sessions/" + account.id
                    let rows = sidebarOrder.sorted(groups[account.id] ?? [], in: sidebarGroup(scope), by: \.sidebarID)
                    let expanded = expandedHistoryAccounts.contains(account.id)
                    let searching = !sessionSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let visible = Array(rows.prefix(expanded || searching ? rows.count : 4))
                    let siblings = visible.map(\.sidebarID)
                    VStack(alignment: .leading, spacing: 2) {
                        if hasMultipleAccounts {
                            Text(account.name).font(.caption2.weight(.semibold)).foregroundStyle(muted)
                                .padding(.leading, 7).accessibilityAddTraits(.isHeader)
                        }
                        ForEach(visible) { group in
                            let item = reorderItem(scope, id: group.sidebarID, siblings: siblings)
                            groupedSessionRows(group) { recent in
                                sessionRow(recentHandoff(recent, account: account), recent: true,
                                           reorder: recent.id == group.latest.id ? item : nil)
                            }
                            .modifier(SidebarReorderItem.Target(item: item))
                        }
                        if !searching && rows.count > 4 {
                            Button(expanded ? "Show fewer" : "Show \(rows.count - 4) more") {
                                if expanded { expandedHistoryAccounts.remove(account.id) }
                                else { expandedHistoryAccounts.insert(account.id) }
                            }
                            .buttonStyle(.link)
                            .font(.caption2)
                            .padding(.leading, 7).padding(.vertical, 2)
                            .help(account.name)
                        }
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: provider.icon).foregroundStyle(provider.tint)
                Text(provider.name).foregroundStyle(.primary)
                Spacer(minLength: 4)
                reorder.grip
            }
            .modifier(SidebarReorderItem.Target(item: reorder))
            .font(.caption.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, 4)
    }

    private var sessionFilters: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button { searchFocused = true } label: { Image(systemName: "magnifyingglass").foregroundStyle(muted) }
                    .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command).accessibilityLabel("Focus session search")
                TextField("Find a session", text: $sessionSearch)
                    .textFieldStyle(.plain).focused($searchFocused)
                if !sessionSearch.isEmpty {
                    Button { sessionSearch = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(muted) }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(.horizontal, 8).frame(height: 29)
                .background(ink, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(rule))
            HStack(spacing: 6) {
                Menu {
                    Button("All projects") { project = "" }
                    Divider()
                    ProjectChoices(deck: model.deck, selection: project) { project = $0.path }
                } label: {
                    Text(project.isEmpty ? "All projects" : (project as NSString).lastPathComponent).lineLimit(1)
                }
                .accessibilityLabel("Filter sessions by project")
                Picker("Filter sessions by account", selection: $sessionAccount) {
                    Text("All accounts").tag("")
                    ForEach(model.deck.accounts.filter(\.enabled)) { Text($0.name).tag($0.id) }
                }.labelsHidden()
            }.controlSize(.small)
        }
    }

    private func groupedSessionRows<Content: View>(_ group: RecentSessionGroup,
                                                    @ViewBuilder row: @escaping (RecentSession) -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            row(group.latest)
            if !group.earlier.isEmpty {
                DisclosureGroup(group.earlier.count == 1 ? "1 earlier session" : "\(group.earlier.count) earlier sessions") {
                    ForEach(group.earlier, content: row)
                }
                .font(.caption2)
                .foregroundStyle(muted)
                .padding(.leading, 9)
                .padding(.bottom, 3)
            }
        }
    }

    private func recentHandoff(_ recent: RecentSession, account: Account) -> Handoff {
        let bookmark = model.deck.handoffs.first { saved in
            guard saved.account.id == account.id, !saved.sessionID.isEmpty else { return false }
            return Sessions.identity(accountID: account.id, reference: saved.sessionID) == recent.id
        }
        var record = recent.handoff(for: account, reference: bookmark?.sessionID)
        record.isConversation = bookmark?.isConversation
        record.hostedConversationTurns = bookmark?.hostedConversationTurns
        if let bookmark {
            record.id = bookmark.id
            record.claudeBackgroundJob = bookmark.claudeBackgroundJob
        } else if let id = Self.providerThreadID(recent.reference) { record.id = id }
        return record
    }

    private static func providerThreadID(_ reference: String) -> UUID? {
        UUID(uuidString: URL(string: reference)?.lastPathComponent ?? reference)
    }

    private func matches(_ title: String, directory: String, accountID: String, confirmedProject: Bool = false) -> Bool {
        let term = sessionSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return (project.isEmpty || confirmedProject || ProjectSessionSearch.includes(directory, in: selectedProjectSearch?.folders ?? [project]))
            && (sessionAccount.isEmpty || accountID == sessionAccount)
            && (term.isEmpty || title.localizedCaseInsensitiveContains(term) || directory.localizedCaseInsensitiveContains(term))
    }

    private func sessionRow(_ session: Handoff, recent: Bool, reorder: SidebarReorderItem? = nil) -> some View {
        let folder = URL(fileURLWithPath: session.directory).lastPathComponent
        let projectName = project.isEmpty && !session.directory.isEmpty ? folder : nil
        let source = session.desktop ? "Desktop" : nil
        let metadata = recent ? [projectName, source] : [session.account.name, projectName, session.options?.model, session.options?.effort?.label]
        let selected = model.sessionPage.map {
            !$0.record.sessionID.isEmpty && Sessions.identity(accountID: $0.record.account.id, reference: $0.record.sessionID)
                == Sessions.identity(accountID: session.account.id, reference: session.sessionID)
        } ?? false
        return HStack(spacing: 2) {
            Button {
                if session.sessionID.isEmpty && session.desktop {
                    model.notice = "This is a desktop draft. Send it in the provider, then scan Sessions."
                    Task { await model.scan() }
                } else if session.sessionID.isEmpty { reference = session }
                else { openSession(session) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title).font(.system(size: 12, weight: selected ? .semibold : .medium)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(metadata.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if session.sessionID.isEmpty {
                            Text(session.desktop ? "Desktop draft" : "Add link or ID").foregroundStyle(mint)
                        } else {
                            Text(session.date, style: .relative).lineLimit(1)
                        }
                    }.font(.caption2).foregroundStyle(muted)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(WorkspaceRowButton(selected: selected))
            .help([session.title, session.account.name, session.directory, session.date.formatted()].filter { !$0.isEmpty }.joined(separator: " · "))
            .accessibilityHint(session.sessionID.isEmpty ? (session.desktop ? "Scan for the provider session" : "Add link or ID") : "Open in Turnspan")
            if let reorder { reorder.grip }
            Menu {
                Button("Handoff…") { beginCompose(from: session) }
                if !session.sessionID.isEmpty {
                    Button(model.remote != nil ? "Open on host" : session.account.provider == .muse ? "Open in Terminal" : "Open in provider") { model.reopen(session) }
                }
                if recent {
                    Button("Bookmark") {
                        model.save { deck in
                            let identity = Sessions.identity(accountID: session.account.id, reference: session.sessionID)
                            guard !deck.handoffs.contains(where: {
                                Sessions.identity(accountID: $0.account.id, reference: $0.sessionID) == identity
                            }) else { return }
                            deck.handoffs.append(session)
                        }
                    }
                    Button("Copy title") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.title, forType: .string)
                    }
                } else {
                    Button("Edit link or ID") { reference = session }
                    Button("Remove from Turnspan", role: .destructive) {
                        model.save { $0.handoffs.removeAll { $0.id == session.id } }
                    }
                }
            } label: { Image(systemName: "ellipsis").foregroundStyle(muted) }
                .menuStyle(.borderlessButton).fixedSize().padding(.trailing, 5)
                .accessibilityLabel("Actions for \(session.title)")
        }
    }

    var accounts: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                heading("Accounts", "Connect agent subscriptions and manage the profiles on \(model.hostName).")
                Spacer()
                Button("Discover installed") { Task { await model.discoverAccounts() } }
                    .disabled(model.demo)
                Menu {
                    ForEach(Provider.allCases, id: \.self) { provider in
                        let exists = model.deck.accounts.contains { $0.provider == provider }
                        Button(exists && provider.profileVariable != nil ? "Another \(provider.name) account" : provider.name) {
                            Task {
                                do { editing = try await model.host.call(.draftAccount(provider)) }
                                catch { model.problem = error.localizedDescription }
                            }
                        }.disabled(exists && provider.profileVariable == nil)
                    }
                } label: {
                    Label("Add account", systemImage: "plus")
                }.disabled(model.demo)
            }
            if model.deck.accounts.isEmpty {
                Label("Add an account or discover agents already installed on this Mac.", systemImage: "person.crop.circle.badge.plus")
                    .foregroundStyle(muted).padding(14)
            }
            ForEach(model.deck.accounts) { account in
                HStack(spacing: 12) {
                    ProviderGlyph(provider: account.provider)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.name).fontWeight(.semibold)
                        Text(model.deck.subscriptionLabel(for: account)).font(.caption).foregroundStyle(muted)
                        if model.deck.duplicateAccountIDs?.contains(account.id) == true {
                            Text("Uses an existing sign-in").font(.caption2).foregroundStyle(.orange)
                        } else if let plan = model.deck.detectedPlans?[account.id] {
                            Text("Detected from the signed-in CLI").font(.caption2).foregroundStyle(mint)
                                .help("Checked " + plan.checkedAt.formatted())
                        } else if !account.plan.isEmpty {
                            Text("Manual label").font(.caption2).foregroundStyle(muted)
                        }
                    }
                    Spacer()
                    Text("Stop at \(account.ceiling)%").monospacedDigit().foregroundStyle(muted)
                    Button("Enter usage") { manual = account }
                    Button("Edit") { editing = account }
                    Toggle("Enable \(account.name)", isOn: accountEnabled(account))
                        .labelsHidden().toggleStyle(.switch).tint(mint)
                        .disabled(model.accountTogglesInFlight.contains(account.id))
                }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 12))
            }
            Stepper("Refresh interval · \(model.deck.interval) minutes", value: Binding(get: { model.deck.interval }, set: { value in
                model.save { $0.interval = value }
            }), in: 15...720, step: 15).frame(maxWidth: 365)
        }
    }

    private func accountEnabled(_ account: Account) -> Binding<Bool> {
        Binding(get: {
            model.deck.accounts.first(where: { $0.id == account.id })?.enabled ?? false
        }, set: { model.setAccountEnabled($0, id: account.id) })
    }

    var routing: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Role preferences", "Adjust the order for each role. Headroom and burn rate can move a lower-ranked account up.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 265), spacing: 14)], spacing: 14) {
                ForEach(Role.allCases) { role in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(role.rawValue).font(.headline).padding(.bottom, 5)
                        let order = model.deck.order(for: role)
                        ForEach(Array(order.enumerated()), id: \.element) { index, id in
                            if let account = model.deck.accounts.first(where: { $0.id == id }) {
                                HStack {
                                    ProviderGlyph(provider: account.provider, size: 23)
                                    Text(account.name).foregroundStyle(account.enabled ? Color.primary : muted)
                                    Spacer()
                                    Button { move(id, role: role, by: -1) } label: { Image(systemName: "chevron.up") }
                                        .disabled(index == 0).accessibilityLabel("Raise \(account.name)")
                                    Button { move(id, role: role, by: 1) } label: { Image(systemName: "chevron.down") }
                                        .disabled(index == order.count - 1).accessibilityLabel("Lower \(account.name)")
                                }.font(.system(size: 12))
                            }
                        }
                    }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    func move(_ id: String, role: Role, by delta: Int) {
        model.save { deck in
            var order = deck.order(for: role)
            guard let index = order.firstIndex(of: id), order.indices.contains(index + delta) else { return }
            order.swapAt(index, index + delta)
            deck.preferences[role.rawValue] = order
        }
    }
}

func heading(_ title: String, _ subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.system(size: 30, weight: .bold, design: .default)).tracking(-0.65)
        Text(subtitle).font(.system(size: 13)).foregroundStyle(muted)
    }.frame(maxWidth: .infinity, alignment: .leading)
}

struct WorkspaceRowButton: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }

    private struct Row<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool
        @State private var hovering = false

        var body: some View {
            label
                .padding(.horizontal, 8).frame(minHeight: 29)
                .contentShape(Rectangle())
                .background(
                    selected ? mint.opacity(0.10) : (pressed || hovering ? Color.white.opacity(0.06) : .clear),
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .onHover { hovering = $0 }
        }
    }
}

struct ProviderGlyph: View {
    let provider: Provider
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: provider.icon)
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(provider.tint)
            .frame(width: size, height: size)
            .background(provider.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

struct AccountCard: View {
    let account: Account
    let deck: Deck
    @Binding var enabled: Bool
    let updating: Bool
    let manual: () -> Void
    let setup: () -> Void

    var body: some View {
        let reading = deck.latest(account.id)
        let issue = deck.errors[account.id]
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                ProviderGlyph(provider: account.provider)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(deck.subscriptionLabel(for: account))
                        .font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if account.enabled {
                    Button(action: manual) { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.plain).foregroundStyle(muted).help("Enter usage")
                }
            }
            if !account.enabled {
                Text("Disabled").font(.system(size: 19, weight: .semibold)).foregroundStyle(muted).padding(.top, 6)
            } else if let reading, let quota = reading.quotas.max(by: { $0.used < $1.used }) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(Int(100 - quota.used))%").font(.system(size: 32, weight: .semibold, design: .monospaced))
                    Text("left").font(.system(size: 11)).foregroundStyle(muted)
                    Spacer()
                    Text(quota.label).font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
                }
                GeometryReader { proxy in
                    Capsule().fill(rule).overlay(alignment: .leading) {
                        Capsule().fill(quota.used >= Double(account.ceiling) ? Color.orange : account.provider.tint)
                            .frame(width: proxy.size.width * quota.used / 100)
                    }
                }.frame(height: 5).accessibilityLabel("\(Int(quota.used)) percent used")
                HStack {
                    Text(quota.resets == nil ? "Reset unavailable" : "Reset \(countdown(quota.resets))")
                    Spacer()
                    if let rate = deck.burn(account.id, quota: quota) {
                        Text("+\(rate, specifier: "%.1f") pp/h")
                    }
                }.font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                if reading.quotas.count > 1 {
                    DisclosureGroup("All quota windows") {
                        ForEach(reading.quotas) { quota in
                            HStack {
                                Text(quota.label)
                                Spacer()
                                Text("\(Int(quota.used))% · \(countdown(quota.resets))")
                            }.padding(.top, 4)
                        }
                    }.font(.caption2).foregroundStyle(muted)
                }
                Text(reading.source + " · " + reading.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(muted)
            } else {
                Text("Awaiting usage").font(.system(size: 19, weight: .semibold)).padding(.top, 6)
            }
            if account.enabled, let issue {
                Text(issue).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                if account.provider == .claude && reading == nil {
                    Button("Check Claude setup", action: setup).buttonStyle(.link).font(.caption)
                }
            }
            Spacer(minLength: 0)
            Divider().overlay(rule)
            Toggle("Use account", isOn: $enabled)
                .font(.caption)
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(mint)
                .disabled(updating)
                .help("Include \(account.name) in usage checks and routing on this host")
                .accessibilityLabel("Enable \(account.name)")
        }.padding(15).frame(minHeight: 167)
            .background(panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule))
    }
}

struct DeckPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isEnabled ? ink : muted)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(isEnabled ? mint.opacity(configuration.isPressed ? 0.75 : 1) : rule,
                        in: RoundedRectangle(cornerRadius: 8))
    }
}
