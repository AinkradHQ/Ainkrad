import SwiftUI
import UniformTypeIdentifiers

/// A place to drop a file, or choose one (Hosts' Import Key): a dashed well with an icon and one line, and a Choose
/// File… button; it takes the accent while a file is dragged over it. `targeted` lets the owner see (or set) the drag-over state.
/// Hands the dropped files' URLs to `drop`, on the main actor.
public struct CoreDropZone: View {
    let symbol: String
    let title: String
    let choose: () -> Void
    let drop: @MainActor ([URL]) -> Void
    @Binding var targeted: Bool
    @Environment(\.corePalette) private var palette

    public init(
        symbol: String, title: String, targeted: Binding<Bool>, choose: @escaping () -> Void,
        drop: @escaping @MainActor ([URL]) -> Void
    ) {
        self.symbol = symbol
        self.title = title
        self._targeted = targeted
        self.choose = choose
        self.drop = drop
    }

    public var body: some View {
        VStack(spacing: Space.s2) {
            Image(systemName: symbol).coreFont(size: MacTextSize.large, weight: .medium)
                .foregroundStyle(targeted ? palette.tone(.accent) : GlassInk.tertiary)
                .accessibilityHidden(true)
            Text(title).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                .multilineTextAlignment(.center)
            Button("Choose File…", action: choose).buttonStyle(CoreButtonStyle(.secondary, size: .small))
        }
        .padding(Space.s5)
        .frame(maxWidth: .infinity)
        .background(targeted ? GlassInk.wellHover : GlassInk.well, in: coreShape(Radius.cardMac))
        .overlay {
            coreShape(Radius.cardMac)
                .strokeBorder(
                    targeted ? palette.tone(.accent) : GlassInk.tertiary.opacity(0.6),
                    style: StrokeStyle(lineWidth: 1.5, dash: [Space.s1h, Space.s1]))
        }
        .animation(Motion.out(Motion.hover), value: targeted)
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Self.urls(from: providers) { drop($0) }
            // Taken only when one of them is a file.
            return providers.contains { $0.canLoadObject(ofClass: URL.self) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    /// The file URLs a drop carries, read off the providers and handed back on the main actor.
    static func urls(from providers: [NSItemProvider], then: @escaping @MainActor ([URL]) -> Void) {
        let loads = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !loads.isEmpty else { return }
        let box = URLBox(count: loads.count, then: then)
        for provider in loads {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in box.add(url) }
        }
    }
}

/// Collects the URLs of one drop as they load (in any order, on any queue), then hands them over once.
private final class URLBox: @unchecked Sendable {
    // @unchecked: every access holds `lock`.
    private let lock = NSLock()
    private var urls: [URL] = []
    private var left: Int
    private let then: @MainActor ([URL]) -> Void

    init(count: Int, then: @escaping @MainActor ([URL]) -> Void) {
        left = count
        self.then = then
    }

    func add(_ url: URL?) {
        lock.lock()
        if let url { urls.append(url) }
        left -= 1
        let done = left == 0 ? urls : nil
        lock.unlock()
        if let done { Task { @MainActor in then(done) } }
    }
}
