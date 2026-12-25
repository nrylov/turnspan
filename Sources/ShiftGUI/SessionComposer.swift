import AppKit
import ImageIO
import ShiftCore
import SwiftUI
import UniformTypeIdentifiers

struct SessionImage: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let data: Data

    var base64: String { data.base64EncodedString() }

    init(file: URL) throws {
        name = file.lastPathComponent
        let accessed = file.startAccessingSecurityScopedResource()
        defer { if accessed { file.stopAccessingSecurityScopedResource() } }
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1400
              ] as CFDictionary) else {
            throw DeckError("Choose an image under 32 MB.")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw DeckError("Couldn’t prepare this image.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= 750_000 else {
            throw DeckError("This image is too large to attach.")
        }
        data = output as Data
    }
}

struct SessionComposer: View {
    let session: Handoff
    private var provider: String { session.account.provider.name }
    @Binding var draft: String
    @Binding var images: [SessionImage]
    let canAttachImages: Bool
    let running: Bool
    let submitting: Bool
    var queueLabel: String?
    var stop: (() -> Void)?
    var steer: (() -> Void)?
    var compact: (() -> Void)?
    let send: () -> Void
    @State private var attachmentError: String?

    private var hasInput: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !images.isEmpty {
                HStack(spacing: 7) {
                    ForEach(images) { image in
                        HStack(spacing: 5) {
                            Image(systemName: "photo")
                            Text(image.name).lineLimit(1).help(image.name)
                            Button { images.removeAll { $0.id == image.id } } label: {
                                Image(systemName: "xmark.circle.fill")
                            }.buttonStyle(.plain).accessibilityLabel("Remove \(image.name)")
                        }.font(.caption).padding(6).background(panel, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            if let attachmentError { Text(attachmentError).font(.caption).foregroundStyle(.orange) }
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("Message \(provider)…").font(.body).foregroundStyle(muted)
                        .padding(.leading, 5).padding(.top, 1).allowsHitTesting(false).accessibilityHidden(true)
                }
                TextEditor(text: $draft)
                    .font(.body).scrollContentBackground(.hidden)
                    .accessibilityLabel("Message \(provider)")
            }
                .frame(minHeight: 58, idealHeight: 74, maxHeight: 112)

            HStack(spacing: 8) {
                ComposerCommandPicker(provider: session.account.provider, conversation: session.isConversation == true,
                                      draft: $draft, compact: running ? nil : compact)
                if canAttachImages {
                    Button { attach() } label: { Label("Attach image", systemImage: "paperclip") }
                        .buttonStyle(.borderless).foregroundStyle(muted)
                        .disabled(images.count >= 3 || submitting)
                }
                Spacer()
                if running, let stop { Button("Stop", action: stop) }
                if running, let steer {
                    Button("Steer") { submit(steer) }.disabled(submitting || !hasInput)
                }
                Button(running ? queueLabel ?? "Send" : "Send") { submit(send) }
                    .buttonStyle(DeckPrimaryButton()).keyboardShortcut(.return, modifiers: .command)
                    .disabled(submitting || !hasInput || (running && queueLabel == nil))
            }
        }
        .padding(11)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule).allowsHitTesting(false))
        .frame(maxWidth: 800)
        .frame(maxWidth: .infinity)
    }

    private func submit(_ action: () -> Void) {
        if let command = SessionCommand.resolve(draft, session: session) {
            switch command.kind {
            case .prompt: draft = command.prompt ?? draft
            case .compact where compact != nil && !running && SessionCommand.query(draft) == command.name:
                draft = ""
                compact?()
                return
            case .native, .compact:
                attachmentError = "Use \(command.name) in the provider app or CLI."
                return
            }
        }
        attachmentError = nil
        action()
    }

    private func attach() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        attachmentError = nil
        for file in picker.urls.prefix(max(0, 3 - images.count)) {
            do {
                let item = try SessionImage(file: file)
                guard images.reduce(item.data.count, { $0 + $1.data.count }) <= 1_500_000 else {
                    throw DeckError("Use smaller images or remove an attachment before adding another.")
                }
                images.append(item)
            } catch { attachmentError = error.localizedDescription }
        }
    }
}
