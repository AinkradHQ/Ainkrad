import AinkradKit
import AinkradUI
import SwiftUI

/// Settings → Apps → Brain: the model that words the lessons Ainkrad proposes in Decisions and picks the memories a
/// prompt needs. Core holds it, so the fields are saved together with Save.
struct BrainSettings: View {
    @Environment(BrainModel.self) private var brain
    @State private var address = ""
    @State private var model = ""
    @State private var key = ""
    @State private var daily = ""
    @State private var picks = ""

    /// The turns a day on offer; one Core holds that isn't among them is offered too.
    private static let turns = [10, 20, 40, 80, 160, 320]
    /// The prompts a day on offer, in the same way; 0 is off.
    private static let prompts = [0, 100, 200, 400, 800, 1600]

    var body: some View {
        let writer = brain.writer
        GlassSection(
            "Writer", sub: "The model that words the lessons Ainkrad proposes and picks the memories a prompt needs",
            symbol: "sparkles",
            hue: .accent, index: 0
        ) {
            CoreSettingLine(
                "Address",
                sub: "Any server that speaks the OpenAI chat API: a provider, or a model on your own machine. "
                    + "Without one, nothing is proposed or picked."
            ) {
                CoreTextField("", placeholder: "https://openrouter.ai/api/v1", text: $address)
                    .frame(width: SettingsControl.field).accessibilityLabel("Address")
            }
            CoreSettingLine("Model", sub: "Its name, as that server calls it.") {
                CoreTextField("", placeholder: "anthropic/claude-haiku-5.5", text: $model)
                    .frame(width: SettingsControl.field).accessibilityLabel("Model")
            }
            CoreSettingLine("Key", sub: "Kept encrypted in your Core and never shown again.") {
                CoreSecureField(
                    "", placeholder: writer?.keySet == true ? "Saved — type to change" : "None", text: $key
                )
                .frame(width: SettingsControl.field).accessibilityLabel("Key")
            }
            CoreSettingLine("Turns a day", sub: "The most turns a day it is given to word a lesson.") {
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
                "Prompts a day",
                sub: "The most prompts a day it picks memories for, so the agent hears the few that matter with "
                    + "the prompt."
            ) {
                CoreSelect(
                    nil, selection: $picks,
                    options: Set(Self.prompts + [writer?.picks].compactMap(\.self)).sorted().map {
                        CoreSelectOption("\($0)", $0 == 0 ? "Off" : "\($0)")
                    },
                    accessibilityLabel: "Prompts a day"
                )
                .frame(width: SettingsControl.width)
            }
            CoreSettingLine(
                "What it is sent",
                sub: "For a lesson: what you typed in a turn that may last and, unless the lesson may be saved "
                    + "without asking, the agent’s message before it. For a "
                    + "prompt: what you typed in it, from a session’s second prompt on, never what you pasted. "
                    + "Both with that project’s memories. Secrets are masked."
            ) {
                Button("Save", action: save).buttonStyle(CoreButtonStyle(.prominent)).disabled(!changed)
            }
            if let why = brain.notLearning { CoreFieldError("Not learning from your sessions. \(why)") }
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
            || picks != "\(writer.picks)"
    }

    /// Shows what Core holds.
    private func fill() {
        guard let writer = brain.writer else { return }
        (address, model, key, daily) = (writer.address, writer.model, "", "\(writer.daily)")
        picks = "\(writer.picks)"
    }

    private func save() {
        brain.setWriter(
            address: address, model: model, key: key.isEmpty ? nil : key, daily: Int(daily), picks: Int(picks))
    }
}
