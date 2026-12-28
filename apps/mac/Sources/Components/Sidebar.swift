import AinkradUI
import SwiftUI

/// An in-app sidebar: a header, then rows under small headings, one selection fill gliding between the rows. Any app
/// with pages (Settings now) builds its list from it, so every list selects and moves the same way. Compact, it is a
/// narrow rail of icons.
struct Sidebar<Header: View, Content: View>: View {
    var compact = false
    @ViewBuilder let header: Header
    @ViewBuilder let content: (Namespace.ID) -> Content
    @Namespace private var glide

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s1) {
                header.padding(.bottom, Space.s3)
                content(glide)
            }
            .padding(compact ? Space.s4 : Space.s5)
        }
        .scrollIndicators(.never)
        .frame(width: compact ? MacSize.controlLg + Space.s2 + 2 * Space.s4 : 256)
        .frame(maxHeight: .infinity, alignment: .top)
        // A quiet tint sets the list apart without a separator line.
        .background(GlassInk.adaptive(.black.opacity(0.12), day: .white.opacity(0.25)))
    }
}

/// A group's heading inside a `Sidebar`.
struct SidebarHeading: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .coreFont(size: MacTextSize.row, weight: .semibold)
            .foregroundStyle(GlassInk.secondary)
            .padding(.top, Space.s3)
            .padding(.bottom, Space.s1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One row of a `Sidebar`: its icon on a tile in the group's colour, then its name (compact: the tile alone, the name
/// in its tooltip). Pass the sidebar's namespace so the selection glides to it; the tile bounces when the row is
/// chosen.
struct SidebarRow: View {
    let title: String
    let symbol: String
    let hue: Hue
    let selected: Bool
    var compact = false
    let glide: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                IconTile(symbol, hue: hue, size: MacSize.controlMd, bounce: selected)
                if !compact {
                    Text(title)
                        .coreFont(size: MacTextSize.row, weight: selected ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(GlassInk.primary)
            .padding(.horizontal, compact ? (MacSize.controlLg + Space.s2 - MacSize.controlMd) / 2 : Space.s2)
            .frame(height: MacSize.controlLg + Space.s2)
            .background { CoreSelectionFill(selected: selected, hover: hover, id: "sidebar.selection", glide: glide) }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .animation(Motion.out(Motion.move), value: selected)
        .help(compact ? title : "")
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
