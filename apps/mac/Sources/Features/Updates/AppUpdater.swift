import Foundation
import Observation
import Sparkle

/// This app's own updates, through Sparkle 2: the release's appcast, each archive checked against the release key
/// (`SUPublicEDKey`, the same key as Core's `latest.json`). Updates download quietly and install when Ainkrad quits, or
/// at once with Restart Ainkrad; Sparkle's own windows never show, the Updates card draws the state.
///
/// Only a release build has a feed (`SUFeedURL`, added by the release job): a local build never looks, so Sparkle can't
/// put a release over the build being worked on.
@MainActor @Observable
final class AppUpdater: NSObject {
    enum State: Equatable {
        /// A local build: it updates with the next build, not through Sparkle.
        case unavailable
        case idle
        case checking
        /// Found `version`, downloading it.
        case downloading(String)
        /// `version` is downloaded and checked; it installs at quit, or now with ``restart()``.
        case ready(String)
        case failed(String)
    }

    private(set) var state: State
    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var installNow: (() -> Void)?

    override init() {
        state = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil ? .unavailable : .idle
        super.init()
        guard state != .unavailable, !AinkradMacApp.isTesting else { return }
        let updater = SPUUpdater(
            hostBundle: .main, applicationBundle: .main,
            userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: self)
        // Found updates download on their own and wait for the quit: no Sparkle window asks first.
        updater.automaticallyDownloadsUpdates = true
        do {
            try updater.start()
            self.updater = updater
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Looks for a new version now, in the background.
    func check() {
        // A look or a download Sparkle runs on its own answers nothing to a second one.
        guard let updater, !updater.sessionInProgress, state == .idle || isFailed else { return }
        state = .checking
        updater.checkForUpdatesInBackground()
    }

    /// Daily looks on their own, with Core's automatic updates.
    func setAutomatic(_ on: Bool) {
        updater?.automaticallyChecksForUpdates = on
    }

    /// Installs the downloaded version now; Ainkrad quits and opens again on it.
    func restart() { installNow?() }

    private var isFailed: Bool {
        if case .failed = state { true } else { false }
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        state = .downloading(item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        state = .idle
    }

    func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        installNow = immediateInstallHandler
        state = .ready(item.displayVersionString)
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        // "No update" ends a look as an error too; it isn't one here.
        let code = (error as NSError).code
        guard code != Int(SUError.noUpdateError.rawValue) else {
            state = .idle
            return
        }
        state = .failed(error.localizedDescription)
    }
}
