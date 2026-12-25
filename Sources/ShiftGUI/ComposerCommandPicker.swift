import AppKit
import ShiftCore
import SwiftUI

struct ComposerCommandPicker: View {
    let provider: Provider
    let conversation: Bool
    @Binding var draft: String
    var compact: (() -> Void)?
    @State private var showing = false
    @State private var dismissedQuery: String?
    @State private var copiedCommand: String?

    private var query: String? { SessionCommand.query(draft) }

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "command")
                .foregroundStyle(muted)
        }
        .buttonStyle(.borderless)
        .help("Commands for \(provider.name)")
        .accessibilityLabel("Commands for \(provider.name)")
        .popover(isPresented: Binding(get: { showing || (query != nil && query != dismissedQuery) }, set: { value in
            showing = value
            if !value { dismissedQuery = query }
        }), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(provider.name) commands").font(.headline).padding(.bottom, 5)
                let matches = SessionCommand.list(for: provider, conversation: conversation)
                    .filter { command in query.map { command.name.hasPrefix($0) } ?? true }
                if matches.isEmpty { Text("No matching suggestions").foregroundStyle(muted) }
                ForEach(matches) { command in
                    Button {
                        switch command.kind {
                        case .prompt:
                            draft = command.prompt ?? draft
                        case .compact where compact != nil:
                            if query != nil { draft = "" }
                            compact?()
                        case .native, .compact:
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command.name, forType: .string)
                            copiedCommand = command.name
                            if query != nil { draft = "" }
                        }
                        dismissedQuery = query
                        showing = false
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(command.name).font(.system(.body, design: .monospaced))
                            Text(command.detail + " · " + destination(command.kind))
                                .font(.caption).foregroundStyle(muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                    }.buttonStyle(.plain)
                }
                if let copiedCommand {
                    Text("Copied \(copiedCommand) for the provider app or CLI.").font(.caption).foregroundStyle(muted)
                }
            }.padding(13).frame(width: 300)
        }
    }

    private func destination(_ kind: SessionCommand.Kind) -> String {
        switch kind {
        case .prompt: "Insert prompt"
        case .compact where compact != nil: "Run in Turnspan"
        case .native, .compact: "Copy for provider"
        }
    }
}
