import Foundation
import Combine

public enum KeyFlowConstants {
    public static let appGroupID = "group.com.example.keyflow"
    public static let syncPasteboardPrefix = "KEYFLOW_SYNC:"
    public static let settingsStorageKey = "keyflow.settings.v1"
    public static let clipboardStorageKey = "keyflow.clipboard.v1"
    public static let hideMyEmailStorageKey = "keyflow.hidemyemail.v1"
    public static let snippetsStorageKey = "keyflow.snippets.v1"
    public static let personalDictStorageKey = "keyflow.personaldict.v1"
    public static let personalBigramsStorageKey = "keyflow.personalbigrams.v1"
    public static let autofillProfileStorageKey = "keyflow.autofillprofile.v1"
    public static let emojiUsageStorageKey = "keyflow.emojiusage.v1"
    public static let customWordEmojisStorageKey = "keyflow.customwordemojis.v1"
    public static let learnedCorrectionsStorageKey = "keyflow.learnedcorrections.v1"
    public static let charConfusionStorageKey = "keyflow.charconfusion.v1"
    public static let rejectedCorrectionsKey = "keyflow.rejected.v1"
    public static let protectedWordsKey = "keyflow.protectedWords.v1"
    public static let touchBiasStorageKey = "keyflow.touchmodel.v2"
    public static let recentEmojisKey = "keyflow.recentemojis.v1"
    public static let externalNowPlayingKey = "keyflow.externalnowplaying.v1"
    public static let externalOTPKey = "keyflow.externalotp.v1"

    public static let hasAppGroupAccess: Bool = {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }()

    public static let sharedDefaults: UserDefaults = {
        if hasAppGroupAccess, let suite = UserDefaults(suiteName: appGroupID) {
            return suite
        }
        return .standard
    }()
}

/// Portable sync bundle allowing instant 1-tap sync from KeyFlowApp to KeyFlowKeyboard
/// even on Free Personal Apple Developer accounts (where iOS blocks App Groups).
public struct KeyFlowSyncPayload: Codable {
    public let settings: KeyFlowSettings
    public let aliases: [EmailAliasEntry]
    public let snippets: [TextSnippet]
    public let nowPlayingTrack: NowPlayingTrack?
    public let learnedCorrections: [LearnedCorrection]?

    public init(
        settings: KeyFlowSettings,
        aliases: [EmailAliasEntry],
        snippets: [TextSnippet],
        nowPlayingTrack: NowPlayingTrack?,
        learnedCorrections: [LearnedCorrection]? = nil
    ) {
        self.settings = settings
        self.aliases = aliases
        self.snippets = snippets
        self.nowPlayingTrack = nowPlayingTrack
        self.learnedCorrections = learnedCorrections
    }

    public func encodeToPasteboardString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return KeyFlowConstants.syncPasteboardPrefix + data.base64EncodedString()
    }

    public static func decode(from pasteboardString: String) -> KeyFlowSyncPayload? {
        guard pasteboardString.hasPrefix(KeyFlowConstants.syncPasteboardPrefix) else { return nil }
        let b64 = String(pasteboardString.dropFirst(KeyFlowConstants.syncPasteboardPrefix.count))
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONDecoder().decode(KeyFlowSyncPayload.self, from: data)
    }
}

public enum AutocorrectAggressiveness: String, Codable, CaseIterable, Identifiable {
    case conservative = "Conservative"
    case balanced = "Balanced"
    case turboEyesClosed = "Turbo (Eyes-Closed)"

    public var id: String { rawValue }

    public var description: String {
        switch self {
        case .conservative:
            return "Fixes clear typos while preserving unusual words and slang."
        case .balanced:
            return "Strong spatial + context correction similar to enhanced QuickType."
        case .turboEyesClosed:
            return "Maximum spatial proximity, transposition, split-word, and sentence-context repair."
        }
    }
}

public enum FlickNumberDirection: String, Codable, CaseIterable, Identifiable {
    case off = "Off"
    case pullDown = "Pull Down (iPadOS)"
    case liftUp = "Lift Up"
    case both = "Pull Down or Lift Up"

    public var id: String { rawValue }
}

public enum KeyboardThemeMode: String, Codable, CaseIterable, Identifiable {
    case systemApple = "Match Apple System"
    case alwaysLight = "Always Light"
    case alwaysDark = "Always Dark"
    case oledBlack = "OLED Pure Black"
    case midnight = "Midnight"
    case ocean = "Ocean"
    case forest = "Forest"
    case ember = "Ember"
    case neon = "Neon"
    case lavender = "Lavender"
    case rose = "Rose"
    case sand = "Sand"

    /// Fits under a swatch in the theme picker.
    public var shortName: String {
        switch self {
        case .systemApple: return "Apple"
        case .alwaysLight: return "Light"
        case .alwaysDark: return "Dark"
        case .oledBlack: return "Black"
        default: return rawValue
        }
    }

    public var id: String { rawValue }
}

public enum HapticStrength: String, Codable, CaseIterable, Identifiable {
    case off = "Off"
    case light = "Light"
    case medium = "Medium"

    public var id: String { rawValue }
}

public enum OneHandedMode: String, Codable, CaseIterable, Identifiable {
    case off = "Off"
    case left = "Left"
    case right = "Right"

    public var id: String { rawValue }
}

public enum KeyboardHeightPreset: String, Codable, CaseIterable, Identifiable {
    case exactApple = "Exact Apple"
    case compact = "Compact"
    case tall = "Tall"

    public var id: String { rawValue }

    public var heightDelta: CGFloat {
        switch self {
        case .exactApple: return 0
        case .compact: return -18
        case .tall: return 22
        }
    }
}

public enum NowPlayingActivationMode: String, Codable, CaseIterable, Identifiable {
    case wheneverPlaying = "Whenever Music Is Playing"
    case searchFieldsOnly = "Search Fields Only (Ultimate Guitar)"
    case manualShortcutOnly = "Shortcut / Trigger Only"

    public var id: String { rawValue }
}

/// What the Translate writing tool translates into.
public enum TranslateLanguage: String, Codable, CaseIterable, Identifiable {
    case spanish = "Spanish", french = "French", german = "German", italian = "Italian", portuguese = "Portuguese"
    case japanese = "Japanese", korean = "Korean", chinese = "Simplified Chinese", english = "English"

    public var id: String { rawValue }
}

/// When KeyFlow hands a field to the next keyboard (Apple's) so iOS AutoFill can fill it: codes
/// from Messages and Mail and saved passwords only appear in Apple's keyboard.
public enum AppleAutoFillSwitch: String, Codable, CaseIterable, Identifiable {
    case never = "Never (Show AutoFill Button)"
    case codeFields = "Code Fields"
    case codeAndLoginFields = "Code & Login Fields"

    public var id: String { rawValue }
}

/// What the key to the left of the space bar does (Apple's emoji key position).
public enum BottomLeftKeyOption: String, Codable, CaseIterable, Identifiable {
    case emoji = "Emoji"
    case comma = "Comma"
    case period = "Period"
    case hidden = "None (Wider Space Bar)"

    public var id: String { rawValue }
}

public enum ClipboardAutoExpire: String, Codable, CaseIterable, Identifiable {
    case never = "Never"
    case oneHour = "1 Hour"
    case twentyFourHours = "24 Hours"

    public var id: String { rawValue }

    public var seconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .oneHour: return 3600
        case .twentyFourHours: return 86400
        }
    }
}

public enum SwipeTrailStyle: String, Codable, CaseIterable, Identifiable {
    case appleBlue = "Apple Blue"
    case graphite = "Subtle Graphite"
    case neonViolet = "AI Violet"
    case invisible = "Hidden"

    public var id: String { rawValue }
}

/// What the middle of the suggestion bar shows while you type.
public enum SuggestionBarMode: String, Codable, CaseIterable, Identifiable {
    /// Three word suggestions, like QuickType.
    case words = "Words"
    /// Only the fix that space is about to apply (tap to keep what you typed), or nothing.
    case correctionsOnly = "Corrections Only"
    /// Punctuation ordered for your sentence (a question puts ? first) plus your favourite emoji.
    case quickKeys = "Quick Keys"

    public var id: String { rawValue }
}

/// The button at the left end of the suggestion bar.
public enum TopLeftButtonOption: String, Codable, CaseIterable, Identifiable {
    case clipboard = "Clipboard"
    case numPad = "NumPad"
    case hideKeyboard = "Hide Keyboard"
    case pauseLearning = "Pause Learning"
    case oneHanded = "One-Handed"
    case none = "None"

    public var id: String { rawValue }
}

public struct KeyFlowSettings: Codable, Equatable {
    // Typing & Autocorrect
    public var autocorrectEnabled: Bool = true
    public var autocorrectAggressiveness: AutocorrectAggressiveness = .turboEyesClosed
    public var spatialKeyProximityEnabled: Bool = true
    public var adaptiveInvisibleHitboxesEnabled: Bool = true
    public var contextSentenceAutocorrectEnabled: Bool = true
    public var retroactiveWordFixEnabled: Bool = true
    public var autoSplitMissedSpacesEnabled: Bool = true
    public var smartContractionsEnabled: Bool = true
    /// Fix a digit typed in place of the top-row letter below it ("2ater" -> "water").
    public var fixNumberRowSlips: Bool = true
    public var personalVocabularyLearningEnabled: Bool = true
    public var learnFromManualCorrectionsEnabled: Bool = true
    public var autoCapitalizationEnabled: Bool = true
    public var doubleSpacePeriodEnabled: Bool = true
    public var smartPunctuationEnabled: Bool = true
    public var nextWordPredictionEnabled: Bool = true
    public var oneTapUndoAutocorrectEnabled: Bool = true
    /// After an autocorrect the space waits until you type the next letter, so punctuation attaches to the word.
    /// Off by default: Apple's keyboard shows the space at once, and a space that doesn't appear reads as a missed tap.
    public var holdSpaceAfterCorrection: Bool = false

    // Swipe Typing
    public var swipeTypingEnabled: Bool = true
    public var swipeTrailStyle: SwipeTrailStyle = .appleBlue
    public var swipeAutoSpaceEnabled: Bool = true
    public var swipeDeleteWholeWordOnBackspace: Bool = true
    public var swipeSensitivity: Double = 0.65

    // Gestures
    public var flickNumberDirection: FlickNumberDirection = .pullDown
    public var showFlickNumberHintsOnKeys: Bool = true
    public var secondarySymbolFlickOnAllRows: Bool = false
    public var flickThresholdPoints: Double = 22.0
    public var spacebarTrackpadEnabled: Bool = true
    /// Faster space-bar drags move the cursor further; fast drags while selecting select whole words.
    public var spacebarAccelerationEnabled: Bool = true
    public var backspaceSwipeDeleteWordEnabled: Bool = true
    public var backspaceAccelerationEnabled: Bool = true
    public var backspaceLeftEdgeClearAllEnabled: Bool = true
    public var backspaceScrubRightRestoreEnabled: Bool = true
    public var backspaceScrubStepPoints: Double = 26.0
    public var longPressAccentsEnabled: Bool = true
    public var capsLockDoubleTapShiftEnabled: Bool = true

    // Suggestion Bar
    public var showTopMenuBar: Bool = true
    public var showWordSuggestionsInTopBar: Bool = true
    public var suggestionBarMode: SuggestionBarMode = .words
    public var showUndoRedoInTopBar: Bool = true
    public var shakeToUndoEnabled: Bool = true
    public var showCursorArrowsInTopBar: Bool = false
    public var showCaseCycleOnSelection: Bool = true
    public var showQuickDateStampInTopBar: Bool = false
    public var emojiPredictionsInTopBar: Bool = true
    public var selectionCutCopyPasteBarEnabled: Bool = true
    public var persistentClipboardPastePillEnabled: Bool = true
    public var clipboardHistoryEnabled: Bool = true
    public var clipboardMaxHistoryCount: Int = 50
    public var clipboardAutoExpire: ClipboardAutoExpire = .never

    // Writing Tools (Apple Intelligence, only shown when available on device)
    public var aiEnabled: Bool = true
    /// Proofread each finished sentence with Apple Intelligence (when available) and fix what autocorrect missed.
    public var aiAutoProofreadEnabled: Bool = true
    /// At the end of each sentence, let Apple Intelligence pick between close-call words autocorrect
    /// left alone ("form"/"from", "its"/"it's"), choosing only among KeyFlow's own candidates.
    public var aiContextAutocorrectEnabled: Bool = true
    public var learnWritingStyleEnabled: Bool = true
    public var perFieldMemoryEnabled: Bool = true
    public var phrasePredictionsEnabled: Bool = true
    public var slashCommandsEnabled: Bool = true
    public var translateLanguage: TranslateLanguage = .spanish
    public var smartFormattingEnabled: Bool = true
    public var swipeDownToDismissEnabled: Bool = true
    /// Roughly how many characters fit on one line, used when moving the cursor up or down.
    public var cursorLineCharacters: Double = 30
    /// Turn autocorrect off in fields that ask for it (URLs, emails, usernames, code).
    public var respectFieldAutocorrectOff: Bool = true
    public var topLeftButton: TopLeftButtonOption = .clipboard

    // AutoFill
    public var smartOTPAutofillPillEnabled: Bool = true
    public var autoClearOTPAfterPaste: Bool = true
    /// Code fields with no code to offer switch to Apple's keyboard once, so its AutoFill can fill them.
    public var appleAutoFillSwitch: AppleAutoFillSwitch = .codeFields
    /// Number and code fields open on the number pad.
    public var numPadInNumberFields: Bool = true
    public var hideMyEmailEnabled: Bool = true
    public var contactAutoFillEnabled: Bool = true
    public var defaultAliasBaseEmail: String = ""

    // Now Playing
    public var nowPlayingPasteEnabled: Bool = true
    public var nowPlayingActivationMode: NowPlayingActivationMode = .wheneverPlaying
    public var nowPlayingStripParenthesesAndBrackets: Bool = true
    public var nowPlayingStripFeaturingClauses: Bool = true
    public var nowPlayingStripByWord: Bool = true
    public var nowPlayingStripRemasterSuffixes: Bool = true
    public var nowPlayingStripPunctuationAndApostrophes: Bool = true
    public var nowPlayingLowercaseOutput: Bool = true
    public var nowPlayingIncludeArtist: Bool = true

    // Layout & Appearance
    public var themeMode: KeyboardThemeMode = .systemApple
    public var bottomLeftKey: BottomLeftKeyOption = .emoji
    public var keyPopupPreviewEnabled: Bool = true
    public var hapticStrength: HapticStrength = .light
    public var keyClickSoundEnabled: Bool = false
    public var oneHandedMode: OneHandedMode = .off
    public var dedicatedNumberRowEnabled: Bool = false
    public var heightPreset: KeyboardHeightPreset = .exactApple
    public var showLowercaseKeyLabelsWhenUnshifted: Bool = true
    public var useSystemKeyboardBackground: Bool = true
    public var keyCornerRadius: Double = AppleKeyboardLayout.defaultKeyCornerRadius
    public var keyShadowEnabled: Bool = AppleKeyboardLayout.defaultKeyShadow

    // Snippets
    public var textSnippetsEnabled: Bool = true

    // Behavior (keyboard controller)
    /// Expands your iOS Text Replacement shortcuts ("omw" -> "On my way!") when you press space or punctuation.
    public var expandTextReplacements: Bool = true
    /// Strong emoji matches show up to three emoji in the suggestion bar ("lmao" -> 😂 🤣 💀).
    public var multipleEmojiSuggestions: Bool = true

    // Design & Layout preferences
    public var showSpaceLabel: Bool = true
    public var musicSymbolAlternates: Bool = true
    public var fieldSpecificLayouts: Bool = true

    // Clipboard
    /// The paste chip's × also empties the system clipboard, unless something newer was copied since.
    public var clipboardXClearsSystemClipboard: Bool = true
    /// Remove tracking parameters (utm_*, si, fbclid, …) from links pasted from the chip or history.
    public var stripLinkTrackers: Bool = true

    /// Tapping (, ", ', [, { or ` while text is selected wraps the selection instead of replacing it.
    public var smartSelectionWrappingEnabled: Bool = true
    /// Long-pressing non-accented letter keys pops up quick punctuation/symbols (f→(, g→), h→-, v→", b→!, m→?).
    public var longPressSymbolsOnLetters: Bool = true

    public init() {}

    /// Decodes saved settings while tolerating missing, renamed or retired keys,
    /// so app updates never reset your preferences.
    public static func resilientDecode(from data: Data) -> KeyFlowSettings {
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode(KeyFlowSettings.self, from: data) { return direct }
        guard let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defaultsData = try? JSONEncoder().encode(KeyFlowSettings()),
              var merged = (try? JSONSerialization.jsonObject(with: defaultsData)) as? [String: Any] else {
            return KeyFlowSettings()
        }
        let knownKeys = Set(merged.keys)
        // Fast path: merge every known key at once (1 decode instead of N).
        var bulk = merged
        for (key, value) in saved where knownKeys.contains(key) {
            bulk[key] = value
        }
        if let bulkData = try? JSONSerialization.data(withJSONObject: bulk),
           let bulkDecoded = try? decoder.decode(KeyFlowSettings.self, from: bulkData) {
            return bulkDecoded
        }
        // Per-key fallback only if a saved value has an incompatible type/enum case.
        for (key, value) in saved where knownKeys.contains(key) {
            var candidate = merged
            candidate[key] = value
            if let d = try? JSONSerialization.data(withJSONObject: candidate),
               (try? decoder.decode(KeyFlowSettings.self, from: d)) != nil {
                merged = candidate
            }
        }
        guard let finalData = try? JSONSerialization.data(withJSONObject: merged),
              let result = try? decoder.decode(KeyFlowSettings.self, from: finalData) else {
            return KeyFlowSettings()
        }
        return result
    }
}

public final class KeyFlowSettingsStore: ObservableObject {
    public static let shared = KeyFlowSettingsStore()

    @Published public var settings: KeyFlowSettings {
        didSet {
            guard !isReloading else { return }
            save()
        }
    }

    private let defaults: UserDefaults
    private var isReloading = false

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        self.settings = Self.load(from: defaults)
    }

    public func reload() {
        isReloading = true
        self.settings = Self.load(from: defaults)
        isReloading = false
    }

    public func resetToDefaults() {
        self.settings = KeyFlowSettings()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: KeyFlowConstants.settingsStorageKey)
    }

    private static func load(from defaults: UserDefaults) -> KeyFlowSettings {
        guard let data = defaults.data(forKey: KeyFlowConstants.settingsStorageKey) else {
            return KeyFlowSettings()
        }
        if let direct = try? JSONDecoder().decode(KeyFlowSettings.self, from: data) {
            return direct
        }
        let migrated = KeyFlowSettings.resilientDecode(from: data)
        if let migratedData = try? JSONEncoder().encode(migrated) {
            defaults.set(migratedData, forKey: KeyFlowConstants.settingsStorageKey)
        }
        return migrated
    }
}
