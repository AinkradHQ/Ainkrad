import AinkradKit
import AinkradUI
import SwiftUI

/// The numbered options an agent's last message offers ("Which would you like? 1. … 2. …"), so they can be picked
/// with one click: the agent asks in plain text, and the walk had nothing to press (2026-12-25).
enum QuestionChoices {
    /// The options, in order, when the message asks a question and then lists two to six numbered lines; nil
    /// otherwise.
    static func parse(_ text: String) -> [String]? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var options: [String] = []
        var span = 0..<0
        for (index, line) in lines.enumerated() {
            if let option = numbered(line, expecting: options.count + 1) {
                span = (options.isEmpty ? index : span.lowerBound)..<(index + 1)
                options.append(option)
            } else if !options.isEmpty, let first = numbered(line, expecting: 1) {
                // Only one run of numbers counts: a later list starts over, with this line.
                span = index..<(index + 1)
                options = [first]
            }
        }
        guard (2...6).contains(options.count) else { return nil }
        // The question leads into its options, and nothing is asked after them. A numbered list above a question
        // ("1. … 2. … 3. … Should I make these three fixes?") is what the question is about, not what to answer with:
        // picking one sent a finding back as the answer (2027-01-01 walk).
        let lead = lines[..<span.lowerBound].last { !$0.isEmpty }
        guard lead?.contains("?") == true, !lines[span.upperBound...].contains(where: { $0.contains("?") }) else {
            return nil
        }
        return options
    }

    /// "2. Keep both" or "2) **Keep both**" read as option 2, without its markdown emphasis.
    private static func numbered(_ line: String, expecting n: Int) -> String? {
        for mark in ["\(n). ", "\(n)) "] where line.hasPrefix(mark) {
            let rest = line.dropFirst(mark.count).replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }
}

/// The options as buttons under the question; a click sends "2. Keep both" as the reply. Typing still works.
struct QuestionChoicesView: View {
    let options: [String]
    @Environment(SessionsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Pick one, or type your own answer").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary)
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                Button {
                    Task { await model.sendReply(text: "\(index + 1). \(option)") }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(GlassInk.tertiary)
                        Text(option).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(CoreButtonStyle(.secondary, size: .medium))
                .help("Answer with option \(index + 1): \(option)")
            }
        }
    }
}
