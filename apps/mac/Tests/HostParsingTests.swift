import Foundation
import Testing

@testable import AinkradMac

/// Add Host's one field, ~/.ssh/config, and the words every screen uses for a host.
struct HostParsingTests {
    private func parse(_ text: String) -> HostAddress? { HostAddress.parse(text).flatMap { try? $0.get() } }
    private func problem(_ text: String) -> HostAddress.Problem? {
        if case .failure(let problem) = HostAddress.parse(text) { return problem }
        return nil
    }

    // MARK: The big field

    @Test func userHostAndPortFillTheirFields() {
        #expect(
            parse("deploy@web-3.harbor.dev:2222")
                == HostAddress(user: "deploy", hostname: "web-3.harbor.dev", port: 2222))
        #expect(parse("web-3") == HostAddress(user: "", hostname: "web-3", port: 22))
        #expect(parse("  ubuntu@10.0.4.20  ") == HostAddress(user: "ubuntu", hostname: "10.0.4.20", port: 22))
    }

    @Test func aPastedSshCommandReadsItsFlags() {
        #expect(parse("ssh -p 2222 deploy@web-3") == HostAddress(user: "deploy", hostname: "web-3", port: 2222))
        #expect(parse("ssh deploy@web-3 -p2200") == HostAddress(user: "deploy", hostname: "web-3", port: 2200))
        #expect(parse("ssh -l ops web-3") == HostAddress(user: "ops", hostname: "web-3", port: 22))
        #expect(parse("ssh -J ubuntu@bastion.lab -i ~/.ssh/id deploy@db")?.jump == "ubuntu@bastion.lab")
        #expect(parse("ssh -i ~/.ssh/id deploy@db")?.hostname == "db")
        // A command after the host isn't part of it.
        #expect(parse("ssh web-1 uptime")?.hostname == "web-1")
    }

    @Test func sshURLsAndIPv6Read() {
        #expect(parse("ssh://deploy@web:2201") == HostAddress(user: "deploy", hostname: "web", port: 2201))
        #expect(parse("root@[fe80::1]:2222") == HostAddress(user: "root", hostname: "fe80::1", port: 2222))
        #expect(parse("fe80::1")?.hostname == "fe80::1")
    }

    @Test func injectionAndBadValuesAreRefusedInWords() {
        #expect(problem("-oProxyCommand=touch") == .noHost)
        #expect(problem("deploy@-oProxyCommand=x") == .host)
        #expect(problem("dep$loy@web") == .user)
        // Without ssh, a second word is a typo inside the address; after ssh it is a command and is left out.
        #expect(problem("deploy@web 3.harbor.dev") == .shape)
        #expect(parse("ssh web-1 uptime")?.hostname == "web-1")
        #expect(problem("-x@web") == .noHost)
        #expect(problem("deploy@web:70000") == .port)
        #expect(problem("ssh -p abc web") == .port)
        #expect(problem("deploy@we$b") == .host)
        #expect(problem("deploy@.web") == .host)
        #expect(HostAddress.parse("   ") == nil)
        #expect(HostAddress.Problem.port.words.contains("65535"))
    }

    /// A paste into Host splits into User, Host and Port; the name follows the host until typed.
    @Test func aPasteIntoHostSplitsAndTheNameFollows() {
        var draft = HostDraft()
        draft.host("deploy@web-3:2222", hosts: [])
        #expect(draft.fields.user == "deploy" && draft.fields.hostname == "web-3" && draft.fields.port == 2222)
        #expect(draft.fields.name == "web-3")
        draft.name("prod web")
        draft.host("ssh -p 2200 ops@web-4", hosts: [])
        #expect(draft.fields.name == "prod web" && draft.fields.hostname == "web-4" && draft.fields.user == "ops")
        #expect(draft.fields.port == 2200)
    }

    /// Typed a character at a time, Host never splits on `:` (the port field keeps its own), but `@` splits at once.
    @Test func typingIntoHostSplitsOnlyOnAt() {
        var draft = HostDraft()
        for text in ["w", "we", "web", "web:", "web:2"] { draft.host(text, hosts: []) }
        #expect(draft.fields.hostname == "web:2" && draft.fields.port == 22 && draft.addressProblem == .host)
        draft = HostDraft()
        for text in ["d", "de", "de@", "de@w"] { draft.host(text, hosts: []) }
        #expect(draft.fields.user == "de" && draft.fields.hostname == "w")
        // A paste it can't read stays as typed and says why under Host; the name waits.
        draft = HostDraft()
        draft.host("deploy@web 3.harbor.dev", hosts: [])
        #expect(draft.addressProblem == .shape && draft.fields.name.isEmpty && !draft.canSave)
    }

    @Test func aJumpInThePasteNamesAKnownHost() {
        let bastion = HostItem(id: "h5", fields: HostFields(name: "bastion", user: "ubuntu", hostname: "bastion.lab"))
        var draft = HostDraft()
        draft.host("ssh -J ubuntu@bastion.lab deploy@db", hosts: [bastion])
        #expect(draft.fields.jumpHostID == "h5")
    }

    // MARK: ~/.ssh/config

    private let config = """
        # personal
        Host *
            ServerAliveInterval 30
        Host web-1 web1
            HostName web-1.harbor.dev
            User deploy
            IdentityFile ~/.ssh/harbor
        Host backup
          HostName=backup.harbor.dev
          Port = 2200
          User "deploy"
        Host *.lab
            User ubuntu
        Host lab-nas
            HostName 192.168.50.30
            ProxyJump bastion,other
        Host bastion
            HostName bastion.lab
        Match host foo
            User nobody
        """

    @Test func configBlocksBecomeHostsAndPatternsAreSkipped() {
        let found = SSHConfig.parse(config)
        #expect(found.entries.map(\.alias) == ["web-1", "backup", "lab-nas", "bastion"])
        #expect(found.skipped == ["*", "*.lab"])
        let web = found.entries[0]
        #expect(web.fields == HostFields(name: "web-1", user: "deploy", hostname: "web-1.harbor.dev", port: 22))
        #expect(web.identityFile)
        #expect(found.entries[1].fields.port == 2200 && found.entries[1].user == "deploy")
        #expect(found.entries[2].jump == "bastion")
        // A block's host defaults to its name; Match ends the block before it.
        #expect(found.entries[3].fields.hostname == "bastion.lab" && found.entries[3].user.isEmpty)
    }

    @Test func importPicksNewHostsAndNamesTheirJumpHosts() {
        let known = [
            HostItem(id: "h1", fields: HostFields(name: "web-1", user: "deploy", hostname: "web-1.harbor.dev"))
        ]
        let draft = ImportDraft(found: SSHConfig.parse(config), hosts: known, group: "Lab")
        #expect(draft.picked == ["backup", "lab-nas", "bastion"])
        let items = draft.items(hosts: known)
        #expect(items.map(\.fields.group) == ["Lab", "Lab", "Lab"])
        #expect(items.first { $0.fields.name == "lab-nas" }?.jump == "bastion")
        #expect(items.first { $0.fields.name == "backup" }?.jump == nil)
    }

    // MARK: Words

    private let db = HostFields(
        name: "db", user: "ubuntu", hostname: "10.0.4.12", port: 2222,
        forwards: [HostForward(localPort: 5433, remoteHost: "localhost", remotePort: 5432)],
        options: [HostOption(name: "ServerAliveInterval", value: "30")])

    @Test func theAddressLeavesOutTheUsualPort() {
        #expect(HostWords.target(db) == "ubuntu@10.0.4.12:2222")
        #expect(HostWords.target(HostFields(hostname: "web")) == "web")
        #expect(HostWords.fullTarget(HostFields(user: "a", hostname: "web")) == "a@web:22")
    }

    @Test func theCommandIsWhatYoudPaste() {
        let jump = HostFields(user: "ubuntu", hostname: "bastion.lab")
        #expect(
            HostWords.command(db, jumps: [jump])
                == "ssh -J ubuntu@bastion.lab -p 2222 -L 5433:localhost:5432 -o ServerAliveInterval=30 ubuntu@10.0.4.12"
        )
    }

    @Test func keyAndStateWords() {
        let key = SshKeyItem(
            id: "k1", name: "deploy", type: "ed25519", publicKey: "", fingerprint: "", usedBy: 1)
        #expect(HostWords.keyChip(.key(id: "k1"), keys: [key]) == "Key: deploy")
        #expect(HostWords.keyChip(.agent, keys: []) == "Agent")
        #expect(HostWords.signsIn(.password, keys: []) == "Password at the prompt")
        #expect(HostWords.reach(.offline) == ("Offline", .caution))
        #expect(HostWords.reach(.unknown).word == "Not checked yet")
        #expect(HostWords.lastConnected(nil, now: .now) == "Never")
    }

    @Test func theSummaryCountsHostsAndGroups() {
        let hosts = [("a", "Lab"), ("b", "Lab"), ("c", "Harbor")].map {
            HostItem(id: $0.0, fields: HostFields(name: $0.0, group: $0.1, hostname: $0.0))
        }
        #expect(HostWords.summary(hosts) == "3 hosts · 2 groups")
        #expect(HostWords.summary([]) == "Places you SSH into")
    }

    /// The whole line, exactly: `sh -c` with one single-quoted script (no quote inside it), the key as `$1`, the jump
    /// hosts farthest first, so it runs the same under sh, bash, zsh and fish.
    @Test func installIsOneShLineWithTheKeyAsItsArgument() {
        let near = HostFields(user: "ubuntu", hostname: "inner.lab")
        let far = HostFields(user: "ops", hostname: "bastion.lab", port: 2200)
        let line = HostWords.installCommand("ssh-ed25519 AAAA it's", host: db, jumps: [near, far])
        #expect(
            line
                == #"sh -c 'd=$(mktemp -d) && printf "%s\n" "$1" > "$d/key.pub" && ssh-copy-id -f -i "$d/key.pub" -p 2222 -o ProxyJump=ops@bastion.lab:2200,ubuntu@inner.lab ubuntu@10.0.4.12; rm -rf "$d"' sh 'ssh-ed25519 AAAA it'\''s'"#
        )
        let direct = HostWords.installCommand("ssh-ed25519 AAAA k", host: HostFields(hostname: "web"), jumps: [])
        #expect(direct.contains(#"ssh-copy-id -f -i "$d/key.pub" web; rm"#))
    }

    /// ssh's -J takes the hop reached first first: Core's chain (nearest the target first) read backwards.
    @Test func aChainOfJumpsIsWrittenFarthestFirst() {
        let near = HostFields(user: "a", hostname: "near")
        let mid = HostFields(user: "b", hostname: "mid")
        let far = HostFields(user: "c", hostname: "far", port: 2200)
        #expect(HostWords.jumpList([near, mid, far]) == "c@far:2200,b@mid,a@near")
        #expect(HostWords.command(HostFields(hostname: "t"), jumps: [near, far]) == "ssh -J c@far:2200,a@near t")
    }

    // MARK: Audit fixes (2026-12-17)

    /// H-6, H-11: an emptied big field blocks Add; a small field that fixes a parse problem clears it.
    /// An emptied Host or port blocks Add, each with its own problem.
    @Test func anEmptiedHostOrPortBlocksAdd() {
        var draft = HostDraft()
        draft.host("deploy@web", hosts: [])
        #expect(draft.canSave)
        draft.host("", hosts: [])
        #expect(!draft.canSave && draft.addressProblem == .noHost)
        draft.host("web", hosts: [])
        draft.fields.port = 0
        #expect(draft.addressProblem == .port)
    }

    /// H-7, H-8: no key picked, or a forward without a far port, block Add with words.
    @Test func anUnfinishedForwardBlocksAdd() {
        var draft = HostDraft()
        draft.host("deploy@web", hosts: [])
        draft.fields.forwards = [HostForward(localPort: 5433, remoteHost: "localhost", remotePort: 0)]
        #expect(draft.forwardProblem != nil && !draft.canSave)
        draft.fields.forwards[0].remotePort = 5432
        #expect(draft.canSave)
    }

    /// H-14: IPv6 is bracketed where a port follows, and the address reads back the same.
    @Test func ipv6IsBracketedAndRoundTrips() {
        let f = HostFields(user: "root", hostname: "2001:db8::1", port: 2200)
        #expect(HostWords.target(f) == "root@[2001:db8::1]:2200")
        #expect(HostWords.fullTarget(HostFields(hostname: "::1")) == "[::1]:22")
        #expect(parse(HostWords.target(f)) == HostAddress(user: "root", hostname: "2001:db8::1", port: 2200))
        let plain = HostFields(user: "root", hostname: "2001:db8::1")
        #expect(parse(HostWords.target(plain)) == HostAddress(user: "root", hostname: "2001:db8::1", port: 22))
    }

    /// H-19: a -J matches the port too.
    @Test func aJumpMatchesItsPort() {
        let a = HostItem(id: "a", fields: HostFields(name: "a", hostname: "127.0.0.1", port: 2299))
        let b = HostItem(id: "b", fields: HostFields(name: "b", hostname: "127.0.0.1", port: 22))
        #expect(SSHConfig.jumpTarget("127.0.0.1:2299", among: [b, a])?.id == "a")
        #expect(SSHConfig.jumpTarget("127.0.0.1", among: [a, b])?.id == "b")
    }

    /// H-36: marks match whole words.
    @Test func marksMatchWholeWords() {
        #expect(HostWords.symbol(os: "alpine") == "server.rack")
        #expect(HostWords.symbol(os: "Raspberry Pi OS") == "cpu" && HostWords.symbol(os: "raspbian") == "cpu")
        #expect(HostWords.symbol(os: "macos") == "laptopcomputer")
    }

    /// H-2: a ProxyJump is never dropped without a word: one defined in the file comes along, one that isn't must be
    /// chosen as "connect straight" before Import.
    @Test func importJumpHostsAreNeverDroppedSilently() {
        let text = """
            Host lab-nas
                HostName 192.168.50.30
                ProxyJump bastion
            Host bastion
                HostName bastion.lab
            Host far
                ProxyJump nowhere
            """
        var draft = ImportDraft(found: SSHConfig.parse(text), hosts: [], group: "Lab")
        #expect(draft.jump(of: "lab-nas", hosts: []) == .along("bastion"))
        draft.pick("bastion", false, hosts: [])
        #expect(draft.jump(of: "lab-nas", hosts: []) == .left("bastion"))
        draft.pick("lab-nas", true, hosts: [])
        #expect(draft.picked.contains("bastion"))
        #expect(draft.jump(of: "far", hosts: []) == .missing("nowhere") && !draft.ready(hosts: []))
        draft.straight.insert("far")
        #expect(draft.ready(hosts: []))
        let items = draft.items(hosts: [])
        #expect(items.first { $0.fields.name == "lab-nas" }?.jump == "bastion")
        #expect(items.first { $0.fields.name == "far" }?.jump == nil)
    }
}
