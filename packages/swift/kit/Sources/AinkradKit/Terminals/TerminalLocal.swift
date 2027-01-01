import Foundation

#if os(macOS)
/// This computer's machine, as its `local.json` says (`packages/rust/runner/src/terminal/local.rs`): its id, and the
/// port and token it takes viewers on.
public enum TerminalLocal {
    /// The machine's state folder: `AINKRAD_MACHINE_DIR`, else `~/.ainkrad/machine`.
    public static var folder: URL {
        if let dir = ProcessInfo.processInfo.environment["AINKRAD_MACHINE_DIR"], !dir.isEmpty {
            return URL(filePath: dir)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ainkrad/machine")
    }

    /// The id of the machine this computer runs, when it runs one.
    public static var machineID: String? { read(folder)?.deviceID }

    /// The local socket for terminal `id`. Each open reads the file again (the machine may write it later, and its
    /// port and token change when it restarts); it throws `TerminalNotLocal` unless `machineID` is this computer's.
    public static func opener(_ id: String, machineID: String, folder: URL = folder) -> TerminalAttachment.Opener {
        { after in
            guard let found = read(folder), found.deviceID == machineID else { throw TerminalNotLocal() }
            var parts = URLComponents()
            parts.scheme = "ws"
            parts.host = "127.0.0.1"
            parts.port = found.port
            parts.path = "/terminals/\(id)"
            parts.queryItems = [URLQueryItem(name: "after", value: String(after))]
            guard let url = parts.url else { throw TerminalNotLocal() }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(found.token)", forHTTPHeaderField: "Authorization")
            let socket = WebSocket(URLSession.core.webSocketTask(with: request))
            try await socket.opened()
            return socket
        }
    }

    struct Found: Decodable {
        let deviceID: String
        let port: Int
        let token: String

        enum CodingKeys: String, CodingKey {
            case deviceID = "device_id"
            case port, token
        }
    }

    static func read(_ folder: URL) -> Found? {
        guard let data = try? Data(contentsOf: folder.appending(path: "local.json")) else { return nil }
        return try? JSONDecoder().decode(Found.self, from: data)
    }
}
#endif
