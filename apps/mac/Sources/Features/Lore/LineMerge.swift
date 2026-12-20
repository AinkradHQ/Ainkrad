import Foundation

/// A three-way line merge (diff3), the same rule Core merges a save by: what each side changed against `base` is kept;
/// where both changed the same lines differently, that stretch is a conflict holding both versions. Used to rebase this
/// Mac's unsaved text on a version Core merged, and to build the overlap sheet's choices from the page's current text.
enum LineMerge {
    enum Piece: Equatable {
        case clean([String])
        case conflict(ours: [String], theirs: [String])
    }

    /// Which side a conflict keeps: ours, theirs, or theirs then ours.
    enum Keep: Sendable { case ours, theirs, both }

    static func merge(base: String, ours: String, theirs: String) -> [Piece] {
        let b = lines(base)
        let o = lines(ours)
        let t = lines(theirs)
        let mine = hunks(from: b, to: o)
        let their = hunks(from: b, to: t)
        var pieces: [Piece] = []
        var at = 0
        var i = 0
        var j = 0
        func emit(_ lines: [String]) {
            guard !lines.isEmpty else { return }
            if case .clean(let prior) = pieces.last {
                pieces[pieces.count - 1] = .clean(prior + lines)
            } else {
                pieces.append(.clean(lines))
            }
        }
        while i < mine.count || j < their.count {
            // The next change, and every change of either side that touches it (overlapping, or inserting at its edge).
            let start = min(
                i < mine.count ? mine[i].base.lowerBound : .max, j < their.count ? their[j].base.lowerBound : .max)
            var end = start
            var ourGroup: [Hunk] = []
            var theirGroup: [Hunk] = []
            var grew = true
            while grew {
                grew = false
                while i < mine.count, touches(mine[i].base, start, end) {
                    end = max(end, mine[i].base.upperBound)
                    ourGroup.append(mine[i])
                    i += 1
                    grew = true
                }
                while j < their.count, touches(their[j].base, start, end) {
                    end = max(end, their[j].base.upperBound)
                    theirGroup.append(their[j])
                    j += 1
                    grew = true
                }
            }
            emit(Array(b[at..<start]))
            let ourLines = apply(ourGroup, to: b, in: start..<end)
            let theirLines = apply(theirGroup, to: b, in: start..<end)
            if ourGroup.isEmpty {
                emit(theirLines)
            } else if theirGroup.isEmpty || ourLines == theirLines {
                emit(ourLines)
            } else {
                pieces.append(.conflict(ours: ourLines, theirs: theirLines))
            }
            at = end
        }
        emit(Array(b[at...]))
        return pieces
    }

    /// The merged text, each conflict resolved by `keep`; nil when there is a conflict and no `keep`.
    static func text(_ pieces: [Piece], keep: Keep? = nil) -> String? {
        var out: [String] = []
        for piece in pieces {
            switch piece {
            case .clean(let lines): out += lines
            case .conflict(let ours, let theirs):
                guard let keep else { return nil }
                switch keep {
                case .ours: out += ours
                case .theirs: out += theirs
                case .both: out += theirs + ours
                }
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Parts

    /// A stretch of base lines (`base`) that one side replaced by `lines` (an empty stretch: lines inserted there).
    struct Hunk: Equatable {
        let base: Range<Int>
        let lines: [String]
    }

    /// The text's lines; a trailing newline is an empty last line, so joining with "\n" gives the text back.
    static func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }

    /// What `other` changed against `base`, as hunks in base order.
    static func hunks(from base: [String], to other: [String]) -> [Hunk] {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in other.difference(from: base) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var hunks: [Hunk] = []
        var (i, j) = (0, 0)
        while i < base.count || j < other.count {
            if (i < base.count && removed.contains(i)) || (j < other.count && inserted.contains(j)) {
                let start = i
                var lines: [String] = []
                while (i < base.count && removed.contains(i)) || (j < other.count && inserted.contains(j)) {
                    if i < base.count, removed.contains(i) { i += 1 }
                    if j < other.count, inserted.contains(j) {
                        lines.append(other[j])
                        j += 1
                    }
                }
                hunks.append(Hunk(base: start..<i, lines: lines))
            } else {
                i += 1
                j += 1
            }
        }
        return hunks
    }

    /// Whether a hunk belongs to the group spanning `start..<end`: it overlaps it, or touches it at an edge where one of
    /// them only inserts (two inserts at one place, or an insert at a changed stretch's edge, are one change).
    static func touches(_ range: Range<Int>, _ start: Int, _ end: Int) -> Bool {
        if range.lowerBound < end && start < range.upperBound { return true }
        let groupEmpty = start == end
        return (range.isEmpty || groupEmpty) && (range.lowerBound == end || range.upperBound == start)
            || (range.isEmpty && groupEmpty && range.lowerBound == start)
    }

    /// The base stretch `span` with one side's hunks in it applied.
    static func apply(_ hunks: [Hunk], to base: [String], in span: Range<Int>) -> [String] {
        var out: [String] = []
        var at = span.lowerBound
        for hunk in hunks {
            out += base[at..<hunk.base.lowerBound]
            out += hunk.lines
            at = hunk.base.upperBound
        }
        out += base[at..<span.upperBound]
        return out
    }
}
