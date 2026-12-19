import AinkradKit
import CryptoKit
import Foundation
import Testing

@testable import AinkradMac

/// Import Key: reading a key file, refusing what can't be imported in words, the preview read off the key itself, and
/// the name it is saved under. The keys are built here in OpenSSH's own layout from made-up bytes: no real key is kept.
@MainActor
struct KeyImportTests {
    /// An OpenSSH ed25519 private key (`openssh-key-v1`), unencrypted or with `cipher`'s encryption marked.
    static func key(comment: String, cipher: String = "none") -> (text: String, fingerprint: String) {
        func u32(_ n: Int) -> Data { Data([24, 16, 8, 0].map { UInt8((n >> $0) & 0xff) }) }
        func str(_ d: Data) -> Data { u32(d.count) + d }
        func str(_ s: String) -> Data { str(Data(s.utf8)) }
        let point = Data(repeating: 7, count: 32)
        let publicKey = str("ssh-ed25519") + str(point)
        var secret = u32(42) + u32(42) + str("ssh-ed25519") + str(point) + str(Data(repeating: 9, count: 64))
        secret += str(comment)
        let pad = (8 - secret.count % 8) % 8
        secret += Data((0..<pad).map { UInt8($0 + 1) })
        let kdf = cipher == "none" ? "none" : "bcrypt"
        let blob =
            Data("openssh-key-v1\0".utf8) + str(cipher) + str(kdf) + str(Data()) + u32(1) + str(publicKey)
            + str(secret)
        let lines = blob.base64EncodedString(options: .lineLength64Characters).replacingOccurrences(of: "\r", with: "")
        let fingerprint =
            "SHA256:" + Data(SHA256.hash(data: publicKey)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return ("\(KeyFile.header)\n\(lines)\n-----END OPENSSH PRIVATE KEY-----\n", fingerprint)
    }

    private func write(_ text: String, _ name: String, in scratch: Scratch) throws -> URL {
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        let url = scratch.folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aKeySaysItsTypeFingerprintAndComment() throws {
        let made = Self.key(comment: "laptop@example")
        let file = try KeyFile.read(made.text).get()
        let preview = try #require(file.preview)
        #expect(preview.type == "ed25519" && preview.fingerprint == made.fingerprint)
        #expect(preview.comment == "laptop@example" && !preview.encrypted)
        #expect(file.name == "laptop@example", "the comment names it")
    }

    /// A passphrase hides only the comment: the type and fingerprint still show, and the file name names it.
    @Test func aKeyWithAPassphraseStillShowsItsFingerprint() throws {
        let made = Self.key(comment: "hidden", cipher: "aes256-ctr")
        let file = try KeyFile.read(made.text, fileName: "id_work").get()
        #expect(file.preview?.encrypted == true && file.preview?.comment == nil)
        #expect(file.preview?.fingerprint == made.fingerprint && file.name == "id_work")
    }

    @Test func tooLargePublicAndOldKeysAreRefusedInWords() throws {
        let scratch = Scratch()
        let big = try write(String(repeating: "a", count: KeyFile.most + 1), "big", in: scratch)
        #expect(KeyFile.read(big) == .failure(.tooLarge))
        let pub = try write("ssh-ed25519 AAAAC3Nza laptop@example\n", "id_ed25519.pub", in: scratch)
        #expect(KeyFile.read(pub) == .failure(.publicKey))
        #expect(KeyFileProblem.publicKey.words == "That’s a public key: pick the file without .pub.")
        #expect(KeyFile.read("ssh-rsa AAAAB3 me") == .failure(.publicKey), "pasted too")
        #expect(KeyFile.read("-----BEGIN RSA PRIVATE KEY-----\nMIIE\n") == .failure(.oldFormat))
        #expect(KeyFile.read("hello") == .failure(.notAKey))
    }

    /// Choose File… or a drop: the file's name fills Name when the key has no comment; a name typed stays.
    @Test func aDroppedFileFillsTheNameUntilOneIsTyped() throws {
        let scratch = Scratch()
        let url = try write(Self.key(comment: "").text, "id_harbor", in: scratch)
        var draft = KeyImportDraft()
        draft.drop([url])
        #expect(draft.fileName == "id_harbor" && draft.name == "id_harbor" && draft.ready)
        let other = try write(Self.key(comment: "build-box").text, "id_other", in: scratch)
        draft.load(other)
        #expect(draft.name == "build-box", "a prefilled name follows the next key")
        draft.type("mine")
        draft.load(url)
        #expect(draft.name == "mine", "a typed name stays")
        let pub = try write("ssh-ed25519 AAAA x\n", "id_harbor.pub", in: scratch)
        draft.drop([pub])
        #expect(draft.file == nil && draft.problem == .publicKey && !draft.ready)
    }

    /// Paste instead: the pasted text is the key, read the same way, and saving sends it as is.
    @Test func aPastedKeyImports() {
        var draft = KeyImportDraft()
        draft.pasting = true
        draft.paste("ssh-ed25519 AAAA")
        #expect(draft.pasteProblem == .publicKey && !draft.ready)
        draft.paste(Self.key(comment: "pasted").text)
        #expect(draft.pasteProblem == nil && draft.name == "pasted" && draft.ready)
    }

    /// Import Key sends the key as read under the trimmed name, and nothing while it isn't ready.
    @Test func importingSendsTheKeyUnderItsName() async {
        let source = FakeHostsSource(hosts: [], keys: [])
        let model = HostsModel(stores: CoreStores(), source: source, defaults: Scratch().defaults)
        var draft = KeyImportDraft()
        #expect(await model.importKey(draft) == nil && source.asked.isEmpty)
        draft.pasting = true
        draft.paste(Self.key(comment: "").text)
        draft.type("  laptop  ")
        let made = await model.importKey(draft)
        #expect(source.asked == ["importKey laptop"] && made?.name == "laptop")
    }

    @Test func aKeyRowShowsTheFingerprintsFirst16Characters() {
        #expect(KeysSheet.shortFingerprint("SHA256:gNSIRW+2Iyiuvsdp/bgjy38b") == "SHA256:gNSIRW+2I…")
        #expect(KeysSheet.shortFingerprint("SHA256:short") == "SHA256:short")
    }
}
