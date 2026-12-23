import AinkradUI
import SwiftUI

/// OpenCode's providers on its login sheet: a search over the list, a row per provider; picking one asks for its key.
struct ProviderList: View {
    @Bindable var flow: LoginFlow

    var body: some View {
        VStack(spacing: Space.s2) {
            CoreSearchField("Search providers", text: $flow.search)
            switch flow.providers {
            case nil:
                CoreSearching("Asking OpenCode for its providers…")
                    .frame(maxWidth: .infinity, minHeight: Self.height)
            case .failure(let error):
                Text(error.message).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                    .frame(maxWidth: .infinity, minHeight: Self.height)
            case .success:
                let shown = flow.shownProviders
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { provider in
                            CoreRow(provider.name, subtitle: provider.variable) { flow.pick(provider) }
                        }
                    }
                }
                .frame(height: Self.height)
                .overlay {
                    if shown.isEmpty {
                        Text("No provider matches “\(flow.search)”.").coreFont(size: MacTextSize.detail)
                            .foregroundStyle(GlassInk.secondary)
                    }
                }
            }
        }
    }

    private static let height: CGFloat = 240
}
