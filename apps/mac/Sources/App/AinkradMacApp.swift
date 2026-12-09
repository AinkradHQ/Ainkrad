import AinkradUI
import SwiftUI

@main
struct AinkradMacApp: App {
    @State private var shell: ShellModel
    @AppStorage("shell.rail") private var rail = false
    @AppStorage(AppTheme.key) private var theme = AppTheme.system

    /// Under unit tests the app is only the test host: no window, no full screen.
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        let shell = ShellModel()
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            shell.fillPreview()
            // `-shellOpen launcher|glance|core`: open an overlay for its screenshot.
            let open = UserDefaults.standard.string(forKey: "shellOpen")
            shell.launcherOpen = open == "launcher"
            shell.glanceOpen = open == "glance"
            shell.coreMenuOpen = open == "core"
        }
        #endif
        _shell = State(initialValue: shell)
    }

    var body: some Scene {
        Window("Ainkrad", id: "main") {
            if !Self.isTesting {
                ShellView()
                    .background(MainWindow())
                    .environment(shell)
                    .environment(CustomWallpaper.shared)
                    .coreTheme()
                    .onAppear { theme.apply() }
                    .onChange(of: theme) { theme.apply() }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .commands { ShellCommands(shell: shell, rail: $rail) }

        // A plain window rather than the `Settings` scene: that scene forces a system tab toolbar (the Mac's accent and a
        // separator line). ⌘, opens it from the app menu (`ShellCommands`).
        Window("Settings", id: SettingsView.windowID) {
            if !Self.isTesting {
                SettingsView()
                    .environment(CustomWallpaper.shared)
                    .coreTheme()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

/// The menu bar: ⌘N and ⌥⌘N in File, ⌃⌘S in View, ⌘K and ⌘1–4 in Go. Settings (⌘,) comes with the Settings scene.
struct ShellCommands: Commands {
    let shell: ShellModel
    @Binding var rail: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: SettingsView.windowID) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("New AI Session") { shell.perform(.newSession) }
                .keyboardShortcut("n")
            Button("New AI Session (advanced)…") { shell.perform(.newSessionAdvanced) }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .sidebar) {
            Button(rail ? "Show labels" : "Hide labels") { rail.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandMenu("Go") {
            Button("Go to or do…") { shell.launcherOpen.toggle() }
                .keyboardShortcut("k")
            Divider()
            ForEach(Route.allCases, id: \.self) { route in
                Button(route.title) { shell.go(route) }
                    .keyboardShortcut(KeyEquivalent(Character("\(route.number)")))
            }
        }
    }
}
