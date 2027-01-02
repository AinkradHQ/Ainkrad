import Foundation

/// One command of a shell line or script, as ``CommandReading`` reads it.
struct ShellSegment {
    var words: [String] = []
    /// It reads from a pipe.
    var piped = false
    var heredoc = false
    /// The file its output is redirected to.
    var written: String?

    /// The parts of a line or script, each as its words with quotes taken off. Nil for what it can't follow: a
    /// subshell or `$(…)`, an input redirect, an open quote or heredoc.
    static func split(_ command: String) -> [ShellSegment]? {
        var segments: [ShellSegment] = []
        var segment = ShellSegment()
        var word = ""
        var started = false
        var quoted = false
        /// What the next word is, when it isn't an argument.
        var next: (redirect: Bool, heredoc: Bool) = (false, false)
        var heredocs: [(end: String, expands: Bool)] = []
        var text = command[...]

        func endWord() {
            guard started else { return }
            if next.heredoc {
                heredocs.append((word, !quoted))
                segment.heredoc = true
            } else if next.redirect {
                if word != "/dev/null" { segment.written = word }
            } else {
                segment.words.append(word)
            }
            (word, started, quoted) = ("", false, false)
            next = (false, false)
        }
        func endSegment(pipe: Bool) -> Bool {
            endWord()
            guard !next.redirect, !next.heredoc else { return false }
            let empty = segment.words.isEmpty && segment.written == nil
            if !empty { segments.append(segment) }
            segment = ShellSegment(piped: pipe || empty && segment.piped)
            return true
        }

        while let character = text.popFirst() {
            switch character {
            case "'":
                guard let end = text.firstIndex(of: "'") else { return nil }
                word += text[..<end]
                text = text[text.index(after: end)...]
                (started, quoted) = (true, true)
            case "\"":
                (started, quoted) = (true, true)
                var closed = false
                while let inner = text.popFirst() {
                    if inner == "\"" {
                        closed = true
                        break
                    }
                    // It runs what is inside, quotes or not.
                    if inner == "`" || inner == "$" && text.first == "(" { return nil }
                    if inner == "\\", let escaped = text.first, "\"\\$`".contains(escaped) {
                        word.append(text.removeFirst())
                    } else {
                        word.append(inner)
                    }
                }
                guard closed else { return nil }
            case "\\":
                if let escaped = text.popFirst(), !escaped.isNewline {
                    word.append(escaped)
                    (started, quoted) = (true, true)
                }
            case "`", "(", ")": return nil
            case "$" where text.first == "'": return nil
            case "#" where !started: text = text.drop { !$0.isNewline }
            case ";": if !endSegment(pipe: false) { return nil }
            case "|":
                let or = text.first == "|"
                if or || text.first == "&" { text = text.dropFirst() }
                if !endSegment(pipe: !or) { return nil }
            // `&>file`: the `>` that follows redirects.
            case "&" where text.first == ">": endWord()
            case "&":
                if text.first == "&" { text = text.dropFirst() }
                if !endSegment(pipe: false) { return nil }
            case ">":
                // A number right before it is the stream, not an argument.
                if started, !quoted, Int(word) != nil { (word, started) = ("", false) }
                endWord()
                if text.first == ">" { text = text.dropFirst() }
                if text.first == "&" {
                    // `2>&1` joins streams and writes no file.
                    let stream = text.dropFirst().prefix { $0.isNumber }
                    guard !stream.isEmpty else { return nil }
                    text = text.dropFirst(stream.count + 1)
                } else {
                    next = (true, false)
                }
            case "<":
                // Only a heredoc: `<` and `<<<` feed a program something this doesn't follow.
                guard text.first == "<", text.dropFirst().first != "<" else { return nil }
                text = text.dropFirst()
                if text.first == "-" { text = text.dropFirst() }
                endWord()
                next = (false, true)
            case _ where character.isNewline:
                if !endSegment(pipe: false) { return nil }
                for heredoc in heredocs {
                    var closed = false
                    while !closed, !text.isEmpty {
                        let line = text.prefix { !$0.isNewline }
                        text = text.dropFirst(line.count).dropFirst()
                        closed = line.drop { $0 == "\t" } == heredoc.end
                        if !closed, heredoc.expands, line.contains("$(") || line.contains("`") { return nil }
                    }
                    guard closed else { return nil }
                }
                heredocs = []
            case _ where character.isWhitespace: endWord()
            default:
                word.append(character)
                started = true
            }
        }
        guard endSegment(pipe: false), heredocs.isEmpty else { return nil }
        return segments
    }
}
