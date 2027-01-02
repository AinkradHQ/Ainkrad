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
    /// one it doesn't know, when two that change things matter alike, and when a script ran beside a write.
    static func of(_ command: String) -> CommandReading? {
        guard let found = parts(command), let top = found.map(\.rank).max() else { return nil }
        let best = found.filter { $0.rank == top }.map(\.reading)
        // From 6 up a part changes something, and naming one of two hides the other.
        if top >= 6, best.contains(where: { $0 != best[0] }) { return nil }
        // Only a script reads "Ran …" at 6.
        let ran = found.contains { $0.rank == 6 && $0.reading.sentence.hasPrefix("Ran ") }
        if ran, found.contains(where: { $0.reading.sentence.hasPrefix("Wrote ") }) { return nil }
        return best[0]
    }

    /// A reading and its weight: 0 looks around, 1 reads, 2 searches, 3 asks git or GitHub, 4 and 5 build and test,
    /// 6 and 7 change things, 8 commits, 9 deletes.
    private typealias Part = (rank: Int, reading: CommandReading)

    private static func part(_ rank: Int, _ sentence: String) -> Part { (rank, .did(sentence)) }

    private static func parts(_ command: String) -> [Part]? {
        guard let segments = ShellSegment.split(command) else { return nil }
        var found: [Part] = []
        let moved = segments.contains { $0.words.contains("cd") }
        for segment in segments {
            let sets = segment.words.prefix { $0.wholeMatch(of: #/[A-Za-z_]\w*=.*/#) != nil }.count
            let words = segment.words.dropFirst(sets)
            // A bare assignment changes what later parts do, and `> file` empties a file.
            guard let first = words.first else { return nil }
            // A variable set for a program can make it run another (`GIT_EXTERNAL_DIFF=./x git diff`).
            guard sets == 0, let name = program(first) else { return nil }
            let args = Array(words.dropFirst())
            if setsVariable(name, args) { return nil }
            // A heredoc is data only for a plain file write.
            if segment.heredoc, name != "cat" || segment.written.isEmpty { return nil }
            if segment.piped {
                guard isFilter(name, args), segment.written.isEmpty else { return nil }
            } else if ["bash", "sh", "zsh"].contains(name), args.count == 2, ["-c", "-lc"].contains(args[0]) {
                guard segment.written.isEmpty, let inner = parts(args[1]) else { return nil }
                found += inner
            } else {
                let quiet = ["cd", "echo", "printf", "true", "pwd", "export", "set"].contains(name)
                let reading = quiet ? nil : one(name, args)
                if !segment.written.isEmpty {
                    // A redirect writes the file, whatever read its content. What builds, tests or changes things
                    // would hide that behind its own sentence, so it says nothing.
                    guard quiet || name == "cat" || reading.map({ $0.rank < 4 }) == true else { return nil }
                    // A file outside the folder, or one only the shell can name, is more than a sentence would say.
                    for written in segment.written {
                        if written.hasPrefix("/") || written.hasPrefix("~") || written.contains("..")
                            || written.contains("$")
                        {
                            return nil
                        }
                        found.append(part(7, "Wrote \(fileName(written) ?? "a file")"))
                    }
                } else if !quiet {
                    guard let reading else { return nil }
                    found.append(reading)
                }
            }
        }
        // A write (7) and a delete (9) name their file. Two of a kind would be said as one, and after a `cd` the
        // name says nothing about where the file is.
        let writes = found.filter { $0.rank == 7 }.count
        let deletes = found.filter { $0.rank == 9 }.count
        if writes > 1 || deletes > 1 || (moved && writes + deletes > 0) { return nil }
        return found
    }

    /// Whether a shell builtin is given what can set a variable, and so change what runs after it.
    private static func setsVariable(_ name: String, _ args: [String]) -> Bool {
        switch name {
        case "export": args.contains { $0.contains("=") }
        case "printf": args.first?.hasPrefix("-v") == true
        case "set": !args.allSatisfy { $0 == "pipefail" || $0.wholeMatch(of: #/-[euxo]+/#) != nil }
        default: false
        }
    }

    /// The tool a command's first word names: a bare name, or one in a usual bin folder. Any other path is a program of
    /// its own, whatever it is called (`./git`); a script is said by its own name, so it stands.
    private static func program(_ word: String) -> String? {
        let name = (word as NSString).lastPathComponent
        let usual = ["", "/usr/bin", "/bin", "/usr/local/bin", "/opt/homebrew/bin"]
        return usual.contains((word as NSString).deletingLastPathComponent) || name.hasSuffix(".sh") ? name : nil
    }

    /// What only passes on what a pipe gives it: these read no file of their own, write none and run no program.
    private static func isFilter(_ name: String, _ args: [String]) -> Bool {
        /// Every flag is a known one, and there are no more other words than a filter takes (a pattern, a set).
        func takes(_ most: Int, flags: String, valued: String = "") -> Bool {
            plain(args, flags: flags, valued: valued).map { $0.count <= most } ?? false
        }
        return switch name {
        case "head", "tail": takes(0, flags: "-q", valued: "-n -c")
        case "wc": takes(0, flags: "-l -w -c -m")
        case "cat": takes(0, flags: "-n -A -b")
        case "grep", "rg": searchWords(name, args)?.count == 1
        case "jq": takes(1, flags: "-r -c -s -e -S -M -R -j --raw-output --compact-output")
        case "cut": takes(0, flags: "-s", valued: "-d -f -c -b")
        case "tr": takes(2, flags: "-d -s -c")
        case "sort": takes(0, flags: "-u -r -n -h -V -f -b", valued: "-k -t")
        case "base64": takes(0, flags: "-d -D --decode")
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
        // A script may ignore `--dry-run`, so it is only said to have run.
        if let script { return part(6, "Ran \(script)") }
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

    /// A search, naming the word when it reads as one.
    private static func search(_ name: String, _ args: [String]) -> Part? {
        guard let words = searchWords(name, args) else { return nil }
        let word = words.first.flatMap { $0.wholeMatch(of: #/[\w .:\-]{1,40}/#) == nil ? nil : $0 }
        return (rank: 2, reading: .searched(word))
    }

    /// A search's words, only when every flag is a known one: another may run a program, or take the next word.
    private static func searchWords(_ name: String, _ args: [String]) -> [String]? {
        // These search nothing, or run a program.
        let other = ["--help", "--version", "--files", "--type-list", "--pre"]
        guard !args.contains(where: { arg in other.contains { arg.hasPrefix($0) } }) else { return nil }
        // A version, or `rg`'s help; `grep -h` only hides file names.
        if args.contains("-V") || name == "rg" && args.contains("-h") { return nil }
        // The two read some letters differently: `rg -r` takes a value, `grep -r` does not.
        let both = "-n -i -w -x -l -c -o -q -s -v -F -P -H -I "
        let around = "-A -B -C -m "
        return
            name == "rg"
            ? plain(
                args, flags: both + "-L -S -U -u --hidden --no-ignore", valued: around + "-M -g -t -T --glob --type")
            : plain(args, flags: both + "-r -R -E -L", valued: around + "--include --exclude --exclude-dir")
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
            // To `bun`, `-r` loads a file before it runs.
            let flags =
                (name == "bun" ? "" : "-r --recursive ")
                + "-s --silent -D --save-dev -E -g --global --frozen-lockfile --run --coverage --runInBand --ci"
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
        // Only a folder and no pager may stand before the verb: `-c` sets anything, a program to run among them.
        var words = args[...]
        while let word = words.first, word.hasPrefix("-") {
            guard word == "-C" || word == "--no-pager" else { return nil }
            words = words.dropFirst(word == "-C" ? 2 : 1)
        }
        guard let verb = words.popFirst() else { return nil }
        let rest = Array(words)
        // `:branch` deletes it, `+branch` overwrites it, `a:b` moves another branch than the one named.
        if ["push", "pull", "fetch"].contains(verb),
            rest.contains(where: { !$0.hasPrefix("-") && ($0.hasPrefix("+") || $0.contains(":")) })
        {
            return nil
        }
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
        case "push": return named(rest, 7, "Pushed the commits", flags: "-u --set-upstream --no-verify -q")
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
