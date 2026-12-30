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
        #expect(pasted.pieces.isEmpty)
        pasted.note(from: text, to: text + log + "\n")
        #expect(pasted.pieces == [log])
        // "Why? " is 5 characters; the é and the emoji after it are one scalar and two.
        #expect(pasted.ranges(in: "Why? " + log) == [[5, 5 + log.unicodeScalars.count]])
        #expect(pasted.ranges(in: "é👍🏽 " + log) == [[4, 4 + log.unicodeScalars.count]])
    }

    @Test func aPasteOverASelectionIsOnlyWhatCameIn() {
        var pasted = PastedText()
        pasted.note(from: "See OLD here", to: "See \(log) here")
        #expect(pasted.pieces == [log])
    }

    @Test func aShortPasteAndAnEditedOneCountAsTyped() {
        var pasted = PastedText()
        pasted.note(from: "Use ", to: "Use feat/brain-record")
        #expect(pasted.pieces.isEmpty)
        pasted.note(from: "", to: log)
        #expect(pasted.ranges(in: "error: the lockfile is fine") == [])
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

    @Test func onlyWhatThePromptBoxEditsCanBePasted() {
        var draft = PromptDraft()
        // A file name the app completed, or a message tried again: long, at one go, and not pasted.
        draft.text = "@Sources/Features/Sessions/SessionComposer.swift "
        #expect(draft.pasted.pieces.isEmpty)
        draft.edited = draft.text + log
        #expect(draft.pasted.pieces == [log])
    }
}
