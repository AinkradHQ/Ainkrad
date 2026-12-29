import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// The list: its groups and finding, its words and counts, what it leaves out, the empty state.
@MainActor
struct TerminalListTests: TerminalFixtures {
    @Test func terminalsGroupUnderTheirMachinesOldestFirstAndFindMatchesEveryWord() {
        let all = [
            item("a", "m2", "htop", age: 10),
            item("b", "m1", "dev server", age: 30),
            item("c", "m1", "harbor-web", age: 60, folder: .project(id: "p", name: "Harbor app", repo: "harbor-web")),
        ]
        let groups = TerminalList.groups(all, machines: listMachines)
        #expect(groups.map(\.machine.name) == ["studio-mac", "lab-box"])
        #expect(groups[0].terminals.map(\.id) == ["c", "b"])
        #expect(TerminalList.order(groups).map(\.id) == ["c", "b", "a"])
        let lines = ["a": "Load average 2.14", "b": "[vite] hmr update"]
        let byLine = TerminalList.groups(all, machines: listMachines, query: "VITE") { lines[$0] ?? "" }
        #expect(byLine.flatMap(\.terminals).map(\.id) == ["b"])
        #expect(
            TerminalList.groups(all, machines: listMachines, query: "lab-box").flatMap(\.terminals).map(\.id) == ["a"])
        #expect(
            TerminalList.groups(all, machines: listMachines, query: "harbor app").flatMap(\.terminals).map(\.id) == [
                "c"
            ])
        #expect(TerminalList.groups(all, machines: listMachines, query: "nothing").isEmpty)
    }

    /// A running row says what it uses instead of its live output; nothing before its machine says.
    @Test func aRowSaysActivityCpuAndMemory() {
        #expect(TerminalUsageWords.of(nil, now: now) == "")
        let busy = TerminalUsage(cpu: 187, memoryMB: 1460, activeAt: now.addingTimeInterval(-20))
        #expect(TerminalUsageWords.of(busy, now: now) == "Active now · CPU 187% · 1.4 GB")
        let quiet = TerminalUsage(cpu: 0, memoryMB: 0, activeAt: now.addingTimeInterval(-720))
        #expect(TerminalUsageWords.of(quiet, now: now) == "Quiet for 12 min · CPU 0% · <1 MB")
        #expect(TerminalUsageWords.activity(now.addingTimeInterval(-7200), now: now) == "Quiet for 2 h")
        #expect(TerminalUsageWords.of(TerminalUsage(memoryMB: 38), now: now) == "38 MB")
    }

    @Test func theHeaderCountsTerminalsRunningAndMachinesOnline() {
        #expect(TerminalList.summary([], machines: listMachines) == "A shell on any of your machines")
        let all = [
            item("a", "m1", "zsh"), item("b", "m2", "x", state: .ended(TerminalExit(reason: "exited", code: 0))),
        ]
        #expect(TerminalList.summary(all, machines: listMachines) == "2 terminals · 1 running · 2 of 3 machines online")
    }

    @Test func everyStateHasItsWordsAndTone() {
        let t = item("a", "m1", "zsh")
        #expect(TerminalLook.of(t) == TerminalLook(tone: .live, word: "Running"))
        #expect(TerminalLook.of(t, paused: true) == TerminalLook(tone: .amber, word: "Paused"))
        #expect(TerminalLook.of(t, bell: now.addingTimeInterval(-90), now: now).word == "Bell rang · 1 min ago")
        func ended(_ how: TerminalExit) -> TerminalLook { TerminalLook.of(item("a", "m1", "x", state: .ended(how))) }
        #expect(ended(TerminalExit(reason: "exited", code: 0)) == TerminalLook(tone: .quiet, word: "Ended · exit 0"))
        #expect(ended(TerminalExit(reason: "exited", code: 1)) == TerminalLook(tone: .amber, word: "Ended · exit 1"))
        #expect(ended(TerminalExit(reason: "exited", signal: "KILL")).word == "Ended · signal KILL")
        #expect(ended(TerminalExit(reason: "machine_restarted")).word == "Ended · machine restarted")
        #expect(ended(TerminalExit(reason: "failed")) == TerminalLook(tone: .amber, word: "Couldn't start"))
        #expect(ended(TerminalExit(reason: "idle")).word == "Ended · closed after a day unused")
        #expect(ended(TerminalExit(reason: "ended")).word == "Ended from another device")
        #expect(
            TerminalWell.endedLine(
                TerminalExit(reason: "exited", code: 1), machine: nil, error: nil, outputShown: false)
                == "The shell is gone. Restart in the same folder, or close it.")
        #expect(
            TerminalWell.endedLine(TerminalExit(reason: "exited", code: 0), machine: nil, error: nil, outputShown: true)
                == "The output above stays until you close it.")
        #expect(TerminalLook.of(item("a", "m1", "x", state: .machineOffline)).word == "Machine offline")
        #expect(
            TerminalFolder.session(id: "s", title: "Fix the login redirect", repo: nil).label
                == "AI Session: Fix the login redirect")
        #expect(
            TerminalFolder.project(id: "p", name: "Harbor app", repo: "harbor-web").label == "Harbor app / harbor-web")
    }

    @Test func endedTerminalsLeaveTheListsUnlessOnScreen() {
        let (model, scratch) = model(terminals: [
            terminal("a", age: 30), terminal("b", age: 20), terminal("e", age: 10, state: .ended),
        ])
        _ = scratch
        #expect(model.order.map(\.id) == ["a", "b"] && model.groups.first?.terminals.count == 2)
        #expect(
            TerminalList.summary(model.listed, machines: model.machines)
                == "2 terminals · 2 running · 1 of 1 machine online")
        model.query = "e"
        #expect(!model.groups.flatMap(\.terminals).contains { $0.id == "e" })
        model.query = ""
        // Open, it stays (with its Ended card) and has its place in the rail; switched away, it's gone.
        model.open("e", fromList: false)
        #expect(model.order.contains { $0.id == "e" })
        model.show("a")
        #expect(model.order.map(\.id) == ["a", "b"])
        // Only ended ones left: the list is empty.
        let (ended, scratch2) = self.model(terminals: [terminal("x", age: 10, state: .ended)])
        _ = scratch2
        #expect(ended.listed.isEmpty && ended.groups.isEmpty)
    }

    @Test func anIdleTerminalSaysWhenItCloses() {
        #expect(TerminalIdle.words(now.addingTimeInterval(3600), now: now) == "Closes in 1 h unless you use it")
        #expect(TerminalIdle.words(now.addingTimeInterval(720), now: now) == "Closes in 12 min unless you use it")
        #expect(TerminalIdle.words(now, now: now) == "Closes in 1 min unless you use it")
    }

    @Test func theShellsTitleShowsOverTheLabelAndThePathIsCopied() {
        var withPath = terminal("a", age: 30)
        withPath.path = "/home/dev/harbor-web"
        let (model, scratch) = model(terminals: [withPath, terminal("b", age: 20)])
        _ = scratch
        model.stores.terminalLines.apply(.init(id: "a", text: "ok", shellTitle: "vim notes.md"))
        #expect(model.item("a")?.title == "vim notes.md" && model.item("b")?.title == "b")
        model.stores.terminalLines.apply(.init(id: "a", text: "ok", shellTitle: nil))
        #expect(model.item("a")?.title == "a")
        func copies(_ id: String) -> Bool {
            TerminalMenus.more(model.item(id)!, model: model).contains { $0.title == "Copy Folder Path" }
        }
        #expect(copies("a") && !copies("b"))
        #expect(
            TerminalWell.endedLine(
                TerminalExit(reason: "failed", error: "No such folder: ~/gone"), machine: nil,
                error: "No such folder: ~/gone", outputShown: false) == "No such folder: ~/gone")
    }

    @Test func theEmptyStateNamesOnlyMachinesThatCanOpenAShell() {
        let (model, scratch) = model(terminals: [])
        _ = scratch
        #expect(TerminalList.emptyLine(model.machines).hasPrefix("Open a shell on lab-box. "))
        let off = [TerminalMachine(id: "m2", name: "old-mac", online: false, isMac: true)]
        #expect(TerminalList.emptyLine(off).hasPrefix("Your machines are offline."))
    }
}
