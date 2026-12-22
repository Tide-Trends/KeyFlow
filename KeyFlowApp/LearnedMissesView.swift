import SwiftUI
import KeyFlowEngine

/// Every typo KeyFlow learned from you going back and fixing a word, plus manual rules.
struct LearnedMissesView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @State private var items: [LearnedCorrection] = []
    @State private var words: [(word: String, count: Int)] = []
    @State private var search = ""
    @State private var newTypo = ""
    @State private var newFix = ""
    private let engine = SpatialAutocorrectEngine()

    private var filtered: [LearnedCorrection] {
        let q = search.lowercased()
        return q.isEmpty ? items : items.filter { $0.typo.contains(q) || $0.correction.lowercased().contains(q) }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Typo", text: $newTypo)
                    Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                    TextField("Correct word", text: $newFix)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button("Add Rule") {
                    engine.recordManualCorrection(from: newTypo, to: newFix, settings: settingsStore.settings, force: true)
                    newTypo = ""
                    newFix = ""
                    reload()
                }
                .disabled(newTypo.count < 2 || newFix.count < 2)
            } header: {
                Text("Add Manually")
            } footer: {
                Text("KeyFlow also learns automatically: when you go back and change a word (for example \u{201C}exmaple\u{201D} to \u{201C}example\u{201D}), it fixes that typo for you next time. Undoing an autocorrect removes the rule.")
            }

            Section("Learned Misses (\(items.count))") {
                if filtered.isEmpty {
                    Text(items.isEmpty ? "No misses learned yet." : "No matches.").foregroundStyle(.secondary)
                }
                ForEach(filtered) { item in
                    HStack {
                        Text(item.typo).strikethrough().foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                        Text(item.correction).fontWeight(.medium)
                        Spacer()
                        Text(item.count == 1 ? "1 time" : "\(item.count) times").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for i in offsets { engine.deleteLearnedCorrection(typo: filtered[i].typo) }
                    reload()
                }
            }

            Section {
                ForEach(words.prefix(40), id: \.word) { w in
                    LabeledContent(w.word) { Text("\(w.count)").foregroundStyle(.secondary) }
                }
            } header: {
                Text("Your Most Used Words")
            } footer: {
                Text("Words not in the dictionary count as real words after you've typed and kept them three times.")
            }
        }
        .searchable(text: $search, prompt: "Search misses")
        .navigationTitle("Learned Misses")
        .onAppear(perform: reload)
        .refreshable { reload() }
    }

    private func reload() {
        engine.reloadUserData()
        items = engine.allLearnedCorrections()
        words = engine.learnedWords()
    }
}
