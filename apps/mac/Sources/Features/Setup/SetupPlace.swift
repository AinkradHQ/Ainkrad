import Foundation

extension SetupModel.Place {
    var title: String {
        switch self {
        case .linux: "A Linux server"
        case .mac: "A Mac that stays on"
        case .docker: "Docker"
        }
    }

    var detail: String {
        switch self {
        case .linux: "Always on, so AI Sessions keep running."
        case .mac: "Sessions pause while it sleeps."
        case .docker: "Any box that runs containers."
        }
    }

    var symbol: String {
        switch self {
        case .linux: "server.rack"
        case .mac: "desktopcomputer"
        case .docker: "shippingbox"
        }
    }

    var runHere: String {
        switch self {
        case .linux: "On the Linux server, run:"
        case .mac: "On the Mac, run:"
        case .docker: "On the box with Docker, run:"
        }
    }

    /// Proposed for M3 (E4-1, E4-2): only the Linux install is planned so far.
    var commands: [String] {
        switch self {
        case .linux: ["curl -fsSL https://ainkrad.io/install.sh | sh", "sudo ainkrad core install"]
        case .mac: ["brew install ainkradhq/ainkrad/ainkrad", "ainkrad core install"]
        case .docker:
            ["docker run -d -p 7420:7420 -v ainkrad:/data ghcr.io/ainkradhq/core"]
        }
    }
}
