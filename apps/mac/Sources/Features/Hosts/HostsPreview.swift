#if DEBUG
import AinkradKit
import Foundation

extension HostsModel {
    /// For `-shellPreview`: made-up hosts and keys in the stores (machines and projects come from Machines' preview),
    /// no Core.
    func preview() {
        let now = Date.now
        let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
        func host(
            _ id: String, _ name: String, group: String, user: String, hostname: String, port: Int = 22,
            auth: Components.Schemas.HostAuth = .init(kind: .agent), jump: String? = nil,
            forwards: [Components.Schemas.Forward] = [], projects: [String] = [], os: String = "ubuntu",
            last: Double? = nil, status: CoreHost.StatusPayload = .reachable
        ) -> CoreHost {
            CoreHost(
                id: id, name: name, group: group, user: user, hostname: hostname, port: port, auth: auth,
                jumpHostId: jump,
                forwards: forwards, options: .init(), projects: projects, os: os, lastConnectedAt: last.map(ago),
                status: status, checkedAt: status == .unknown ? nil : ago(5), createdAt: ago(9000), updatedAt: ago(1))
        }
        let deploy = Components.Schemas.HostAuth(kind: .key, keyId: "k1")
        let lab = Components.Schemas.HostAuth(kind: .key, keyId: "k2")
        stores.hosts.load([
            host(
                "h1", "web-1.example.dev", group: "Harbor", user: "deploy", hostname: "web-1.example.dev", auth: deploy,
                projects: ["p3"], last: 120),
            host(
                "h2", "web-2.example.dev", group: "Harbor", user: "deploy", hostname: "web-2.example.dev", auth: deploy,
                projects: ["p3"], last: 1500),
            host(
                "h3", "db-primary", group: "Harbor", user: "ubuntu", hostname: "10.0.4.12", auth: deploy, jump: "h5",
                forwards: [.init(localPort: 5433, remoteHost: "localhost", remotePort: 5432)], projects: ["p3", "p1"],
                os: "debian",
                last: 4320),
            host(
                "h4", "staging-api", group: "Harbor", user: "deploy", hostname: "staging-api.example.dev", port: 2222,
                projects: ["p1"], last: 7200),
            host("h5", "bastion.lab", group: "Lab", user: "ubuntu", hostname: "bastion.lab", os: "debian", last: 5),
            host(
                "h6", "gpu-box", group: "Lab", user: "ubuntu", hostname: "10.0.9.3", auth: lab, jump: "h5",
                status: .unknown),
            host(
                "h7", "pi-garage", group: "Lab", user: "ubuntu", hostname: "192.168.50.21", auth: lab, os: "raspbian",
                last: 20_000, status: .offline),
            host(
                "h8", "build-mini", group: "Personal", user: "deploy", hostname: "build-mini.local", os: "macos",
                last: 5760),
        ])
        stores.sshKeys.load([
            SshKey(
                id: "k1", name: "harbor-deploy", _type: "ssh-ed25519",
                publicKey: "ssh-ed25519 AAAAC3Nza… harbor-deploy",
                fingerprint: "SHA256:Xq3v…k9F2", createdAt: ago(90_000), usedBy: ["h1", "h2", "h3"]),
            SshKey(
                id: "k2", name: "lab-ed25519", _type: "ssh-ed25519", publicKey: "ssh-ed25519 AAAAC3Nza… lab-ed25519",
                fingerprint: "SHA256:pL7d…02Qa", createdAt: ago(80_000), usedBy: ["h6", "h7"]),
        ])
    }
}
#endif
