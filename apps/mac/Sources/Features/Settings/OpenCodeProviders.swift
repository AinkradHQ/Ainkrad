import Foundation

/// A provider OpenCode can use, as `ainkrad login opencode --integrations` lists it: its API key goes in `variable`.
struct OpenCodeProvider: Identifiable, Hashable, Sendable, Decodable {
    struct Method: Hashable, Sendable, Decodable {
        let id: String
        let label: String
    }

    let id: String
    let name: String
    /// The variables it reads its key from, the first one preferred.
    let env: [String]
    /// Its browser sign-ins.
    let browser: [Method]

    var variable: String { env.first ?? "" }

    /// Shown first: OpenCode's own, then the providers most people use.
    private static let first = ["opencode", "anthropic", "openai", "google", "openrouter", "github-copilot"]

    /// Those that take a key and match `search` (name or id, any case), the well known first, then by name.
    static func matching(_ search: String, in all: [OpenCodeProvider]) -> [OpenCodeProvider] {
        let words = search.trimmingCharacters(in: .whitespaces)
        return all.filter { provider in
            !provider.env.isEmpty
                && (words.isEmpty || provider.name.localizedCaseInsensitiveContains(words)
                    || provider.id.localizedCaseInsensitiveContains(words))
        }
        .sorted { a, b in
            let (ra, rb) = (first.firstIndex(of: a.id) ?? first.count, first.firstIndex(of: b.id) ?? first.count)
            return ra != rb ? ra < rb : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}

extension CLILoginProcess {
    /// OpenCode's providers, from the OpenCode on this Mac through `ainkrad login opencode --integrations`.
    static func providers(binary: URL) async throws(LoginLaunchError) -> [OpenCodeProvider] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath(env["PATH"] ?? "")
        let result = await Task.detached { [env] () -> Result<Data, LoginLaunchError> in
            let process = Process()
            process.executableURL = binary
            process.arguments = ["login", "opencode", "--integrations"]
            process.environment = env
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do { try process.run() } catch { return .failure(.cantStart(error.localizedDescription)) }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let problem = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let said = String(decoding: problem, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(.cantStart(said.replacingOccurrences(of: "error: ", with: "")))
            }
            return .success(data)
        }.value
        let data = try result.get()
        do {
            return try JSONDecoder().decode([OpenCodeProvider].self, from: data)
        } catch {
            throw .cantStart("OpenCode's provider list didn't read.")
        }
    }
}

extension OpenCodeProvider {
    /// OpenCode's own key, offered before its list has loaded.
    static let openCode = OpenCodeProvider(id: "opencode", name: "OpenCode", env: ["OPENCODE_API_KEY"], browser: [])
}
