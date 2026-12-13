import AinkradUI
import SwiftUI

extension EnvironmentValues {
    /// The namespace a machine's node on the map and its node in the page's strip share, so opening one moves the node
    /// into the strip and back reverses it.
    @Entry var machineSpace: Namespace.ID?
}

extension View {
    /// Ties a machine's node to its twin on the other screen (map ↔ page).
    @ViewBuilder func machineMatch(_ id: String, in space: Namespace.ID?) -> some View {
        if let space { matchedGeometryEffect(id: "machine \(id)", in: space) } else { self }
    }
}

extension EnvironmentValues {
    /// Whether the map's pulses run: only while Machines is the focused window.
    @Entry var mapMotion = true
    /// Whether the map plays its entrance (nodes rising, lines drawing): the first time only, not on every way back.
    @Entry var mapIntro = true
}
