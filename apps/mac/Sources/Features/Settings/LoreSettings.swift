import AinkradUI
import SwiftUI

/// Settings → Apps → Lore: where New Note puts a note, the template of the today note and whether Lore opens on it, how
/// the page looks while you write, and whether AI Sessions may use the notes.
struct LoreSettings: View {
    @Environment(LoreModel.self) private var lore
    @AppStorage(Prefs.loreDefaultFolder) private var folder: String
    @AppStorage(Prefs.loreTodayTemplate) private var template: String
    @AppStorage(Prefs.loreOpenOnToday) private var openOnToday: Bool
    @AppStorage(Prefs.loreFontSize) private var fontSize: String
    @AppStorage(Prefs.loreSpellCheck) private var spellCheck: Bool

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection("New notes", sub: "Where ⌘N puts a note", symbol: "plus", hue: .accent, index: 0) {
                CoreSettingLine(
                    "Default folder",
                    sub: "New Note and ⌘K “Create note” use it. Inside a folder, New Note uses that folder."
                ) {
                    CoreSelect(
                        nil, selection: $folder,
                        options: [CoreSelectOption("", LoreWords.topLevel)]
                            + lore.folders.filter { !$0.isTemplates }.map {
                                CoreSelectOption($0.id, $0.name, symbol: $0.symbol)
                            },
                        accessibilityLabel: "Default folder"
                    )
                    .frame(width: LoreLayout.settingsSelect)
                }
            }
            GlassSection(
                "Today note", sub: "One note per day, made the first time you open it", symbol: LoreSymbol.today,
                hue: .accent, index: 1
            ) {
                CoreSettingLine("Template", sub: "Edit it in the Templates folder.") {
                    // By id, so renaming the template keeps it (an older setting by title still finds it).
                    CoreSelect(
                        nil, selection: Binding(get: { lore.todayTemplate?.id ?? "" }, set: { template = $0 }),
                        options: [CoreSelectOption("", "Daily (built in)")]
                            + lore.templates.map { CoreSelectOption($0.id, $0.title) },
                        accessibilityLabel: "Today note template"
                    )
                    .frame(width: LoreLayout.settingsSelect)
                }
                SwitchLine(
                    title: "Open Lore on today’s note", sub: "Otherwise Lore opens the last note you had open.",
                    isOn: $openOnToday)
            }
            GlassSection("Editor", sub: "How the page looks while you write", symbol: "pencil", hue: .accent, index: 2)
            {
                CoreSettingLine("Font size") {
                    CoreSegmented(
                        "Font size",
                        segments: LoreFontSize.allCases.map { CoreSegment($0.rawValue, $0.title) },
                        selection: $fontSize, small: true)
                }
                SwitchLine(title: "Check spelling while typing", isOn: $spellCheck)
            }
            GlassSection(
                "AI Sessions", sub: "What agents may do with your notes and past sessions", symbol: "sparkles",
                hue: .accent, index: 3
            ) {
                SwitchLine(
                    title: "AI Sessions can use notes and past sessions",
                    sub: lore.aiAccessFailed
                        ? "Unable to load it from Core. It loads again when this page opens."
                        : "Read and write notes, and search what was said before. Off also stops the sessions running now.",
                    isOn: Binding(get: { lore.aiAccess ?? true }, set: { lore.setAIAccess($0) })
                )
                // Until Core says how it is set.
                .disabled(lore.aiAccess == nil)
            }
        }
        .task { await lore.loadAIAccess() }
    }
}

/// The page's text sizes (Settings → Lore → Font size).
enum LoreFontSize: String, CaseIterable, Sendable {
    case small, medium, large

    var title: String { rawValue.capitalized }
    var points: CGFloat {
        switch self {
        case .small: 13
        case .medium: 15
        case .large: 17
        }
    }
}
