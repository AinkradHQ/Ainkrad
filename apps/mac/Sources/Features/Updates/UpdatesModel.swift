import AinkradKit
import AinkradUI
import Foundation
import Observation

/// Ainkrad updating itself, for Settings › General › Updates, the top bar and Machines (Ahmed, 2026-12-27, the
/// approved mockups `Designs/rebuild/settings` and `updates-bar`): Core's state from `/api/updates`, each machine's from
/// the runners list, and this app's from Sparkle. Core runs the updates: Core first, then the machines follow it to its
/// version, then this app finishes when it restarts.
@MainActor @Observable
final class UpdatesModel {
    /// One thing that updates: Core, a machine, or this app.
    struct Part: Identifiable, Equatable {
        enum Kind: Equatable { case core, machine, app }
        enum State: Equatable {
            case current
            /// A newer version waits for Update.
            case ready
            case running(step: String)
            /// A machine waits for its AI Sessions to finish.
            case waiting
            case failed(String)
            case offline
            /// A machine inside the app: it updates with the app.
            case withApp
            /// This app has the new version; it finishes on restart.
            case restart
        }

        let id: String
        let kind: Kind
        let name: String
        let symbol: String
        /// The version it runs now.
        let version: String
        /// The version it goes to: Core's newer release for Core, Core's version for a machine (machines follow
        /// Core), the downloaded one for this app.
        let next: String?
        let state: State
    }

    private(set) var core: Updates?
    /// The release notes of the newest release seen, kept once Core is on it, for What's New.
    private(set) var release: Release?
    private(set) var checking = false
    /// What's New is open.
    var showingNews = false
    let app: AppUpdater
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Says it as a macOS notification while Ainkrad isn't in front; set by the app.
    @ObservationIgnored var notify: (String) -> Void = { _ in }
    @ObservationIgnored private let stores: CoreStores
    @ObservationIgnored private let connection: () -> CoreConnection?
    @ObservationIgnored private var watch: Task<Void, Never>?
    #if DEBUG
    /// `-shellPreview`: made-up updates that no Core replaces.
    @ObservationIgnored var previewing = false
    #endif

    init(stores: CoreStores, app: AppUpdater = AppUpdater(), connection: @escaping () -> CoreConnection?) {
        self.stores = stores
        self.app = app
        self.connection = connection
    }

    // MARK: What it shows

    /// The version Core installs, or runs when it is the newest: what every part ends up on.
    var target: String? { core?.available?.version ?? core?.current }

    var parts: [Part] {
        guard let core else { return [] }
        return [corePart(core)] + stores.runners.records.sorted { $0.name < $1.name }.map(machinePart) + [appPart]
    }

    func part(_ id: String) -> Part? { parts.first { $0.id == id } }

    /// The part that is updating now, the first that failed, and those that wait for Update.
    var running: Part? { parts.first { if case .running = $0.state { true } else { false } } }
    var failed: Part? { parts.first { if case .failed = $0.state { true } else { false } } }
    var ready: [Part] { parts.filter { $0.state == .ready } }
    /// A machine holding its update until its AI Sessions finish.
    var waiting: Part? { parts.first { $0.state == .waiting } }

    /// The machine runs an older version than Core: Core asks it to follow.
    func behind(_ runner: Runner) -> Bool {
        guard let version = runner.version, let current = core?.current else { return false }
        return Self.older(version, than: current)
    }

    /// The runner row: "0.4.1 → 0.4.2" while it is behind.
    func versionLine(_ runner: Runner) -> String {
        guard let version = runner.version else { return "Unknown" }
        return behind(runner) ? "\(version) → \(core?.current ?? "")" : version
    }

    /// "Core, lab-box and this Mac".
    static func names(_ parts: [Part]) -> String {
        parts.map { $0.kind == .app ? "this Mac" : $0.name }.formatted(.list(type: .and))
    }

    /// How many parts wait for Update: the Updates tab's count and the top bar's square.
    var readyCount: Int { parts.filter { $0.state == .ready || $0.state == .restart }.count }

    /// Something is updating or waits: the links on the map run.
    var updating: Bool { running != nil || waiting != nil }

    /// The one thing to say about updates now, as Settings' hero card and the top bar both say it, in the mockup's
    /// order: one running, one failed, those ready, a restart, a machine waiting, a look that failed, all clear.
    enum Headline: Equatable {
        case running(Part, step: String)
        case failed(Part)
        case ready([Part])
        case restart
        case waiting(Part)
        case checkFailed(String)
        case current
    }

    var headline: Headline {
        if let part = running, case .running(let step) = part.state { return .running(part, step: step) }
        if let part = failed { return .failed(part) }
        let ready = ready
        if !ready.isEmpty { return .ready(ready) }
        if parts.contains(where: { $0.state == .restart }) { return .restart }
        if let part = waiting { return .waiting(part) }
        if let why = core?.checkError { return .checkFailed(why.sentence) }
        return .current
    }

    /// The headline's title and line.
    func words(_ headline: Headline) -> (title: String, line: String) {
        let target = target ?? ""
        switch headline {
        case .running(let part, let step):
            return (
                "Updating to \(part.next ?? target)", "\(part.kind == .app ? "This app" : part.name): \(step.sentence)"
            )
        case .failed(let part):
            return ("\(part.name) didn't update", failure(part))
        case .ready(let parts):
            return ("Ainkrad \(target) is ready", "For \(Self.names(parts))")
        case .restart:
            return ("Restart to finish", "This app finishes when it restarts, or the next time you quit.")
        case .waiting(let part):
            return (
                "\(part.next ?? target) waits for \(part.name)",
                "\(part.name) is running an AI Session. It updates when that finishes."
            )
        case .checkFailed(let why):
            return ("Unable to look for updates", why)
        case .current:
            let checked = core?.checkedAt.map { " · checked \($0.formatted(.relative(presentation: .named)))" }
            return ("Everything is up to date", "Ainkrad \(core?.current ?? "")\(checked ?? "")")
        }
    }

    private func corePart(_ core: Updates) -> Part {
        let state: Part.State
        switch core.run?.state {
        case .running: state = .running(step: core.run?.step ?? "Installing \(core.run?.version ?? "")…")
        case .failed where core.run?.version == core.available?.version:
            state = .failed(core.run?.error ?? "The new Core didn't start; the one before is back.")
        default: state = core.available == nil ? .current : .ready
        }
        return Part(
            id: "core", kind: .core, name: "Core", symbol: "server.rack", version: core.current,
            next: core.available?.version, state: state)
    }

    private func machinePart(_ runner: Runner) -> Part {
        let version = runner.version ?? "?"
        let state: Part.State
        switch runner.update?.state {
        case .withApp: state = .withApp
        case .waiting: state = .waiting
        case .installing: state = .running(step: "Installing \(runner.update?.version ?? "")…")
        case .failed: state = .failed(runner.update?.error ?? "It kept the version it has.")
        case nil:
            if !runner.online {
                state = .offline
            } else if behind(runner) {
                state = .ready
            } else {
                state = .current
            }
        }
        let symbol = runner.platform.lowercased().contains("mac") ? "laptopcomputer" : "terminal"
        return Part(
            id: runner.id, kind: .machine, name: runner.name, symbol: symbol, version: version,
            next: core?.current, state: state)
    }

    private var appPart: Part {
        let state: Part.State
        var next: String?
        switch app.state {
        case .ready(let version): (state, next) = (.restart, version)
        case .downloading(let version): (state, next) = (.running(step: "Downloading \(version)…"), version)
        case .failed(let why): state = .failed(why)
        case .unavailable, .idle, .checking: state = .current
        }
        return Part(
            id: "app", kind: .app, name: "Ainkrad for Mac", symbol: "macwindow", version: AppVersion.short,
            next: next, state: state
        )
    }

    /// `a` is an older `major.minor.patch` than `b`, as Core compares them (`ainkrad_update::newer`): a missing part
    /// counts as 0, build metadata after `+` is ignored, and a pre-release (`-dev`) is older than its release.
    nonisolated static func older(_ a: String, than b: String) -> Bool {
        func order(_ version: String) -> ([Int], Bool) {
            let version = version.split(separator: "+", omittingEmptySubsequences: false).first ?? ""
            let parts = version.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let numbers = (parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            return ((numbers + [0, 0, 0]).prefix(3).map { $0 }, parts.count == 1)
        }
        let (x, y) = (order(a), order(b))
        return x.0 == y.0 ? !x.1 && y.1 : x.0.lexicographicallyPrecedes(y.0)
    }

    // MARK: Loading

    /// Core's state while connected: now, then hourly (Core itself looks daily); while Core updates, every few seconds
    /// until it is back on the new version.
    func watchCore() async {
        while !Task.isCancelled {
            await load()
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    /// Core's state now; while Core updates, again every few seconds until it is back on the new version. False when
    /// Core didn't answer.
    @discardableResult func load() async -> Bool {
        guard let core = connection() else {
            #if DEBUG
            if previewing { return true }
            #endif
            watch?.cancel()
            watch = nil
            self.core = nil
            return true
        }
        var answered = true
        do throws(CoreError) {
            remember(try await core.updates())
        } catch {
            // Core is restarting into its update: keep what was shown, the next look finds it.
            answered = false
        }
        if self.core?.run?.state == .running { follow() }
        return answered
    }

    /// The live link to Core is back: what it says now. Core can still be starting, so a few tries.
    func linkUp() async {
        for _ in 0..<5 {
            if await load() { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Takes Core's answer: what shows, the notes kept for What's New, and the toast once Core's update is done.
    func remember(_ updates: Updates) {
        let finished = core?.run?.state == .running && updates.run?.state == .done
        // An update Core ran on its own, with nobody following it here: it only came back on another version.
        let moved = core.map { $0.current != updates.current && updates.run?.state != .running } ?? false
        core = updates
        // This app's own daily look follows Core's switch, whoever flipped it.
        app.setAutomatic(updates.auto)
        if let available = updates.available { release = available }
        if finished || moved { announce("Core updated to \(updates.current)") }
    }

    private func follow() {
        guard watch == nil else { return }
        watch = Task { [weak self] in
            while let self, !Task.isCancelled, self.core?.run?.state == .running {
                try? await Task.sleep(for: .seconds(3))
                // Signed out meanwhile: nothing to follow.
                guard let core = connection() else { break }
                if let updates = try? await core.updates() { remember(updates) }
            }
            self?.watch = nil
        }
    }

    // MARK: Actions

    /// Update All: Core first (machines follow it once it is back), else every machine behind Core, then this app.
    func updateAll() async {
        guard let core = connection() else { return }
        do throws(CoreError) {
            if self.core?.available != nil {
                // The app looks too, so its download is ready by the time Core and the machines are.
                app.check()
                remember(try await core.installUpdate())
                follow()
                return
            }
            for part in parts where part.kind == .machine && part.state == .ready {
                stores.runners.upsert(try await core.upgradeRunner(id: part.id, now: false))
            }
            if app.state.isReady { app.restart() }
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    /// One part again: Try Again on a failure.
    func retry(_ part: Part) async {
        switch part.kind {
        case .core: await updateAll()
        case .machine: await updateMachine(part.id, now: false)
        case .app: app.check()
        }
    }

    /// A machine to Core's version; `now` stops its AI Sessions to do it.
    func updateMachine(_ id: String, now: Bool) async {
        guard let core = connection() else { return }
        do throws(CoreError) {
            stores.runners.upsert(try await core.upgradeRunner(id: id, now: now))
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    func check() async {
        guard let core = connection(), !checking else { return }
        checking = true
        defer { checking = false }
        app.check()
        do throws(CoreError) {
            let updates = try await core.checkUpdates()
            remember(updates)
            if let why = updates.checkError {
                showToast(ToastItem("Unable to look for updates. \(why.sentence)", kind: .error))
            }
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    func setAutomatic(_ on: Bool) async {
        guard let core = connection() else { return }
        do throws(CoreError) {
            remember(try await core.setAutomaticUpdates(on))
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    private func announce(_ message: String) {
        let news: ToastAction? = release.map { _ in .custom("What's New") { [weak self] in self?.showingNews = true } }
        showToast(ToastItem(message, action: news))
        notify(message)
    }

    /// The failure in one line. Core's reason is its server's own output, so Copy Details keeps it; a machine's is
    /// one plain sentence.
    func failure(_ part: Part) -> String {
        guard case .failed(let why) = part.state else { return "" }
        return part.kind == .core ? "Core \(core?.current ?? "") is back, as it was." : why
    }

    /// The failure's details for Copy Details: the part, its versions and the reason; never a secret.
    func details(_ part: Part) -> String {
        guard case .failed(let why) = part.state else { return "" }
        return "\(part.name) \(part.version) → \(part.next ?? "?"): \(why)"
    }
}

extension String {
    /// Core's reasons start in lowercase, as error text does; on screen they read as a sentence.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
}

extension AppUpdater.State {
    var isReady: Bool {
        if case .ready = self { true } else { false }
    }
}

#if DEBUG
extension UpdatesModel {
    /// For `-shellPreview` (after `MachinesModel.preview`, whose machines run 0.4.1): Core on 0.4.1 with 0.4.2 out.
    /// `-updatesPreview running|failed|waiting|current` shows that state instead of "ready".
    func preview() {
        previewing = true
        let scene = UserDefaults.standard.string(forKey: "updatesPreview") ?? "ready"
        let release = Release(
            version: "0.4.2",
            notes: "- **Updates install themselves.** Core, machines and this app update at a quiet moment.\n"
                + "- A new AI Session is ready about a second sooner.\n- The plan strip hides once a session ends.")
        let run: UpdateRun? =
            switch scene {
            case "running": .init(state: .running, version: "0.4.2", step: "Backing up the database…", at: .now)
            case "failed":
                .init(state: .failed, version: "0.4.2", error: "The new Core didn't answer; 0.4.1 is back.", at: .now)
            default: nil
            }
        let current = scene == "current" || scene == "waiting"
        remember(
            Updates(
                current: current ? "0.4.2" : "0.4.1", available: current ? nil : release,
                checkedAt: .now.addingTimeInterval(-7200), auto: true, installable: true, run: run))
        self.release = release
        if current {
            for runner in stores.runners.records where runner.online {
                stores.runners.edit(runner.id) { $0.version = "0.4.2" }
            }
        }
        if scene == "ready" {
            // Machines follow Core's own version: one behind it shows the machine's update.
            stores.runners.edit("m1") { $0.version = "0.4.0" }
        }
        if scene == "waiting" {
            stores.runners.edit("m1") {
                $0.version = "0.4.1"
                $0.update = .init(state: .waiting, version: "0.4.2")
            }
        }
    }
}
#endif
