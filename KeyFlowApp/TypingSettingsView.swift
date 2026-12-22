import SwiftUI
import KeyFlowEngine

/// Typing settings, grouped into short pages instead of one long list.
struct TypingSettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("What KeyFlow Has Learned") {
                    NavigationLink { HitboxMapView() } label: { SettingLabel(title: "Error Heatmap & Hitboxes", systemImage: "scope", color: .teal) }
                    NavigationLink { LearnedMissesView() } label: { SettingLabel(title: "Learned Misses", systemImage: "brain.head.profile", color: .purple) }
                    NavigationLink { WritingStylePage() } label: { SettingLabel(title: "My Writing Style", systemImage: "person.wave.2", color: .indigo) }
                }
                Section("Correction") {
                    NavigationLink { AutocorrectPage() } label: { SettingLabel(title: "Autocorrect", systemImage: "textformat.abc.dottedunderline", color: .blue) }
                    NavigationLink { LearningPage() } label: { SettingLabel(title: "Learning", systemImage: "graduationcap", color: .purple) }
                }
                Section("Input") {
                    NavigationLink { BasicsPage() } label: { SettingLabel(title: "Typing Basics", systemImage: "keyboard", color: .gray) }
                    NavigationLink { SlidePage() } label: { SettingLabel(title: "Slide to Type", systemImage: "scribble", color: .orange) }
                    NavigationLink { GesturesPage() } label: { SettingLabel(title: "Gestures", systemImage: "hand.draw", color: .red) }
                }
                Section("Shortcuts") {
                    NavigationLink { ShortcutsPage() } label: { SettingLabel(title: "Commands & Formatting", systemImage: "command", color: .green) }
                }
            }
            .navigationTitle("Typing")
        }
    }
}

private struct AutocorrectPage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $store.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Autocorrect", isOn: s.autocorrectEnabled)
                Picker("Strength", selection: s.autocorrectAggressiveness) {
                    ForEach(AutocorrectAggressiveness.allCases) { Text($0.rawValue).tag($0) }
                }
            } footer: {
                Text("Conservative only fixes clear typos. Balanced fixes more. Turbo fixes the most and will sometimes change a word you meant.")
            }
            Section {
                Toggle("Words Around It", isOn: s.contextSentenceAutocorrectEnabled)
                Toggle("Re-read Previous Word", isOn: s.retroactiveWordFixEnabled)
                Toggle("Missed Spaces", isOn: s.autoSplitMissedSpacesEnabled)
                Toggle("Contractions", isOn: s.smartContractionsEnabled)
                Toggle("Number-Row Slips", isOn: s.fixNumberRowSlips)
            } header: {
                Text("What It Considers")
            } footer: {
                Text("Number-Row Slips: fixes a number typed in place of the letter below it (2ater becomes water) and leaves things like FSD15, 5k and 10:30 alone.")
            }
            Section {
                Toggle("AI Word Choice with Apple Intelligence", isOn: s.aiContextAutocorrectEnabled)
                Toggle("Proofread Each Sentence with Apple Intelligence", isOn: s.aiAutoProofreadEnabled)
                Toggle("Remember Per Field", isOn: s.perFieldMemoryEnabled)
                Toggle("Off in URL, Email and Code Fields", isOn: s.respectFieldAutocorrectOff)
            } footer: {
                Text("Remember Per Field: undo three corrections in one kind of field (say, a search box) and autocorrect turns off there. Switch it back from the keyboard's tools menu.")
            }
        }
        .navigationTitle("Autocorrect")
    }
}

private struct LearningPage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $store.settings }

    var body: some View {
        Form {
            Section("Touch") {
                Toggle("Learn Where I Tap", isOn: s.spatialKeyProximityEnabled)
                Toggle("Adaptive Hitboxes", isOn: s.adaptiveInvisibleHitboxesEnabled)
            }
            Section("Words") {
                Toggle("Learn From My Fixes", isOn: s.learnFromManualCorrectionsEnabled)
                Toggle("Learn New Words", isOn: s.personalVocabularyLearningEnabled)
                Toggle("Learn My Writing Style", isOn: s.learnWritingStyleEnabled)
            }
        }
        .navigationTitle("Learning")
    }
}

private struct BasicsPage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $store.settings }

    var body: some View {
        Form {
            Section("Suggestions") {
                Toggle("Predictive Text", isOn: s.nextWordPredictionEnabled)
                Toggle("Phrase Suggestions", isOn: s.phrasePredictionsEnabled)
            }
            Section("Automatic") {
                Toggle("Auto-Capitalization", isOn: s.autoCapitalizationEnabled)
                Toggle("Double Space for Period, Triple for ?", isOn: s.doubleSpacePeriodEnabled)
                Toggle("Space Waits After a Correction", isOn: s.holdSpaceAfterCorrection)
                Toggle("Smart Punctuation", isOn: s.smartPunctuationEnabled)
            }
            Section {
                Toggle("Caps Lock", isOn: s.capsLockDoubleTapShiftEnabled)
                Toggle("Character Accents", isOn: s.longPressAccentsEnabled)
                Toggle("Long-Press Symbols on Letters", isOn: s.longPressSymbolsOnLetters)
                    .disabled(!store.settings.longPressAccentsEnabled)
                    .opacity(store.settings.longPressAccentsEnabled ? 1 : 0.5)
            } header: {
                Text("Keys")
            } footer: {
                Text("Long-Press Symbols lets you hold f/g for (/), h/j for -/+, v for \", b for !, m for ?, d for $, l for / and more without leaving ABC.")
            }
        }
        .navigationTitle("Typing Basics")
    }
}

private struct SlidePage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $store.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Slide to Type", isOn: s.swipeTypingEnabled)
                Picker("Trail", selection: s.swipeTrailStyle) {
                    ForEach(SwipeTrailStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Add Space Automatically", isOn: s.swipeAutoSpaceEnabled)
                Toggle("Delete Whole Slid Word", isOn: s.swipeDeleteWholeWordOnBackspace)
                SliderRow(title: "Sensitivity", value: s.swipeSensitivity, range: 0.2...1, step: 0.05) { "\(Int($0 * 100))%" }
            }
        }
        .navigationTitle("Slide to Type")
    }
}

private struct GesturesPage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $store.settings }

    var body: some View {
        Form {
            Section {
                Picker("Number Flick", selection: s.flickNumberDirection) {
                    ForEach(FlickNumberDirection.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show Numbers on Keys", isOn: s.showFlickNumberHintsOnKeys)
                Toggle("Symbols on Other Rows", isOn: s.secondarySymbolFlickOnAllRows)
                SliderRow(title: "Flick Distance", value: s.flickThresholdPoints, range: 14...40, step: 2) { "\(Int($0)) pt" }
            } header: {
                Text("Number Flick")
            }
            Section {
                Toggle("Space Bar Trackpad", isOn: s.spacebarTrackpadEnabled)
                Toggle("Space Bar Acceleration", isOn: s.spacebarAccelerationEnabled)
                SliderRow(title: "Characters per Line (Up/Down)", value: s.cursorLineCharacters, range: 15...60, step: 1) { "\(Int($0))" }
                Toggle("Swipe Down to Hide Keyboard", isOn: s.swipeDownToDismissEnabled)
            } header: {
                Text("Space Bar")
            } footer: {
                Text("Hold the space bar to move the cursor, including up and down. With acceleration, faster drags move further. While dragging, tap anywhere with another finger to start selecting; fast drags then select whole words. Swipe down from the space bar or the suggestion bar to hide the keyboard.")
            }
            Section {
                Toggle("Slide From Delete", isOn: s.backspaceSwipeDeleteWordEnabled)
                if store.settings.backspaceSwipeDeleteWordEnabled {
                    Toggle("Speed Changes Amount", isOn: s.backspaceAccelerationEnabled)
                    Toggle("Fast Swipe to Edge Clears All", isOn: s.backspaceLeftEdgeClearAllEnabled)
                    Toggle("Slide Back to Restore", isOn: s.backspaceScrubRightRestoreEnabled)
                    SliderRow(title: "Distance per Word", value: s.backspaceScrubStepPoints, range: 14...42, step: 2) { "\(Int($0)) pt" }
                }
            } header: {
                Text("Delete")
            }
            Section {
                Text("Swipe right on Shift to redo, left to undo. Press 123, slide to a symbol and release to type it and return to letters.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Always On")
            }
        }
        .navigationTitle("Gestures")
    }
}

private struct ShortcutsPage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $store.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Slash Commands & Auto-Math", isOn: s.slashCommandsEnabled)
            } footer: {
                Text("Type any math or unit followed by = (75*1.07=, 72f=, 60mph=) and tap the result in the bar.\nType / to see every command in the bar and tap one: /calc 75x1.07   /convert 60mph kph   /tip 85 20% 4   /date +3   /until dec 25   /in tokyo   /pick pizza, tacos   /pass 16   /roll 20   /lenny")
            }
            Section {
                Toggle("Smart Formatting", isOn: s.smartFormattingEnabled)
                Toggle("Smart Selection Wrapping", isOn: s.smartSelectionWrappingEnabled)
            } footer: {
                Text("Lists continue when you press return (\u{201C}- \u{201D} or \u{201C}1. \u{201D}); return on an empty item ends the list. Phone numbers, street addresses and dates like \u{201C}tomorrow\u{201D} or \u{201C}in 3 days\u{201D} get a formatted suggestion you can tap, and 72f, 10 miles or 180 lbs offer the converted value. With Smart Selection Wrapping, tapping (, \", ', [, { or ` wraps selected text instead of replacing it. Autocorrect stays out of text inside `backticks`.")
            }
            Section {
                Toggle("KeyFlow Shortcuts", isOn: s.textSnippetsEnabled)
                Toggle("Expand iOS Text Replacements", isOn: s.expandTextReplacements)
            } header: {
                Text("Text Replacement")
            } footer: {
                Text("KeyFlow shortcuts are managed under More > Text Replacement and support {date}, {time} and {clipboard}. iOS Text Replacements come from Settings > General > Keyboard > Text Replacement and expand on space or punctuation; press Backspace right away to put the shortcut back.")
            }
        }
        .navigationTitle("Commands & Formatting")
    }
}

private struct WritingStylePage: View {
    @EnvironmentObject private var store: KeyFlowSettingsStore
    @State private var notes: [String] = []
    @State private var samples: [String] = []
    @State private var count = 0

    var body: some View {
        Form {
            Section {
                Toggle("Learn My Writing Style", isOn: $store.settings.learnWritingStyleEnabled)
                LabeledContent("Sentences Learned", value: "\(count)")
            } footer: {
                Text("KeyFlow keeps your last 30 finished sentences on this iPhone and uses them when you choose the My Voice rewrite. My Voice needs Apple Intelligence. Sentences with links, addresses or long numbers are never kept.")
            }
            Section("What It Has Noticed") {
                if notes.isEmpty { Text("Needs at least 5 sentences.").foregroundStyle(.secondary) }
                ForEach(notes, id: \.self) { Text($0) }
            }
            if !samples.isEmpty {
                Section("Recent Sentences") {
                    ForEach(samples.suffix(8).reversed(), id: \.self) { Text($0).font(.footnote) }
                }
            }
            Section {
                Button("Forget My Writing Style", role: .destructive) {
                    WritingStyleStore.shared.reset()
                    load()
                }
            }
        }
        .navigationTitle("My Writing Style")
        .onAppear(perform: load)
    }

    private func load() {
        WritingStyleStore.shared.reload()
        notes = WritingStyleStore.shared.styleNotes()
        samples = WritingStyleStore.shared.samples
        count = WritingStyleStore.shared.sentenceCount
    }
}
