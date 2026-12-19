import AinkradUI
import SwiftUI

/// Add Host's More options and Edit Host's Advanced: the jump host (ProxyJump), local port forwards (`ssh -L`) and extra options from the
/// allow-list. A local view only to keep the sheet short; every field is a shared one.
struct HostAdvancedFields: View {
    @Environment(HostsModel.self) private var model

    var body: some View {
        if let draft = model.draft {
            Grid(alignment: .topLeading, horizontalSpacing: Space.s3, verticalSpacing: Space.s3) {
                GridRow {
                    hostFieldLabel("Jump host")
                    // Chips, as the mockup: None, then each other host; the route picture grows with the pick.
                    CoreFlow(spacing: Space.s1h) {
                        CoreTokenChip("None", on: draft.fields.jumpHostID == nil) {
                            model.editDraft { $0.fields.jumpHostID = nil }
                        }
                        ForEach(model.hosts.filter { $0.id != draft.editing }) { host in
                            CoreTokenChip(host.name, on: draft.fields.jumpHostID == host.id) {
                                model.editDraft { $0.fields.jumpHostID = host.id }
                            }
                            .help(HostWords.target(host.fields))
                        }
                    }
                }
                GridRow {
                    hostFieldLabel("Port forwards")
                    VStack(alignment: .leading, spacing: Space.s2) {
                        ForEach(draft.fields.forwards.indices, id: \.self) { forward($0) }
                        add("Add Forward") {
                            $0.fields.forwards.append(HostForward(localPort: 0, remoteHost: "localhost", remotePort: 0))
                        }
                        if let problem = draft.forwardProblem { CoreFieldError(problem) }
                        note("A port on the machine reaches a port on the far side, as with ssh -L.")
                    }
                }
                GridRow {
                    hostFieldLabel("Extra options")
                    VStack(alignment: .leading, spacing: Space.s2) {
                        ForEach(draft.fields.options.indices, id: \.self) { option($0) }
                        if let next = HostDraft.allowedOptions.first(where: { o in
                            !draft.fields.options.contains { $0.name == o.name }
                        }) {
                            add("Add Option") {
                                $0.fields.options.append(HostOption(name: next.name, value: next.values?.first ?? ""))
                            }
                        }
                        note(
                            "Only options that are safe to pass on. Options that run a command, like ProxyCommand, aren’t offered."
                        )
                    }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func add(_ title: String, _ change: @escaping (inout HostDraft) -> Void) -> some View {
        Button(title, systemImage: "plus") { model.editDraft(change) }.buttonStyle(
            CoreButtonStyle(.plain, size: .small))
    }

    /// A number field that keeps digits only; empty reads as 0, which Add leaves out.
    private func number(_ get: @escaping (HostDraft) -> Int, _ set: @escaping (inout HostDraft, Int) -> Void)
        -> Binding<String>
    {
        Binding(
            get: { model.draft.map(get).map { $0 == 0 ? "" : "\($0)" } ?? "" },
            set: { text in model.editDraft { set(&$0, Int(text.filter(\.isNumber).prefix(5)) ?? 0) } })
    }

    private func forward(_ i: Int) -> some View {
        HStack(spacing: Space.s1h) {
            CoreTextField(
                "", placeholder: "5433",
                text: number(
                    { $0.fields.forwards[safe: i]?.localPort ?? 0 }, { d, n in d.forward(i) { $0.localPort = n } }),
                mono: true
            )
            .frame(width: HostsLayout.portField)
            Image(systemName: "chevron.right").foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
            CoreTextField(
                "", placeholder: "localhost:5432",
                text: Binding(
                    get: {
                        model.draft?.fields.forwards[safe: i].map {
                            "\($0.remoteHost):\($0.remotePort == 0 ? "" : "\($0.remotePort)")"
                        } ?? ""
                    },
                    set: { text in
                        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                        model.editDraft { d in
                            d.forward(i) {
                                $0.remoteHost = String(parts.first ?? "")
                                $0.remotePort = parts.count > 1 ? Int(parts[1].filter(\.isNumber).prefix(5)) ?? 0 : 0
                            }
                        }
                    }),
                mono: true)
            CoreIconButton(symbol: "xmark", label: "Remove this forward") {
                model.editDraft {
                    $0.fields.forwards = $0.fields.forwards.enumerated().filter { $0.offset != i }.map(\.element)
                }
            }
        }
    }

    private func option(_ i: Int) -> some View {
        let name = model.draft?.fields.options[safe: i]?.name ?? ""
        let values = HostDraft.allowedOptions.first { $0.name == name }?.values
        let taken = Set(model.draft?.fields.options.map(\.name) ?? [])
        return HStack(spacing: Space.s1h) {
            CoreSelect(
                nil,
                selection: Binding(
                    get: { name },
                    set: { new in
                        let value = HostDraft.allowedOptions.first { $0.name == new }?.values?.first ?? ""
                        model.editDraft { d in d.option(i) { $0 = HostOption(name: new, value: value) } }
                    }),
                options: HostDraft.allowedOptions.filter { $0.name == name || !taken.contains($0.name) }.map {
                    CoreSelectOption($0.name, $0.name)
                },
                accessibilityLabel: "Option")
            if let values {
                CoreSelect(
                    nil,
                    selection: Binding(
                        get: { model.draft?.fields.options[safe: i]?.value ?? "" },
                        set: { v in model.editDraft { d in d.option(i) { $0.value = v } } }),
                    options: values.map { CoreSelectOption($0, $0) }, accessibilityLabel: "\(name) value")
            } else {
                CoreTextField(
                    "", placeholder: "30",
                    text: Binding(
                        get: { model.draft?.fields.options[safe: i]?.value ?? "" },
                        set: { v in
                            model.editDraft { d in d.option(i) { $0.value = String(v.filter(\.isNumber).prefix(4)) } }
                        }),
                    mono: true)
            }
            CoreIconButton(symbol: "xmark", label: "Remove this option") {
                model.editDraft {
                    $0.fields.options = $0.fields.options.enumerated().filter { $0.offset != i }.map(\.element)
                }
            }
        }
    }
}

extension HostDraft {
    /// Changes one forward or option, if it is still there (a row can redraw once after its item went).
    mutating func forward(_ i: Int, _ change: (inout HostForward) -> Void) {
        if fields.forwards.indices.contains(i) { change(&fields.forwards[i]) }
    }

    mutating func option(_ i: Int, _ change: (inout HostOption) -> Void) {
        if fields.options.indices.contains(i) { change(&fields.options[i]) }
    }
}

extension Array {
    /// The element at `index`, or nil past either end (a row drawn once more after its item was removed).
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
