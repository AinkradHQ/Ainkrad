import AinkradKit
import Foundation

/// What a shell command does: the sentence of a step whose agent described nothing (findings #34, #191, #230, #335:
/// raw shell lines, cut in the middle). No model and no request to the agent. It names a sentence only when it knows
/// every part of the line: a wrong confident sentence is the defect, "Ran a command" is always fine.
enum CommandReading: Equatable {
    /// The files it reads, as written; none when the command doesn't say which.
    case read([String])
    /// What it searched for, when that reads as words.
    case searched(String?)
    case did(String)

    var sentence: String {
        switch self {
        case .read(let files):
            if files.count > 1 {
                "Read \(files.count) files"
            } else if files.first?.contains("*") == true {
                "Read files"
            } else {
                "Read \(files.first.flatMap(Self.fileName) ?? "a file")"
            }
        case .searched(let words): words.map { "Searched for \($0)" } ?? "Searched the code"
        case .did(let sentence): sentence
        }
    }

    /// A command of several parts is said by the one that matters most, the first of equals. Nil when any part is
    /// one it doesn't know.
    static func of(_ command: String) -> CommandReading? {
        parts(command)?.reduce(nil as Part?) { best, next in next.rank > (best?.rank ?? -1) ? next : best }?.reading
    }

    /// A reading and its weight: 0 looks around, 1 reads, 2 searches, 3 asks git or GitHub, 4 and 5 build and test,
    /// 6 and 7 change things, 8 commits, 9 deletes.
    private typealias Part = (rank: Int, reading: CommandReading)

    private static func part(_ rank: Int, _ sentence: String) -> Part { (rank, .did(sentence)) }

    private static func parts(_ command: String) -> [Part]? {
        guard let segments = ShellSegment.split(command) else { return nil }
        var found: [Part] = []
        for segment in segments {
            let words = segment.words.drop { $0.wholeMatch(of: #/[A-Za-z_]\w*=.*/#) != nil }
            guard let first = words.first else {
                // `> file` empties it.
                if segment.written != nil { return nil }
                continue
            }
            let name = (first as NSString).lastPathComponent
            let args = Array(words.dropFirst())
            // A heredoc is data only for a plain file write.
            if segment.heredoc, name != "cat" || segment.written == nil { return nil }
            if segment.piped {
                guard isFilter(name, args), segment.written == nil else { return nil }
            } else if ["bash", "sh", "zsh"].contains(name), args.count == 2, ["-c", "-lc"].contains(args[0]) {
                guard segment.written == nil, let inner = parts(args[1]) else { return nil }
                found += inner
            } else {
                let quiet = ["cd", "echo", "printf", "true", "pwd", "export", "set"].contains(name)
                let reading = quiet ? nil : one(name, args)
                if let written = segment.written {
                    // A redirect writes the file, whatever read its content.
                    guard quiet || name == "cat" || reading != nil else { return nil }
                    if let reading, reading.rank >= 4 {
                        found.append(reading)
                    } else {
                        found.append(part(7, "Wrote \(fileName(written) ?? "a file")"))
                    }
                } else if !quiet {
                    guard let reading else { return nil }
                    found.append(reading)
                }
            }
        }
        return found
    }

    /// What only passes on what a pipe gives it: these write no file and run no program.
    private static func isFilter(_ name: String, _ args: [String]) -> Bool {
        switch name {
        case "head", "tail", "wc", "grep", "jq", "cut", "tr", "cat": true
        case "rg": search(name, args) != nil
        case "sort": plain(args, flags: "-u -r -n -h -V -f -b", valued: "-k -t") != nil
        case "base64": plain(args, flags: "-d -D --decode") != nil
        case "sed": args.count == 2 && args[0] == "-n" && isPrint(args[1])
        default: false
        }
    }

    /// `1,60p`: a sed script that only prints.
    private static func isPrint(_ script: String) -> Bool {
        script.wholeMatch(of: #/\d+(?:,(?:\d+|\$))?p/#) != nil
    }

    /// The arguments that are no flag, when every flag is one of `flags`, or one of `valued`, which takes a value
    /// (the next word unless attached). Short ones may be bundled, and `-20` is a count. Nil for any other flag.
    private static func plain(_ args: [String], flags: String = "", valued: String = "") -> [String]? {
        let flags = Set(flags.split(separator: " ").map(String.init))
        let valued = Set(valued.split(separator: " ").map(String.init))
        var plain: [String] = []
        var rest = args[...]
        while let word = rest.popFirst() {
            guard word.count > 1, word.hasPrefix("-") else {
                plain.append(word)
                continue
            }
            let name = String(word.prefix { $0 != "=" })
            if word == "--" || flags.contains(name) || word.dropFirst().allSatisfy(\.isNumber) { continue }
            if valued.contains(name) {
                if name == word { rest = rest.dropFirst() }
                continue
            }
            guard !word.hasPrefix("--") else { return nil }
            var letters = word.dropFirst()
            while let letter = letters.popFirst() {
                if valued.contains("-\(letter)") {
                    if letters.isEmpty { rest = rest.dropFirst() }
                    break
                }
                guard flags.contains("-\(letter)") else { return nil }
            }
        }
        return plain
    }

    /// One program and its arguments, in the shapes it knows; nil for anything else.
    private static func one(_ name: String, _ args: [String]) -> Part? {
        var script = name.hasSuffix(".sh") ? name : nil
        if ["bash", "sh", "zsh", "python", "python3", "node"].contains(name), let first = args.first,
            first.wholeMatch(of: #/[\w.\/\-]+\.(?:sh|py|js|mjs|ts)/#) != nil
        {
            script = fileName(first)
        }
        if let script {
            return args.contains("--dry-run") ? part(5, "Checked \(script) with a dry run") : part(6, "Ran \(script)")
        }
        func read(_ files: [String]?) -> Part? { files.map { (rank: 1, reading: CommandReading.read($0)) } }

        switch name {
        case "cat": return read(plain(args, flags: "-n -A -b"))
        case "head", "tail": return read(plain(args, flags: "-q", valued: "-n -c"))
        case "sed":
            guard args.count > 2, args[0] == "-n", isPrint(args[1]) else { return nil }
            return read(plain(Array(args.dropFirst(2))))
        // `-h` is human sizes here, not help.
        case "ls": return named(args, 0, "Listed files", flags: "-l -a -h -A -R -1 -t -r -S -d -F -G")
        case "wc": return named(args, 0, "Counted lines", flags: "-l -w -c -m")
        case "grep", "rg": return search(name, args)
        case "rm":
            guard let files = plain(args, flags: "-r -f -R -v"), !files.isEmpty else { return nil }
            return part(9, "Deleted \((files.count == 1 ? fileName(files[0]) : nil) ?? "files")")
        case "git": return git(args)
        case "gh": return gh(args)
        case "pytest", "jest", "vitest":
            if name == "vitest", let verb = args.first, ["list", "init", "bench"].contains(verb) { return nil }
            let flags = "-v -q -x -s --runInBand --coverage --ci --silent"
            return named(args, 5, "Ran the tests", flags: flags, valued: "-k -m")
        default: return task(name, args)
        }
    }

    /// `sentence`, when every flag is one of the verb's own.
    private static func named(
        _ args: [String], _ rank: Int, _ sentence: String, flags: String = "", valued: String = ""
    ) -> Part? {
        plain(args, flags: flags, valued: valued).map { _ in part(rank, sentence) }
    }

    /// A search, naming the word only when every flag is a known one: another may take the next word as its value.
    private static func search(_ name: String, _ args: [String]) -> Part? {
        // These search nothing, or run a program.
        let other = ["--help", "--version", "--files", "--type-list", "--pre"]
        guard !args.contains(where: { arg in other.contains { arg.hasPrefix($0) } }) else { return nil }
        // A version, or `rg`'s help; `grep -h` only hides file names.
        if args.contains("-V") || name == "rg" && args.contains("-h") { return nil }
        // The two read some letters differently: `rg -r` takes a value, `grep -r` does not.
        let both = "-n -i -w -x -l -c -o -q -s -v -F -P -H -I "
        let around = "-A -B -C -m "
        let words =
            name == "rg"
            ? plain(
                args, flags: both + "-L -S -U -u --hidden --no-ignore", valued: around + "-M -g -t -T --glob --type")
            : plain(args, flags: both + "-r -R -E -L", valued: around + "--include --exclude --exclude-dir")
        let word = words?.first.flatMap { $0.wholeMatch(of: #/[\w .:\-]{1,40}/#) == nil ? nil : $0 }
        return (rank: 2, reading: .searched(word))
    }

    /// A build tool's verb: `pnpm test`, `cargo build`, `npm install`. Each tool lists the flags it may carry; one
    /// that only lists, compiles or explains is on none.
    private static func task(_ name: String, _ args: [String]) -> Part? {
        let tests = part(5, "Ran the tests")
        let build = part(4, "Built the project")
        let install = part(6, "Installed packages")
        let style = part(4, "Checked the code style")
        switch name {
        case "cargo":
            let flags =
                "--release --all --workspace --all-features --all-targets --no-fail-fast -q --quiet --lib --bins "
                + "--tests --nocapture --exact --check"
            let words = plain(args, flags: flags, valued: "-p --package --features --target --test -D")
            switch words?.first {
            case "test": return tests
            case "nextest": return words?.dropFirst().first == "run" ? tests : nil
            case "build": return build
            case "check": return part(4, "Checked that it builds")
            case "clippy": return style
            case "fmt": return args.contains("--check") ? style : part(6, "Formatted the code")
            case "add", "install": return install
            default: return nil
            }
        case "swift":
            let words = plain(
                args, flags: "-q --quiet --parallel --strict -r --recursive -p -i --in-place",
                valued: "--filter --package-path -c --configuration -j --product --target")
            switch words?.first {
            case "test": return words?.count == 1 ? tests : nil
            case "build": return build
            case "format":
                if words?.dropFirst().first == "lint" { return part(4, "Checked the formatting") }
                return args.contains("-i") || args.contains("--in-place") ? part(6, "Formatted the code") : nil
            default: return nil
            }
        case "go":
            let words = plain(args, flags: "-v -race -cover", valued: "-run -count")
            return words?.first == "test" ? tests : words?.first == "build" ? build : nil
        case "make":
            // Every target must be one it knows; tests say more than the build before them.
            guard let targets = plain(args, flags: "-s --silent -j", valued: "-C"), !targets.isEmpty,
                targets.allSatisfy({ $0 == "test" || $0 == "build" })
            else { return nil }
            return targets.contains("test") ? tests : build
        case "npm", "pnpm", "yarn", "bun":
            let flags =
                "-r --recursive -s --silent -D --save-dev -E -g --global --frozen-lockfile --run --coverage "
                + "--runInBand --ci"
            var words = plain(args, flags: flags, valued: "--filter -F -C --prefix --workspace")?[...]
            let runs = words?.first == "run"
            if runs { words = words?.dropFirst() }
            switch words?.first {
            case "test": return tests
            case "build": return build
            case "install", "i", "add", "ci": return runs ? nil : install
            default: return nil
            }
        case "pip", "pip3", "brew":
            return plain(args, flags: "-U --upgrade -q", valued: "-r")?.first == "install" ? install : nil
        default: return nil
        }
    }

    private static func git(_ args: [String]) -> Part? {
        var words = SessionTimeline.gitCommand(args[...])
        guard let verb = words.popFirst() else { return nil }
        let rest = Array(words)
        switch verb {
        case "status": return named(rest, 3, "Checked what changed", flags: "-s --short --porcelain -b --branch -u")
        case "diff":
            let flags = "--stat --cached --staged --name-only --name-status --shortstat --no-color"
            return named(rest, 3, "Looked at the changes", flags: flags, valued: "-U --unified")
        case "log":
            let flags = "--oneline --stat --graph --all --no-merges -p --name-only --no-color --format --pretty"
            let valued = "-n --max-count --author --since"
            return named(rest, 3, "Read the history", flags: flags, valued: valued)
        case "show": return named(rest, 3, "Read a commit", flags: "--stat --name-only --format --pretty")
        case "add": return named(rest, 6, "Staged the changes", flags: "-A --all -u")
        case "commit":
            let flags = "-a --all --amend --no-edit -s --no-verify -q"
            return named(rest, 8, "Committed the changes", flags: flags, valued: "-m --message")
        case "push":
            // `:branch` deletes it, `+branch` overwrites it.
            guard !rest.contains(where: { $0.hasPrefix(":") || $0.hasPrefix("+") }) else { return nil }
            return named(rest, 7, "Pushed the commits", flags: "-u --set-upstream --no-verify -q")
        case "pull": return named(rest, 6, "Pulled the latest commits", flags: "--rebase --no-rebase --ff-only -q")
        case "fetch": return named(rest, 3, "Fetched the latest commits", flags: "--all --prune -p -q")
        // With a name it makes a branch.
        case "branch":
            let words = plain(rest, flags: "-a -r -v --show-current --list")
            return words == [] ? part(3, "Listed the branches") : nil
        case "grep": return search(verb, rest)
        default: return nil
        }
    }

    private static func gh(_ args: [String]) -> Part? {
        let rest = Array(args.dropFirst(2))
        let shared = "--json --jq -q --repo -R --limit -L "
        let listed = shared + "--state -s --author --label"
        let ran = shared + "--workflow -w --job -j --branch -b --status"
        switch (args.first, args.dropFirst().first) {
        case ("pr", "create"):
            let valued = "--title -t --body -b --base -B --head -H --repo -R"
            return named(rest, 8, "Opened a pull request", flags: "--draft -d --fill -f", valued: valued)
        case ("pr", "view"), ("pr", "list"):
            return named(rest, 3, "Read the pull request", flags: "--comments", valued: listed)
        case ("run", "view"), ("run", "list"):
            return named(rest, 3, "Read the CI run", flags: "--log --log-failed", valued: ran)
        case ("issue", "view"), ("issue", "list"):
            return named(rest, 3, "Read the issues", flags: "--comments", valued: listed)
        default: return nil
        }
    }

    /// A path's last part; nil for a variable or a glob, which name nothing the person knows (#230).
    static func fileName(_ path: String) -> String? {
        guard !path.contains("$"), !path.contains("*") else { return nil }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty || name == "." || name == "/" ? nil : name
    }
}
