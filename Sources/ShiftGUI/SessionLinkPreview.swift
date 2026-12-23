import AppKit
import QuickLookUI
import ShiftCore
import SwiftUI
import WebKit

struct SessionLinkPreview: ViewModifier {
    let host: HostAccess
    let workspace: String
    @State private var history: [PreviewTarget] = []

    func body(content: Content) -> some View {
        GeometryReader { bounds in
            let split = bounds.size.width >= 850
            let width = split ? min(570, bounds.size.width * 0.46) : bounds.size.width
            HStack(spacing: 0) {
                content
                    .environment(\.openURL, OpenURLAction { open($0, directory: workspace) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(!split && !history.isEmpty)
                if split && !history.isEmpty { Color.clear.frame(width: width) }
            }
            .overlay(alignment: .trailing) {
                if let target = history.last {
                    LinkPreviewPanel(target: target, host: host, back: history.count > 1 ? { history.removeLast() } : nil,
                                     close: { history.removeAll() }, open: open)
                        .id(target)
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        .background(rail)
                        .overlay(alignment: .leading) { if split { Rectangle().fill(rule).frame(width: 1) } }
                }
            }
        }
    }

    private func open(_ url: URL, directory: String) -> OpenURLAction.Result {
        guard let target = PreviewTarget(url: url, workspace: directory) else { return .discarded }
        if history.last != target { history.append(target) }
        return .handled
    }
}

private struct LinkPreviewPanel: View {
    let target: PreviewTarget
    let host: HostAccess
    let back: (() -> Void)?
    let close: () -> Void
    let open: (URL, String) -> OpenURLAction.Result
    @State private var file: PreviewFile?
    @State private var document: PreviewCopy?
    @State private var error: String?
    @State private var loading = true
    @State private var reload = 0
    @State private var showEntireFile = false
    @State private var loadedURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let back {
                    Button(action: back) { Image(systemName: "chevron.left") }
                        .help("Back in preview").accessibilityLabel("Back in preview")
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(location).font(.caption).foregroundStyle(muted)
                        .lineLimit(1).truncationMode(.middle).help(location)
                }
                Spacer(minLength: 4)
                if case .web(let url) = target {
                    Button {
                        NSWorkspace.shared.open(loadedURL.flatMap { PreviewTarget.isWebURL($0) ? $0 : nil } ?? url)
                    } label: { Image(systemName: "arrow.up.right.square") }
                    .help("Open in browser").accessibilityLabel("Open in browser")
                } else if case .file(let path, _) = target, file != nil, host.remote == nil {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: { Image(systemName: "folder") }
                    .help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .help("Close preview").accessibilityLabel("Close preview")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 15).padding(.vertical, 12)
            Divider()
            ZStack {
                switch target {
                case .web(let url):
                    WebLinkPreview(url: url, loading: $loading, error: $error, loadedURL: $loadedURL,
                                   follow: { _ = open($0, "") })
                        .id(reload)
                case .file(let path, let line):
                    if let document {
                        DocumentQuickLook(url: document.url)
                    } else if let file, let text = String(data: file.data, encoding: .utf8) {
                        let directory = (path as NSString).deletingLastPathComponent
                        textPreview(text, markdown: file.kind == .markdown, line: line)
                            .environment(\.openURL, OpenURLAction { open($0, directory) })
                    }
                }
                if loading || error != nil {
                    VStack(spacing: 13) {
                        if let error {
                            Label("Preview unavailable", systemImage: "doc.badge.ellipsis").font(.headline)
                            Text(error).font(.caption).foregroundStyle(muted).multilineTextAlignment(.center)
                            Button("Retry") {
                                self.error = nil
                                loading = true
                                reload += 1
                            }
                        } else {
                            ProgressView("Loading preview…").controlSize(.small)
                        }
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(rail)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: reload) {
            guard case .file(let path, _) = target else { return }
            error = nil
            loading = true
            do {
                let result: PreviewFile = try await host.call(.previewFile(path))
                try Task.checkCancellation()
                document = result.kind == .document ? try PreviewCopy(file: result) : nil
                file = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private var title: String {
        switch target {
        case .web(let url): (loadedURL ?? url).host() ?? "Webpage"
        case .file(let path, _): (path as NSString).lastPathComponent
        }
    }

    private var location: String {
        switch target {
        case .web(let url): (loadedURL ?? url).absoluteString
        case .file(let path, _): [host.remote?.destination, path].compactMap { $0 }.joined(separator: " · ")
        }
    }

    @ViewBuilder private func textPreview(_ text: String, markdown: Bool, line: Int?) -> some View {
        if let line, !showEntireFile {
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
            let start = max(1, min(line, lines.count) - 10)
            let end = min(lines.count, min(line, lines.count) + 20)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(line <= lines.count ? "Line \(line)" : "Line \(line) is past the end of this file")
                        .font(.caption.weight(.semibold)).foregroundStyle(muted)
                    Spacer()
                    Button("Show full file") { showEntireFile = true }.buttonStyle(.link)
                }
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(start...end, id: \.self) { number in
                            Text("\(number)  \(lines[number - 1])").textSelection(.enabled)
                                .foregroundStyle(number == line ? mint : .primary)
                        }
                    }.font(.system(.callout, design: .monospaced))
                }
            }.padding(16)
        } else {
            ScrollView {
                if markdown { ChatMarkdown(source: text).padding(18) }
                else {
                    Text(ChatLinks.detect(in: AttributedString(text)))
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
            }
        }
    }
}

private final class PreviewCopy {
    let url: URL
    private let directory: URL

    init(file: PreviewFile) throws {
        guard !file.name.isEmpty, file.name != ".", file.name != "..",
              file.name == (file.name as NSString).lastPathComponent else { throw DeckError("Invalid preview file name.") }
        directory = FileManager.default.temporaryDirectory.appending(path: "Turnspan-preview-" + UUID().uuidString)
        url = directory.appending(path: file.name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try file.data.write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private struct DocumentQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSTextField(labelWithString: "Quick Look is unavailable.")
        }
        view.autostarts = true
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}

private struct WebLinkPreview: NSViewRepresentable {
    let url: URL
    @Binding var loading: Bool
    @Binding var error: String?
    @Binding var loadedURL: URL?
    let follow: (URL) -> Void

    func makeCoordinator() -> Navigator { Navigator(preview: self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url, timeoutInterval: 25))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.preview = self
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Navigator) {
        view.navigationDelegate = nil
        view.stopLoading()
    }

    final class Navigator: NSObject, WKNavigationDelegate {
        var preview: WebLinkPreview
        init(preview: WebLinkPreview) { self.preview = preview }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, PreviewTarget.isWebURL(url) else { return .cancel }
            if action.navigationType == .linkActivated {
                preview.follow(url)
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if !response.canShowMIMEType {
                if response.isForMainFrame { failed("Open this file in your browser to view or download it.") }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            preview.loadedURL = webView.url
            preview.loading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failed(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failed(error.localizedDescription) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failed("The webpage closed while loading.")
        }

        private func failed(_ message: String) {
            preview.error = message
            preview.loading = false
        }
    }
}
