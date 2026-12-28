import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import AinkradKit

/// A row as Core sends it: `data` is JSON text.
func row(_ seq: Int, _ kind: String, _ data: String) throws -> SessionUpdateRow {
    let json = #"{"seq":\#(seq),"at":"2026-12-04T14:24:00Z","kind":"\#(kind)","data":\#(data)}"#
    return try CoreJSON.decoder().decode(SessionUpdateRow.self, from: Data(json.utf8))
}

/// An `acp` row.
func acp(_ seq: Int, _ update: String) throws -> SessionUpdateRow { try row(seq, "acp", update) }

/// The first turn of the recorded Claude session (`packages/rust/runner/tests/fixtures/
/// claude.jsonl`), as Core stores it: the prompt, each ACP update, each ask answered "allow
/// once", then the turn's end. Built the way the CLI's render tests build it.
func recordedClaudeTurn() throws -> [SessionUpdateRow] {
    let repo = URL(filePath: #filePath).deletingLastPathComponent()  // Tests/AinkradKitTests
        .deletingLastPathComponent().deletingLastPathComponent()  // packages/swift/kit
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fixture = repo.appending(path: "packages/rust/runner/tests/fixtures/claude.jsonl")
    var rows: [[String: Any]] = []
    func push(_ kind: String, _ data: Any) {
        rows.append(["seq": rows.count + 1, "at": "2026-12-04T14:24:00Z", "kind": kind, "data": data])
    }
    for line in try String(contentsOf: fixture, encoding: .utf8).split(separator: "\n") {
        let record = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let message = try #require(record["msg"] as? [String: Any])
        let params = message["params"] as? [String: Any] ?? [:]
        switch (record["dir"] as? String, message["method"] as? String) {
        case ("out", "session/prompt"):
            let prompt = try #require((params["prompt"] as? [[String: Any]])?.first)
            push("user", ["text": prompt["text"] ?? "", "attachments": []])
        case ("in", "session/update"):
            push("acp", params["update"] ?? [:])
        case ("in", "session/request_permission"):
            let toolCall = try #require(params["toolCall"] as? [String: Any])
            let options = (params["options"] as? [[String: Any]] ?? []).map {
                ["option_id": $0["optionId"] ?? "", "name": $0["name"] ?? "", "kind": $0["kind"] ?? ""]
            }
            let askID = toolCall["toolCallId"] ?? ""
            push("ask", ["ask_id": askID, "tool_call": toolCall, "options": options])
            push("answer", ["ask_id": askID, "option_id": "allow-once"])
        case ("in", nil) where message["id"] as? Int == 4:
            // Core keeps the prompt result's `usage` unchanged in `turn_end`.
            let result = try #require(message["result"] as? [String: Any])
            push("turn_end", ["stop_reason": result["stopReason"] ?? "", "usage": result["usage"] ?? [:]])
            let json = try JSONSerialization.data(withJSONObject: rows)
            return try CoreJSON.decoder().decode([SessionUpdateRow].self, from: json)
        default: break
        }
    }
    Issue.record("the fixture has no end of the first turn")
    return []
}

/// A Core that answers each request with the next scripted reply, and records the requests.
actor ScriptedTransport: ClientTransport {
    enum Reply {
        case response(status: Int, body: HTTPBody)
        case failure(URLError.Code)
    }

    private var replies: [Reply]
    private(set) var requests: [HTTPRequest] = []
    /// Each request's body, as text ("" for none).
    private(set) var bodies: [String] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(request)
        var text = ""
        if let body, let data = try? await Data(collecting: body, upTo: 1 << 20) {
            text = String(decoding: data, as: UTF8.self)
        }
        bodies.append(text)
        guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
        switch replies.removeFirst() {
        case .response(let status, let body):
            return (HTTPResponse(status: .init(code: status)), body)
        case .failure(let code):
            throw URLError(code)
        }
    }
}

extension ScriptedTransport.Reply {
    static func json(_ status: Int, _ text: String) -> Self { .response(status: status, body: HTTPBody(text)) }

    /// An event stream that sends these events, then ends as if the connection dropped.
    static func events(_ seqs: Int...) -> Self {
        .response(status: 200, body: HTTPBody(seqs.map(sse).joined()))
    }
}

/// One event as Core's stream frames it.
func sse(_ seq: Int) -> String {
    let event = #"{"seq":\#(seq),"at":"2026-12-04T10:00:00Z","kind":"session.updated","subject":"ses_1","data":{}}"#
    return "event: session.updated\nid: \(seq)\ndata: \(event)\n\n"
}

func connection(_ transport: some ClientTransport, token: String = "ak_app_test") throws -> CoreConnection {
    CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: token, transport: transport)
}
