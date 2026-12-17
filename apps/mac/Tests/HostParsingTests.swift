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
        #expect(problem("-x@web") == .noHost)
        #expect(problem("deploy@web:70000") == .port)
        #expect(problem("ssh -p abc web") == .port)
        #expect(problem("deploy@we$b") == .host)
        #expect(problem("deploy@.web") == .host)
        #expect(HostAddress.parse("   ") == nil)
        #expect(HostAddress.Problem.port.words.contains("65535"))
    }

    @Test func theNameFollowsTheHostUntilTyped() {
        var draft = HostDraft()
        draft.type("deploy@web-3:2222", hosts: [])
        #expect(draft.fields.name == "web-3" && draft.fields.port == 2222)
        draft.name("prod web")
        draft.type("deploy@web-4", hosts: [])
        #expect(draft.fields.name == "prod web" && draft.fields.hostname == "web-4")
        // A small field writes back into the big one.
        draft.fields.port = 2200
        draft.edited()
        #expect(draft.typed == "deploy@web-4:2200")
    }

    @Test func aJumpInThePasteNamesAKnownHost() {
        let bastion = HostItem(id: "h5", fields: HostFields(name: "bastion", user: "ubuntu", hostname: "bastion.lab"))
        var draft = HostDraft()
        draft.type("ssh -J ubuntu@bastion.lab deploy@db", hosts: [bastion])
        #expect(draft.fields.jumpHostID == "h5" && draft.advanced)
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
            HostWords.command(db, jump: jump)
                == "ssh -J ubuntu@bastion.lab -p 2222 -L 5433:localhost:5432 -o ServerAliveInterval=30 ubuntu@10.0.4.12"
        )
    }

    @Test func keyAndStateWords() {
        let key = SshKeyItem(
            id: "k1", name: "deploy", type: "ed25519", publicKey: "", fingerprint: "", createdAt: .now, usedBy: 1)
        #expect(HostWords.keyChip(.key(id: "k1"), keys: [key]) == "Key: deploy")
        #expect(HostWords.keyChip(.agent, keys: []) == "Agent")
        #expect(HostWords.signsIn(.password, keys: []) == "Password at the prompt")
        #expect(HostWords.reach(.offline) == ("Offline", .caution))
        #expect(HostWords.reach(.unknown).word == "Not checked yet")
        #expect(HostWords.lastConnected(nil, now: .now) == "Never")
        #expect(HostWords.duration(46 * 60) == "46 min" && HostWords.duration(125 * 60) == "2 h 5 min")
    }

    @Test func theSummaryCountsHostsAndGroups() {
        let hosts = [("a", "Lab"), ("b", "Lab"), ("c", "Harbor")].map {
            HostItem(id: $0.0, fields: HostFields(name: $0.0, group: $0.1, hostname: $0.0))
        }
        #expect(HostWords.summary(hosts) == "3 hosts · 2 groups")
        #expect(HostWords.summary([]) == "Places you SSH into")
    }

    @Test func installQuotesTheKeyAndPassesPortAndJump() {
        let line = HostWords.installCommand(
            "ssh-ed25519 AAAA it's", host: db, jump: HostFields(user: "ubuntu", hostname: "bastion.lab"))
        #expect(line.contains("printf '%s\\n' 'ssh-ed25519 AAAA it'\\''s'"))
        #expect(
            line.contains(
                "ssh-copy-id -f -i \"$d/key.pub\" -p 2222 -o ProxyJump=ubuntu@bastion.lab:22 ubuntu@10.0.4.12"))
        #expect(line.hasSuffix("rm -rf \"$d\""))
    }
}
