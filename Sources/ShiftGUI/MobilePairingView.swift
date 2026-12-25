import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ShiftCore
import SwiftUI

struct MobilePairingView: View {
    let host: HostAccess
    let hostName: String
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var invite: MobilePairingInvite?
    @State private var fingerprint: String?
    @State private var issue: String?
    @State private var working = false
    @State private var approved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Pair a phone", "Connect Turnspan Mobile to \(hostName).")
            if approved {
                Label("Phone approved", systemImage: "checkmark.circle.fill").foregroundStyle(mint)
                Text("Turnspan Mobile will finish connecting on your phone.").foregroundStyle(muted)
            } else if let invite {
                VStack(spacing: 12) {
                    if let image = qr(invite.code) {
                        Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
                            .frame(width: 248, height: 248).padding(14)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Pairing QR code")
                    }
                    Text("On your phone, tap Pair a Mac and scan this code.").font(.callout)
                    Text(invite.host + " · expires " + invite.expires.formatted(date: .omitted, time: .shortened))
                        .font(.caption).foregroundStyle(muted)
                }.frame(maxWidth: .infinity)
                if let fingerprint {
                    Text("Confirm the fingerprint ends in \(fingerprint.suffix(8)) on both devices.").font(.callout)
                } else if issue == nil {
                    ProgressView("Waiting for your phone…").controlSize(.small)
                }
            } else {
                Text("Put both devices on Tailscale and enable Remote Login for your Mac user.").foregroundStyle(muted)
                TextField("Mac address (automatic)", text: $address).textFieldStyle(.roundedBorder)
                Text("Enter the Mac’s Tailscale name or IP if automatic detection picks the wrong address.")
                    .font(.caption).foregroundStyle(muted)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button(approved ? "Done" : "Cancel") { dismiss() }.disabled(working)
                Spacer()
                if !approved, invite != nil {
                    Button("Start over") { Task { await reset() } }.disabled(working)
                    Button("Approve phone") { Task { await approve() } }
                        .buttonStyle(DeckPrimaryButton()).disabled(working || fingerprint == nil)
                } else if !approved {
                    Button(working ? "Creating…" : "Show pairing code") { Task { await create() } }
                        .buttonStyle(DeckPrimaryButton()).disabled(working)
                }
            }
        }.padding(22).frame(width: 445)
            .interactiveDismissDisabled(working)
            .task(id: invite?.id) {
                guard let invite else { return }
                while !Task.isCancelled && !approved {
                    do {
                        let status: MobilePairingStatus = try await host.call(.mobilePairStatus(invite.id))
                        guard !Task.isCancelled, !approved else { return }
                        fingerprint = status.fingerprint
                        try await Task.sleep(for: .seconds(2))
                    } catch {
                        if !Task.isCancelled && !approved {
                            fingerprint = nil
                            issue = error.localizedDescription
                        }
                        return
                    }
                }
            }
            .onDisappear {
                if !approved, let id = invite?.id { Task { try? await host.perform(.mobilePairCancel(id)) } }
            }
    }

    private func qr(_ code: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
              let bitmap = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: bitmap, size: .zero)
    }

    private func create() async {
        working = true
        issue = nil
        defer { working = false }
        do { invite = try await host.call(.mobilePairInvite(address)) }
        catch { issue = error.localizedDescription }
    }

    private func reset() async {
        if let id = invite?.id { try? await host.perform(.mobilePairCancel(id)) }
        invite = nil
        fingerprint = nil
        issue = nil
    }

    private func approve() async {
        guard let id = invite?.id else { return }
        working = true
        issue = nil
        defer { working = false }
        do {
            try await host.perform(.mobilePairApprove(id))
            approved = true
            invite = nil
        } catch { issue = error.localizedDescription }
    }
}
