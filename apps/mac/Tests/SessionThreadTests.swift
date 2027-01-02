import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// The conversation's blocks, steps and side panel read Core's stored update rows as they are.
@MainActor
struct SessionThreadTests {
    /// A timeline from rows in Core's stored shape: (seconds after start, kind, data).
    private func timeline(_ rows: [(Int, String, String)]) throws -> SessionTimeline {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let decoded = try rows.enumerated().map { index, row in
            let at = ISO8601DateFormatter().string(from: start.addingTimeInterval(TimeInterval(row.0)))
            let json = #"{"seq":\#(index + 1),"at":"\#(at)","kind":"\#(row.1)","data":\#(row.2)}"#
            return try decoder.decode(SessionUpdateRow.self, from: Data(json.utf8))
        }
        return SessionTimeline(rows: decoded)
    }

    @Test func theLastAnswerIsWhatCopyTakes() throws {
        let first = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"First."}}"#
        let last = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"All **done**."}}"#
        let items = try timeline([
            (0, "user", #"{"text":"Go"}"#), (1, "acp", first), (2, "user", #"{"text":"Again"}"#), (3, "acp", last),
            (4, "user", #"{"text":"Thanks"}"#),
        ])
        .items
        #expect(SessionActions.lastAnswer(items) == "All **done**.")
        #expect(SessionActions.lastAnswer([]) == nil)
    }

    @Test func usageReadsAsOneCountAndASentence() {
        func session(input: Int, output: Int, cached: Int?) -> Session {
            let at = Date(timeIntervalSince1970: 1_797_087_600)
            return Session(
                id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Task", state: .waiting,
                branch: nil, branches: [], mode: nil, pendingAsk: nil,
                usage: .init(input: input, output: output, cached: cached, costUsd: nil), error: nil, archived: false,
                createdAt: at, updatedAt: at)
        }
        let words = session(input: 63, output: 18_044, cached: 2_171_890).tokenWords
        #expect(words?.total == "18.1k")
        #expect(words?.note == "Plus 2.2M through the prompt cache, mostly re-read at a lower price.")
        #expect(session(input: 63, output: 12, cached: nil).tokenWords?.note == "63 read, 12 written.")
        #expect(session(input: 0, output: 0, cached: nil).tokenWords == nil)
        #expect(session(input: 999_999, output: 0, cached: nil).tokenWords?.total == "1.0M")
    }

    @Test func aLineOfTheHistoryIsFoundInTheBlockThatHoldsIt() throws {
        let read =
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Read a.ts","kind":"read","status":"completed"}"#
        let said = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Done."}}"#
        let blocks = ThreadBlock.blocks(
            try timeline([
                (0, "user", #"{"text":"Go"}"#), (1, "acp", read), (2, "acp", read), (3, "acp", said),
                (9, "user", #"{"text":"Again"}"#),
            ])
            .items)
        #expect(blocks.map(\.id) == [1, 2, 4, 5])
        // A row inside a run of work lands on its card; one past the end, on the last block.
        #expect(ThreadBlock.index(holding: 3, in: blocks) == 1)
        #expect(ThreadBlock.index(holding: 5, in: blocks) == 3)
        #expect(ThreadBlock.index(holding: 40, in: blocks) == 3)
        #expect(ThreadBlock.index(holding: 0, in: blocks) == nil)
    }

    @Test func thinkingAndWorkCarryHowLongTheyTook() throws {
        let thought = #"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Hmm"}}"#
        let more = #"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":" ok"}}"#
        let read =
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Read a.ts","kind":"read","status":"completed"}"#
        let edit =
            #"{"sessionUpdate":"tool_call","toolCallId":"t2","title":"Edit a.ts","kind":"edit","status":"completed","content":[{"type":"diff","path":"a.ts","oldText":"a\nb","newText":"a\nc"}]}"#
        let blocks = ThreadBlock.blocks(
            try timeline([
                (0, "user", #"{"text":"Go"}"#), (1, "acp", thought), (5, "acp", more), (6, "acp", read),
                (70, "acp", edit),
            ])
            .items)
        // The thought before the first step joins its card.
        guard blocks.count == 2, case .steps(_, let rows, let span, _) = blocks[1],
            case .thought(let text) = rows[0]
        else {
            Issue.record("Unexpected blocks: \(blocks)")
            return
        }
        let steps = rows.compactMap(\.step)
        #expect(text == "Hmm ok")
        #expect(steps.map(\.id) == ["t1", "t2"])
        #expect(Int(span.upperBound.timeIntervalSince(span.lowerBound)) == 69)
        #expect(StepText.detail(steps[1]) == "+1 −1")
    }

    /// OpenCode thinks before every tool call and names steps by tool ("read", "glob"), with its working folder (named
    /// for the session) as their location: one card, readable titles, no session folder on the right.
    @Test func anAgentThatThinksBeforeEachStepStillWorksInOneCard() throws {
        let thought = #"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Look around"}}"#
        let empty = #"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":" "}}"#
        let work = "/home/river/.ainkrad/machine/work/ses_01MADEUP"
        let read =
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"read","kind":"read","status":"completed","locations":[{"path":"\#(work)/go.mod"}]}"#
        let glob =
            #"{"sessionUpdate":"tool_call","toolCallId":"t2","title":"glob","kind":"search","status":"completed","locations":[{"path":"\#(work)"}]}"#
        let ls =
            #"{"sessionUpdate":"tool_call","toolCallId":"t3","title":"ls -la api/","kind":"execute","status":"completed","locations":[{"path":"\#(work)"}]}"#
        let answer = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Done."}}"#
        let blocks = ThreadBlock.blocks(
            try timeline([
                (0, "user", #"{"text":"Go"}"#), (1, "acp", thought), (2, "acp", read), (3, "acp", empty),
                (4, "acp", glob), (5, "acp", thought), (6, "acp", ls), (7, "acp", thought), (8, "acp", answer),
            ])
            .items)
        guard blocks.count == 4, case .steps(_, let rows, _, _) = blocks[1], case .thought = blocks[2],
            case .answer = blocks[3]
        else {
            Issue.record("Unexpected blocks: \(blocks)")
            return
        }
        let steps = rows.compactMap(\.step)
        #expect(steps.count == 3)
        #expect(steps.map(StepText.title) == ["Read go.mod", "Searched files", "Listed files"])
        #expect(steps.map(StepText.detail) == [nil, nil, nil])
        // A two-line script reads as one sentence.
        let script = try timeline([
            (
                0, "acp",
                #"{"sessionUpdate":"tool_call","toolCallId":"s","title":"ls\nwc -l README.md","kind":"execute","status":"completed"}"#
            )
        ])
        #expect(script.steps.map(StepText.title) == ["Listed files"])
        let search = try timeline([
            (
                0, "acp",
                #"{"sessionUpdate":"tool_call","toolCallId":"q","title":"ToolSearch","kind":"other","status":"completed"}"#
            )
        ])
        #expect(search.steps.map(StepText.title) == ["Loaded a tool"])
        // The agent's own plan file is "the plan", not a path in the person's home folder.
        let file = "/Users/ada/.claude/plans/quiet-harbor.md"
        let plan = try timeline([
            (
                0, "acp",
                #"{"sessionUpdate":"tool_call","toolCallId":"p","title":"Write \#(file)","kind":"edit","status":"completed","locations":[{"path":"\#(file)"}]}"#
            )
        ])
        #expect(plan.steps.map(StepText.title) == ["Wrote the plan"])
    }

    /// An answer of only whitespace between a thought and its step isn't a block, so the card stays whole.
    @Test func aBlankAnswerBetweenAThoughtAndItsStepKeepsOneCard() throws {
        let thought = #"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Next the tests"}}"#
        let blank = #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"\n "}}"#
        let read = #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Read a.ts","kind":"read"}"#
        let test = #"{"sessionUpdate":"tool_call","toolCallId":"t2","title":"Read b.ts","kind":"read"}"#
        let blocks = ThreadBlock.blocks(
            try timeline([
                (0, "user", #"{"text":"Go"}"#), (1, "acp", read), (2, "acp", thought), (3, "acp", blank),
                (4, "acp", test),
            ])
            .items)
        guard blocks.count == 2, case .steps(_, let rows, _, _) = blocks[1] else {
            Issue.record("Unexpected blocks: \(blocks)")
            return
        }
        #expect(rows.compactMap(\.step).map(\.id) == ["t1", "t2"])
        #expect(rows[1] == .thought("Next the tests"))
    }

    /// A long card shows its last four steps, from the thought before the first of them.
    @Test func aLongCardShowsItsLastStepsFromTheirThought() throws {
        let thought = #"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Hmm"}}"#
        let rows = (1...7).flatMap { id in
            [(id * 2, "acp", thought), (id * 2 + 1, "acp", #"{"sessionUpdate":"tool_call","toolCallId":"t\#(id)"}"#)]
        }
        guard case .steps(_, let seven, _, _) = ThreadBlock.blocks(try timeline(rows).items).first else {
            Issue.record("expected one card")
            return
        }
        #expect(ThreadBlock.firstShown(Array(seven.prefix(12))) == 0)
        #expect(ThreadBlock.firstShown(seven) == 6)
        #expect(seven[..<6].count { $0.step != nil } == 3)
        #expect(ThreadBlock.firstShown(seven.filter { $0.step != nil }) == 3)
    }

    @Test func anOpenAskWaitsInTheComposerNotTheThread() throws {
        let ask =
            #"{"ask_id":"q1","tool_call":{"toolCallId":"t1","title":"Run npm test","kind":"execute","rawInput":{"command":"npm test"}},"options":[{"option_id":"y","name":"Allow","kind":"allow_once"}]}"#
        let items = try timeline([(0, "user", #"{"text":"Go"}"#), (1, "ask", ask)]).items
        #expect(ThreadBlock.blocks(items).count == 1)
        guard case .ask(let open) = items[1].content else {
            Issue.record("No ask")
            return
        }
        #expect(open.command == "npm test")
        #expect(open.kind == .execute)
    }

    @Test func anAnsweredAskIsARowOfItsStepsCardAndItsWaitIsNotWork() throws {
        let read =
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Read a.ts","kind":"read","status":"completed"}"#
        let ask =
            #"{"ask_id":"q1","tool_call":{"toolCallId":"t2","title":"Edit a.ts","kind":"edit"},"options":[{"option_id":"y","name":"Allow","kind":"allow_once"}]}"#
        let edit =
            #"{"sessionUpdate":"tool_call","toolCallId":"t2","title":"Edit a.ts","kind":"edit","status":"completed"}"#
        let blocks = ThreadBlock.blocks(
            try timeline([
                (0, "user", #"{"text":"Go"}"#), (1, "acp", read), (2, "ask", ask),
                (62, "answer", #"{"ask_id":"q1","option_id":"y"}"#), (65, "acp", edit),
            ])
            .items)
        #expect(blocks.count == 2)
        guard case .steps(_, let rows, let span, let waited) = blocks[1] else {
            Issue.record("Unexpected blocks: \(blocks)")
            return
        }
        #expect(rows.count == 3)
        #expect(rows[1].step == nil)
        #expect(Int(waited) == 60)
        #expect(Int(span.upperBound.timeIntervalSince(span.lowerBound) - waited) == 4)
    }

    @Test func twoThousandUpdatesFoldIntoBlocksQuickly() throws {
        var rows: [(Int, String, String)] = [(0, "user", #"{"text":"Go"}"#)]
        for i in 1...2_000 {
            rows.append(
                i % 4 == 0
                    ? (
                        i, "acp",
                        #"{"sessionUpdate":"tool_call","toolCallId":"t\#(i)","title":"Read a\#(i).ts","kind":"read","status":"completed"}"#
                    )
                    : (
                        i, "acp",
                        #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"word \#(i) "}}"#
                    ))
        }
        let items = try timeline(rows).items
        let clock = ContinuousClock()
        let took = clock.measure { _ = ThreadBlock.blocks(items) }
        print("blocks for \(items.count) items: \(took)")
        #expect(took < .milliseconds(16))
    }

    @Test func aPlanToApproveComesWithItsAsk() throws {
        let ask =
            #"{"ask_id":"q1","tool_call":{"toolCallId":"t1","title":"Ready to code?","kind":"switch_mode","rawInput":{"plan":"1. Add tests\n2. Fix it"}},"options":[{"option_id":"y","name":"Yes","kind":"allow_once"},{"option_id":"n","name":"No, keep planning","kind":"reject_once"}]}"#
        let items = try timeline([(0, "user", #"{"text":"Plan it"}"#), (1, "ask", ask)]).items
        guard case .ask(let open) = items[1].content else {
            Issue.record("No ask")
            return
        }
        #expect(open.plan == "1. Add tests\n2. Fix it")
        #expect(Session.askLine(kind: open.kind?.rawValue, title: open.title) == "Has a plan, and wants to start on it")
    }

    @Test func aPlanAnswerNamesAModeOnlyWhenTheAgentsWordsDo() throws {
        let options =
            #"[{"option_id":"a","name":"Yes, and auto-accept edits","kind":"allow_always"},{"option_id":"b","name":"Yes, and don't ask again","kind":"allow_always"}]"#
        let ask = #"{"ask_id":"q1","tool_call":{"toolCallId":"t1","kind":"switch_mode"},"options":\#(options)}"#
        let open = try #require(try timeline([(0, "ask", ask)]).openAsk)
        #expect(open.options.map { PlanAnswer($0).title } == ["Approve and accept edits", "Yes, and don't ask again"])
    }

    @Test func theCardHoldsAWholePlanOnlyWhenItIsShort() {
        #expect(PlanExcerpt.isWhole("1\n2\n\n3\n4\n5"))
        #expect(!PlanExcerpt.isWhole("1\n2\n3\n4\n5\n6"))
        #expect(!PlanExcerpt.isWhole(String(repeating: "word ", count: 90)))
        #expect(!PlanExcerpt.isWhole("Run\n```\nrm -rf x\n```"))
        #expect(!PlanExcerpt.isWhole("| a |\n|---|"))
        #expect(
            PlanPiece.split("Run\n```sh\nrm -rf x\n```\nDone") == [
                PlanPiece(text: "Run", isCode: false), PlanPiece(text: "rm -rf x", isCode: true),
                PlanPiece(text: "Done", isCode: false),
            ])
    }

    /// Sending a plan back is the person's answer, not a fault: no failed step, no "You stopped it."
    @Test func aPlanSentBackIsOneCalmLine() throws {
        let call =
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Approve Plan","kind":"switch_mode","status":"failed"}"#
        let options =
            #"[{"option_id":"bypassPermissions","name":"Yes, and bypass permissions","kind":"allow_always"},{"option_id":"acceptEdits","name":"Yes, and auto-accept edits","kind":"allow_always"},{"option_id":"default","name":"Yes, and manually approve edits","kind":"allow_once"},{"option_id":"plan","name":"No, keep planning","kind":"reject_once"}]"#
        let ask =
            #"{"ask_id":"q1","tool_call":{"toolCallId":"t1","title":"Approve Plan","kind":"switch_mode","rawInput":{"plan":"1. Add tests"}},"options":\#(options)}"#
        let rows = [
            (0, "user", #"{"text":"Plan it"}"#), (1, "acp", call), (2, "ask", ask),
            (9, "answer", #"{"ask_id":"q1","option_id":"plan"}"#), (10, "turn_end", #"{"stop_reason":"cancelled"}"#),
            (20, "user", #"{"text":"Go on"}"#), (25, "turn_end", #"{"stop_reason":"cancelled"}"#),
        ]
        let items = try timeline(rows).items
        let blocks = ThreadBlock.blocks(items)
        guard blocks.count == 4, case .plan(_, "1. Add tests", false, _) = blocks[1], case .you = blocks[2],
            // A turn the person did stop still says so.
            case .note(_, let stopped) = blocks[3]
        else {
            Issue.record("Unexpected blocks: \(blocks)")
            return
        }
        #expect(stopped.text == "You stopped it.")

        // The card's answers are a plan's, not a command's.
        let open = try #require(try timeline(Array(rows.prefix(3))).openAsk)
        #expect(
            open.options.map { PlanAnswer($0).title } == [
                "Approve and bypass permissions", "Approve and accept edits", "Approve", "Send Back",
            ])
        #expect(open.options.map { PlanAnswer($0).mode } == ["Bypass permissions", "Accept edits", nil, nil])
        #expect(
            PlanAnswer(open.options[1]).help
                == "Starts on the plan in Accept edits: Edits files without asking; asks before commands")
        // Accepting edits stays a button; bypass goes under More, apart.
        #expect(open.options.map { PlanAnswer($0).more } == [true, false, false, false])
        #expect(open.options.map { PlanAnswer($0).risky } == [true, false, false, false])

        // The side panel's Plan is never empty beside a plan: the one that waits, then the one approved.
        let waiting = SessionPlan(try timeline(Array(rows.prefix(3))))
        #expect(waiting.waiting == "1. Add tests" && waiting.approved == nil && !waiting.isEmpty)
        let sentBack = SessionPlan(try timeline(rows))
        #expect(sentBack.isEmpty, "a plan sent back is nobody's plan")
        let approved = SessionPlan(
            try timeline(Array(rows.prefix(3)) + [(9, "answer", #"{"ask_id":"q1","option_id":"acceptEdits"}"#)]))
        #expect(approved.waiting == nil && approved.approved == "1. Add tests")
        #expect(SessionPlan(nil).isEmpty)
    }

    @Test func aPatchSplitsIntoHunksThatApplyAlone() {
        let patch =
            "diff --git a/n.txt b/n.txt\n--- a/n.txt\n+++ b/n.txt\n@@ -1,3 +1,3 @@\n 1\n-2\n+two\n@@ -27,3 +27,3 @@\n 27\n-28\n+twenty-eight\n"
        let split = PatchHunks(patch)
        #expect(split.hunks.count == 2)
        #expect(split.hunks[1] == "@@ -27,3 +27,3 @@\n 27\n-28\n+twenty-eight")
        #expect(
            split.patch(split.hunks[0])
                == "diff --git a/n.txt b/n.txt\n--- a/n.txt\n+++ b/n.txt\n@@ -1,3 +1,3 @@\n 1\n-2\n+two\n")
    }

    @Test func theRowReadsTheFirstSentenceOfProse() {
        #expect(SessionsModel.firstSentence("```swift\nlet a = 1\n```\n**Done.** Tests pass now. More.") == "Done.")
        #expect(SessionsModel.firstSentence("| a | b |\n## Fixed the login\nDetails") == "Fixed the login")
        #expect(SessionsModel.firstSentence("Here is the plan: three steps") == "Here is the plan")
        #expect(SessionsModel.firstSentence("```\nonly code\n```") == nil)
    }

    @Test func commandOutputDropsItsFence() throws {
        let run =
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"ls","kind":"execute","status":"completed","content":[{"type":"content","content":{"type":"text","text":"```\na.txt\nb.txt\n```"}}]}"#
        let steps = try timeline([(0, "acp", run)]).steps
        #expect(StepText.output(steps[0]) == "a.txt\nb.txt")
    }

    @Test func toolAndFileStepsReadAsSentences() throws {
        let rows = [
            #"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Searched your notes","kind":"search"}"#,
            #"{"sessionUpdate":"tool_call","toolCallId":"t2","title":"mcp__jira__get_issue","kind":"other"}"#,
            #"{"sessionUpdate":"tool_call","toolCallId":"t3","title":"MCP Tool open_ticket","kind":"execute"}"#,
            #"{"sessionUpdate":"tool_call","toolCallId":"t4","title":"File README.md","kind":"read","locations":[{"path":"docs/README.md"}]}"#,
            #"{"sessionUpdate":"tool_call","toolCallId":"t5","title":"Read lines 1-20 of a.rs","kind":"read","locations":[{"path":"a.rs"}]}"#,
        ]
        let steps = try timeline(rows.enumerated().map { ($0.offset, "acp", $0.element) }).steps
        #expect(
            steps.map(StepText.title) == [
                "Searched your notes", "Used get issue", "Used open ticket", "Read README.md",
                "Read lines 1-20 of a.rs",
            ])
    }

    @Test func asksSayWhatTheyWantInOneSentence() {
        #expect(Session.askLine(kind: "edit", title: "Edit README.md") == "Wants to edit README.md")
        #expect(Session.askLine(kind: "execute", title: "`npm test`") == "Wants to run npm test")
        #expect(Session.askLine(kind: "execute", title: "Terminal") == "Wants to run a command")
        #expect(Session.askLine(kind: nil, title: "") == "Asks you something")
    }

    @Test func settingsUsageAndCommandsComeFromTheAgent() throws {
        let config =
            #"{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","name":"Model","category":"model","currentValue":"opus","options":[{"name":"Opus 5.5","value":"opus"},{"name":"Haiku","value":"haiku"}]},{"id":"mode","name":"Mode","category":"mode","currentValue":"default","options":[{"name":"Default","value":"default"},{"name":"Plan","value":"plan"}]}]}"#
        let mode = #"{"sessionUpdate":"current_mode_update","currentModeId":"plan"}"#
        let usage =
            #"{"sessionUpdate":"usage_update","used":50000,"size":200000,"cost":{"amount":0.84,"currency":"USD"}}"#
        let commands =
            #"{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"review","description":"Review","input":null},{"name":"init","description":"Init"}]}"#
        let timeline = try timeline([(0, "acp", config), (1, "acp", mode), (2, "acp", usage), (3, "acp", commands)])
        #expect(timeline.setting("model")?.current?.name == "Opus 5.5")
        #expect(timeline.setting("mode")?.currentValue == "plan")
        #expect(timeline.usage?.fraction == 0.25)
        #expect(timeline.usage?.cost == 0.84)
        #expect(CommandSuggestions.matches("/re", in: timeline.commands).map(\.name) == ["review"])
        #expect(CommandSuggestions.matches("/review now", in: timeline.commands).isEmpty)
        let files = ["src/auth/login.ts", "src/login.test.ts", "README.md", "docs/logins.md"]
        let found = CommandSuggestions.options("Fix @log", commands: [], files: files)
        #expect(found.map(\.detail) == ["src/auth", "docs", "src"])
        #expect(found.first?.insert == "Fix @src/auth/login.ts ")
        #expect(CommandSuggestions.options("mail me@log", commands: [], files: files).isEmpty)
    }

    @Test func filesListEachPathOnceWithItsLastAction() throws {
        let read = #"{"sessionUpdate":"tool_call","toolCallId":"t1","kind":"read","locations":[{"path":"/r/a.ts"}]}"#
        let edit =
            #"{"sessionUpdate":"tool_call","toolCallId":"t2","kind":"edit","content":[{"type":"diff","path":"/r/a.ts","newText":"x"}]}"#
        let files = FilesTab.files(try timeline([(0, "acp", read), (1, "acp", edit)]).steps)
        #expect(files.map(\.path) == ["/r/a.ts"])
        #expect(files.first?.kind == .edit)
        // A file a command wrote is only in the branch's changes.
        let both = FilesTab.files(try timeline([(0, "acp", read)]).steps, changed: ["/r/a.ts", "docs/new.md"])
        #expect(both.map(\.path) == ["/r/a.ts", "docs/new.md"])
        #expect(both.allSatisfy { $0.kind == .edit })
    }

    @Test func aSentMessageShowsUntilTheAgentEchoesIt() throws {
        let stores = CoreStores()
        let model = SessionsModel(stores: stores) { nil }
        model.noteSent("Fix it", to: "s1")
        model.noteSent("And tests", to: "s1")
        #expect(model.waiting("s1").map(\.text) == ["Fix it", "And tests"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = try decoder.decode(
            SessionUpdateRow.self,
            from: Data(#"{"seq":1,"at":"2026-12-12T10:00:00Z","kind":"user","data":{"text":"Fix it"}}"#.utf8))
        stores.histories.load("s1", rows: [row])
        #expect(model.waiting("s1").map(\.text) == ["And tests"])
    }
}
