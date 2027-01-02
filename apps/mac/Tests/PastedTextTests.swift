import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// What counts as pasted in a prompt, and where Core is told it is.
struct PastedTextTests {
    private let log = "error: the lockfile is frozen and can't be updated"

    @Test func aLongPieceArrivingAtOnceIsPastedAndTypingIsNot() {
        var pasted = PastedText()
        var text = ""
        for character in "Why? " {
            pasted.note(from: text, to: text + String(character))
            text.append(character)
        }
        #expect(pasted.pieces.isEmpty && pasted.typed(in: text))
        pasted.note(from: text, to: text + log + "\n")
        #expect(pasted.pieces == [log])
        // Marked, so the rest still counts as seen typed.
        #expect(pasted.typed(in: text + log))
        // "Why? " is 5 characters; the é and the emoji after it are one scalar and two.
        #expect(pasted.ranges(in: "Why? " + log) == [[5, 5 + log.unicodeScalars.count]])
        #expect(pasted.ranges(in: "é👍🏽 " + log) == [[4, 4 + log.unicodeScalars.count]])
    }

    @Test func aPasteOverASelectionIsOnlyWhatCameIn() {
        var pasted = PastedText()
        pasted.note(from: "See OLD here", to: "See \(log) here")
        #expect(pasted.pieces == [log])
        // Measured by what came in, not by how much longer the prompt got.
        let long = String(repeating: "x", count: 40)
        pasted.note(from: "See \(log) here \(long)", to: "See \(log) here \(log)")
        #expect(pasted.pieces == [log, log])
    }

    @Test func aShortPasteAndAnEditedOneAreNotMarkedAndThePromptNoLongerCountsAsTyped() {
        var short = PastedText()
        short.note(from: "Use ", to: "Use feat/brain-record")
        #expect(short.pieces.isEmpty && !short.typed(in: "Use feat/brain-record"))
        var edited = PastedText()
        edited.note(from: "", to: log)
        #expect(edited.typed(in: log))
        #expect(edited.ranges(in: "error: the lockfile is fine") == [])
        #expect(!edited.typed(in: "error: the lockfile is fine"))
        // A small autocorrection is typing.
        var corrected = PastedText()
        corrected.note(from: "I recieve", to: "I receive")
        #expect(corrected.typed(in: "I receive"))
    }

    @Test func wordsNobodyTypedHereAreAllMarkedAndNeverCountAsTyped() {
        let picked = PastedText.foreign("2. Keep both")
        #expect(picked.ranges(in: "2. Keep both") == [[0, 12]])
        #expect(!picked.typed(in: "2. Keep both"))
    }

    @Test func theSamePiecePastedTwiceIsMarkedTwiceAndAnEmptiedPromptForgets() {
        var pasted = PastedText()
        pasted.note(from: "", to: log)
        pasted.note(from: log, to: log + " " + log)
        let count = log.unicodeScalars.count
        #expect(pasted.ranges(in: log + " " + log) == [[0, count], [count + 1, 2 * count + 1]])
        pasted.note(from: log + " " + log, to: "")
        #expect(pasted.pieces.isEmpty)
    }

    private func session(_ state: Components.Schemas.SessionState) -> Session {
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        return Session(
            id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Task", state: state, branch: "b",
            branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
            archived: false, createdAt: at, updatedAt: at)
    }

    @MainActor @Test func aReplyTypedKeyByKeyIsSentAsTyped() async throws {
        let core = GatedCore()
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let stores = CoreStores()
        stores.sessions.load([session(.waiting)])
        let model = SessionsModel(stores: stores) { connection }
        model.selection = "a"
        for character in "Use tabs here" { model.editedReply.append(character) }
        let sent = Task { await model.sendReply() }
        for _ in 0..<300 where !(await core.holds("/prompt")) { try await Task.sleep(for: .milliseconds(10)) }
        await core.release("/prompt")
        await sent.value
        let data = try #require(await core.sent("/prompt"))
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(body?["typed"] as? Bool == true)
        #expect(body?["pasted"] == nil)
    }

    @MainActor @Test func aFailedSessionsMessageTriedAgainIsSentAsNotTyped() throws {
        let failed = session(.failed)
        let text = "remember: " + log
        let defaults = try #require(UserDefaults(suiteName: "pasted-text-tests"))
        defer { defaults.removePersistentDomain(forName: "pasted-text-tests") }
        let body = Operations.CreateSession.Input.Body.JsonPayload.again(
            failed, text, defaults: defaults, in: CoreStores())
        // Its marks stayed with the failed session, so none of it counts as the person's typing.
        #expect(body.pasted == [[0, text.unicodeScalars.count]])
        #expect(body.typed == false)
        #expect(body.projectId == "p1" && body.runnerId == "r" && body.prompt == text)
        // Run again elsewhere: the same message, with another agent on another machine.
        let moved = Operations.CreateSession.Input.Body.JsonPayload.again(
            failed, text, agent: "codex", runner: "r2", defaults: defaults, in: CoreStores())
        #expect(moved.agent == "codex" && moved.runnerId == "r2" && moved.prompt == text && moved.typed == false)
    }

    @Test func onlyWhatThePromptBoxEditsCanBePasted() {
        var draft = PromptDraft()
        // A file name the app completed, or a message tried again: long, at one go, and not pasted.
        draft.text = "@Sources/Features/Sessions/SessionComposer.swift "
        #expect(draft.pasted.pieces.isEmpty)
        // Nobody typed it either, so the app doesn't say the prompt was typed, until it is emptied.
        #expect(!draft.pasted.typed(in: draft.text))
        draft.edited = draft.text + log
        #expect(draft.pasted.pieces == [log])
        draft.edited = ""
        draft.edited = "o"
        #expect(draft.pasted.typed(in: "o"))
    }
}
