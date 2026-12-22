import SwiftUI
import KeyFlowEngine

struct HomeView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @State private var testText = ""
    @State private var testFieldKind: PlaygroundKind = .prose
    @FocusState private var testFocused: Bool
    @State private var learnedCount = 0
    @State private var customEmojiCount = 0
    @State private var touchSamples = 0
    @State private var week = UsageStatsStore.Day()
    @State private var showSetupSteps = false

    private enum PlaygroundKind: String, CaseIterable, Identifiable {
        case prose = "Text"
        case email = "Email"
        case url = "URL"
        case numbers = "123"
        var id: String { rawValue }
    }

    private var isSetUpAndActive: Bool {
        SharedStorage.isConnected && (touchSamples > 0 || week.words > 0)
    }

    private var keepRateText: String {
        guard week.corrected > 0 else { return "—" }
        let kept = max(0, week.corrected - week.undone)
        let pct = Int(round(Double(kept) / Double(week.corrected) * 100))
        return "\(pct)%"
    }

    var body: some View {
        NavigationStack {
            List {
                if isSetUpAndActive {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("KeyFlow Is Active")
                                    .font(.headline)
                                Text("App Group connected · \(touchSamples) taps learned")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                        DisclosureGroup("Setup Instructions", isExpanded: $showSetupSteps) {
                            setupInstructionsBody
                        }
                    }
                } else {
                    Section {
                        setupInstructionsBody
                    } header: {
                        Text("Set Up")
                    } footer: {
                        Text("Full Access is needed for clipboard history, haptics and sharing what KeyFlow learns with this app. Nothing you type leaves your iPhone.")
                    }
                }

                Section {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        statCard(title: "Words", value: "\(week.words)", icon: "text.word.spacing", color: .blue)
                        statCard(title: "Slid", value: "\(week.swiped)", icon: "scribble", color: .orange)
                        statCard(title: "Auto-Fixed", value: "\(week.corrected)", icon: "wand.and.stars", color: .purple)
                        statCard(title: "Keep Rate", value: keepRateText, icon: "checkmark.seal", color: .green)
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                    .listRowBackground(Color.clear)
                    NavigationLink { StatsView() } label: {
                        SettingLabel(title: "Speed, Streak & Daily Words", systemImage: "chart.bar.fill", color: .blue)
                    }
                } header: {
                    Text("Last 7 Days")
                } footer: {
                    Text("Only counts are kept, never what you typed. \(week.undone) corrections undone this week.")
                }

                Section("Intelligence") {
                    NavigationLink { HitboxMapView() } label: {
                        LabeledContent {
                            Text("\(touchSamples) taps").foregroundStyle(.secondary)
                        } label: {
                            SettingLabel(title: "Error Heatmap & Hitboxes", systemImage: "scope", color: .teal)
                        }
                    }
                    NavigationLink { LearnedMissesView() } label: {
                        LabeledContent {
                            Text("\(learnedCount)").foregroundStyle(.secondary)
                        } label: {
                            SettingLabel(title: "Learned Misses", systemImage: "brain.head.profile", color: .purple)
                        }
                    }
                    NavigationLink { CustomEmojiDefaultsView() } label: {
                        LabeledContent {
                            Text("\(customEmojiCount)").foregroundStyle(.secondary)
                        } label: {
                            SettingLabel(title: "Custom Emoji Defaults", systemImage: "face.smiling", color: .orange)
                        }
                    }
                    if !SharedStorage.isConnected {
                        LabeledContent {
                            Text("Not connected").foregroundStyle(.orange)
                        } label: {
                            SettingLabel(title: "Keyboard Link", systemImage: "link", color: .orange)
                        }
                    }
                }

                Section {
                    Picker("Field", selection: $testFieldKind) {
                        ForEach(PlaygroundKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: testFieldKind) { _, _ in
                        if testFocused {
                            testFocused = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { testFocused = true }
                        }
                    }

                    Group {
                        switch testFieldKind {
                        case .prose:
                            TextField("Type here, type / for commands or hold a suggested emoji…", text: $testText, axis: .vertical)
                                .lineLimit(3...8)
                        case .email:
                            TextField("Try email layout (long-press . for .com)…", text: $testText)
                                .keyboardType(.emailAddress)
                                .textContentType(.emailAddress)
                                .textInputAutocapitalization(.never)
                        case .url:
                            TextField("Try URL layout…", text: $testText)
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                        case .numbers:
                            TextField("Try numeric keypad…", text: $testText)
                                .keyboardType(.decimalPad)
                        }
                    }
                    .focused($testFocused)

                    if testFocused || !testText.isEmpty {
                        HStack {
                            if !testText.isEmpty {
                                Button("Clear") { testText = "" }
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if testFocused {
                                Button("Done") { testFocused = false }
                                    .fontWeight(.semibold)
                            }
                        }
                    }
                } header: {
                    Text("Playground")
                } footer: {
                    Text("Switch field types to test URL, email, and number layouts, emoji search, or press-and-hold on a suggested emoji.")
                }
            }
            .navigationTitle("KeyFlow")
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if testFocused {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { testFocused = false }
                    }
                }
            }
            .onAppear(perform: refreshStats)
        }
    }

    private var setupInstructionsBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            setupStep(1, "Open Settings > General > Keyboard > Keyboards")
            setupStep(2, "Add New Keyboard, then choose KeyFlow")
            setupStep(3, "Tap KeyFlow and turn on Allow Full Access")
            setupStep(4, "Press and hold the globe below the keyboard to switch")
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Text("Open Settings").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .padding(.vertical, 6)
    }

    private func statCard(title: String, value: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                Spacer()
            }
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func setupStep(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.blue))
            Text(text).font(.subheadline)
        }
    }

    private func refreshStats() {
        // Lightweight reads from shared UserDefaults without constructing a full autocorrect engine.
        if let data = KeyFlowConstants.sharedDefaults.data(forKey: KeyFlowConstants.learnedCorrectionsStorageKey),
           let decoded = try? JSONDecoder().decode([String: LearnedCorrection].self, from: data) {
            learnedCount = decoded.count
        } else {
            learnedCount = 0
        }
        EmojiEngine.shared.reloadUserData()
        customEmojiCount = EmojiEngine.shared.allCustomDefaults().count
        TouchModel.shared.reload()
        UsageStatsStore.shared.reload()
        week = UsageStatsStore.shared.lastWeek()
        touchSamples = TouchModel.shared.learnedStats().values.reduce(0) { $0 + $1.count }
    }
}
