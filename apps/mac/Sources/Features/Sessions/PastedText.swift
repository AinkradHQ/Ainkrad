import Foundation

/// A prompt while it is written, with what was pasted into it.
struct PromptDraft: Equatable {
    private var words = ""
    private(set) var pasted = PastedText()

    init(text: String = "", pasted: PastedText = PastedText()) {
        words = text
        self.pasted = pasted
    }

    /// The words. Set here by the app itself (a completed file name, a message tried again): nobody typed those,
    /// so the app no longer says the prompt was typed.
    var text: String {
        get { words }
        set {
            pasted.wrote(newValue)
            words = newValue
        }
    }

    /// `text` as the prompt box edits it: only there can text have been typed or pasted.
    var edited: String {
        get { words }
        set {
            pasted.note(from: words, to: newValue)
            words = newValue
        }
    }
}

/// What was pasted into a prompt while it was written. Sent with the prompt, so Core's Brain keeps pasted text (a log,
/// code, someone else's words) apart from what the person wrote: it only learns rules from typed words, and saves
/// one by itself only from a prompt this app saw typed (`typed(in:)`).
struct PastedText: Equatable {
    /// The fewest characters arriving in the prompt box at one go that are marked as pasted.
    // ponytail: judged by size, not read from the clipboard (reading it on every change shows macOS's paste alert).
    // What arrives shorter is not marked, and neither is a pasted piece the person edits: both make `unsure`.
    static let least = 32
    /// The most characters typing adds at one go: a key, a composed character, a small autocorrection.
    static let keyed = 3
    private(set) var pieces: [String] = []
    /// Something arrived that nobody was seen typing and that isn't marked: a short paste, dictation, a text
    /// replacement, or words the app wrote.
    private(set) var unsure = false

    /// Text nobody typed or pasted here: an option of the agent's the person picked. All of it is marked.
    static func foreign(_ text: String) -> PastedText { PastedText(pieces: [text], unsure: true) }

    /// Notes what `new` gained over `old` at one go, by what arrived (a paste over a selection too). An emptied
    /// prompt forgets everything.
    mutating func note(from old: String, to new: String) {
        guard !new.isEmpty else {
            self = PastedText()
            return
        }
        // A key at the end, by far the most common change: nothing to measure.
        if new.count - old.count <= Self.keyed, new.hasPrefix(old) { return }
        let (before, after) = (Array(old), Array(new))
        let head = zip(before, after).prefix { $0 == $1 }.count
        let tail = zip(before.dropFirst(head).reversed(), after.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        let arrived = after[head..<after.count - tail]
        guard arrived.count > Self.keyed else { return }
        // Trimmed, as the prompt is when it is sent.
        let piece = String(arrived).trimmingCharacters(in: .whitespacesAndNewlines)
        if arrived.count >= Self.least, !piece.isEmpty { pieces.append(piece) } else { unsure = true }
    }

    /// Notes that the app itself set the prompt to `text`.
    mutating func wrote(_ text: String) {
        if text.isEmpty { self = PastedText() } else { unsure = true }
    }

    /// Whether everything in `text` outside `ranges(in:)` was seen typed: nothing unsure arrived, and every pasted
    /// piece is still there as it was pasted.
    func typed(in text: String) -> Bool { !unsure && found(in: text).count == pieces.count }

    /// Where the pieces still are in `text`, in order, as `[start, end)` in Unicode scalars: what Core counts in.
    func ranges(in text: String) -> [[Int]] {
        let scalars = text.unicodeScalars
        let offset = { scalars.distance(from: scalars.startIndex, to: $0) }
        return found(in: text).sorted { $0.lowerBound < $1.lowerBound }
            .map { [offset($0.lowerBound), offset($0.upperBound)] }
    }

    private func found(in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for piece in pieces {
            var from = text.startIndex
            while let range = text.range(of: piece, options: .literal, range: from..<text.endIndex) {
                if !found.contains(where: { $0.overlaps(range) }) {
                    found.append(range)
                    break
                }
                from = range.upperBound
            }
        }
        return found
    }
}
