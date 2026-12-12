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
        guard case .thought(_, _, let seconds) = blocks[1], case .steps(_, let rows, let span, _) = blocks[2] else {
            Issue.record("Unexpected blocks: \(blocks)")
            return
        }
        let steps = rows.compactMap(\.step)
        #expect(seconds == 4)
        #expect(steps.map(\.id) == ["t1", "t2"])
        #expect(Int(span.upperBound.timeIntervalSince(span.lowerBound)) == 64)
        #expect(StepText.detail(steps[1]) == "+1 −1")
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

    @Test func asksSayWhatTheyWantInOneSentence() {
        #expect(Session.askLine(kind: "edit", title: "Edit README.md") == "Wants to edit README.md")
        #expect(Session.askLine(kind: "execute", title: "`npm test`") == "Wants to run a command")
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
