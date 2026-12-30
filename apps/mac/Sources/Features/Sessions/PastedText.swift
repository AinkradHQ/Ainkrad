import Foundation

/// A prompt while it is written, with what was pasted into it.
struct PromptDraft: Equatable {
    /// The words. What the app writes itself (a completed file name, a message tried again) is set here.
    var text = ""
    private(set) var pasted = PastedText()

    init(text: String = "", pasted: PastedText = PastedText()) {
        self.text = text
        self.pasted = pasted
    }

    /// `text` as the prompt box edits it: only there can text have been pasted.
    var edited: String {
        get { text }
        set {
            pasted.note(from: text, to: newValue)
            text = newValue
        }
    }
}

/// What was pasted into a prompt while it was written. Sent with the prompt, so Core's Brain keeps pasted text (a log,
/// code, someone else's words) apart from what the person wrote: it only learns rules from typed words.
struct PastedText: Equatable {
    /// The fewest characters arriving in the prompt box at one go that count as pasted: typing and dictation add fewer.
    // ponytail: judged by size, not read from the clipboard (reading it on every change shows macOS's paste alert).
    // A shorter paste counts as typed, and so does a pasted piece the person edits afterwards.
    static let least = 32
    private(set) var pieces: [String] = []

    /// Notes what `new` gained over `old` at one go, when it is long enough to have been pasted. An emptied prompt
    /// forgets what was pasted.
    mutating func note(from old: String, to new: String) {
        if new.isEmpty { pieces = [] }
        guard new.count - old.count >= Self.least else { return }
        let (before, after) = (Array(old), Array(new))
        let head = zip(before, after).prefix { $0 == $1 }.count
        let tail = zip(before.dropFirst(head).reversed(), after.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        // Trimmed, as the prompt is when it is sent.
        let piece = String(after[head..<after.count - tail]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !piece.isEmpty { pieces.append(piece) }
    }

    /// Where the pieces still are in `text`, in order, as `[start, end)` in Unicode scalars: what Core counts in.
    func ranges(in text: String) -> [[Int]] {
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
        let scalars = text.unicodeScalars
        let offset = { scalars.distance(from: scalars.startIndex, to: $0) }
        return found.sorted { $0.lowerBound < $1.lowerBound }.map { [offset($0.lowerBound), offset($0.upperBound)] }
    }
}
