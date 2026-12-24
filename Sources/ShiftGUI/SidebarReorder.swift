import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarReorderItem {
    private struct Payload: Codable {
        let group: String
        let id: String
    }

    private static let type = UTType(exportedAs: "io.github.nrylov.turnspan.sidebar-order")
    let group: String
    let id: String
    let siblings: [String]
    let move: (String, String) -> Void

    private var preceding: String? {
        guard let index = siblings.firstIndex(of: id), index > 0 else { return nil }
        return siblings[index - 1]
    }

    private var following: String? {
        guard let index = siblings.firstIndex(of: id), index + 1 < siblings.count else { return nil }
        return siblings[index + 1]
    }

    var grip: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(muted.opacity(0.76))
            .frame(width: 20, height: 22)
            .contentShape(Rectangle())
            .onDrag { itemProvider() }
            .help("Drag to reorder")
            .accessibilityLabel("Reorder")
            .accessibilityActions {
                if let preceding { Button("Move up") { move(id, preceding) } }
                if let following { Button("Move down") { move(id, following) } }
            }
            .contextMenu {
                if let preceding { Button("Move Up") { move(id, preceding) } }
                if let following { Button("Move Down") { move(id, following) } }
            }
    }

    private func itemProvider() -> NSItemProvider {
        let data = (try? JSONEncoder().encode(Payload(group: group, id: id))) ?? Data()
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    func receive(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: Self.type.identifier) { data, _ in
            guard let data, let payload = try? JSONDecoder().decode(Payload.self, from: data),
                  payload.group == group, siblings.contains(payload.id), payload.id != id else { return }
            DispatchQueue.main.async { move(payload.id, id) }
        }
        return true
    }

    struct Target: ViewModifier {
        let item: SidebarReorderItem
        @State private var targeted = false

        func body(content: Content) -> some View {
            content
                .overlay {
                    if targeted {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(mint.opacity(0.8), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [SidebarReorderItem.type], isTargeted: $targeted, perform: item.receive)
        }
    }
}
