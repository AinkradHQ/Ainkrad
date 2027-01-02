import Foundation
import Testing

@testable import AinkradKit

/// The recorded Claude turn folds into the thread the Sessions screen shows, and each folding
/// rule holds on its own.
struct SessionTimelineTests {
    @Test func theRecordedClaudeTurnFoldsIntoItsThread() throws {
        let rows = try recordedClaudeTurn()
        let timeline = SessionTimeline(rows: rows)
        let items = timeline.items.map(\.content)
        #expect(items.count == 11)
        #expect(timeline.plan.isEmpty)

        guard case .user(let prompt) = items[0] else { throw Unexpected(items[0]) }
        #expect(prompt.hasPrefix("Start by creating a task list"))

        let steps = items.compactMap { if case .step(let step) = $0 { step } else { nil } }
        #expect(steps.map(\.title) == ["ToolSearch", "Read README.md", "Write notes.txt", "Edit README.md", "ls"])
        #expect(steps.map(\.kind) == [.other, .read, .edit, .edit, .execute])
        #expect(steps.allSatisfy { $0.status == .completed })
        #expect(steps[1].paths == ["/work/demo/README.md"])
        #expect(steps[2].diffs == [.init(path: "/work/demo/notes.txt", oldText: nil, newText: "These are my notes.\n")])
        // The last diff an update carried wins; the completing update carries none.
        #expect(steps[3].diffs == [.init(path: "/work/demo/README.md", oldText: "# demo", newText: "# demo\n\nHello!")])

        let messages = items.compactMap { if case .message(let message) = $0 { message } else { nil } }
        #expect(
            messages.map(\.text) == [
                "The task tools (TaskCreate/TaskUpdate) aren't available in this session, so I'll do the three"
                    + " steps directly and report on each.",
                """
                I did all three steps, but I couldn't create the task list. TaskCreate and TaskUpdate aren't \
                available in this session, so nothing was tracked or marked done.

                1. **README.md:** I added a "Hello!" line under the heading, using the edit tool.
                2. **notes.txt:** I created it with one line, "These are my notes."
                3. **ls:** It lists `README.md` and `notes.txt`.
                """,
            ]
        )
        #expect(messages.map(\.id) == ["msg_011ChgqbwKmqx9ocwqepCZ4v", "msg_011ChgqcDPAT6sxKxnFrWjTJ"])

        let asks = items.compactMap { if case .ask(let ask) = $0 { ask } else { nil } }
        #expect(asks.map(\.title) == ["Write notes.txt", "Edit README.md"])
        #expect(asks.map(\.stepID) == [steps[2].id, steps[3].id])
        #expect(asks.allSatisfy { !$0.isOpen && $0.chosen?.name == "Yes" && $0.chosen?.kind == .allowOnce })
        #expect(asks[0].options.map(\.kind).contains(.rejectOnce))

        // In the order each started: the ls step began before the Edit ask was raised.
        let order = timeline.items.map(\.label)
        #expect(
            order == ["user", "step", "message", "step", "step", "ask", "step", "step", "ask", "message", "turnEnd"])

        guard case .turnEnd(let end) = items[10] else { throw Unexpected(items[10]) }
        #expect(end.stopReason == .endTurn)
        #expect(end.usage?.outputTokens == 643 && end.usage?.cachedReadTokens == 66_018)

        // Live, row by row and with every row delivered twice, it is the same thread.
        var live = SessionTimeline()
        for row in rows + rows { live.apply(row) }
        #expect(live == timeline)
    }

    @Test(arguments: ["7", #"{"text":"x"}"#])
    func aDescriptionThatIsNotTextDoesNotLoseTheCommand(description: String) throws {
        let call =
            #"{"sessionUpdate":"tool_call","toolCallId":"t","rawInput":{"command":"ls","description":\#(description)}}"#
        let step = try #require(SessionTimeline(rows: [try acp(1, call)]).steps.first)
        #expect(step.command == "ls")
        #expect(step.purpose == nil)
        #expect(step.input == nil)
    }

    @Test func lateRowsLandInSeqOrderAndRepeatsAreIgnored() throws {
        let rows = [
            try row(1, "user", #"{"text":"Go","attachments":[]}"#),
            try acp(2, #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hel"}}"#),
            try acp(3, #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"lo"}}"#),
        ]
        var timeline = SessionTimeline(rows: [rows[2], rows[0]])
        timeline.apply(rows[1])
        timeline.apply(rows[2])
        #expect(timeline == SessionTimeline(rows: rows))
        #expect(timeline.items.map(\.label) == ["user", "message"])
    }

    @Test func chunksMergeByMessageIDAndOtherwiseWithTheMessageBefore() throws {
        let chunk = { (seq: Int, kind: String, text: String, id: String?) in
            let messageID = id.map { #","messageId":"\#($0)""# } ?? ""
            return try acp(
                seq, #"{"sessionUpdate":"\#(kind)","content":{"type":"text","text":"\#(text)"}\#(messageID)}"#)
        }
        let timeline = SessionTimeline(rows: [
            try chunk(1, "agent_message_chunk", "A1", "a"),
            try chunk(2, "agent_thought_chunk", "T1", "a"),  // same id, other kind: its own item
            try chunk(3, "agent_message_chunk", "A2", "a"),  // back to message "a"
            try chunk(4, "agent_thought_chunk", "T2", nil),  // no id, after a message chunk: a new thought
            try chunk(5, "agent_thought_chunk", "T3", nil),  // no id, after a thought chunk: joins it
            try acp(6, #"{"sessionUpdate":"agent_message_chunk","content":{"type":"image","data":"…"}}"#),
        ])
        #expect(
            timeline.items.map(\.content) == [
                .message(.init(id: "a", text: "A1A2")),
                .thought(.init(id: "a", text: "T1")),
                .thought(.init(id: nil, text: "T2T3")),
            ]
        )
    }

    @Test func stepsMergeOnlyTheFieldsAnUpdateCarries() throws {
        let timeline = SessionTimeline(rows: [
            try acp(
                1,
                #"{"sessionUpdate":"tool_call","toolCallId":"t","title":"Terminal","kind":"execute","status":"pending"}"#
            ),
            try acp(
                2, #"{"sessionUpdate":"tool_call_update","toolCallId":"t","title":"npm test","status":"in_progress"}"#),
            try acp(3, #"{"sessionUpdate":"tool_call_update","toolCallId":"t","kind":"brand_new","status":"later"}"#),
            try acp(4, #"{"sessionUpdate":"tool_call_update","toolCallId":"t","status":"failed"}"#),
            try acp(5, #"{"sessionUpdate":"tool_call_update","title":"no id"}"#),
        ])
        #expect(
            timeline.items.map(\.content) == [
                .step(.init(id: "t", title: "npm test", kind: .other, status: .failed))
            ]
        )
    }

    @Test func theLatestPlanWins() throws {
        let plan = { (seq: Int, status: String) in
            try acp(
                seq,
                #"{"sessionUpdate":"plan","entries":[{"content":"Fix it","priority":"high","status":"\#(status)"}]}"#)
        }
        let timeline = SessionTimeline(rows: [try plan(1, "in_progress"), try plan(2, "completed")])
        #expect(timeline.plan == [.init(content: "Fix it", status: .completed)])
        #expect(timeline.items.isEmpty)
    }

    @Test func asksStayOpenUntilAnswered() throws {
        let ask = #"""
            {"ask_id":"a1","tool_call":{"toolCallId":"t","title":"Edit README.md"},
             "options":[{"option_id":"y","name":"Allow","kind":"allow_once"},{"option_id":"n","name":"Deny","kind":"reject_once"}]}
            """#
        var timeline = SessionTimeline(rows: [try row(1, "ask", ask)])
        guard case .ask(let open) = timeline.items[0].content else { throw Unexpected(timeline.items[0].content) }
        #expect(open.isOpen && open.title == "Edit README.md" && open.stepID == "t")
        timeline.apply(try row(2, "answer", #"{"ask_id":"a1","option_id":"n"}"#))
        timeline.apply(try row(3, "answer", #"{"ask_id":"unknown","option_id":"y"}"#))
        guard case .ask(let answered) = timeline.items[0].content else { throw Unexpected(timeline.items[0].content) }
        #expect(answered.chosen?.name == "Deny" && answered.chosen?.kind == .rejectOnce)
        #expect(timeline.items.count == 1)
    }

    @Test func turnEndsStatesAndGapsAreItems() throws {
        let timeline = SessionTimeline(rows: [
            try row(1, "turn_end", #"{"stop_reason":"cancelled"}"#),
            try row(2, "state", #"{"state":"failed","error":"spawn failed"}"#),
            try row(3, "gap", #"{"from":4,"to":9}"#),
            try row(10, "turn_end", #"{"stop_reason":"something_new"}"#),
        ])
        #expect(
            timeline.items.map(\.content) == [
                .turnEnd(try decode(#"{"stop_reason":"cancelled"}"#)),
                .state(.failed, error: "spawn failed"),
                .gap(4...9),
                .turnEnd(try decode(#"{"stop_reason":"something_new"}"#)),
            ]
        )
        guard case .turnEnd(let unknown) = timeline.items[3].content else {
            throw Unexpected(timeline.items[3].content)
        }
        #expect(unknown.stopReason == nil && unknown.usage == nil)
    }

    /// Core's quiet lines are kept, and a turn that ended in an error keeps the agent's words.
    @Test func notesAndTurnErrorsAreKept() throws {
        let timeline = SessionTimeline(rows: [
            try row(1, "note", #"{"text":"first@x hit its usage limit. Switched to second@x."}"#),
            try row(2, "turn_end", #"{"stop_reason":"error","error":"Usage limit reached"}"#),
        ])
        #expect(timeline.items.first?.content == .note("first@x hit its usage limit. Switched to second@x."))
        guard case .turnEnd(let end) = timeline.items.last?.content else { throw Unexpected(timeline.items[1].content) }
        #expect(end.stopReason == .error && end.error == "Usage limit reached")
    }

    /// The agent's plan file in its home folder is no change to the session's work: only edits under its own folder are.
    @Test func editsOutsideTheSessionsFolderAreNotItsChanges() throws {
        func edit(_ seq: Int, _ path: String) throws -> SessionUpdateRow {
            let diff = #"{"type":"diff","path":"\#(path)","oldText":null,"newText":"x\n"}"#
            return try acp(
                seq,
                #"{"sessionUpdate":"tool_call","toolCallId":"t\#(seq)","title":"Write","kind":"edit","status":"completed","content":[\#(diff)]}"#
            )
        }
        let timeline = SessionTimeline(rows: [
            try edit(1, "/Users/sam/.claude/plans/tidy.md"),
            try edit(2, "/Users/sam/.ainkrad/machine/work/ses_1/web/README.md"),
            try edit(3, "docs/notes.md"),
        ])
        #expect(timeline.edits.count == 3)
        #expect(
            timeline.edits(in: "ses_1").map(\.path) == [
                "/Users/sam/.ainkrad/machine/work/ses_1/web/README.md", "docs/notes.md",
            ])
    }

    /// A commit after Ainkrad's push leaves the pull request behind, even one made with the shell; a read doesn't.
    @Test func aCommitAfterThePushIsNew() throws {
        func after(_ command: String) throws -> Bool {
            SessionTimeline(rows: [
                try row(1, "note", #"{"text":"Pushed fix/a in web"}"#),
                try acp(
                    2,
                    #"{"sessionUpdate":"tool_call","toolCallId":"t","title":"Terminal","kind":"execute","status":"completed","rawInput":{"command":"\#(command)"}}"#
                ),
            ]).editedSincePush
        }
        #expect(try after("echo Thanks >> README.md && git commit -qam thanks"))
        #expect(try after("git -C x commit -m y"))
        #expect(try !after("ls"))
        #expect(try !after("git commit-tree abc"))
        #expect(try !after(#"git log --grep \"git commit\""#))
        #expect(try !after(#"echo \"then git commit\""#))
    }

    @Test func theOpenAskIsTheLatestUnanswered() throws {
        let ask = { (seq: Int, id: String) in
            try row(
                seq, "ask",
                #"{"ask_id":"\#(id)","tool_call":{"toolCallId":"t\#(id)","title":"Edit"},"options":[{"option_id":"y","name":"Allow","kind":"allow_once"}]}"#
            )
        }
        var timeline = SessionTimeline(rows: [try ask(1, "a1"), try ask(2, "a2")])
        #expect(timeline.openAsk?.id == "a2")
        timeline.apply(try row(3, "answer", #"{"ask_id":"a2","option_id":"y"}"#))
        #expect(timeline.openAsk?.id == "a1")
        timeline.apply(try row(4, "answer", #"{"ask_id":"a1","option_id":"y"}"#))
        #expect(timeline.openAsk == nil)
    }

    @Test func aRequestSaysWhatAlwaysCoversAndARuleAnswersIt() throws {
        let data =
            #"{"ask_id":"a1","tool_call":{"toolCallId":"t1","title":"Run","kind":"execute"},"options":[{"option_id":"y","name":"Allow","kind":"allow_once"}],"always":"gh run view --log","parts":[{"command":"gh run view 4 --log","reads":true},{"command":"rm out.log","reads":false}]}"#
        var timeline = SessionTimeline(rows: [try row(1, "ask", data)])
        let open = try #require(timeline.openAsk)
        #expect(open.always == "gh run view --log" && open.parts.map(\.reads) == [true, false] && open.rule == nil)
        timeline.apply(try row(2, "answer", #"{"ask_id":"a1","option_id":"y","rule":"gh run view --log"}"#))
        guard case .ask(let answered) = timeline.items[0].content else { throw Unexpected(timeline.items[0].content) }
        #expect(answered.chosen?.kind == .allowOnce && answered.rule == "gh run view --log")
        // A request from an older machine says neither.
        let plain = #"{"ask_id":"a2","tool_call":{"toolCallId":"t2","title":"Run"},"options":[]}"#
        let old = try #require(SessionTimeline(rows: [try row(1, "ask", plain)]).openAsk)
        #expect(old.always == nil && old.parts.isEmpty)
    }

    /// A session that started on one model and ended on another says what each used (2027-01-01 walk).
    @Test func eachModelKeepsTheTokensOfItsOwnTurns() throws {
        func model(_ seq: Int, _ value: String) throws -> SessionUpdateRow {
            try acp(
                seq,
                #"{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","name":"Model","category":"model","currentValue":"\#(value)","options":[{"name":"Opus 5.5","value":"opus"},{"name":"Sonnet 5.5","value":"sonnet"}]}]}"#
            )
        }
        func turn(_ seq: Int, _ input: Int, _ output: Int) throws -> SessionUpdateRow {
            let usage = #"{"inputTokens":\#(input),"outputTokens":\#(output),"totalTokens":\#(input + output)}"#
            return try row(seq, "turn_end", #"{"stop_reason":"end_turn","usage":\#(usage)}"#)
        }
        // The pick came while the first turn ran: the agent took it once that turn had ended.
        let rows = [
            try model(0, "opus"), try turn(1, 100, 10), try model(2, "sonnet"), try turn(3, 40, 4), try turn(4, 2, 1),
        ]
        let used = SessionTimeline(rows: rows).modelUse
        #expect(used.map(\.model) == ["opus", "sonnet"])
        #expect(used.map(\.input) == [100, 42])
        #expect(used.map(\.output) == [10, 5])
    }

    @Test func rowsThisBuildCantReadAreSkipped() throws {
        let timeline = SessionTimeline(rows: [
            try row(1, "summary", #"{"text":"Done"}"#),
            try row(2, "state", #"{"state":"paused"}"#),
            try acp(3, #"{"sessionUpdate":"usage_update","used":1,"size":2}"#),
            try row(4, "user", #"{"text":"Still here","attachments":[]}"#),
        ])
        #expect(timeline.items.map(\.content) == [.user("Still here")])
    }

    @Test func aMessageKeepsTheNamesOfItsImages() throws {
        let timeline = SessionTimeline(rows: [
            try row(
                5, "user",
                #"{"text":"Look","attachments":[{"type":"image","name":"shot.png","mime_type":"image/png"}],"checkpoint":"abc"}"#
            )
        ])
        #expect(timeline.items.map(\.content) == [.user("Look")])
        #expect(timeline.attachments == [5: ["shot.png"]])
        #expect(timeline.checkpoints == [5: "abc"])
    }

    @Test func aRowFromTheGeneratedClientReadsTheSame() throws {
        let generated = Components.Schemas.SessionUpdateRow(
            seq: 2,
            at: Date(timeIntervalSince1970: 1_796_394_240),  // 2026-12-04T14:24:00Z, as `row` writes
            kind: .user,
            data: try .init(unvalidatedValue: ["text": "Go", "attachments": [String]()])
        )
        #expect(try SessionUpdateRow(generated) == row(2, "user", #"{"text":"Go","attachments":[]}"#))
    }

    private func decode<Value: Decodable>(_ json: String) throws -> Value {
        try CoreJSON.decoder().decode(Value.self, from: Data(json.utf8))
    }
}

private struct Unexpected: Error {
    init(_ content: SessionTimeline.Content) { description = "\(content)" }
    let description: String
}

extension SessionTimeline.Item {
    /// The item's case name, to compare the thread's shape.
    fileprivate var label: String {
        switch content {
        case .user: "user"
        case .message: "message"
        case .thought: "thought"
        case .step: "step"
        case .ask: "ask"
        case .turnEnd: "turnEnd"
        case .state: "state"
        case .gap: "gap"
        case .note: "note"
        }
    }
}
