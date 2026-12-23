import Foundation

/// Joins this Mac as a machine: Core's one-line join (`<core>/j/<code>`, which installs `ainkrad` and runs
/// `ainkrad machine join`), run through the person's login shell so the machine service keeps their PATH and finds
/// the agents they installed. Each line it prints comes back as a live status; `ended` says whether it worked and
/// what it said last.
@MainActor
final class MacJoin {
    private var process: Process?
    /// The last line it printed: on a failure, why.
    private var last: String?
    /// Output after the last newline: a read can end mid-line.
    private var partial = ""

    /// Starts the join for `url`, the Core's `/j/<code>` link. False when it couldn't start.
    @discardableResult
    func start(
        url: URL, line: @escaping @MainActor (String) -> Void,
        ended: @escaping @MainActor (_ ok: Bool, _ last: String?) -> Void
    ) -> Bool {
        // A POSIX login shell (fish isn't one): its profile sets the PATH the agents are on.
        let shell =
            ProcessInfo.processInfo.environment["SHELL"].flatMap {
                $0.hasPrefix("/") && !$0.hasSuffix("fish") ? $0 : nil
            }
            ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        // The link is an argument, never part of the script (`$0`). Downloaded first, so a failed download fails the
        // join (in `curl | sh` the status is sh's), then `exec`: stopping this process stops the join, not only a shell.
        process.arguments = ["-lc", "script=$(curl -fsSL \"$0\") && exec sh -c \"$script\"", url.absoluteString]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        last = nil
        partial = ""
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            // Strong on purpose: a running join keeps itself alive; the cycle ends with the process.
            Task { @MainActor in
                var lines = (self.partial + chunk).split(separator: "\n", omittingEmptySubsequences: false)
                self.partial = String(lines.removeLast())
                for text in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) where !text.isEmpty {
                    self.last = text
                    line(text)
                }
            }
        }
        process.terminationHandler = { finished in
            let ok = finished.terminationStatus == 0
            Task { @MainActor in
                // Lines still on their way land first.
                try? await Task.sleep(for: .milliseconds(200))
                self.process = nil
                ended(ok, self.last)
            }
        }
        do {
            try process.run()
        } catch {
            return false
        }
        self.process = process
        return true
    }

    /// Stops a join still running (the step went away).
    func stop() {
        process?.terminate()
        process = nil
    }
}
