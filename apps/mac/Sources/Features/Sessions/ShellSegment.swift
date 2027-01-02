import Foundation

/// One command of a shell line or script, as ``CommandReading`` reads it.
struct ShellSegment {
    var words: [String] = []
    /// It reads from a pipe.
    var piped = false
    var heredoc = false
    /// The files its output is redirected to.
    var written: [String] = []

    /// The parts of a line or script, each as its words with quotes taken off. Nil for what it can't follow: a
    /// subshell, what the shell expands (`$`, `{…}`), an input redirect, a stream joined to anything but `2>&1`, an
    /// open quote or heredoc, and text that Swift and the shell would cut differently.
    static func split(_ command: String) -> [ShellSegment]? {
        // After a `\`, a CRLF is an escaped return and then a line end; anywhere else it ends the line.
        guard !command.contains("\\\r\n") else { return nil }
        let command = command.replacingOccurrences(of: "\r\n", with: "\n")
        // A mark joined to a `(` hides it from a Character comparison, and the shell splits at no other spaces.
        let unclear = command.contains {
            $0.unicodeScalars.count > 1 && $0.unicodeScalars.contains(where: \.isASCII)
                || $0.isWhitespace && !" \t\n".contains($0)
        }
        guard !unclear else { return nil }
        var segments: [ShellSegment] = []
        var segment = ShellSegment()
        var word = ""
        var started = false
        var quoted = false
        /// What the next word is, when it isn't an argument.
        var next: (redirect: Bool, heredoc: Bool) = (false, false)
        /// The heredoc under way is `<<-`, which alone drops its lines' leading tabs.
        var dashed = false
        /// The stream number of the redirect under way, "" for a bare `>`.
        var stream = ""
        var heredocs: [(end: String, expands: Bool, dashed: Bool)] = []
        var text = command[...]

        func endWord() {
            guard started else { return }
            if next.heredoc {
                heredocs.append((word, !quoted, dashed))
                segment.heredoc = true
            } else if next.redirect {
                // Only errors thrown away write nothing.
                if stream != "2" || word != "/dev/null" { segment.written.append(word) }
            } else {
                segment.words.append(word)
            }
            (word, started, quoted) = ("", false, false)
            next = (false, false)
        }
        func endSegment(pipe: Bool) -> Bool {
            endWord()
            guard !next.redirect, !next.heredoc else { return false }
            let empty = segment.words.isEmpty && segment.written.isEmpty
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
                    // It runs what is inside, quotes or not; `${…}` can put in words that aren't here.
                    if inner == "`" || inner == "$" && (text.first == "(" || text.first == "{") { return nil }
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
            case "`", "(", ")", "$", "{": return nil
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
                let number = started && !quoted && Int(word) != nil ? word : ""
                if !number.isEmpty { (word, started) = ("", false) }
                endWord()
                stream = number
                if text.first == ">" { text = text.dropFirst() }
                if text.first == "&" {
                    // `2>&1` joins errors to the output and writes no file; `>&1name` would write one.
                    let after = text.dropFirst(2).first
                    guard stream == "2", text.dropFirst().first == "1",
                        after.map({ $0.isWhitespace || ";|&".contains($0) }) ?? true
                    else { return nil }
                    text = text.dropFirst(2)
                } else {
                    next = (true, false)
                }
            case "<":
                // Only a heredoc: `<` and `<<<` feed a program something this doesn't follow.
                guard text.first == "<", text.dropFirst().first != "<" else { return nil }
                text = text.dropFirst()
                endWord()
                dashed = text.first == "-"
                if dashed { text = text.dropFirst() }
                next = (false, true)
            case _ where character.isNewline:
                if !endSegment(pipe: false) { return nil }
                for heredoc in heredocs {
                    var closed = false
                    while !closed, !text.isEmpty {
                        let line = text.prefix { !$0.isNewline }
                        text = text.dropFirst(line.count).dropFirst()
                        closed = (heredoc.dashed ? line.drop { $0 == "\t" } : line) == heredoc.end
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
