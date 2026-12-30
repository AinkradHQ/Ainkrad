#if DEBUG
import AinkradKit
import AinkradUI
import AppKit
import Observation
import SwiftUI

/// Debug builds only. Launch a copy for measuring or pictures with `-shellPreview -shellBackground`: its window, and
/// every sheet and panel on it, is never on screen (`MainWindow.keepHidden`). Writes the main window to a PNG
/// when asked, so a test copy left in the background (or on another
/// Space, where `screencapture -l` can't reach it) can still be looked at: post the distributed notification
/// `io.ainkrad.snapshot.<pid>` with the PNG's path as its object: one copy answers when several run. A child window
/// ("Quit Ainkrad?") goes beside it as `<path>-sheet.png`. Posting `io.ainkrad.run.<pid>` with a `ShellShortcut` name (`goProjects`,
/// `newProject`, `cycleWidth`) runs that command, so a walk can move the copy without bringing it to the front.
/// `io.ainkrad.debug.<pid>` takes:
/// - Projects: `project:<name>`, `section:<overview|sessions|branches|settings>`, and in New Project
///   `pick:<owner/repo>` and `confirm:`.
/// - AI Sessions: `session:<title>`, `list:` (⌃⌘S).
/// - Machines: `machine:<name>` (its page; `machine:` back to the map), `select:<name>` (the panel),
///   `rename:<name>` (the inline rename), `open:addMachine`, `open:revoke:<app name>`.
/// - Settings: `settings:<page>` opens Settings on that page (`general`, `sessions`, `logins`…), `settings:` closes
///   them; `settings:login:<agent>` and `settings:github` open the login sheets (`settings:loginprovider:<id>`
///   picks OpenCode's provider, `settings:loginstart` presses Open Browser…, `settings:loginstep:token` / `:code` moves GitHub's to its token or a made-up device code); `settings:scroll:<card>` scrolls to a
///   card (`agents`, `github`, `reset`, `unlock`…); `settings:tab:<tab>` picks a tab of the page (`updates`),
///   `settings:window` moves them onto the strip.
/// - Terminals: `terminals:` (the list; `terminals:new` the sheet), `terminal:<#n|id|name>` (opens the n-th in list
///   order, or by id or name; `terminal:` back to the list), `focus:` (Focus on or off), `termstat:` (every terminal
///   screen's state as JSON in `$TMPDIR/ainkrad-termstat.json`), `split:` (⌘D: split in two, or close the split).
/// - Hosts: `hosts:` (the shelf), `host:<name>` (its quick view), `hostpage:<name>` (its page), `hosts:add`,
///   `hosts:import` (reads this Mac's ~/.ssh/config), `hosts:keys`, `hostsimport:<a,b>` (imports those, keys too), `hostdelete:<name>`, `hostconnect:<name>`, `hostsfilter:<project name|all|none>`.
/// - Lore: `lore:` (the page; `lore:today`, `lore:all`, `lore:trash`, `lore:drawer`, `lore:pin`, `lore:palette`,
///   `lore:shortcuts`), `note:<title>` (opens it), `lorepanel:<outline|linked|history|>`, `loreversion:<n|>` (History's
///   diff), `loresearch:<words>` (⌘K with them), `lorefilter:<all|today|pinned|folder name>`.
/// - Updates: `news:` opens What's New.
/// - Brain (`DebugSnapshot+Brain.swift`): `brain:<project name|>` (the place; empty for Everywhere),
///   `brainkind:<rule|preference|procedure|decision|fact|>`, `brainadd:<sentence>`, `brainrow:<n>` (opens the n-th
///   row), `brainedit:<n>=<sentence>`, `braindelete:<n>`, `brainundo:`, `brainsearch:<words>`, `brainpick:<n>` (Save
///   as Memory… on the n-th past-session line), `brainconfirm:` (its Save), `brainopen:<n>` (Open Session on it),
///   `braintold:`.
/// - Decisions: `decide:<n>` answers the waiting decision in view with its n-th option, as that key does;
///   `decisionrow:<n>` opens the n-th row of Recent.
/// - Setup: `pair:<ainkrad://pair link>` connects with that link, as a pasted one does.
/// - Any screen: `theme:<night|day|system>`; `hide:` and `unhide:` (a background copy's loops run as if hidden, or as
///   if seen); `quit:` quits as ⌘Q does (through `applicationShouldTerminate`); `locked:<true|false>` locks the shell;
///   `menus:<path>` writes the menu bar (titles, enabled) as JSON.
enum DebugSnapshot {
    @MainActor static func listen(
        _ shell: ShellModel, projects: ProjectsModel, windows: AppWindows, machines: MachinesModel,
        hosts: HostsModel, lore: LoreModel, settings: SettingsModel, updates: UpdatesModel, brain: BrainModel,
        decisions: DecisionsModel, setup: SetupModel
    ) {
        DistributedNotificationCenter.default().addObserver(
            forName: .init("io.ainkrad.debug.\(ProcessInfo.processInfo.processIdentifier)"), object: nil, queue: .main
        ) { note in
            guard let text = note.object as? String, let colon = text.firstIndex(of: ":") else { return }
            let (key, value) = (String(text[..<colon]), String(text[text.index(after: colon)...]))
            MainActor.assumeIsolated {
                // Terminals and AI Sessions: the window in front (or the first), as the menus act on.
                let (terminals, sessions) = (windows.frontTerminals, windows.frontSessions)
                // No animation: a test copy in the background may never finish a transition (the Settings scrim stayed).
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    switch key {
                    case "session":
                        // Opened as a click on its row opens it (in Focus when Settings say so).
                        if let id = sessions.stores.sessions.records.first(where: { $0.title == value })?.id {
                            sessions.show(id)
                        } else {
                            sessions.selection = nil
                        }
                    case "list": sessions.toggleSidebar()
                    // `newsession:<machine>|<prompt>` and `reply:<text>`: start and write through the app's own path.
                    case "newsession":
                        let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
                        sessions.startNew()
                        sessions.draft.runner = sessions.stores.runners.records.first { $0.name == parts[0] }?.id
                        sessions.draft.text = parts.count > 1 ? parts[1] : ""
                        Task { await sessions.start() }
                    case "reply":
                        sessions.reply = value
                        Task { await sessions.sendReply() }
                    // `answer:<kind>` (allow_once, reject_once, …) presses that option of the open question; `stopsession:` stops it.
                    case "answer":
                        let ask = sessions.selection.flatMap { sessions.stores.histories[$0]?.openAsk }
                        if let ask, let option = ask.options.first(where: { $0.kind?.rawValue == value }) {
                            Task { await sessions.answer(ask.id, option: option.id) }
                        }
                    case "stopsession": Task { await sessions.stop() }
                    // `closeapp:<window>`: closes that window (`terminals`, `terminals~2`), as its close button does.
                    case "closeapp": if let window = AppWindow(rawValue: value) { shell.strip.close(window) }
                    // `windowname:<window>=<name>`: names that window, as a double-click on its tab does.
                    case "windowname":
                        let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
                        if parts.count == 2, let window = AppWindow(rawValue: parts[0]) {
                            shell.rename(window, to: parts[1])
                        }
                    // `sidepanel:<tab>`: the open session's side panel on that tab (`changes`, `plan`, …).
                    case "sidepanel": if let tab = SidePanel(rawValue: value) { sessions.open(tab) }
                    case "endsession": if let id = sessions.selection { Task { await sessions.end(id) } }
                    // `attach:<image path>`: as if the image were picked in the open panel.
                    case "attach": sessions.attach([URL(fileURLWithPath: value)].compactMap(ImageAttachment.file))
                    case "pick": projects.draft?.pickLink(value)
                    case "confirm": projects.draft?.step = .confirm
                    case "open":
                        // `open:addMachine`, `open:revoke:<app name>`: show a sheet, so a snapshot can include it.
                        if value == "addMachine" {
                            shell.run(.addMachine)
                        } else if value.hasPrefix("revoke:") {
                            let name = String(value.dropFirst("revoke:".count))
                            machines.revoking = machines.devices.first { $0.name == name }
                        }
                    case "machine": machines.open = machines.stores.runners.records.first { $0.name == value }?.id
                    case "select": machines.selected = machines.stores.runners.records.first { $0.name == value }?.id
                    case "rename": machines.renaming = machines.stores.runners.records.first { $0.name == value }
                    case "project": projects.open = projects.stores.projects.records.first { $0.name == value }?.id
                    case "section":
                        let all: [String: ProjectSection] = [
                            "overview": .overview, "sessions": .sessions, "branches": .branches, "settings": .settings,
                        ]
                        if let section = all[value] { projects.page.section = section }
                    case "news": updates.showingNews = true
                    case "settings":
                        if value.isEmpty {
                            // Closes Settings wherever they are: over the screen, or as a window on the strip.
                            shell.settingsOpen = false
                            if shell.strip.openApps.contains(AppWindow(.settings)) { shell.close(AppWindow(.settings)) }
                        } else if value.hasPrefix("login:") {
                            settings.showLogin(LoginAgent.named(String(value.dropFirst("login:".count))))
                        } else if value.hasPrefix("logout:") {
                            // `settings:logout:claude:2`: the agent's 2nd account, as its menu's Log Out, confirmed.
                            let parts = value.split(separator: ":").map(String.init)
                            let accounts = parts.count == 3 ? settings.logins.accounts(of: parts[1]) : []
                            if let n = Int(parts.last ?? ""), accounts.indices.contains(n - 1) {
                                settings.logins.logOut(accounts[n - 1])
                            }
                        } else if value == "github" {
                            settings.showGitHubLogin()
                        } else if value.hasPrefix("loginprovider:") {
                            settings.logins.loginSheet?.providerID = String(value.dropFirst("loginprovider:".count))
                        } else if value == "loginstart" {
                            // Presses the login sheet's Open Browser…, as a person would.
                            if let flow = settings.logins.loginSheet { Task { await flow.openBrowser() } }
                        } else if value == "loginstep:token" {
                            settings.gitHub.useToken()
                        } else if value == "loginstep:code" {
                            settings.gitHub.gitHubSheet = .code(
                                "WDJB-MJHT", URL(string: "https://github.com/login/device"))
                        } else if value.hasPrefix("scroll:") {
                            shell.settings.scrollTarget = String(value.dropFirst("scroll:".count))
                        } else if value == "window" {
                            shell.openSettingsWindow()
                        } else if value.hasPrefix("tab:"), let tab = SettingsTab(rawValue: String(value.dropFirst(4))) {
                            shell.settings.select(tab)
                        } else if let page = SettingsPage(rawValue: value) {
                            shell.settings.open(page)
                            if !shell.settingsOpen { shell.go(.settings) }
                        }
                    case "terminals":
                        terminals.back()
                        shell.go(.terminals)
                        if value == "new" { terminals.showSheet() }
                    case "terminal":
                        // `terminal:#2` is the second in list order; else an id, else a title.
                        let order = terminals.order
                        let item =
                            value.hasPrefix("#")
                            ? Int(value.dropFirst()).flatMap { order.indices.contains($0 - 1) ? order[$0 - 1] : nil }
                            : order.first { $0.id == value } ?? order.first { $0.title == value }
                        if let item {
                            terminals.open(item.id)
                        } else {
                            terminals.back()
                        }
                        shell.go(.terminals)
                    case "focus":
                        if terminals.openID == nil, let first = terminals.order.first {
                            terminals.open(first.id, fromList: false)
                        }
                        terminals.toggleFocus()
                        shell.go(.terminals)
                    case "termstat": termstat(terminals, shell: shell)
                    // `termtype:<text>`, `\r` for Return: into the open terminal by the link keystrokes take.
                    case "termtype":
                        if let id = terminals.openID {
                            terminals.link(id)?.send(Data(value.replacingOccurrences(of: "\\r", with: "\r").utf8))
                        }
                    case "split":
                        terminals.toggleSplit()
                        shell.go(.terminals)
                    case "hosts", "host", "hostpage", "hostsfilter", "hostdelete", "hostconnect", "hostsimport":
                        walk(hosts, key: key, value: value, shell: shell)
                    case "lore", "note", "lorepanel", "loreversion", "loresearch", "lorefilter":
                        walk(lore, key: key, value: value, shell: shell)
                    case "brain", "brainkind", "brainadd", "brainrow", "brainedit", "braindelete", "brainundo",
                        "brainsearch", "brainpick", "brainconfirm", "brainopen", "braintold":
                        walk(brain, key: key, value: value, shell: shell)
                    case "decide":
                        shell.go(.decisions)
                        decisions.choose(Int(value) ?? 0)
                    case "decisionrow":
                        shell.go(.decisions)
                        let rows = decisions.recent.flatMap(\.decisions)
                        decisions.opened = Int(value).flatMap { rows.indices.contains($0 - 1) ? rows[$0 - 1].id : nil }
                    case "pair":
                        if let link = try? PairingLink(value) { Task { await setup.connect(link) } }
                    case "theme":
                        if let theme = AppTheme(rawValue: value) {
                            UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.key)
                            theme.apply()
                        }
                    // From the run loop, as ⌘Q comes (inside a main-queue block AppKit's quit loop runs no tasks), in
                    // every mode: a second `quit:` comes while "Quit Ainkrad?" holds AppKit's quit loop.
                    case "hide":
                        // A background copy is never on screen: its loops run as if hidden from now on.
                        PreviewSeen.shared.hidden = true
                    case "unhide":
                        // And as if seen again.
                        PreviewSeen.shared.hidden = false
                    case "quit":
                        // From the run loop, as ⌘Q comes (inside a main-queue block AppKit's quit loop runs no tasks), in
                        // every mode: a second `quit:` comes while "Quit Ainkrad?" holds AppKit's quit loop.
                        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
                    case "locked":
                        // Locks or unlocks the shell (what greys the menus out) without the lock screen.
                        shell.locked = value == "true"
                    case "menus":
                        // Writes the menu bar's items, their titles and whether each is enabled, as JSON to `value`.
                        writeMenus(to: value)
                    default: break
                    }
                }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("io.ainkrad.run.\(ProcessInfo.processInfo.processIdentifier)"), object: nil, queue: .main
        ) { note in
            guard let name = note.object as? String, let command = ShellShortcut(rawValue: name) else { return }
            MainActor.assumeIsolated { shell.run(command) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("io.ainkrad.snapshot.\(ProcessInfo.processInfo.processIdentifier)"), object: nil,
            queue: .main
        ) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated { write(to: path) }
        }
    }

    /// The Lore walk: the page, a note, a slide-over, a version's diff, ⌘K, a filter, the drawer.
    @MainActor private static func walk(_ lore: LoreModel, key: String, value: String, shell: ShellModel) {
        shell.go(.lore)
        switch (key, value) {
        case ("lore", "today"): lore.openToday()
        case ("lore", "all"): lore.showAll()
        case ("lore", "trash"): lore.showTrash()
        case ("lore", "drawer"): lore.toggleDrawer()
        case ("lore", "pin"): lore.togglePin()
        case ("lore", "palette"): lore.openPalette()
        case ("lore", "shortcuts"): lore.sheet = .shortcuts
        case ("lore", _): lore.place = .page
        case ("note", _): if let note = lore.notes.first(where: { $0.title == value }) { lore.open(note.id) }
        case ("lorepanel", _):
            if let slide = LoreModel.Slide(rawValue: value) { lore.toggle(slide) } else { lore.closeSlide() }
        case ("loreversion", _): lore.pickVersion(Int(value))
        case ("loresearch", _):
            lore.openPalette()
            lore.searchPalette(value)
        default:
            let folder = lore.folders.first { $0.name == value }?.id
            lore.showAll(
                folder.map(LoreModel.ShelfFilter.folder)
                    ?? (value == "today" ? .today : value == "pinned" ? .pinned : .all))
        }
    }

    /// The Hosts walk: the shelf, a quick view, a page, a sheet, a filter.
    @MainActor private static func walk(_ hosts: HostsModel, key: String, value: String, shell: ShellModel) {
        let named = hosts.hosts.first { $0.name == value }?.id
        shell.go(.hosts)
        switch (key, value) {
        case ("hosts", "add"): hosts.add()
        case ("hosts", "import"): hosts.startImport()
        case ("hosts", "keys"): hosts.keysShown = true
        case ("hosts", _):
            hosts.back()
            hosts.quickID = nil
        case ("host", _):
            hosts.back()
            if let named { hosts.glance(named) }
        case ("hostpage", _): if let named { hosts.openPage(named) } else { hosts.back() }
        case ("hostdelete", _): if let named { hosts.delete(named) }
        case ("hostconnect", _): if let named { hosts.connect(named) }
        case ("hostsimport", _):
            // `hostsimport:web-1,db` imports those aliases from ~/.ssh/config, keys brought along.
            hosts.startImport()
            hosts.importing?.picked = Set(value.split(separator: ",").map(String.init))
            hosts.runImport()
        default:
            let project = hosts.stores.projects.records.first { $0.name == value }?.id
            hosts.pick(project.map(HostFilter.project) ?? HostFilter(raw: value))
        }
    }

    /// `termstat:`: every terminal screen's link, its engine and where its view is, every terminal view in every
    /// window, and the windows, as JSON in `$TMPDIR/ainkrad-termstat.json`.
    @MainActor private static func termstat(_ terminals: TerminalsModel, shell: ShellModel) {
        let links: [[String: Any]] = terminals.allLinks.map { place, link in
            var entry: [String: Any] = [
                "id": link.id, "place": "\(place)", "state": "\(link.state)", "received": link.stats.received,
                "fed": link.stats.fed, "held": link.stats.held, "sizing": link.stats.sizing,
                "letterbox": link.letterbox.map { "\($0.cols)x\($0.rows)" } ?? "none",
                "machineOffline": link.machineOffline, "note": "\(String(describing: link.note))",
                "attempts": link.attachAttempts, "sentSizes": link.sentSizes,
                "realFrame": link.surface.hasRealFrame, "lastError": link.attachError ?? "",
                "nextOffset": link.nextOffset,
                "view": "\(ObjectIdentifier(link.surface.view).hashValue)",
                "viewWindow": link.surface.view.window?.windowNumber ?? -1,
                "viewFrame": NSStringFromRect(link.surface.view.frame),
                "viewInWindow": link.surface.view.convert(link.surface.view.bounds, to: nil).debugDescription,
                "viewHidden": link.surface.view.isHiddenOrHasHiddenAncestor,
                "viewSuperviews": sequence(first: link.surface.view, next: \.superview).dropFirst().prefix(4)
                    .map { "\(type(of: $0))" },
                "item": terminals.item(link.id).map { "\($0.state)" } ?? "missing",
            ]
            if let surface = link.surface as? TerminalSurface { entry["engine"] = surface.probe }
            return entry
        }
        let screens: [[String: Any]] = NSApp.windows.flatMap { window in
            (window.contentView?.superview).map { views(in: $0) }.map {
                $0.compactMap { $0 as? SurfaceContainer }.map { screen in
                    [
                        "view": "\(ObjectIdentifier(screen).hashValue)", "window": window.windowNumber,
                        "frame": NSStringFromRect(screen.convert(screen.bounds, to: nil)),
                        "hidden": screen.isHiddenOrHasHiddenAncestor,
                    ] as [String: Any]
                }
            } ?? []
        }
        let windows: [[String: Any]] = NSApp.windows.map {
            [
                "number": $0.windowNumber, "class": "\(type(of: $0))", "visible": $0.isVisible, "key": $0.isKeyWindow,
                "main": $0.isMainWindow, "frame": NSStringFromRect($0.frame),
                "content": $0.contentView.map { "\(type(of: $0))" } ?? "",
            ]
        }
        let all: [String: Any] = [
            "openID": terminals.openID ?? "", "splitID": terminals.splitID ?? "", "links": links,
            "settingsOpen": shell.settingsOpen, "route": shell.route.rawValue, "locked": shell.locked,
            "openApps": shell.strip.openApps.map(\.rawValue), "screens": screens,
            "windows": windows,
        ]
        let url = FileManager.default.temporaryDirectory.appending(path: "ainkrad-termstat.json")
        if let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
    }

    /// Terminal screens are AppKit views inside SwiftUI's layers, which `cacheDisplay` leaves out: each is drawn in,
    /// but only where the well's own background shows, so what SwiftUI lays over it (the Ended bar, the letterbox note)
    /// stays on top, as in the window.
    @MainActor private static func drawTerminals(in root: NSView, onto rep: NSBitmapImageRep) {
        let scale = CGFloat(rep.pixelsWide) / max(root.bounds.width, 1)
        for screen in views(in: root).compactMap({ $0 as? SurfaceContainer }) where !screen.isHiddenOrHasHiddenAncestor
        {
            guard let colors = screen.colors else { continue }
            var rect = screen.convert(screen.bounds, to: root)
            if !root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
            let x0 = Int(rect.minX * scale)
            let y0 = Int(rect.minY * scale)
            let width = Int(rect.width * scale)
            let height = Int(rect.height * scale)
            guard width > 0, height > 0,
                let picture = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            screen.snapshot().draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            let well = (
                Int(colors.background >> 16 & 0xFF), Int(colors.background >> 8 & 0xFF), Int(colors.background & 0xFF)
            )
            for y in 0..<height where y0 + y < rep.pixelsHigh {
                for x in 0..<width where x0 + x < rep.pixelsWide {
                    var pixel = [Int](repeating: 0, count: 4)
                    rep.getPixel(&pixel, atX: x0 + x, y: y0 + y)
                    // A solid terminal shows through where the window has its background (or close to it); a see-through
                    // one tints that colour with the wallpaper, so it draws wherever it painted.
                    guard !screen.solid || abs(pixel[0] - well.0) + abs(pixel[1] - well.1) + abs(pixel[2] - well.2) < 24
                    else { continue }
                    var drawn = [Int](repeating: 0, count: 4)
                    picture.getPixel(&drawn, atX: x, y: y)
                    // A see-through terminal leaves its empty cells clear: blend over what the window shows there.
                    let alpha = drawn[3]
                    guard alpha > 0 else { continue }
                    for c in 0..<3 { drawn[c] += pixel[c] * (255 - alpha) / 255 }  // `picture` is premultiplied
                    drawn[3] = pixel.count > 3 ? pixel[3] : 255
                    rep.setPixel(&drawn, atX: x0 + x, y: y0 + y)
                }
            }
        }
    }

    @MainActor private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    /// Writes the snapshot; a window busy redrawing (right after a theme change) gets a few more tries.
    /// The menu bar as `{menu: [{title, enabled}]}`, after AppKit has validated it (what a person opening it sees).
    @MainActor private static func writeMenus(to path: String) {
        var out: [String: [[String: Any]]] = [:]
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            menu.update()
            out[top.title] = menu.items.filter { !$0.isSeparatorItem }.map {
                ["title": $0.title, "enabled": $0.isEnabled]
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    @MainActor private static func write(to path: String, tries: Int = 5) {
        // The main window: the largest one on screen (full screen and child windows bring others); a background copy's are
        // never on screen, so any.
        let shown = NSApp.windows.filter { ($0.isVisible || MainWindow.background) && $0.frame.height > 300 }
        guard let window = shown.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
            let view = window.contentView?.superview ?? window.contentView,
            view.bounds.width > 0,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Motion.ui) {
                    MainActor.assumeIsolated { write(to: path, tries: tries - 1) }
                }
            }
            return
        }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        drawTerminals(in: view, onto: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        // A child window ("Quit Ainkrad?") is a window of its own: it goes beside, as `<path>-sheet.png`.
        guard let sheet = window.childWindows?.first,
            let sheetView = sheet.contentView?.superview ?? sheet.contentView,
            let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sheetView.bounds)
        else { return }
        sheetView.cacheDisplay(in: sheetView.bounds, to: sheetRep)
        let base = path.hasSuffix(".png") ? String(path.dropLast(4)) : path
        try? sheetRep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: base + "-sheet.png"))
    }
}

/// Whether a background copy's loops run as if its window were seen (the default) or hidden (`hide:`): the copy itself is
/// never on screen, so the window can't say.
@MainActor @Observable
final class PreviewSeen {
    static let shared = PreviewSeen()
    var hidden = false
}
#endif
