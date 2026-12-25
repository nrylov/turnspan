import CryptoKit
import Darwin
import Foundation

public struct MobilePairingInvite: Codable, Sendable {
    public let id: UUID
    public let host: String
    public let code: String
    public let expires: Date
}

public struct MobilePairingStatus: Codable, Sendable {
    public let fingerprint: String?
}

struct MobilePairing {
    struct Pending: Codable {
        let id: UUID
        let expires: Date
        let helper: String
        var phoneKey: String?
        var approved: Bool?
    }

    let store: Store
    let home: URL
    init(store: Store, home: URL = .homeDirectory) { self.store = store; self.home = home }
    private var file: URL { store.directory.appending(path: "mobile-pairing.json") }

    func invite(host override: String) throws -> MobilePairingInvite {
        let host = override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address() : override.trimmingCharacters(in: .whitespacesAndNewlines)
        guard host.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9.\-]{0,252}/#) != nil else {
            throw DeckError("Enter the Mac’s Tailscale name or IPv4 address.")
        }
        let fingerprintOutput = try? Commands.run("/usr/bin/ssh-keygen", ["-lf", "/etc/ssh/ssh_host_ed25519_key.pub"],
                                                 account: .standard(.codex), timeout: 3)
        guard let fingerprint = fingerprintOutput?.split(whereSeparator: \.isWhitespace).dropFirst().first,
              fingerprint.hasPrefix("SHA256:") else { throw DeckError("Enable Remote Login on the Mac before pairing.") }
        let helper = try executable()
        let id = UUID()
        let expires = Date.now.addingTimeInterval(5 * 60)
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let key = scratch.appending(path: "invitation")
        _ = try Commands.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", key.path],
                             account: .standard(.codex), timeout: 5)
        let publicParts = try String(contentsOf: key.appendingPathExtension("pub"), encoding: .utf8).split(whereSeparator: \.isWhitespace)
        guard publicParts.count >= 2, Self.validKey(String(publicParts[1])) else { throw DeckError("Could not generate an invitation.") }
        let identity = try String(contentsOf: key, encoding: .utf8)
        let payload: [String: Any] = ["host": host, "username": NSUserName(), "fingerprint": String(fingerprint),
                                      "identity": identity, "expires": Int(expires.timeIntervalSince1970)]
        let code = "turnspan-pair-v1:" + (try JSONSerialization.data(withJSONObject: payload)).base64EncodedString()
        try locked {
            let pending = Pending(id: id, expires: expires, helper: helper)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .gmt
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            let line = Self.keyLine(helper: helper, arguments: "pair-host " + id.uuidString,
                                    publicKey: String(publicParts[1]), comment: "turnspan-pair-" + id.uuidString,
                                    expiry: formatter.string(from: expires))
            try updateKeys { lines in
                lines.removeAll(where: Self.invitationLine)
                lines.append(line)
            }
            do { try JSONEncoder().encode(pending).write(to: file, options: .atomic) }
            catch {
                try? updateKeys { $0.removeAll(where: Self.invitationLine) }
                throw error
            }
        }
        return MobilePairingInvite(id: id, host: host, code: code, expires: expires)
    }

    func status(_ id: UUID) throws -> MobilePairingStatus {
        try locked {
            let pending = try active(id)
            let digest = pending.phoneKey.flatMap { Data(base64Encoded: $0) }.map { key in
                Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
            }
            return MobilePairingStatus(fingerprint: digest.map { "SHA256:" + $0 })
        }
    }

    @discardableResult
    func request(_ id: UUID, key: String) throws -> Bool {
        guard Self.validKey(key) else { throw DeckError("The phone sent an invalid public key.") }
        return try locked {
            var pending = try active(id)
            guard pending.phoneKey == nil || pending.phoneKey == key else {
                throw DeckError("This code already has a pairing request. Generate a new code on the Mac.")
            }
            if pending.phoneKey == nil {
                pending.phoneKey = key
                try JSONEncoder().encode(pending).write(to: file, options: .atomic)
            }
            return pending.approved == true
        }
    }

    func approve(_ id: UUID) throws {
        try locked {
            var pending = try active(id)
            guard let key = pending.phoneKey else { throw DeckError("Scan the code on the phone first.") }
            try updateKeys { lines in
                if !lines.contains(where: { Self.managedPhoneLine($0) && $0.hasSuffix(" ssh-ed25519 \(key) turnspan-paired-phone") }) {
                    lines.append(Self.keyLine(helper: pending.helper, arguments: "mobile-host",
                                              publicKey: key, comment: "turnspan-paired-phone"))
                }
            }
            pending.approved = true
            try JSONEncoder().encode(pending).write(to: file, options: .atomic)
        }
    }

    func cancel(_ id: UUID) throws {
        try locked {
            guard let pending = try? read(), pending.id == id else { return }
            try updateKeys { $0.removeAll(where: Self.invitationLine) }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func read() throws -> Pending { try JSONDecoder().decode(Pending.self, from: Data(contentsOf: file)) }

    private func active(_ id: UUID) throws -> Pending {
        guard let pending = try? read(), pending.id == id, pending.expires > .now else {
            throw DeckError("The invitation expired. Generate a new code in Turnspan on the Mac.")
        }
        return pending
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = open(store.directory.appending(path: ".mobile-pairing-lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw DeckError("Could not lock phone pairing.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw DeckError("Could not lock phone pairing.") }
        return try body()
    }

    private func updateKeys(_ edit: (inout [String]) -> Void) throws {
        let ssh = home.appending(path: ".ssh")
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = ssh.appending(path: "authorized_keys")
        let manager = FileManager.default
        var original = ""
        if manager.fileExists(atPath: file.path) {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw DeckError("Turnspan needs a regular ~/.ssh/authorized_keys file to pair automatically.")
            }
            original = try String(contentsOf: file, encoding: .utf8)
        }
        var lines = original.isEmpty ? [] : original.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        edit(&lines)
        let scratch = ssh.appending(path: ".turnspan-" + UUID().uuidString)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }
        let staged = scratch.appending(path: "authorized_keys")
        try Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8).write(to: staged)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        guard rename(staged.path, file.path) == 0 else { throw DeckError("Could not update the Mac’s authorized keys.") }
    }

    static func validKey(_ value: String) -> Bool {
        let header = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32])
        guard let bytes = Data(base64Encoded: value), bytes.count == 51, bytes.starts(with: header) else { return false }
        return value == bytes.base64EncodedString()
    }

    private static func keyLine(helper: String, arguments: String, publicKey: String, comment: String, expiry: String? = nil) -> String {
        let path = "'" + helper.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        let command = ("exec " + path + " " + arguments).replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let exp = expiry.map { ",expiry-time=\"\($0)\"" } ?? ""
        return "restrict\(exp),command=\"\(command)\" ssh-ed25519 \(publicKey) \(comment)"
    }

    private static func invitationLine(_ line: String) -> Bool {
        line.hasPrefix("restrict,expiry-time=") && line.split(whereSeparator: \.isWhitespace).last?.hasPrefix("turnspan-pair-") == true
    }

    private static func managedPhoneLine(_ line: String) -> Bool {
        line.hasPrefix("restrict,command=") && line.hasSuffix(" turnspan-paired-phone")
    }

    private func executable() throws -> String {
        let relative = "Turnspan.app/Contents/Helpers/turnspan"
        let paths = [Bundle.main.bundleURL.appending(path: "Contents/Helpers/turnspan").path,
                     CommandLine.arguments.first ?? "", home.appending(path: "Applications/" + relative).path, "/Applications/" + relative]
        guard let helper = paths.first(where: {
            $0.hasPrefix("/") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                && URL(fileURLWithPath: $0).lastPathComponent == "turnspan" && FileManager.default.isExecutableFile(atPath: $0)
        }) else { throw DeckError("Install Turnspan in Applications before pairing a phone.") }
        return helper
    }

    private func address() -> String {
        for binary in ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
            where FileManager.default.isExecutableFile(atPath: binary) {
            guard let output = try? Commands.run(binary, ["status", "--json"], account: .standard(.codex), timeout: 3),
                  let local = Usage.json(output)?["Self"] as? Usage.Object else { continue }
            if let ips = local["TailscaleIPs"] as? [String], let ip = ips.first(where: { !$0.contains(":") }) { return ip }
        }
        return (try? Commands.run("/usr/sbin/scutil", ["--get", "LocalHostName"], account: .standard(.codex), timeout: 2))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) + ".local" } ?? ""
    }

    static func serve(_ reference: String) throws {
        guard let id = UUID(uuidString: reference) else { throw DeckError("Invalid pairing invitation.") }
        var bytes = Data()
        while let part = try FileHandle.standardInput.read(upToCount: 1024), !part.isEmpty {
            bytes.append(part)
            guard bytes.count <= 4096 else { throw DeckError("Pairing request is too large.") }
        }
        let response: [String: String]
        do {
            guard let payload = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  payload["version"] as? Int == 1, payload["action"] as? String == "pair",
                  let key = payload["publicKey"] as? String else { throw DeckError("Invalid pairing request.") }
            let approved = try Self(store: Store()).request(id, key: key)
            response = ["value": try JSONEncoder().encode(approved).base64EncodedString()]
        } catch { response = ["error": error.localizedDescription] }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(response))
    }
}

public enum MobilePairingCommand {
    public static func serve(_ invitation: String) throws { try MobilePairing.serve(invitation) }
}
