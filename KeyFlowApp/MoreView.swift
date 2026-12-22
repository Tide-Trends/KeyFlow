import SwiftUI
import MediaPlayer
import KeyFlowEngine

struct MoreView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { ClipboardSettingsView() } label: {
                        SettingLabel(title: "Clipboard", systemImage: "doc.on.clipboard", color: .blue)
                    }
                    NavigationLink { SnippetsView() } label: {
                        SettingLabel(title: "Text Replacement", systemImage: "character.cursor.ibeam", color: .gray)
                    }
                    NavigationLink { NowPlayingSettingsView() } label: {
                        SettingLabel(title: "Now Playing", systemImage: "music.note", color: .pink)
                    }
                    NavigationLink { WritingToolsView() } label: {
                        SettingLabel(title: "Writing Tools", systemImage: "pencil.and.outline", color: .indigo)
                    }
                    NavigationLink { PrivacyView() } label: {
                        SettingLabel(title: "Privacy & Reset", systemImage: "hand.raised", color: .red)
                    }
                }
            }
            .navigationTitle("More")
        }
    }
}

private struct ClipboardSettingsView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @EnvironmentObject private var clipboard: ClipboardStore
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    var body: some View {
        Form {
            Section {
                SettingToggle(title: "Keep Clipboard History", systemImage: "clock.arrow.circlepath", color: .blue, isOn: s.clipboardHistoryEnabled)
                Picker("Keep Up To", selection: s.clipboardMaxHistoryCount) {
                    ForEach([10, 25, 50, 100], id: \.self) { Text("\($0) items").tag($0) }
                }
                Picker("Remove Unpinned After", selection: s.clipboardAutoExpire) {
                    ForEach(ClipboardAutoExpire.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            Section {
                SettingToggle(title: "× Clears Clipboard", systemImage: "xmark.circle", color: .gray, isOn: s.clipboardXClearsSystemClipboard)
            } footer: {
                Text("The paste chip's × also empties the clipboard, unless you've copied something newer since.")
            }
            Section {
                SettingToggle(title: "Remove Link Trackers", systemImage: "link", color: .green, isOn: s.stripLinkTrackers)
            } footer: {
                Text("Links pasted from the chip or history drop tracking tags like utm_, si and fbclid.")
            }
            Section("History") {
                if clipboard.items.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                }
                ForEach(clipboard.items) { item in
                    HStack {
                        Text(item.text.trimmingCharacters(in: .whitespacesAndNewlines)).lineLimit(2)
                        Spacer()
                        Button {
                            clipboard.togglePin(item.id)
                        } label: {
                            Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .onDelete { offsets in offsets.map { clipboard.items[$0].id }.forEach(clipboard.delete) }
                if !clipboard.items.isEmpty {
                    Button("Clear Unpinned", role: .destructive) { clipboard.clearUnpinnedHistory() }
                }
            }
        }
        .navigationTitle("Clipboard")
    }
}

private struct SnippetsView: View {
    @EnvironmentObject private var snippets: TextSnippetStore
    @State private var editingID: UUID?
    @State private var shortcut = ""
    @State private var phrase = ""

    var body: some View {
        Form {
            Section {
                TextField("Phrase", text: $phrase)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["{name}", "{first}", "{email}", "{phone}", "{address}", "{date}", "{tomorrow}", "{time}", "{clipboard}"], id: \.self) { token in
                            Button(token) {
                                phrase += (phrase.isEmpty || phrase.hasSuffix(" ") ? "" : " ") + token
                            }
                            .font(.caption.monospaced())
                            .buttonStyle(.bordered)
                        }
                    }
                }
                TextField("Shortcut", text: $shortcut)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button(editingID == nil ? "Add" : "Save Changes") {
                        if let id = editingID {
                            snippets.updateSnippet(id, shortcut: shortcut, expansion: phrase)
                        } else {
                            snippets.addSnippet(shortcut: shortcut, expansion: phrase)
                        }
                        editingID = nil
                        shortcut = ""
                        phrase = ""
                    }
                    .disabled(shortcut.isEmpty || phrase.isEmpty)
                    if editingID != nil {
                        Spacer()
                        Button("Cancel") {
                            editingID = nil
                            shortcut = ""
                            phrase = ""
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(editingID == nil ? "New Snippet" : "Edit Snippet")
            } footer: {
                Text("Type the shortcut and press space to expand it, or pick any snippet from the keyboard's Clipboard > Snippets drawer.")
            }
            Section("Saved Snippets") {
                ForEach(snippets.snippets) { snip in
                    Button {
                        editingID = snip.id
                        shortcut = snip.shortcut
                        phrase = snip.expansion
                    } label: {
                        LabeledContent(snip.expansion) {
                            Text(snip.shortcut).foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                    }
                }
                .onDelete { offsets in offsets.map { snippets.snippets[$0].id }.forEach(snippets.deleteSnippet) }
            }
        }
        .navigationTitle("Text Replacement")
    }
}

private struct NowPlayingSettingsView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @State private var title = "Like I'm Gonna Lose You (feat. John Legend)"
    @State private var artist = "Meghan Trainor"
    @State private var access = "Not requested"
    @State private var copiedURL = false
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    private static let shortcutURL = "keyflow://nowplaying?title=[Song]&artist=[Artist]"

    var body: some View {
        Form {
            Section {
                SettingToggle(title: "Now Playing Suggestion", systemImage: "music.note", color: .pink, isOn: s.nowPlayingPasteEnabled)
                Picker("Show", selection: s.nowPlayingActivationMode) {
                    ForEach(NowPlayingActivationMode.allCases) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("Apple Music Access", value: access)
                if access != "Allowed" {
                    Button("Allow Apple Music Access") {
                        MPMediaLibrary.requestAuthorization { status in
                            DispatchQueue.main.async { access = Self.label(for: status) }
                        }
                    }
                }
            } footer: {
                Text("iOS doesn't tell keyboards which app you're in, so \u{201C}Search Fields Only\u{201D} is the closest match to only showing it in Ultimate Guitar's search.")
            }
            Section("Cleanup") {
                Toggle("Remove (…) and […]", isOn: s.nowPlayingStripParenthesesAndBrackets)
                Toggle("Remove \u{201C}feat.\u{201D}", isOn: s.nowPlayingStripFeaturingClauses)
                Toggle("Remove \u{201C}by\u{201D}", isOn: s.nowPlayingStripByWord)
                Toggle("Remove Remaster / Live", isOn: s.nowPlayingStripRemasterSuffixes)
                Toggle("Remove Punctuation", isOn: s.nowPlayingStripPunctuationAndApostrophes)
                Toggle("Lowercase", isOn: s.nowPlayingLowercaseOutput)
                Toggle("Include Artist", isOn: s.nowPlayingIncludeArtist)
            }
            Section {
                TextField("Song", text: $title)
                TextField("Artist", text: $artist)
                LabeledContent("Result") {
                    Text(NowPlayingCleaner.format(title: title, artist: artist, settings: settingsStore.settings))
                        .font(.body.monospaced())
                }
            } header: {
                Text("Preview")
            }
            Section {
                Text(Self.shortcutURL)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                Button(copiedURL ? "Copied" : "Copy Shortcut URL") {
                    UIPasteboard.general.string = Self.shortcutURL
                    copiedURL = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedURL = false }
                }
            } header: {
                Text("Spotify and Other Apps")
            } footer: {
                Text("Apple Music works automatically. For other players, make a Shortcuts automation that gets the current song and opens this link.")
            }
        }
        .navigationTitle("Now Playing")
        .onAppear { access = Self.label(for: MPMediaLibrary.authorizationStatus()) }
    }

    private static func label(for status: MPMediaLibraryAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "Allowed"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not requested"
        @unknown default: return "Unknown"
        }
    }
}

private struct WritingToolsView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @State private var input = "im gonna be a litle late too teh meeting"
    @State private var output = ""
    @State private var busy = false
    private let engine = LocalAIEngine.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Apple Intelligence", value: engine.isAppleIntelligenceAvailable ? "Available" : "Not available")
                Toggle("Use Apple Intelligence", isOn: $settingsStore.settings.aiEnabled)
                Toggle("AI Word Choice in Each Sentence", isOn: $settingsStore.settings.aiContextAutocorrectEnabled)
                Toggle("Proofread Each Sentence Automatically", isOn: $settingsStore.settings.aiAutoProofreadEnabled)
            } footer: {
                Text("Fix Typos runs on KeyFlow's own autocorrect engine and always works. Rewrites (Proofread, Casual, Professional, Concise, Friendly) use Apple Intelligence's on-device model built into iOS, and only appear when it's turned on in Settings > Apple Intelligence & Siri. No extra model is downloaded.")
            }
            Section {
                Picker("Translate Into", selection: $settingsStore.settings.translateLanguage) {
                    ForEach(TranslateLanguage.allCases) { Text($0.rawValue).tag($0) }
                }
            } footer: {
                Text("Translate is with the other writing tools in the keyboard. Text already in this language is translated into English.\n\nSmart Reply: copy a message, open the reply field and tap the reply arrow in the bar for three answers. Both use Apple Intelligence on this iPhone.")
            }
            Section("Try It") {
                TextField("Text", text: $input, axis: .vertical)
                ForEach(engine.availableActions(settings: settingsStore.settings)) { action in
                    Button {
                        busy = true
                        let current = settingsStore.settings
                        Task {
                            let r = await engine.perform(action: action, on: input, settings: current)
                            await MainActor.run {
                                output = r?.text ?? "Unavailable"
                                busy = false
                            }
                        }
                    } label: {
                        Label(action.rawValue, systemImage: action.systemIcon)
                    }
                    .disabled(busy)
                }
                if !output.isEmpty { Text(output).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Writing Tools")
    }
}

private struct PrivacyView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @EnvironmentObject private var clipboard: ClipboardStore
    @State private var confirmEraseLearned = false
    @State private var confirmResetSettings = false
    @State private var confirmClearClipboard = false

    var body: some View {
        Form {
            Section {
                Button("Reset Learned Words, Misses, Hitboxes & Stats", role: .destructive) { confirmEraseLearned = true }
                Button("Clear All Clipboard History", role: .destructive) { confirmClearClipboard = true }
                Button("Reset All Settings", role: .destructive) { confirmResetSettings = true }
            } footer: {
                Text("Everything KeyFlow learns stays on this iPhone.")
            }
        }
        .navigationTitle("Privacy & Reset")
        .confirmationDialog("Erase everything KeyFlow has learned?", isPresented: $confirmEraseLearned, titleVisibility: .visible) {
            Button("Erase Learned Data", role: .destructive) {
                SpatialAutocorrectEngine().clearPersonalDictionary()
                CorrectionDecisionModel().reset()
                WritingStyleStore.shared.reset()
                FieldMemoryStore.shared.reset()
                UsageStatsStore.shared.reset()
                EmojiEngine.shared.clearCustomDefaults()
            }
        }
        .confirmationDialog("Clear all saved clipboard history (including pinned)?", isPresented: $confirmClearClipboard, titleVisibility: .visible) {
            Button("Clear Clipboard", role: .destructive) { clipboard.clearAllHistory() }
        }
        .confirmationDialog("Reset all KeyFlow settings back to defaults?", isPresented: $confirmResetSettings, titleVisibility: .visible) {
            Button("Reset Settings", role: .destructive) { settingsStore.resetToDefaults() }
        }
    }
}
