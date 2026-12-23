import Foundation
import ShiftCore

@MainActor
enum SharedMuseTerminal {
    static func run(record: Handoff, store: Store, attaching: Bool) async throws {
        let id = record.sessionID
        let connection = try MuseClient(account: record.account, sessionID: id)
        defer { connection.close() }
        let supportsDrive = try await connection.initialize()
        let start: MuseClient.Object
        if attaching {
            start = try await connection.request("session/read", ["sessionId": id, "excludeItems": true])
        } else {
            start = try await connection.request("session/start", [
                "sessionId": id, "commandId": MuseClient.newID(), "workspaceRoot": record.directory, "approvalMode": "onRequest"
            ], timeout: 35)
        }
        guard (start["session"] as? MuseClient.Object)?["sessionId"] as? String == id,
              let cursor = start["viewCursor"] as? String else {
            throw DeckError("Muse didn’t confirm the new session. Scan sessions before retrying.")
        }
        if !attaching { try store.update { $0.handoffs.append(record) } }
        var driving = !attaching
        var messages = Set<String>()
        var streamed = Set<String>()
        connection.onEvent = { method, event in
            guard event["sessionId"] as? String == id else { return }
            switch method {
            case "session/driveChanged":
                if let nowDriving = event["youDrive"] as? Bool, nowDriving != driving {
                    driving = nowDriving
                    output(nowDriving ? "\nTerminal controls restored.\n" : "\nAnother client has controls. Use /controls to request them here.\n")
                }
            case "item/started":
                if let item = event["item"] as? MuseClient.Object, item["kind"] as? String == "agentMessage",
                   let itemID = item["itemId"] as? String { messages.insert(itemID) }
            case "item/delta":
                if let itemID = event["itemId"] as? String, messages.contains(itemID), let text = event["delta"] as? String {
                    streamed.insert(itemID)
                    output(text)
                }
            case "item/completed":
                if let item = event["item"] as? MuseClient.Object, item["kind"] as? String == "agentMessage",
                   let itemID = item["itemId"] as? String {
                    messages.remove(itemID)
                    if streamed.remove(itemID) == nil, let text = item["text"] as? String { output(text) }
                    output("\n")
                }
            case "approval/request", "approval/requested", "userInput/request", "userInput/requested":
                output("\nMuse needs input. Open this session in Turnspan to review the request.\n")
            case "turn/completed":
                if let problem = (event["error"] as? MuseClient.Object)?["message"] as? String {
                    output("\n" + problem + "\n")
                }
            default: break
            }
        }
        _ = try await connection.request("view/subscribe", ["sessionId": id, "after": cursor])
        output("Shared Muse session \(id)\nOpen it in Turnspan and choose Connect live. Use /controls to request control or /quit to detach.\n> ")
        for try await input in FileHandle.standardInput.bytes.lines {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if text == "/quit" { break }
            do {
                if text == "/controls" {
                    if driving { output("This terminal has controls.\n") }
                    else if supportsDrive {
                        let result = try await connection.request("session/requestDrive", ["sessionId": id])
                        driving = result["status"] as? String == "granted"
                        if !driving { output("Muse kept controls in the other client.\n") }
                    }
                } else if !text.isEmpty {
                    guard driving else {
                        output("Use /controls before sending from this terminal.\n> ")
                        continue
                    }
                    let turn = try await connection.request("turn/start", [
                        "sessionId": id, "commandId": MuseClient.newID(), "ifBusy": "queue",
                        "input": [["type": "text", "text": text]]
                    ])
                    if turn["disposition"] as? String == "queued" { output("Queued.\n") }
                }
            } catch {
                output(error.localizedDescription + "\n")
            }
            output("> ")
        }
    }

    private static func output(_ text: String) {
        // Provider output is rendered as text, never as terminal control sequences.
        let visible = text.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
        }
        try? FileHandle.standardOutput.write(contentsOf: Data(String(String.UnicodeScalarView(visible)).utf8))
    }
}
