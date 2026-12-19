import CryptoKit
import Foundation

/// A private key to import, read from a file, a drop or a paste, and what it says about itself before it is saved:
/// its type, its fingerprint (SHA256 of its public half, as ssh-keygen prints it) and its comment. The OpenSSH format
/// keeps the public half unencrypted, so a key with a passphrase still shows its type and fingerprint; only its comment
/// is inside the encrypted part. Nothing here is logged or kept once the sheet closes.
struct KeyFile: Equatable, Sendable {
    var text: String
    /// The name the key is saved under: its comment when it has one, else the file's name.
    var name: String
    var preview: KeyPreview?

    /// The most Core takes (`private_key`'s `maxLength`).
    static let most = 16_384

    /// Reads a key file: refuses one too large for Core, one that isn't text, and a public key, in words.
    static func read(_ url: URL) -> Result<KeyFile, KeyFileProblem> {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= most else { return .failure(.tooLarge) }
        guard let data = try? Data(contentsOf: url) else { return .failure(.unreadable) }
        guard let text = String(data: data, encoding: .utf8) else { return .failure(.notAKey) }
        if url.pathExtension.lowercased() == "pub" { return .failure(.publicKey) }
        return read(text, fileName: url.deletingPathExtension().lastPathComponent)
    }

    /// Reads pasted or loaded text; `fileName` names it when the key has no comment.
    static func read(_ text: String, fileName: String = "") -> Result<KeyFile, KeyFileProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= most else { return .failure(.tooLarge) }
        if ["ssh-", "ecdsa-", "sk-"].contains(where: trimmed.hasPrefix) { return .failure(.publicKey) }
        if trimmed.hasPrefix("-----BEGIN"), !trimmed.hasPrefix(Self.header) { return .failure(.oldFormat) }
        guard trimmed.hasPrefix(Self.header) else { return .failure(.notAKey) }
        let preview = KeyPreview(openSSH: trimmed)
        // A name Core takes: the comment's or the file's, other characters left out, else "imported-<type>".
        let name =
            [preview?.comment ?? "", fileName].lazy.compactMap(HostWords.keyName).first
            ?? "imported-\(preview?.type.lowercased() ?? "key")"
        return .success(KeyFile(text: trimmed + "\n", name: name, preview: preview))
    }

    static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
}

/// Import Key's state: a file chosen or dropped, or text pasted instead, the name it is saved under (prefilled from
/// the key's comment or the file's name until the person types one), and why the last file was refused. It lives only
/// as long as the form shows: closing it drops the key text.
struct KeyImportDraft: Equatable {
    var name = ""
    /// Paste instead: the text area in place of the drop zone.
    var pasting = false
    /// The pasted text, set through `paste(_:)`, which reads it once.
    private(set) var pasted = ""
    private var pastedRead: Result<KeyFile, KeyFileProblem>?
    /// The file chosen or dropped, read and checked.
    var file: KeyFile?
    var fileName = ""
    var problem: KeyFileProblem?
    /// A file is being dragged over the drop zone.
    var targeted = false
    /// The name this draft filled in itself: replaced by the next key's, unlike one the person typed.
    private var prefilled = ""

    /// What would be imported: the file's key, or the pasted one when it reads as a private key.
    var key: KeyFile? { pasting ? (try? pastedRead?.get()) : file }

    /// Why the pasted text isn't a key, once there is some.
    var pasteProblem: KeyFileProblem? {
        guard pasting, case .failure(let problem) = pastedRead else { return nil }
        return problem
    }

    var ready: Bool { key != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Choose File… or a drop: reads the file, or says why it can't be imported.
    mutating func load(_ url: URL) {
        switch KeyFile.read(url) {
        case .success(let read):
            file = read
            fileName = url.lastPathComponent
            problem = nil
            prefill(read.name)
        case .failure(let refused):
            file = nil
            fileName = ""
            problem = refused
        }
    }

    /// A drop: the first file it carries.
    mutating func drop(_ urls: [URL]) {
        if let url = urls.first { load(url) }
    }

    mutating func paste(_ text: String) {
        pasted = text
        pastedRead = text.isEmpty ? nil : KeyFile.read(text)
        if let read = key { prefill(read.name) }
    }

    mutating func type(_ name: String) {
        self.name = name
        prefilled = ""
    }

    private mutating func prefill(_ suggested: String) {
        guard name.isEmpty || name == prefilled, !suggested.isEmpty else { return }
        name = suggested
        prefilled = name
    }
}

/// Why a key can't be imported, in words.
enum KeyFileProblem: Error, Equatable, Sendable {
    case tooLarge, unreadable, notAKey, publicKey, oldFormat

    var words: String {
        switch self {
        case .tooLarge: "That file is too large to be a key."
        case .unreadable: "Unable to read that file."
        case .notAKey: "That isn’t a private key file."
        case .publicKey: "That’s a public key: pick the file without .pub."
        case .oldFormat: "Ainkrad takes OpenSSH keys. Convert this one with ssh-keygen -p -f and the file’s path."
        }
    }
}

/// What a key says about itself before it is saved.
struct KeyPreview: Equatable, Sendable {
    /// "ed25519", "RSA", "ECDSA".
    var type: String
    var fingerprint: String
    /// Unknown (nil) while the key is protected by a passphrase.
    var comment: String?
    /// It has a passphrase: Core stores it as is, and ssh asks for the passphrase in the terminal.
    var encrypted: Bool

    /// Reads an OpenSSH private key (`openssh-key-v1`): its public half for the type and fingerprint, and, when it has
    /// no passphrase, its comment. Nil for anything it can't read: no preview is better than a guessed one.
    init?(openSSH text: String) {
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body) else { return nil }
        var reader = SSHReader(data)
        guard reader.take(15) == Data("openssh-key-v1\0".utf8), let cipher = reader.text(), reader.string() != nil,
            reader.string() != nil, reader.uint32() == 1, let publicKey = reader.string()
        else { return nil }
        var pub = SSHReader(publicKey)
        guard let kind = pub.text() else { return nil }
        type = Self.words(kind)
        fingerprint =
            "SHA256:" + Data(SHA256.hash(data: publicKey)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        encrypted = cipher != "none"
        comment = encrypted ? nil : reader.string().flatMap { Self.comment(in: $0) }
    }

    /// The comment at the end of the unencrypted private part: after two check numbers and the key's own fields.
    private static func comment(in data: Data) -> String? {
        var reader = SSHReader(data)
        guard reader.uint32() != nil, reader.uint32() != nil, let kind = reader.text() else { return nil }
        let fields =
            switch kind {
            case "ssh-ed25519": 2
            case "ssh-rsa": 6
            case let k where k.hasPrefix("ecdsa-sha2-"): 3
            default: -1
            }
        guard fields >= 0 else { return nil }
        for _ in 0..<fields { guard reader.string() != nil else { return nil } }
        return reader.text()
    }

    private static func words(_ kind: String) -> String {
        switch kind {
        case "ssh-ed25519": "ed25519"
        case "ssh-rsa": "RSA"
        case let k where k.hasPrefix("ecdsa-"): "ECDSA"
        default: kind
        }
    }
}

/// SSH's wire encoding: big-endian 32-bit numbers and length-prefixed strings.
private struct SSHReader {
    private let data: Data
    private var at: Int

    init(_ data: Data) {
        self.data = data
        at = data.startIndex
    }

    mutating func take(_ count: Int) -> Data? {
        guard count >= 0, at + count <= data.endIndex else { return nil }
        defer { at += count }
        return data[at..<(at + count)]
    }

    mutating func uint32() -> UInt32? {
        take(4).map { $0.reduce(0) { $0 << 8 | UInt32($1) } }
    }

    mutating func string() -> Data? {
        uint32().flatMap { take(Int($0)) }
    }

    mutating func text() -> String? {
        string().flatMap { String(data: $0, encoding: .utf8) }
    }
}
