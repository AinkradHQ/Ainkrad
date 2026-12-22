#if DEBUG
import SwiftUI

/// The gallery's sections, in the sidebar's order.
public enum GallerySection: String, CaseIterable, Identifiable, Sendable {
    case foundations, styles, buttons, inputs, selection, status, feedback, data, surfaces, navigation
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .foundations: "Foundations"
        case .styles: "Every style"
        case .buttons: "Buttons"
        case .inputs: "Inputs"
        case .selection: "Selection"
        case .status: "Status"
        case .feedback: "Feedback"
        case .data: "Data"
        case .surfaces: "Surfaces"
        case .navigation: "Navigation"
        }
    }
    var symbol: String {
        switch self {
        case .foundations: "paintpalette"
        case .styles: "square.grid.3x3"
        case .buttons: "button.horizontal"
        case .inputs: "character.cursor.ibeam"
        case .selection: "checklist"
        case .status: "tag"
        case .feedback: "bell"
        case .data: "chart.bar"
        case .surfaces: "square.on.square"
        case .navigation: "sidebar.left"
        }
    }
    var sub: String {
        switch self {
        case .foundations: "Colours, type, spacing, corners, motion and wallpapers"
        case .styles: "Every core control on one screen, plus the worst case"
        case .buttons: "Every kind, size and state"
        case .inputs: "Fields, steppers, sliders, selects and menus"
        case .selection: "Switches, checkboxes, radios, segments and tiles"
        case .status: "Badges, counts, chips and icon tiles"
        case .feedback: "Notices, banners, toasts, progress and empty states"
        case .data: "Meters and sparks"
        case .surfaces: "Wells, frames, sheets, dialogs and panes"
        case .navigation: "Headers, steps, sections and rows"
        }
    }
}

/// The component gallery (Ahmed, 2026-11-15): every element in every style and state, drawn over the real wallpaper
/// inside a real pane. The bar at the top sets the theme and the app's Accent, Wallpaper and Content background, so each
/// element can be checked under every style. Debug only: Debug, AinkradUI Gallery (⌥⌘G).
public struct AinkradGallery: View {
    @State var section: GallerySection
    /// Nil follows the system until a theme is picked.
    @State var theme: CoreTheme?
    let sidebar: Bool

    // State the examples share.
    @State var toast: ToastItem?
    @State var confirm = false
    @State var destructive = false
    @State var fieldText = "linux-01"
    @State var emptyText = ""
    @State var secret = "sk-ant-0000"
    @State var selectPick = "claude"
    @State var choice = "b"
    @State var checks: Set<String> = ["read", "terminal"]
    @State var segment = "all"
    @State var tab = "look"
    @State var count = 3
    @State var switchOn = true
    @State var switchOff = false
    @State var slider = 0.6
    @State var mode = SurfaceMode.blurred
    @State var menuOpen = true
    @State var pickedAccent = CoreAccent.blue
    @Namespace var glide
    // Scenarios the Mac can ask for, forced here so they can be checked without System Settings.
    @State var contrast: Bool
    @State var solid: Bool
    @State var rtl: Bool
    static let selectOptions = [
        CoreSelectOption("claude", "Claude Code", symbol: "sparkle", note: "default"),
        CoreSelectOption("codex", "Codex", symbol: "chevron.left.forwardslash.chevron.right"),
        CoreSelectOption("opencode", "OpenCode", symbol: "terminal"),
    ]

    /// `theme`: nil follows the system.
    public init(
        section: GallerySection = .foundations, theme: CoreTheme? = nil, sidebar: Bool = true, contrast: Bool = false,
        solid: Bool = false, rtl: Bool = false
    ) {
        _section = State(initialValue: section)
        _theme = State(initialValue: theme)
        _contrast = State(initialValue: contrast)
        _solid = State(initialValue: solid)
        _rtl = State(initialValue: rtl)
        self.sidebar = sidebar
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Space.s4) {
            if sidebar { sideList.frame(width: Space.s8 * 7) }
            VStack(alignment: .leading, spacing: 0) {
                GalleryStyleBar(section: section, theme: $theme, contrast: $contrast, solid: $solid, rtl: $rtl).padding(
                    Space.s5)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) { content }
                        .padding([.horizontal, .bottom], Space.s5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(GalleryScenario(contrast: contrast, solid: solid, rtl: rtl))
                }
            }
            .coreFrame()
        }
        .padding(Space.s4)
        .background { WallpaperView().ignoresSafeArea() }
        #if os(macOS)
        .background(UnifiedTitleBar())
        #endif
        .coreConfirm(
            "Close this session?", isPresented: $confirm, message: "The AI session stops and its work is kept.",
            confirmTitle: "Close"
        ) { toast = ToastItem("Session closed", action: .undo {}) }
        .coreConfirm(
            "Delete this terminal?", isPresented: $destructive, message: "This cannot be undone from here.",
            confirmTitle: "Delete", destructive: true
        ) { toast = ToastItem("Terminal deleted", action: .undo {}) }
        .coreModalHost()
        .coreTheme()
        .preferredColorScheme(theme?.colorScheme)
        .coreToast($toast)
    }

    private var sideList: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text("Components").coreFont(size: MacTextSize.title, weight: .semibold).padding(Space.s3)
            ForEach(GallerySection.allCases) { s in
                CoreRow(s.title, symbol: s.symbol, selected: section == s) { section = s }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s2)
        .coreFrame()
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .foundations: foundations
        case .styles: styles
        case .buttons: buttons
        case .inputs: inputs
        case .selection: selection
        case .status: status
        case .feedback: feedback
        case .data: data
        case .surfaces: surfaces
        case .navigation: navigation
        }
    }
}

/// The app's style settings, so every element can be seen under each of them. A view of its own: it reads the settings
/// `coreTheme()` injects, which the gallery root (outside it) cannot.
struct GalleryStyleBar: View {
    let section: GallerySection
    @Binding var theme: CoreTheme?
    @Binding var contrast: Bool
    @Binding var solid: Bool
    @Binding var rtl: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(AccentPrefs.self) private var accent
    @Environment(WallpaperPrefs.self) private var wallpaper
    @Environment(LookPrefs.self) private var look

    var body: some View {
        @Bindable var accent = accent
        @Bindable var wallpaper = wallpaper
        @Bindable var look = look
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Text(section.title).coreFont(size: MacTextSize.large, weight: .semibold)
                Text(section.sub).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
            }
            HStack(alignment: .bottom, spacing: Space.s4) {
                CoreSegmented(
                    "Theme",
                    segments: [CoreSegment(CoreTheme.night, "Night"), CoreSegment(.day, "Day")],
                    selection: Binding(get: { theme ?? CoreTheme(scheme) }, set: { theme = $0 })
                )
                .frame(width: Space.s8 * 7)
                CoreSelect(
                    "Accent", selection: $accent.accent,
                    options: CoreAccent.allCases.map { CoreSelectOption($0, $0.title) }
                )
                .frame(width: Space.s8 * 5)
                CoreSelect(
                    "Wallpaper", selection: $wallpaper.choice,
                    options: CoreWallpaper.allCases.map { CoreSelectOption($0, $0.title) }
                )
                .frame(width: Space.s8 * 5)
                SurfaceModeTabs(mode: $look.mode)
                Spacer(minLength: 0)
            }
            HStack(spacing: Space.s5) {
                CoreSwitch("Increase contrast", isOn: $contrast)
                CoreSwitch("Reduce transparency", isOn: $solid)
                CoreSwitch("Right to left", isOn: $rtl)
            }
            Text(
                "Accent, Wallpaper and the background are the app's settings: changing them here changes them everywhere. "
                    + "Theme and the three switches apply only to this gallery."
            )
            .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
        }
    }
}

/// The Mac's accessibility asks, forced on the gallery's content only.
struct GalleryScenario: ViewModifier {
    let contrast: Bool
    let solid: Bool
    let rtl: Bool
    @Environment(\.corePalette) private var palette
    @Environment(\.coreSolidOnly) private var inheritedSolid
    @Environment(\.layoutDirection) private var direction
    func body(content: Content) -> some View {
        content
            .environment(\.corePalette, contrast ? palette.contrast(.increased) : palette)
            .environment(\.coreSolidOnly, solid || inheritedSolid)
            .environment(\.layoutDirection, rtl ? .rightToLeft : direction)
    }
}

/// One component: its type name, what it is for, then its variants.
struct GSpec<Content: View>: View {
    let name: String
    let note: String
    let content: Content
    init(_ name: String, _ note: String, @ViewBuilder content: () -> Content) {
        self.name = name
        self.note = note
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).coreFont(size: MacTextSize.title, weight: .semibold, design: .monospaced)
                Text(note).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
            }
            content
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell()
    }
}

/// One variant with its caption under it.
struct GVariant<Content: View>: View {
    let label: String
    let content: Content
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            content
            Text(label).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
        }
    }
}

/// A colour as the gallery shows it: a 72 × 36 control-radius swatch, with an optional overlay.
struct GSwatch<Overlay: View>: View {
    let fill: Color
    @ViewBuilder var overlay: Overlay
    var body: some View { coreShape(Radius.control).fill(fill).frame(width: 72, height: 36).overlay { overlay } }
}

extension GSwatch where Overlay == EmptyView {
    init(_ fill: Color) { self.init(fill: fill) { EmptyView() } }
}

/// A token's or a variant's name in the left column: monospaced, quiet, 96 pt wide.
struct GLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).coreFont(size: MacTextSize.meta, design: .monospaced)
            .foregroundStyle(GlassInk.secondary).frame(width: 96, alignment: .leading)
    }
}

/// One pinned interaction state a control is shown in.
struct GalleryState: Hashable {
    let name: String
    let interaction: CoreInteraction?
}

/// The pinned interaction states every control is shown in.
let galleryStates = [
    GalleryState(name: "Rest", interaction: nil), GalleryState(name: "Hover", interaction: .hover),
    GalleryState(name: "Pressed", interaction: .pressed), GalleryState(name: "Focus", interaction: .focused),
]

#if os(macOS)
import AppKit

/// Makes the window's title bar the same surface as the gallery: transparent, content running underneath it.
struct UnifiedTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}
#endif
#endif
