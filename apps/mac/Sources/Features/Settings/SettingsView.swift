import AinkradUI
import SwiftUI

/// Settings (⌘,), as the old Core app drew it: the logo and the pages on the left, each with its icon tile; on the right
/// the page's icon, title and line, its tabs, then its sections as glass cards. The same view fills the overlay (the
/// default) and a window on the strip; only the overlay shows its own buttons. In a narrow window (a third of the
/// screen) the list keeps only its icons and the header gets smaller, so the page keeps its room.
struct SettingsView: View {
    var inOverlay = false
    @Environment(ShellModel.self) private var shell
    @Environment(SettingsModel.self) private var model
    @Environment(UpdatesModel.self) private var updates
    @State private var compact = false

    /// A tab's count: Updates shows how many parts wait for Update.
    private func count(_ tab: SettingsTab) -> String? {
        tab == .updates && updates.readyCount > 0 ? "\(updates.readyCount)" : nil
    }

    /// Narrower than this, Settings go compact.
    private nonisolated static let compactWidth: CGFloat = 760

    var body: some View {
        let navigator = shell.settings
        let margin = compact ? Space.s4 : Space.s6
        HStack(spacing: 0) {
            SettingsSidebar(navigator: navigator, compact: compact)
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(alignment: .top, spacing: Space.s4) {
                    PageHeader(page: navigator.page, compact: compact)
                    Spacer(minLength: Space.s3)
                    if inOverlay {
                        OverlayButtons()
                    } else {
                        CoreIconButton(symbol: "rectangle.inset.filled", label: "Show over the screen") {
                            shell.showSettingsOverScreen()
                        }
                        .help("Put Settings back over the screen")
                    }
                }
                if let tab = navigator.tab {
                    CoreTabs(
                        "\(navigator.page.title) tabs",
                        tabs: navigator.page.tabs.map { CoreTab($0, $0.title, count: count($0)) },
                        selection: Binding(get: { tab }, set: { navigator.select($0) }))
                }
                // The scroller runs to the panel's right edge: the page's margin is inside it.
                ScrollViewReader { scroller in
                    // One scroll view per page and tab, so each opens at its top; stacked, so the two cross-fade.
                    ZStack {
                        ScrollView {
                            SettingsContent(page: navigator.page, tab: navigator.tab)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, margin)
                                .padding(.bottom, Space.s5)
                        }
                        .scrollIndicators(.automatic)
                        .id("\(navigator.page)-\(navigator.tab?.rawValue ?? "")")
                        .transition(.opacity)
                    }
                    .padding(.horizontal, -margin)
                    .onChange(of: navigator.scrollTarget) {
                        guard let card = navigator.scrollTarget else { return }
                        scroller.scrollTo("card-\(card)", anchor: .top)
                        navigator.scrollTarget = nil
                    }
                }
            }
            .padding([.top, .horizontal], margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .coreAnimation(Motion.out(Motion.ui), value: navigator.page)
            .coreAnimation(Motion.out(Motion.ui), value: navigator.tab)
        }
        .foregroundStyle(GlassInk.primary)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < Self.compactWidth
        } action: {
            compact = $0
        }
        .coreAnimation(Motion.out(Motion.ui), value: compact)
        // This Mac, logins and GitHub for every page, each time Settings show and with each connection.
        .task(id: model.connectionID) { await model.load() }
    }
}

/// The page's icon tile, title and line.
private struct PageHeader: View {
    let page: SettingsPage
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? Space.s3 : Space.s4) {
            IconTile(page.symbol, hue: .slate, size: compact ? MacSize.controlLg + Space.s2 : 56, bounce: page)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title)
                    .coreFont(size: compact ? MacTextSize.large : MacTextSize.pageTitle, weight: .bold)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(page.subtitle)
                    .coreFont(size: compact ? MacTextSize.body : MacTextSize.title)
                    .foregroundStyle(GlassInk.secondary)
                    .lineLimit(2)
            }
        }
        .id(page)
        .transition(.opacity)
    }
}

/// The page for a page and tab.
private struct SettingsContent: View {
    let page: SettingsPage
    let tab: SettingsTab?

    var body: some View {
        Group {
            switch page {
            case .general: GeneralSettings(tab: tab ?? .thisMac)
            case .appearance: AppearanceSettings(tab: tab ?? .look)
            case .keyboard: KeyboardSettings()
            case .lock: LockSettings()
            case .sessions: AppSettingsPage(app: .sessions) { SessionsSettings() }
            case .projects: AppSettingsPage(app: .projects) { ProjectsSettings() }
            case .machines: AppSettingsPage(app: .machines) { MachinesSettings() }
            case .terminals: AppSettingsPage(app: .terminals) { TerminalsSettings() }
            case .hosts: AppSettingsPage(app: .hosts) { HostsSettings() }
            case .lore: AppSettingsPage(app: .lore) { LoreSettings() }
            case .brain: AppSettingsPage(app: .brain) { BrainSettings() }
            case .decisions: AppSettingsPage(app: .decisions) { DecisionsSettings() }
            case .logins: LoginsSettings()
            case .advanced: AdvancedSettings()
            }
        }

    }
}

/// The logo and "Settings", then the pages under their headings; compact, the logo and the pages' icons only.
private struct SettingsSidebar: View {
    let navigator: SettingsNavigator
    let compact: Bool

    var body: some View {
        Sidebar(compact: compact) {
            HStack(spacing: Space.s2) {
                AinkradMark().frame(width: 28, height: 28)
                if !compact {
                    Text("Settings").coreFont(size: MacTextSize.sidebarTitle, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        } content: { glide in
            ForEach(SettingsGroup.allCases, id: \.self) { group in
                if !compact { SidebarHeading(group.title) }
                ForEach(SettingsPage.pages(in: group), id: \.self) { page in
                    SidebarRow(
                        title: page.title, symbol: page.symbol, hue: .slate, selected: navigator.page == page,
                        compact: compact, glide: glide
                    ) { navigator.open(page) }
                }
            }
        }
    }
}

/// The overlay's own way out: into a window on the strip, or closed.
private struct OverlayButtons: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        HStack(spacing: Space.s1) {
            CoreIconButton(symbol: "macwindow", label: "Open in a window") { shell.openSettingsWindow() }
            CoreIconButton(symbol: "xmark", label: "Close Settings (Esc)") { shell.settingsOpen = false }
        }
    }
}

/// Settings over the screen: the screen dims and the panel rises in the middle, most of the screen in size. Esc, ⌘W,
/// a click outside or × close it.
struct SettingsOverlay: View {
    @Environment(ShellModel.self) private var shell

    private enum Metrics {
        /// Most of the screen, as the old Core app's Settings; capped only on very large displays.
        static let share = CGSize(width: 0.88, height: 0.86)
        static let maxSize = CGSize(width: 2000, height: 1400)
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                // The screen goes dark behind the panel, as in the old Core app, so the panel is the only thing in view.
                Scrim(opacity: Scrim.deep) { shell.settingsOpen = false }
                SettingsView(inOverlay: true)
                    .frame(
                        width: min(Metrics.maxSize.width, g.size.width * Metrics.share.width),
                        height: min(Metrics.maxSize.height, g.size.height * Metrics.share.height)
                    )
                    .coreFrame(radius: Radius.pane)
                    .coreModalEntrance()
                    .coreEscape {
                        // While a shortcut is being recorded, Esc cancels the recording instead.
                        guard !ShortcutStore.shared.recording else { return false }
                        shell.settingsOpen = false
                        return true
                    }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .keepsFullScreenLights()
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings")
    }
}
