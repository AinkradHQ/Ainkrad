import AinkradKit
import AinkradUI
import SwiftUI

/// Settings → Apps → Brain: the model that words the lessons Ainkrad proposes in Decisions. Core holds it, so the
/// fields are saved together with Save.
struct BrainSettings: View {
    @Environment(BrainModel.self) private var brain
    @State private var address = ""
    @State private var model = ""
    @State private var key = ""
    @State private var daily = ""

    /// The turns a day on offer; one Core holds that isn't among them is offered too.
    private static let turns = [10, 20, 40, 80, 160, 320]
    private static let field = Space.s8 * 9

    var body: some View {
        let writer = brain.writer
        GlassSection(
            "Suggestions", sub: "The model that words the lessons Ainkrad proposes in Decisions", symbol: "sparkles",
            hue: .accent, index: 0
        ) {
            CoreSettingLine(
                "Address",
                sub: "Any server that speaks the OpenAI chat API: a provider, or a model on your own machine. "
                    + "Without one, nothing is proposed."
            ) {
                CoreTextField("", placeholder: "https://openrouter.ai/api/v1", text: $address)
                    .frame(width: Self.field).accessibilityLabel("Address")
            }
            CoreSettingLine("Model", sub: "Its name, as that server calls it.") {
                CoreTextField("", placeholder: "anthropic/claude-haiku-5.5", text: $model)
                    .frame(width: Self.field).accessibilityLabel("Model")
            }
            CoreSettingLine("Key", sub: "Kept encrypted in your Core and never shown again.") {
                CoreSecureField(
                    "", placeholder: writer?.keySet == true ? "Saved — type to change" : "None", text: $key
                )
                .frame(width: Self.field).accessibilityLabel("Key")
            }
            CoreSettingLine("Turns a day", sub: "The most turns it is given in one day.") {
                CoreSelect(
                    nil, selection: $daily,
                    options: Set(Self.turns + [writer?.daily].compactMap(\.self)).sorted().map {
                        CoreSelectOption("\($0)", "\($0)")
                    },
                    accessibilityLabel: "Turns a day"
                )
                .frame(width: SettingsControl.width)
            }
            CoreSettingLine(
                "What it is sent",
                sub: "What you typed in a turn that may last, the agent’s message before it and that project’s "
                    + "memories. Secrets are masked."
            ) {
                Button("Save", action: save).buttonStyle(CoreButtonStyle(.prominent)).disabled(!changed)
            }
            if let failed = writer?.failed { CoreFieldError("Its last call failed. \(failed)") }
        }
        .settingsCard("writer")
        // Until Core says how it is set.
        .disabled(writer == nil)
        .task(id: brain.connectionID) { await brain.loadWriter() }
        .onChange(of: writer, initial: true) { fill() }
    }

    private var changed: Bool {
        guard let writer = brain.writer else { return false }
        return address != writer.address || model != writer.model || !key.isEmpty || daily != "\(writer.daily)"
    }

    /// Shows what Core holds.
    private func fill() {
        guard let writer = brain.writer else { return }
        (address, model, key, daily) = (writer.address, writer.model, "", "\(writer.daily)")
    }

    private func save() {
        brain.setWriter(address: address, model: model, key: key.isEmpty ? nil : key, daily: Int(daily))
    }
}
