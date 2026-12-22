import AppKit
import ShiftCore
import SwiftUI

struct ProjectInput: View {
    @ObservedObject var model: Dashboard
    @Binding var path: String
    var compact = false
    @State private var browsing = false

    var body: some View {
        Group {
            if compact {
                Menu(content: projectActions) {
                    Label(path.isEmpty ? "Choose project" : (path as NSString).lastPathComponent, systemImage: "folder")
                        .lineLimit(1)
                }
                .fixedSize()
                .help(path.isEmpty ? "Choose a folder on \(model.hostName)" : path)
            } else {
                HStack(spacing: 7) {
                    TextField("Project folder on \(model.hostName)", text: $path)
                        .textFieldStyle(.roundedBorder).help(path)
                    Menu("Projects", content: projectActions).fixedSize()
                }
            }
        }
        .modifier(ProjectBrowser(model: model, initialPath: path, presented: $browsing) { path = $0.path })
    }

    @ViewBuilder private func projectActions() -> some View {
        ProjectChoices(deck: model.deck, selection: path) { path = $0.path }
        if !(model.deck.addedProjects ?? []).isEmpty || !model.deck.recentProjects.isEmpty { Divider() }
        if !path.isEmpty && !(model.deck.addedProjects ?? []).contains(where: { $0.path == path }) {
            Button("Add Current Folder to Projects", systemImage: "pin") {
                model.addProject(path) { path = $0.path }
            }
        }
        Button("Add Project…", systemImage: "folder.badge.plus") { browsing = true }
    }
}

struct ProjectChoices: View {
    let deck: Deck
    let selection: String
    let select: (WorkspaceProject) -> Void

    var body: some View {
        let projects = deck.addedProjects ?? []
        let recent = deck.recentProjects
        let nameCounts = Dictionary(grouping: projects, by: \.name).mapValues(\.count)
        ForEach(projects) { project in
            choice(project, qualified: nameCounts[project.name, default: 0] > 1)
        }
        if !recent.isEmpty {
            Menu("Recent Folders") {
                ForEach(recent.prefix(30)) { project in choice(project, qualified: true) }
            }
        }
    }

    private func choice(_ project: WorkspaceProject, qualified: Bool) -> some View {
        let parent = (project.path as NSString).deletingLastPathComponent
        let title = qualified ? project.name + "  ·  " + (parent as NSString).abbreviatingWithTildeInPath : project.name
        return Button {
            select(project)
        } label: {
            Label(title, systemImage: project.path == selection ? "checkmark" : "folder")
        }
    }
}

struct ProjectBrowser: ViewModifier {
    @ObservedObject var model: Dashboard
    let initialPath: String
    @Binding var presented: Bool
    let didAdd: (WorkspaceProject) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: presented) { _, isPresented in
                guard isPresented, model.remote == nil else { return }
                presented = false
                let picker = NSOpenPanel()
                picker.prompt = "Add Project"
                picker.canChooseDirectories = true
                picker.canChooseFiles = false
                if !initialPath.isEmpty { picker.directoryURL = URL(fileURLWithPath: initialPath, isDirectory: true) }
                if picker.runModal() == .OK, let folder = picker.url {
                    model.addProject(folder.path, didAdd: didAdd)
                }
            }
            .sheet(isPresented: model.remote == nil ? .constant(false) : $presented) {
                HostFilePicker(host: model.host, hostName: model.hostName, initialPath: initialPath, mode: .directory) { folder in
                    model.addProject(folder, didAdd: didAdd)
                }
            }
    }
}

struct HostFilePicker: View {
    enum Mode { case directory, markdown, application }

    let host: HostAccess
    let hostName: String
    let initialPath: String
    let mode: Mode
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folder: HostFolder?
    @State private var target = ""
    @State private var path = ""
    @State private var selected: String?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Browse \(hostName)", mode == .directory ? "Choose a workspace folder." : "Choose a file on the host.")
            HStack {
                Button("Parent", systemImage: "arrow.up") { if let parent = folder?.parent { target = parent } }
                    .disabled(folder?.parent == nil)
                TextField("Folder path", text: $path).textFieldStyle(.roundedBorder)
                    .onSubmit { target = path }
                Button("Go") { target = path }
            }
            if let problem { Text(problem).foregroundStyle(.orange).font(.caption) }
            List(selection: $selected) {
                ForEach(folder?.entries.filter { $0.directory || mode == .markdown && canChoose($0) } ?? []) { entry in
                    Label(entry.name, systemImage: entry.directory ? "folder" : "doc.text")
                        .tag(entry.path)
                        .onTapGesture(count: 2) {
                            if mode != .directory && canChoose(entry) { finish(entry.path) }
                            else if entry.directory { target = entry.path }
                        }
                }
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                if let selectedEntry, selectedEntry.directory && !(mode == .application && canChoose(selectedEntry)) {
                    Button("Open Folder") { target = selectedEntry.path }
                }
                Button(mode == .directory ? "Choose Folder" : "Choose") {
                    if let result { finish(result) }
                }.buttonStyle(DeckPrimaryButton()).disabled(result == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 530)
        .background(rail)
        .onAppear { target = initialPath }
        .task(id: target) { await loadFolder() }
    }

    private var selectedEntry: HostFolder.Entry? { folder?.entries.first { $0.path == selected } }
    private var result: String? {
        if let selectedEntry, canChoose(selectedEntry) { return selectedEntry.path }
        return mode == .directory ? folder?.path : nil
    }

    private func canChoose(_ entry: HostFolder.Entry) -> Bool {
        switch mode {
        case .directory: entry.directory && !entry.path.hasSuffix(".app")
        case .markdown: !entry.directory && ["md", "markdown", "txt"].contains(URL(fileURLWithPath: entry.path).pathExtension.lowercased())
        case .application: entry.directory && entry.path.hasSuffix(".app")
        }
    }

    private func loadFolder() async {
        do {
            let next: HostFolder = try await host.call(.folder(target))
            guard !Task.isCancelled else { return }
            folder = next
            path = next.path
            selected = nil
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }

    private func finish(_ path: String) {
        choose(path)
        dismiss()
    }
}
