import SwiftUI

/// One line of a diff: kept, added or removed, or a hunk heading ("@@ -1 +1,2 @@").
public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case kept, added, removed, hunk }
    public let kind: Kind
    public let text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    /// The lines that changed between two texts, with up to `context` kept lines around each change. `old` is nil for
    /// a new file.
    public static func lines(old: String?, new: String, context: Int = 3) -> [DiffLine] {
        let before = old.map(Self.split) ?? []
        let after = Self.split(new)
        var removed = Set<Int>()
        var added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        // Walk both texts together: removals at their old place, insertions at their new place.
        var all: [DiffLine] = []
        var (i, j) = (0, 0)
        while i < before.count || j < after.count {
            if i < before.count, removed.contains(i) {
                all.append(DiffLine(.removed, before[i]))
                i += 1
            } else if j < after.count, added.contains(j) {
                all.append(DiffLine(.added, after[j]))
                j += 1
            } else {
                if j < after.count { all.append(DiffLine(.kept, after[j])) }
                i += 1
                j += 1
            }
        }
        return trimmed(all, context: context)
    }

    /// A text's lines. The newline that ends the last line doesn't start another, and an empty text has none.
    static func split(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// The lines of a unified patch, as `git diff` writes it; file headers are left out.
    public static func lines(patch: String) -> [DiffLine] {
        patch.components(separatedBy: "\n").compactMap { line in
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                return nil
            }
            if line.hasPrefix("@@") { return DiffLine(.hunk, line) }
            if line.hasPrefix("+") { return DiffLine(.added, String(line.dropFirst())) }
            if line.hasPrefix("-") { return DiffLine(.removed, String(line.dropFirst())) }
            if line.hasPrefix("\\") { return nil }
            return DiffLine(.kept, String(line.dropFirst(line.hasPrefix(" ") ? 1 : 0)))
        }
    }

    /// Added and removed line counts: "+8 −3".
    public static func counts(_ lines: [DiffLine]) -> (added: Int, removed: Int) {
        (lines.count { $0.kind == .added }, lines.count { $0.kind == .removed })
    }

    /// The sum of several diffs' counts: a branch's or a turn's "+148 −40".
    public static func total(_ counts: [(added: Int, removed: Int)]) -> (added: Int, removed: Int) {
        (counts.map(\.added).reduce(0, +), counts.map(\.removed).reduce(0, +))
    }

    /// Keeps only `context` unchanged lines around each change; a gap becomes a "…" hunk line.
    private static func trimmed(_ lines: [DiffLine], context: Int) -> [DiffLine] {
        let changed = lines.indices.filter { lines[$0].kind != .kept }
        guard !changed.isEmpty else { return [] }
        var keep = Set<Int>()
        for index in changed {
            for near in max(0, index - context)...min(lines.count - 1, index + context) { keep.insert(near) }
        }
        var out: [DiffLine] = []
        var last: Int?
        for index in keep.sorted() {
            if let last, index > last + 1 { out.append(DiffLine(.hunk, "…")) }
            out.append(lines[index])
            last = index
        }
        return out
    }
}

/// A diff drawn as code: green added lines, red removed lines, quiet kept lines, in monospaced text that scrolls
/// sideways rather than wrapping. Long diffs scroll inside `maxHeight`. `wraps`: long lines wrap instead, where
/// every one must be read whole (a change to allow).
public struct CoreDiffView: View {
    let lines: [DiffLine]
    let maxHeight: CGFloat
    let wraps: Bool
    @Environment(\.corePalette) private var palette

    public init(_ lines: [DiffLine], maxHeight: CGFloat = 320, wraps: Bool = false) {
        self.lines = lines
        self.maxHeight = maxHeight
        self.wraps = wraps
    }

    @State private var width: CGFloat = 0

    public var body: some View {
        ScrollView(wraps ? .vertical : [.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Text(sign(line.kind)).foregroundStyle(ink(line.kind)).frame(width: Space.s2)
                        Text(line.text.isEmpty ? " " : line.text).foregroundStyle(ink(line.kind))
                    }
                    .padding(.horizontal, Space.s2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(fill(line.kind))
                }
            }
            .coreFont(size: MacTextSize.meta, design: .monospaced)
            .textSelection(.enabled)
            .padding(.vertical, Space.s1)
            // At least as wide as the well, so the line fills span it; longer lines scroll sideways. A wrapping view
            // takes the width it is given: a floor read from itself would never let it get narrower again.
            .frame(minWidth: wraps ? nil : width, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .coreWell(radius: Radius.control)
    }

    private func sign(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .kept, .hunk: " "
        }
    }

    private func ink(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: palette.tone(.positive)
        case .removed: palette.tone(.critical)
        case .kept: GlassInk.secondary
        case .hunk: GlassInk.tertiary
        }
    }

    /// How strongly an added or removed line's row is tinted.
    private static let tint = 0.1

    private func fill(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: palette.tone(.positive).opacity(Self.tint)
        case .removed: palette.tone(.critical).opacity(Self.tint)
        case .kept, .hunk: .clear
        }
    }
}

/// "+8 −3" in green and red, for a row or a heading.
public struct CoreDiffCounts: View {
    let added: Int
    let removed: Int
    @Environment(\.corePalette) private var palette

    public init(added: Int, removed: Int) {
        self.added = added
        self.removed = removed
    }

    public var body: some View {
        HStack(spacing: Space.s1) {
            if added > 0 { Text("+\(added)").foregroundStyle(palette.tone(.positive)) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(palette.tone(.critical)) }
        }
        .coreFont(size: MacTextSize.meta, weight: .medium, design: .monospaced)
        .accessibilityLabel("\(added) line\(added == 1 ? "" : "s") added, \(removed) removed")
    }
}
