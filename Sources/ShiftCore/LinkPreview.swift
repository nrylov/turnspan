import Darwin
import Foundation
import UniformTypeIdentifiers

public enum PreviewTarget: Hashable, Sendable {
    case web(URL)
    case file(path: String, line: Int?)

    public init?(url: URL, workspace: String) {
        if Self.isWebURL(url) {
            self = .web(url)
            return
        }
        let reference = url.relativeString
        let address = reference.wholeMatch(of: #/[A-Za-z0-9_.-]+\.[A-Za-z0-9]+:[1-9][0-9]*(?::[0-9]+)?/#)
            .flatMap { _ in URL(string: "./" + reference) } ?? url
        guard let parts = URLComponents(url: address, resolvingAgainstBaseURL: false),
              parts.scheme == nil || parts.scheme?.lowercased() == "file",
              parts.host == nil || parts.scheme?.lowercased() == "file" && ["", "localhost"].contains(parts.host?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil,
              !parts.path.isEmpty, !parts.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }

        var path = parts.path
        var line: Int?
        if let fragment = parts.fragment, let match = fragment.wholeMatch(of: #/L([1-9][0-9]*)(?:-L?[1-9][0-9]*)?/#) {
            line = Int(match.output.1)
        }
        if let match = path.firstMatch(of: #/:([1-9][0-9]*)(?::[0-9]+)?$/#) {
            line = line ?? Int(match.output.1)
            path.removeSubrange(match.range)
        }
        if !path.hasPrefix("/") {
            guard parts.scheme == nil, workspace.hasPrefix("/") else { return nil }
            path = (workspace as NSString).appendingPathComponent(path)
        }
        self = .file(path: URL(fileURLWithPath: path).standardizedFileURL.path, line: line)
    }

    public static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else { return false }
        return true
    }
}

public struct PreviewFile: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case markdown, text, document }

    public let name: String
    public let kind: Kind
    public let data: Data

    static func read(_ path: String) throws -> PreviewFile {
        let url = try validatedURL(path)
        let ext = url.pathExtension.lowercased()
        let documentTypes: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "rtf",
                                          "docx", "pptx", "xlsx", "pages", "key", "numbers", "odt", "ods", "odp"]
        let sourceTypes: Set<String> = ["ts", "tsx", "jsx", "json", "jsonl", "yaml", "yml", "toml", "sql", "sh", "log"]
        let kind: Kind
        if ["md", "markdown", "mdown"].contains(ext) { kind = .markdown }
        else if documentTypes.contains(ext) { kind = .document }
        else if ext.isEmpty || sourceTypes.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .text) == true { kind = .text }
        else { throw DeckError("Turnspan can preview text, images, PDFs, and common office documents.") }

        let limit = kind == .document ? 12 * 1024 * 1024 : 512 * 1024
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw DeckError("The file couldn’t be opened on the selected Mac.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var details = stat()
        guard fstat(descriptor, &details) == 0, details.st_mode & S_IFMT == S_IFREG else {
            throw DeckError("This link no longer points to a regular file.")
        }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else {
            throw DeckError(kind == .document ? "This file exceeds the 12 MB preview limit." : "This text file exceeds the 512 KB preview limit.")
        }
        if kind != .document && (String(data: data, encoding: .utf8) == nil || data.contains(0)) {
            throw DeckError("This file could not be read as UTF-8 text.")
        }
        return PreviewFile(name: url.lastPathComponent, kind: kind, data: data)
    }

    private static func validatedURL(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw DeckError("This link does not identify a file on the selected Mac.")
        }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw DeckError("This file is unavailable on the selected Mac.")
        }
        return url
    }
}
