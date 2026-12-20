import AinkradKit

/// A feature's door to Core (Hosts, Lore): the connection when there is one, `.unreachable` otherwise. One copy.
@MainActor
protocol CoreSourced {
    var core: () -> CoreConnection? { get }
}

extension CoreSourced {
    func connection() throws(CoreError) -> CoreConnection {
        guard let core = core() else { throw .unreachable }
        return core
    }
}
