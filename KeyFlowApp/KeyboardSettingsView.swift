import SwiftUI
import KeyFlowEngine

struct KeyboardSettingsView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            List {
                Section {
                    KeyboardKeyPreview(settings: settingsStore.settings, colorScheme: colorScheme)
                        .listRowInsets(EdgeInsets(top: 14, leading: 12, bottom: 14, trailing: 12))
                }

                Section("Keyboard") {
                    NavigationLink { KeyboardLayoutPage() } label: {
                        SettingLabel(title: "Layout & Keys", systemImage: "keyboard", color: .blue)
                    }
                    NavigationLink { KeyboardAppearancePage() } label: {
                        SettingLabel(title: "Appearance & Theme", systemImage: "paintbrush", color: .purple)
                    }
                    NavigationLink { KeyboardSuggestionBarPage() } label: {
                        SettingLabel(title: "Suggestion Bar", systemImage: "rectangle.topthird.inset.filled", color: .indigo)
                    }
                    NavigationLink { KeyboardFeedbackPage() } label: {
                        SettingLabel(title: "Feedback & Haptics", systemImage: "waveform", color: .pink)
                    }
                }

                Section("Emoji") {
                    NavigationLink { CustomEmojiDefaultsView() } label: {
                        SettingLabel(title: "Custom Emoji Defaults", systemImage: "face.smiling", color: .orange)
                    }
                }
            }
            .navigationTitle("Keyboard")
        }
    }
}

private struct KeyboardLayoutPage: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    var body: some View {
        Form {
            Section("Layout") {
                Picker(selection: s.bottomLeftKey) {
                    ForEach(BottomLeftKeyOption.allCases) { Text($0.rawValue).tag($0) }
                } label: {
                    SettingLabel(title: "Key Left of Space", systemImage: "rectangle.bottomhalf.inset.filled", color: .blue)
                }
                SettingToggle(title: "Number Row", systemImage: "number", color: .blue, isOn: s.dedicatedNumberRowEnabled)
                Picker(selection: s.oneHandedMode) {
                    ForEach(OneHandedMode.allCases) { Text($0.rawValue).tag($0) }
                } label: {
                    SettingLabel(title: "One-Handed", systemImage: "hand.raised", color: .blue)
                }
                Picker(selection: s.heightPreset) {
                    ForEach(KeyboardHeightPreset.allCases) { Text($0.rawValue).tag($0) }
                } label: {
                    SettingLabel(title: "Height", systemImage: "arrow.up.and.down", color: .blue)
                }
                SettingToggle(title: "Lowercase Key Labels", systemImage: "textformat.abc", color: .blue, isOn: s.showLowercaseKeyLabelsWhenUnshifted)
                SettingToggle(title: "Show \"space\" Label", systemImage: "space", color: .blue, isOn: s.showSpaceLabel)
            }

            Section {
                SettingToggle(title: "Field-Specific Layouts", systemImage: "keyboard", color: .blue, isOn: s.fieldSpecificLayouts)
            } footer: {
                Text("Switches to URL, email, search and numeric keypads (number, phone and decimal pads) to match the active field.")
            }

            Section {
                SettingToggle(title: "Music Symbol Alternates", systemImage: "music.note", color: .blue, isOn: s.musicSymbolAlternates)
            } footer: {
                Text("Adds chord and music symbols to long-press menus: b → ♭, # → ♯ ♮, 0/o → ° ø.")
            }
        }
        .navigationTitle("Layout & Keys")
    }
}

private struct KeyboardAppearancePage: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @Environment(\.colorScheme) private var colorScheme
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    var body: some View {
        Form {
            Section {
                KeyboardKeyPreview(settings: settingsStore.settings, colorScheme: colorScheme)
                    .listRowInsets(EdgeInsets(top: 14, leading: 12, bottom: 14, trailing: 12))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                    ForEach(KeyboardThemeMode.allCases) { themeSwatch($0) }
                }
                .padding(.vertical, 6)
                SettingToggle(title: "Use iOS Keyboard Background", systemImage: "square.3.layers.3d", color: .gray, isOn: s.useSystemKeyboardBackground)
                SliderRow(title: "Corner Radius", value: s.keyCornerRadius, range: 3...14, step: 0.5) { String(format: "%.1f", $0) }
                SettingToggle(title: "Key Shadow", systemImage: "shadow", color: .gray, isOn: s.keyShadowEnabled)
                Button("Restore Apple Defaults") {
                    settingsStore.settings.keyCornerRadius = AppleKeyboardLayout.defaultKeyCornerRadius
                    settingsStore.settings.keyShadowEnabled = AppleKeyboardLayout.defaultKeyShadow
                    settingsStore.settings.useSystemKeyboardBackground = true
                }
            } footer: {
                Text("Matches Apple's iOS 26 palette and draws over iOS's own keyboard background in both light and dark modes when enabled. The color themes always use their own background.")
            }
        }
        .navigationTitle("Appearance")
    }

    private func themeSwatch(_ mode: KeyboardThemeMode) -> some View {
        var settings = settingsStore.settings
        settings.themeMode = mode
        let palette = KeyboardPalette.palette(settings: settings, traitCollection: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
        let background = palette.background == .clear
            ? (palette.isDark ? Color(white: 0.17) : Color(red: 0.82, green: 0.83, blue: 0.85))
            : Color(palette.background)
        let isOn = settingsStore.settings.themeMode == mode
        return Button { settingsStore.settings.themeMode = mode } label: {
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 4).fill(Color(palette.regularKeyBackground))
                    RoundedRectangle(cornerRadius: 4).fill(Color(palette.specialKeyBackground))
                    RoundedRectangle(cornerRadius: 4).fill(Color(palette.accentBlue))
                }
                .padding(8)
                .frame(height: 44)
                .background(background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isOn ? Color.accentColor : Color(.separator), lineWidth: isOn ? 2.5 : 0.5))
                Text(mode.shortName)
                    .font(.caption2)
                    .foregroundStyle(isOn ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.rawValue)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct KeyboardSuggestionBarPage: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    var body: some View {
        Form {
            Section("Content") {
                SettingToggle(title: "Show Suggestion Bar", systemImage: "rectangle.topthird.inset.filled", color: .indigo, isOn: s.showTopMenuBar)
                SettingToggle(title: "Word Suggestions", systemImage: "text.bubble", color: .indigo, isOn: s.showWordSuggestionsInTopBar)
                Picker(selection: s.suggestionBarMode) {
                    ForEach(SuggestionBarMode.allCases) { Text($0.rawValue).tag($0) }
                } label: {
                    SettingLabel(title: "Bar Shows", systemImage: "rectangle.split.3x1", color: .indigo)
                }
                SettingToggle(title: "Show Original After Autocorrect", systemImage: "arrow.uturn.left", color: .indigo, isOn: s.oneTapUndoAutocorrectEnabled)
            }

            Section {
                SettingToggle(title: "Emoji Suggestions", systemImage: "face.smiling", color: .orange, isOn: s.emojiPredictionsInTopBar)
                SettingToggle(title: "Up to 3 Emoji Suggestions", systemImage: "face.smiling.inverse", color: .orange, isOn: s.multipleEmojiSuggestions)
                    .disabled(!settingsStore.settings.emojiPredictionsInTopBar)
                    .opacity(settingsStore.settings.emojiPredictionsInTopBar ? 1 : 0.5)
                NavigationLink { CustomEmojiDefaultsView() } label: {
                    SettingLabel(title: "Custom Emoji Defaults", systemImage: "hand.tap", color: .orange)
                }
            } header: {
                Text("Emoji")
            } footer: {
                Text("Press and hold any suggested emoji in the bar to change the default emoji for that word.")
            }

            Section("Controls & Selection") {
                Picker(selection: s.topLeftButton) {
                    ForEach(TopLeftButtonOption.allCases) { Text($0.rawValue).tag($0) }
                } label: {
                    SettingLabel(title: "Left Button", systemImage: "rectangle.lefthalf.inset.filled", color: .indigo)
                }
                SettingToggle(title: "Undo and Redo Buttons", systemImage: "arrow.uturn.backward", color: .indigo, isOn: s.showUndoRedoInTopBar)
                SettingToggle(title: "Shake to Undo", systemImage: "iphone.radiowaves.left.and.right", color: .indigo, isOn: s.shakeToUndoEnabled)
                SettingToggle(title: "Cut, Copy, Paste on Selection", systemImage: "scissors", color: .indigo, isOn: s.selectionCutCopyPasteBarEnabled)
                SettingToggle(title: "Change Case on Selection", systemImage: "textformat", color: .indigo, isOn: s.showCaseCycleOnSelection)
                SettingToggle(title: "Paste Suggestion", systemImage: "doc.on.clipboard", color: .indigo, isOn: s.persistentClipboardPastePillEnabled)
            }
        }
        .navigationTitle("Suggestion Bar")
    }
}

private struct KeyboardFeedbackPage: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    var body: some View {
        Form {
            Section("Feedback") {
                Picker(selection: s.hapticStrength) {
                    ForEach(HapticStrength.allCases) { Text($0.rawValue).tag($0) }
                } label: {
                    SettingLabel(title: "Haptics", systemImage: "waveform", color: .pink)
                }
                SettingToggle(title: "Key Sounds", systemImage: "speaker.wave.2", color: .pink, isOn: s.keyClickSoundEnabled)
                SettingToggle(title: "Character Preview", systemImage: "character.bubble", color: .pink, isOn: s.keyPopupPreviewEnabled)
            }
        }
        .navigationTitle("Feedback")
    }
}

struct CustomEmojiDefaultsView: View {
    @State private var items: [(word: String, emoji: String)] = []
    @State private var newWord = ""
    @State private var newEmoji = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Word (e.g. haha)", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                    TextField("Emoji", text: $newEmoji)
                        .frame(width: 72)
                        .multilineTextAlignment(.center)
                }
                Button("Save Default") {
                    EmojiEngine.shared.setCustomDefault(newEmoji, forWord: newWord)
                    newWord = ""
                    newEmoji = ""
                    reload()
                }
                .disabled(newWord.trimmingCharacters(in: .whitespaces).count < 2 || newEmoji.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("Add Default")
            } footer: {
                Text("You can also press and hold any suggested emoji in the keyboard's suggestion bar to pick a new default for the word you just typed.")
            }

            Section("Saved Defaults (\(items.count))") {
                if items.isEmpty {
                    Text("No custom emoji defaults yet.").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.word) { item in
                    LabeledContent(item.word) {
                        Text(item.emoji).font(.title3)
                    }
                }
                .onDelete { offsets in
                    for i in offsets { EmojiEngine.shared.removeCustomDefault(forWord: items[i].word) }
                    reload()
                }
            }
        }
        .navigationTitle("Custom Emoji Defaults")
        .onAppear(perform: reload)
        .refreshable { reload() }
    }

    private func reload() {
        EmojiEngine.shared.reloadUserData()
        items = EmojiEngine.shared.allCustomDefaults()
    }
}

/// Live preview of key colors and shape using the same palette code as the keyboard.
private struct KeyboardKeyPreview: View {
    let settings: KeyFlowSettings
    let colorScheme: ColorScheme

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        let palette = KeyboardPalette.palette(settings: settings, traitCollection: traits)
        let radius = CGFloat(settings.keyCornerRadius)
        let shadow = settings.keyShadowEnabled
        let backdrop = palette.background == .clear
            ? (palette.isDark ? Color(white: 0.17) : Color(red: 0.82, green: 0.83, blue: 0.85))
            : Color(palette.background)
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Array("qwertyuiop"), id: \.self) { ch in
                    previewKey(String(ch), color: Color(palette.regularKeyBackground), text: Color(palette.keyText), radius: radius, shadow: shadow, palette: palette)
                }
            }
            HStack(spacing: 6) {
                previewKey("shift", symbol: "shift", color: Color(palette.specialKeyBackground), text: Color(palette.keyText), radius: radius, shadow: shadow, palette: palette)
                    .frame(width: 44)
                ForEach(Array("zxcvbnm"), id: \.self) { ch in
                    previewKey(String(ch), color: Color(palette.regularKeyBackground), text: Color(palette.keyText), radius: radius, shadow: shadow, palette: palette)
                }
                previewKey("delete", symbol: "delete.left", color: Color(palette.specialKeyBackground), text: Color(palette.keyText), radius: radius, shadow: shadow, palette: palette)
                    .frame(width: 44)
            }
        }
        .padding(8)
        .background(backdrop, in: RoundedRectangle(cornerRadius: 12))
    }

    private func previewKey(_ label: String, symbol: String? = nil, color: Color, text: Color, radius: CGFloat, shadow: Bool, palette: KeyboardPalette) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(color)
                .shadow(color: shadow ? Color(palette.keyShadow) : .clear, radius: 0, x: 0, y: 1)
            if let symbol {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(text)
            } else {
                Text(label).font(.system(size: 18)).foregroundStyle(text)
            }
        }
        .frame(height: 40)
    }
}
