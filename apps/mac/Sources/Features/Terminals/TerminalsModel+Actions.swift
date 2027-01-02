import AinkradKit
import AinkradUI
import AppKit
import Foundation

extension TerminalsModel {
    // MARK: Making terminals

    /// Core, or a toast saying it isn't there: nothing a person asks for fails silently.
    func connected() -> CoreConnection? {
        guard let core = core() else {
            showToast(ToastItem("Not connected to Core. Check the Core icon in the top bar.", kind: .warn))
            return nil
        }
        return core
    }

    /// ⌘T: a terminal in the home folder of the last machine, at once.
    func quickOpen(on machineID: String? = nil) {
        guard let machine = machineID.flatMap(self.machine) ?? quickMachine, machine.online else {
            showToast(ToastItem("No machine is online to open a terminal on", kind: .info))
            return
        }
        create(on: machine.id, folder: Components.Schemas.TerminalFolder(kind: .home))
    }

    /// ⌥⌘T: the sheet, starting on the last machine.
    func showSheet() {
        draft = NewTerminalDraft(machine: quickMachine?.id ?? machines.first?.id ?? "")
    }

    /// Opens a new terminal at `size` (by default the one its screen will have); one you asked for here (`opens`)
    /// shows, and its machine becomes "Last used" (only once it exists). `made` runs once it exists; the task's value
    /// is its id, nil when it failed.
    @discardableResult
    func create(
        on machineID: String, folder: Components.Schemas.TerminalFolder, title: String? = nil, opens: Bool = true,
        size: (cols: Int, rows: Int)? = nil, failure: String = "Unable to open a terminal.",
        made: (@MainActor (String) -> Void)? = nil
    ) -> Task<String?, Never> {
        guard !creating, let core = connected() else { return Task { nil } }
        creating = true
        let size = size ?? openingSize
        return Task {
            defer { creating = false }
            do throws(CoreError) {
                let terminal = try await core.call {
                    try await $0.createTerminal(
                        body: .json(
                            .init(runnerId: machineID, folder: folder, cols: size.cols, rows: size.rows, title: title))
                    ).created.body.json
                }
                stores.terminals.upsert(terminal)
                if opens {
                    defaults.set(machineID, forKey: Prefs.terminalMachine.key)
                    draft = nil
                    open(terminal.id, fromList: true)
                }
                made?(terminal.id)
                return terminal.id
            } catch {
                showToast(ToastItem("\(failure) \(error.line)", kind: .error))
                return nil
            }
        }
    }

    /// "Restart in Same Folder": a new terminal where the ended one was; the old one closes only once the new one
    /// exists.
    func restart(_ id: String) {
        guard let t = stores.terminals[id] else { return }
        create(on: t.runnerId, folder: t.folder, title: t.title) { [weak self] _ in self?.remove(id, undo: false) }
    }

    // MARK: Acting on one

    /// A new name. Unchanged from what shows (the shell's own title included) changes nothing, so it never pins a shell
    /// title; a refusal puts the old name back.
    func rename(_ id: String, to title: String) {
        renaming = nil
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, item(id)?.title != title, let old = stores.terminals[id]?.title,
            let core = connected()
        else { return }
        stores.terminals.edit(id) { $0.title = title }
        Task {
            do throws(CoreError) {
                let renamed = try await core.call {
                    try await $0.updateTerminal(path: .init(id: id), body: .json(.init(title: title))).ok.body.json
                }
                stores.terminals.upsert(renamed)
            } catch {
                stores.terminals.edit(id) { $0.title = old }
                showToast(ToastItem("Unable to rename the terminal. \(error.line)", kind: .error))
            }
        }
    }

    /// The Running command menu. Pause types ⌃Z and Resume types `fg` into the shell, as a person would (a stop
    /// signal from outside leaves the shell holding the terminal, so the job never resumed); Stop and Force Quit go
    /// as signals to the foreground process group.
    func signal(_ id: String, _ signal: TerminalSignal) {
        switch signal {
        case .pause:
            guard let link = link(id) else { return }
            link.send(Data("\u{1A}".utf8))
        case .resume:
            // Only while a job is stopped and the shell has the terminal back: `fg` goes nowhere else.
            guard isPaused(id), let link = link(id) else { return }
            link.send(Data("fg\r".utf8))
        case .stop, .forceQuit:
            guard let core = connected() else { return }
            Task {
                do throws(CoreError) {
                    _ = try await core.call {
                        try await $0.signalTerminal(path: .init(id: id), body: .json(.init(signal: signal.payload)))
                            .noContent
                    }
                } catch {
                    showToast(ToastItem("Unable to send \(signal.title). \(error.line)", kind: .error))
                }
            }
        }
    }

    /// What ⌘⌫ ends: the open terminal (the focused pane), or the list's highlighted one; nothing while a text field
    /// (Find, rename, a sheet's field) has the keys, where ⌘⌫ edits text.
    func endTarget(firstResponder: NSResponder?) -> String? {
        guard !(firstResponder is NSText), renaming == nil else { return nil }
        return openID != nil ? current?.id : selection
    }

    /// End…: asks first unless Settings say not to.
    func askEnd(_ id: String) {
        guard item(id)?.state.isEnded == false else { return remove(id, undo: true) }
        if Prefs.confirmEnd.read(defaults) { confirming = id } else { end(id) }
    }

    /// Ends the shell and everything in it. "Don't ask again" turns the confirm off. The view closes once Core
    /// ended it; a failure leaves it as it was.
    func end(_ id: String, dontAsk: Bool = false) {
        confirming = nil
        if dontAsk { defaults.set(false, forKey: Prefs.confirmEnd.key) }
        guard let t = item(id), let core = connected() else { return }
        Task {
            do throws(CoreError) {
                _ = try await core.call { try await $0.deleteTerminal(path: .init(id: id)) }
                closeView(id)
                drop(id)
                drop(id, from: .panel)
                showToast(ToastItem("Ended “\(t.title)”"))
            } catch {
                showToast(ToastItem("Unable to end the terminal. \(error.line)", kind: .error))
            }
        }
    }

    /// Close (an ended one): it leaves the list, with Undo while the toast shows; Core forgets it after that. Undo
    /// opens it again, under its Ended bar, so you see what came back. A refused delete brings it back and says so.
    /// ponytail: the delete waits the toast's lifetime, as Settings' log-outs do; a toast held open by hovering
    /// outlives it. Tie it to the toast's dismissal if AinkradUI's toast grows a callback.
    func remove(_ id: String, undo: Bool) {
        guard let record = stores.terminals[id], let core = connected() else { return }
        closeView(id)
        drop(id)
        stores.terminals.remove(id)
        let delete = Task { [weak self, core] in
            if undo { try? await Task.sleep(for: .seconds(ToastItem.actionLifetime)) }
            guard !Task.isCancelled else { return }
            do throws(CoreError) {
                _ = try await core.call { try await $0.deleteTerminal(path: .init(id: id)) }
            } catch {
                self?.stores.terminals.upsertAfterUndo(record)
                self?.showToast(ToastItem("Unable to close “\(record.title)”. \(error.line)", kind: .error))
            }
        }
        guard undo else { return }
        showToast(
            ToastItem(
                "Closed “\(record.title)”",
                action: .undo { [weak self] in
                    delete.cancel()
                    self?.stores.terminals.upsertAfterUndo(record)
                    self?.open(id, fromList: false)
                }))
    }

    /// Detach: closes it here, keeps it running on its machine. An ended one has nothing running: it closes.
    func detach(_ id: String? = nil) {
        guard let t = item(id ?? current?.id) else { return }
        if t.state.isEnded { return remove(t.id, undo: true) }
        closeView(t.id)
        drop(t.id)
        let machine = machine(t.machineID)?.name ?? "its machine"
        showToast(
            ToastItem(
                "Detached “\(t.title)”. It keeps running on \(machine).",
                action: .undo { [weak self] in self?.open(t.id, fromList: false) }))
    }

    /// Copies the folder's absolute path on its machine (offered only once the machine reported it).
    func copyFolderPath(_ id: String) {
        guard let path = item(id)?.path else { return }
        CoreClipboard.copy(path)
        showToast(ToastItem("Copied \(path)"))
    }

    /// Keep Open: an idle terminal Core would close is used once (an attach counts), so it stays. It says so once the
    /// attach went through, and says why when it couldn't (no retrying behind your back).
    /// ponytail: the attach replays the terminal's output (up to Core's ring) only to touch it; a touch endpoint on
    /// Core would skip that.
    func keepOpen(_ id: String) {
        guard let core = connected() else { return }
        let touch = TerminalAttachment(open: core.terminalOpener(id))
        touch.onEvent = { [weak self, weak touch] event in
            switch event {
            case .live:
                touch?.detach()
                self?.showToast(ToastItem("Kept open"))
            case .exited, .gone:
                touch?.detach()
                self?.showToast(ToastItem("Unable to keep it open: it has ended.", kind: .warn))
            case .reconnecting(_, let offline):
                touch?.detach()
                self?.showToast(
                    ToastItem(
                        offline
                            ? "Unable to keep it open: its machine is offline."
                            : "Unable to keep it open. Check the Core icon in the top bar.", kind: .error))
            default: break
            }
        }
        touch.start()
    }

    // MARK: The bell

    /// A terminal rang. The one you're looking at flashes; another is marked in the list and the rail, gets a quiet
    /// toast in Focus (and nothing more), else a notification when Settings ask for one.
    func rang(_ id: String, in place: TerminalPlace = .app) {
        guard let t = item(id), !t.state.isEnded else { return }
        flashes[id] = .now
        let looking =
            place == .panel
            ? panelInFront(id) : inFront() && (id == openID || id == splitID)
        guard !looking else { return }
        bells[id] = .now
        if focus, inFront() {
            focusToast = FocusToast(id: id, words: t.bellWords(lastLine(id)))
            toastTimer?.cancel()
            toastTimer = Task { [weak self] in
                // Its toast has a button ("Show"): it stays as long as any toast with one.
                try? await Task.sleep(for: .seconds(ToastItem.actionLifetime))
                guard !Task.isCancelled else { return }
                self?.focusToast = nil
            }
            return
        }
        if Prefs.terminalBell.read(defaults) { notifyBell(TerminalBell(id: id, words: t.bellWords(lastLine(id)))) }
    }
}
