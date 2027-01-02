import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

struct QuestionChoicesTests {
    @Test func numberedOptionsUnderAQuestionArePicked() {
        let text = """
            I couldn't run it. Which would you like?

            1. **Allow** the command
            2) Skip the tests
            3. Stop here
            """
        #expect(QuestionChoices.parse(text) == ["Allow the command", "Skip the tests", "Stop here"])
    }

    @Test func aListWithoutAQuestionOrWithOneItemIsNotAChoice() {
        #expect(QuestionChoices.parse("Done:\n1. Added shout\n2. Added tests") == nil)
        #expect(QuestionChoices.parse("Want this?\n1. Yes") == nil)
    }

    @Test func aSecondListStartsOverFromItsFirstLine() {
        let text = "Done:\n1. Added shout\n2. Added tests\n\nWhich next?\n1. Ship it\n2. Wait"
        #expect(QuestionChoices.parse(text) == ["Ship it", "Wait"])
    }

    /// A numbered list is what to answer with only when the question leads into it.
    @Test func aListTheQuestionIsAboutIsNotAChoice() {
        let review = """
            I found three things:

            1. The token is logged
            2. The retry never stops
            3. A test is skipped

            Should I make these three fixes on the PR branch?
            """
        #expect(QuestionChoices.parse(review) == nil)
        #expect(QuestionChoices.parse("Is it done? Yes.\n\nWhat changed:\n1. Added shout\n2. Added tests") == nil)
        #expect(QuestionChoices.parse("Which one?\n1. Keep both\n2. Keep mine\nOr should I stop?") == nil)
        #expect(
            QuestionChoices.parse("Which one?\n\n1. Keep both\n2. Keep mine\n\nSay which.") == [
                "Keep both", "Keep mine",
            ])
    }

    @MainActor @Test func aPickedChoiceGoesOutWithoutTheDraftOrItsImages() async throws {
        let core = GatedCore()
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let stores = CoreStores()
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        stores.sessions.load([
            Session(
                id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Task", state: .waiting, branch: "b",
                branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
                archived: false, createdAt: at, updatedAt: at)
        ])
        let model = SessionsModel(stores: stores) { connection }
        model.selection = "a"
        model.reply = "half a thought"
        model.attach([Attachment(name: "shot.png", mime: .imagePng, data: Data([1]))])
        let sent = Task { await model.sendReply(text: "2. Keep both") }
        for _ in 0..<300 where !(await core.holds("/prompt")) { try await Task.sleep(for: .milliseconds(10)) }
        await core.release("/prompt")
        await sent.value
        #expect(model.waiting("a").map(\.text) == ["2. Keep both"])
        // The agent's words: all marked as not typed, and never sent as typed by the person.
        let data = try #require(await core.sent("/prompt"))
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(body?["pasted"] as? [[Int]] == [[0, 12]])
        #expect(body?["typed"] as? Bool == false)
        #expect(model.reply == "half a thought")
        #expect(model.attachments["a"]?.map(\.name) == ["shot.png"])
    }
}
