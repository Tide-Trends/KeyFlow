import Foundation
import UIKit

public enum KeyboardLayer: Equatable {
    case letters
    case numbers
    case symbols
}

public enum ShiftState: Equatable {
    case off
    case shifted
    case capsLock
}

public enum KeyKind: Equatable {
    case character(String)
    case shift
    case backspace
    case layerSwitch(KeyboardLayer, String)
    case emoji
    /// Switches keyboards, on iPhones where iOS shows no globe below the keyboard (those with a Home button).
    case globe
    case space
    case returnKey
}

public struct KeyDefinition: Equatable, Identifiable {
    public let id: String
    public let kind: KeyKind
    public let primaryLabel: String
    public let flickSecondary: String?
    public let row: Int
    public let sublabel: String?
    public let isKeypadKey: Bool
    public let isBorderlessKeypadKey: Bool

    public init(
        id: String,
        kind: KeyKind,
        primaryLabel: String,
        flickSecondary: String? = nil,
        row: Int,
        sublabel: String? = nil,
        isKeypadKey: Bool = false,
        isBorderlessKeypadKey: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.primaryLabel = primaryLabel
        self.flickSecondary = flickSecondary
        self.row = row
        self.sublabel = sublabel
        self.isKeypadKey = isKeypadKey
        self.isBorderlessKeypadKey = isBorderlessKeypadKey
    }

    public var isSpecial: Bool {
        switch kind {
        case .character, .space: return false
        default: return true
        }
    }
}

public struct KeyGeometry: Equatable {
    public let key: KeyDefinition
    public let frame: CGRect
}

public struct KeyboardPalette: Equatable {
    /// `.clear` when iOS's own keyboard backdrop is shown behind the keys.
    public let background: UIColor
    public let regularKeyBackground: UIColor
    public let regularKeyHighlight: UIColor
    public let specialKeyBackground: UIColor
    public let specialKeyHighlight: UIColor
    public let activeShiftBackground: UIColor
    public let activeShiftText: UIColor
    public let keyText: UIColor
    public let secondaryHintText: UIColor
    public let keyShadow: UIColor
    public let topBarSeparator: UIColor
    public let pillBackground: UIColor
    public let accentBlue: UIColor
    public let accentBlueHighlight: UIColor
    public let popupBackground: UIColor
    public let isDark: Bool

    public static func palette(settings: KeyFlowSettings, traitCollection: UITraitCollection) -> KeyboardPalette {
        let mode = settings.themeMode
        if let colors = ColorTheme.of(mode) { return colors.palette }
        let isDark: Bool
        switch mode {
        case .systemApple: isDark = traitCollection.userInterfaceStyle == .dark
        case .alwaysLight: isDark = false
        default: isDark = true
        }
        let systemBackdrop = settings.useSystemKeyboardBackground && mode == .systemApple

        func hex(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }

        if isDark {
            // Measured from Apple's iOS 26 dark keyboard: keys #444443, legends #FFFFFE, background #1F1F1F.
            // Letter and function keys share one color in iOS 26.
            let key = hex(0x444443)
            let bg: UIColor
            if mode == .oledBlack {
                bg = .black
            } else if systemBackdrop {
                bg = .clear
            } else {
                bg = hex(0x1F1F1F)
            }
            return KeyboardPalette(
                background: bg,
                regularKeyBackground: key,
                regularKeyHighlight: hex(0x6E6E6C),
                specialKeyBackground: key,
                specialKeyHighlight: hex(0x6E6E6C),
                // A near-white Shift glared in dark mode; a step lighter than the keys with a filled
                // white arrow reads as "on" without the flash.
                activeShiftBackground: hex(0x5E5E5C),
                activeShiftText: hex(0xFFFFFE),
                keyText: hex(0xFFFFFE),
                secondaryHintText: UIColor(white: 1, alpha: 0.5),
                keyShadow: UIColor(white: 0, alpha: 0.55),
                topBarSeparator: UIColor(white: 1, alpha: 0.16),
                pillBackground: hex(0x333332),
                accentBlue: UIColor(red: 10/255, green: 132/255, blue: 1, alpha: 1),
                accentBlueHighlight: UIColor(red: 0, green: 100/255, blue: 210/255, alpha: 1),
                popupBackground: hex(0x5A5A59),
                isDark: true
            )
        }

        return KeyboardPalette(
            background: systemBackdrop ? .clear : UIColor(red: 209/255, green: 211/255, blue: 217/255, alpha: 1),
            regularKeyBackground: .white,
            regularKeyHighlight: UIColor(red: 0.82, green: 0.83, blue: 0.85, alpha: 1),
            // iOS 26+ light keyboard: function keys are white like the letters (sampled from Apple's keyboard).
            specialKeyBackground: .white,
            specialKeyHighlight: UIColor(red: 0.82, green: 0.83, blue: 0.85, alpha: 1),
            activeShiftBackground: .white,
            activeShiftText: .black,
            keyText: .black,
            secondaryHintText: UIColor(white: 0, alpha: 0.42),
            keyShadow: UIColor(red: 137/255, green: 138/255, blue: 141/255, alpha: 1),
            topBarSeparator: UIColor(white: 0, alpha: 0.14),
            pillBackground: UIColor(white: 1, alpha: 0.7),
            accentBlue: UIColor(red: 0, green: 122/255, blue: 1, alpha: 1),
            accentBlueHighlight: UIColor(red: 0, green: 92/255, blue: 214/255, alpha: 1),
            popupBackground: .white,
            isDark: false
        )
    }
}

/// A colored theme: five colors, everything else follows from them.
struct ColorTheme {
    let background: UInt32, key: UInt32, functionKey: UInt32, text: UInt32, accent: UInt32
    let isDark: Bool

    static func of(_ mode: KeyboardThemeMode) -> ColorTheme? {
        switch mode {
        case .systemApple, .alwaysLight, .alwaysDark, .oledBlack: return nil
        case .midnight: return ColorTheme(background: 0x0E1330, key: 0x2A3263, functionKey: 0x1C2349, text: 0xF2F4FF, accent: 0x5B6CF0, isDark: true)
        case .ocean: return ColorTheme(background: 0x06262F, key: 0x15505F, functionKey: 0x0D3A46, text: 0xEFFBFD, accent: 0x0B84A5, isDark: true)
        case .forest: return ColorTheme(background: 0x10231A, key: 0x2B4D3C, functionKey: 0x1D382B, text: 0xF1FAF4, accent: 0x2E8B57, isDark: true)
        case .ember: return ColorTheme(background: 0x2A1210, key: 0x5A2E28, functionKey: 0x41201C, text: 0xFFF4F0, accent: 0xD1492E, isDark: true)
        case .neon: return ColorTheme(background: 0x0B0713, key: 0x2A1B45, functionKey: 0x1B1130, text: 0xF9F2FF, accent: 0xC026D3, isDark: true)
        case .lavender: return ColorTheme(background: 0xDCD6F2, key: 0xFFFFFF, functionKey: 0xEFEBFB, text: 0x2B2350, accent: 0x6D55C9, isDark: false)
        case .rose: return ColorTheme(background: 0xF3D5DC, key: 0xFFFFFF, functionKey: 0xFBEBEF, text: 0x4A1E2B, accent: 0xC2416B, isDark: false)
        case .sand: return ColorTheme(background: 0xE4DAC6, key: 0xFFFDF8, functionKey: 0xF4EDDF, text: 0x3B3122, accent: 0x9A6A1F, isDark: false)
        }
    }

    var palette: KeyboardPalette {
        func color(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        /// `v` moved `t` of the way towards `to`.
        func mix(_ v: UInt32, _ to: UInt32, _ t: Double) -> UIColor {
            func channel(_ shift: UInt32) -> UInt32 {
                let a = Double((v >> shift) & 0xFF), b = Double((to >> shift) & 0xFF)
                return UInt32((a + (b - a) * t).rounded()) << shift
            }
            return color(channel(16) | channel(8) | channel(0))
        }
        let ink = color(text)
        return KeyboardPalette(
            background: color(background),
            regularKeyBackground: color(key),
            regularKeyHighlight: mix(key, isDark ? text : background, isDark ? 0.25 : 0.7),
            specialKeyBackground: color(functionKey),
            specialKeyHighlight: mix(functionKey, isDark ? text : background, isDark ? 0.25 : 0.7),
            activeShiftBackground: mix(key, isDark ? text : accent, isDark ? 0.2 : 0.2),
            activeShiftText: ink,
            keyText: ink,
            secondaryHintText: ink.withAlphaComponent(0.55),
            keyShadow: mix(background, 0x000000, isDark ? 0.5 : 0.3),
            topBarSeparator: ink.withAlphaComponent(0.16),
            pillBackground: color(functionKey),
            // On dark themes the accent is also text on the background, so it has to stay readable there.
            accentBlue: isDark ? mix(accent, 0xFFFFFF, 0.12) : color(accent),
            accentBlueHighlight: mix(accent, 0x000000, 0.2),
            popupBackground: isDark ? mix(key, text, 0.12) : color(key),
            isDark: isDark
        )
    }
}

public enum AppleKeyboardLayout {
    /// Match the scrolling action controls without changing key heights or row spacing.
    public static let topBarHeight: CGFloat = 32.0
    public static let standardKeysHeightPortrait: CGFloat = 216.0
    public static let standardKeysHeightLandscape: CGFloat = 162.0
    public static let dedicatedNumberRowExtraHeight: CGFloat = 46.0
    // iOS 26 metrics. Spacing and margins are the same on every iPhone; key width follows from the screen.
    public static let horizontalKeySpacing: CGFloat = 6.0
    public static let verticalRowSpacing: CGFloat = 11.0
    public static let landscapeVerticalRowSpacing: CGFloat = 6.0
    public static let sideMargin: CGFloat = 6.5
    public static let keyHeight: CGFloat = 43.0
    /// Plus, Max and Air iPhones (414 pt and wider) and the 375 × 812 pt ones (mini, X, XS, 11 Pro) have taller keys.
    public static let tallKeyHeight: CGFloat = 45.0
    /// Home button iPhones have no system strip below the keyboard, so the bottom row needs its own margin.
    public static let homeButtonBottomPadding: CGFloat = 4.0
    /// Sideways, iOS keeps the keyboard off the edges of notched iPhones only. Others get Apple's inset here.
    public static let landscapeMinInset: CGFloat = 65.0
    // Measured against Apple's keyboard on an iPhone 18 Pro: its rows sit lower, right down to the system's
    // globe row.
    public static let topPadding: CGFloat = 4.5
    public static let bottomPadding: CGFloat = 0.0
    /// Extra room between shift/delete and the letters on the third row.
    public static let edgeGap: CGFloat = 7.7
    /// Shift and delete width in letter-key units.
    public static let edgeKeyUnits: CGFloat = 1.355

    private static let isModernKeyboardStyle = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    /// iOS 26+ uses noticeably rounder, shadowless keys.
    public static let defaultKeyCornerRadius: Double = isModernKeyboardStyle ? 8.0 : 5.0
    public static let defaultKeyShadow: Bool = !isModernKeyboardStyle

    /// Apple's portrait key height for a screen, measured on 375, 402, 420 and 440 pt wide iPhones.
    public static func keyHeight(screen: CGSize) -> CGFloat {
        let short = min(screen.width, screen.height), long = max(screen.width, screen.height)
        return short >= 414 || (short == 375 && long >= 812) ? tallKeyHeight : keyHeight
    }

    public static func totalKeyboardHeight(isLandscape: Bool, screen: CGSize, showsGlobe: Bool = false, settings: KeyFlowSettings) -> CGFloat {
        let keyH = keyHeight(screen: screen)
        let baseKeys = isLandscape ? standardKeysHeightLandscape : topPadding + 3 * (keyH + verticalRowSpacing) + keyH + (showsGlobe ? homeButtonBottomPadding : bottomPadding)
        let bar = settings.showTopMenuBar ? topBarHeight : 0
        let extraRow = settings.dedicatedNumberRowEnabled ? dedicatedNumberRowExtraHeight : 0
        return max(180, baseKeys + bar + extraRow + settings.heightPreset.heightDelta)
    }

    public static let topRowNumbers: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0"
    ]

    public static let allRowsFlickSymbols: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "$", "f": "&", "g": "*",
        "h": "(", "j": ")", "k": ":", "l": "\"",
        "z": "%", "x": "-", "c": "+", "v": "=", "b": "/",
        "n": ";", "m": "'"
    ]

    /// Flicks on letter keys besides the number row: an apostrophe on M.
    public static let letterFlicks: [String: String] = ["m": "'"]

    public static let accentsMap: [String: [String]] = [
        "a": ["a", "à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "e": ["e", "è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["i", "î", "ï", "í", "ī", "į", "ì"],
        "o": ["o", "ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "u": ["u", "û", "ü", "ù", "ú", "ū"],
        "c": ["c", "ç", "ć", "č"],
        "n": ["n", "ñ", "ń"],
        "s": ["s", "ß", "ś", "š"],
        "y": ["y", "ÿ"],
        "z": ["z", "ž", "ź", "ż"],
        "l": ["l", "ł"],
        "0": ["0", "°"],
        "%": ["%", "‰"],
        "=": ["=", "≈", "≠"],
        "/": ["/", "\\"],
        "-": ["-", "–", "—", "•"],
        "$": ["$", "€", "£", "¥", "₩", "¢"],
        "&": ["&", "§"],
        "\"": ["\"", "“", "”", "«", "»", "„"],
        "'": ["'", "‘", "’", "`"],
        "?": ["?", "¿"],
        "!": ["!", "¡"],
        ".": [".", ",", "?", "!", "'", "\"", "…"],
        ",": [",", ".", "?", "!", "'", "\"", ";"]
    ]

    public static let urlDomainAlternates: [String] = [".com", ".net", ".org", ".edu", ".io", ".co"]

    /// Quick punctuation/symbols on long-press for non-accented letter keys so you can type
    /// common symbols without switching to 123. The symbol comes first (default on release).
    public static let letterQuickSymbols: [String: [String]] = [
        "q": ["@", "1", "q"],
        "w": ["#", "2", "w"],
        "r": ["&", "4", "r"],
        "t": ["%", "5", "t"],
        "p": ["0", "?", "p"],
        "d": ["$", "_", "d"],
        "f": ["(", "[", "{", "f"],
        "g": [")", "]", "}", "g"],
        "h": ["-", "—", "h"],
        "j": ["+", "=", "j"],
        "k": [":", ";", "k"],
        "l": ["/", "\\", "l"],
        "x": ["*", "×", "x"],
        "v": ["\"", "'", "`", "v"],
        "b": ["!", "b"],
        "m": ["?", "!", "m"]
    ]

    /// Long-press alternates for a key, respecting field type (URL/email TLDs, phone pad "+"),
    /// musician symbols (♭ on b, ♯ ♮ on #, ° ø on o/0), and optional quick symbols on letter keys.
    public static func accents(
        for key: String,
        keyboardType: UIKeyboardType = .default,
        settings: KeyFlowSettings
    ) -> [String]? {
        if settings.fieldSpecificLayouts {
            if (keyboardType == .URL || keyboardType == .emailAddress), (key == "." || key == ".com") {
                return urlDomainAlternates
            }
            if keyboardType == .phonePad && key == "0" {
                return ["0", "+"]
            }
            if keyboardType == .phonePad && key == "+*#" {
                return ["+", "*", "#"]
            }
        }
        let lower = key.lowercased()
        if settings.musicSymbolAlternates {
            switch lower {
            case "b": return settings.longPressSymbolsOnLetters ? ["!", "♭", "b"] : ["b", "♭"]
            case "#": return ["#", "♯", "♮"]
            case "0": return ["0", "°", "ø"]
            case "o": return (accentsMap["o"] ?? ["o"]) + ["°"]
            default: break
            }
        }
        if let existing = accentsMap[lower] { return existing }
        if settings.longPressSymbolsOnLetters, let syms = letterQuickSymbols[lower] { return syms }
        return nil
    }

    /// True when the active field uses Apple's 3×4 numeric keypad.
    public static func isNumericKeypad(keyboardType: UIKeyboardType, settings: KeyFlowSettings) -> Bool {
        guard settings.fieldSpecificLayouts else { return false }
        switch keyboardType {
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            return true
        default:
            return false
        }
    }

    /// Normalized letter-area coordinates: x spans the top row (0…1), y maps row centers to 0.16 / 0.5 / 0.84.
    public static let normalizedQWERTYCenters: [Character: CGPoint] = {
        var map: [Character: CGPoint] = [:]
        for (i, ch) in "qwertyuiop".enumerated() { map[ch] = CGPoint(x: (CGFloat(i) + 0.5) / 10.0, y: 0.16) }
        for (i, ch) in "asdfghjkl".enumerated() { map[ch] = CGPoint(x: 0.05 + (CGFloat(i) + 0.5) / 10.0, y: 0.50) }
        for (i, ch) in "zxcvbnm".enumerated() { map[ch] = CGPoint(x: 0.15 + (CGFloat(i) + 0.5) / 10.0, y: 0.84) }
        return map
    }()

    public static func rows(
        for layer: KeyboardLayer,
        returnLabel: String = "return",
        keyboardType: UIKeyboardType = .default,
        showsGlobe: Bool = false,
        settings: KeyFlowSettings
    ) -> [[KeyDefinition]] {
        let effectiveType: UIKeyboardType = settings.fieldSpecificLayouts ? keyboardType : .default

        if isNumericKeypad(keyboardType: effectiveType, settings: settings) {
            return numericKeypadRows(for: effectiveType, layer: layer)
        }

        let flickDict = settings.secondarySymbolFlickOnAllRows ? allRowsFlickSymbols : topRowNumbers
        let useFlick = settings.flickNumberDirection != .off
        var result: [[KeyDefinition]] = []

        func letter(_ s: String, row: Int) -> KeyDefinition {
            KeyDefinition(id: "k_\(s)", kind: .character(s), primaryLabel: s, flickSecondary: useFlick ? (flickDict[s] ?? letterFlicks[s]) : nil, row: row)
        }

        var bottom = bottomRow(for: layer, returnLabel: returnLabel, keyboardType: effectiveType, settings: settings)
        if showsGlobe { bottom.insert(KeyDefinition(id: "globe", kind: .globe, primaryLabel: "", row: 3), at: 1) }

        switch layer {
        case .letters:
            if settings.dedicatedNumberRowEnabled {
                result.append("1234567890".map { KeyDefinition(id: "num_\($0)", kind: .character(String($0)), primaryLabel: String($0), row: -1) })
            }
            result.append("qwertyuiop".map { letter(String($0), row: 0) })
            result.append("asdfghjkl".map { letter(String($0), row: 1) })
            var r2 = [KeyDefinition(id: "shift", kind: .shift, primaryLabel: "", row: 2)]
            r2 += "zxcvbnm".map { letter(String($0), row: 2) }
            r2.append(KeyDefinition(id: "backspace", kind: .backspace, primaryLabel: "", row: 2))
            result += [r2, bottom]

        case .numbers:
            result.append("1234567890".map { KeyDefinition(id: "n_\($0)", kind: .character(String($0)), primaryLabel: String($0), row: 0) })
            result.append(["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""].map { KeyDefinition(id: "n_\($0)", kind: .character($0), primaryLabel: $0, row: 1) })
            var r2 = [KeyDefinition(id: "to_symbols", kind: .layerSwitch(.symbols, "#+="), primaryLabel: "#+=", row: 2)]
            r2 += [".", ",", "?", "!", "'"].map { KeyDefinition(id: "n_\($0)", kind: .character($0), primaryLabel: $0, row: 2) }
            r2.append(KeyDefinition(id: "backspace", kind: .backspace, primaryLabel: "", row: 2))
            result += [r2, bottom]

        case .symbols:
            result.append(["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { KeyDefinition(id: "s_\($0)", kind: .character($0), primaryLabel: $0, row: 0) })
            result.append(["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"].map { KeyDefinition(id: "s_\($0)", kind: .character($0), primaryLabel: $0, row: 1) })
            var r2 = [KeyDefinition(id: "to_numbers", kind: .layerSwitch(.numbers, "123"), primaryLabel: "123", row: 2)]
            r2 += [".", ",", "?", "!", "'"].map { KeyDefinition(id: "s_\($0)", kind: .character($0), primaryLabel: $0, row: 2) }
            r2.append(KeyDefinition(id: "backspace", kind: .backspace, primaryLabel: "", row: 2))
            result += [r2, bottom]
        }
        return result
    }

    private static func bottomRow(
        for layer: KeyboardLayer,
        returnLabel: String,
        keyboardType: UIKeyboardType,
        settings: KeyFlowSettings
    ) -> [KeyDefinition] {
        var bottom: [KeyDefinition] = []
        switch layer {
        case .letters:
            bottom.append(KeyDefinition(id: "to_numbers", kind: .layerSwitch(.numbers, "123"), primaryLabel: "123", row: 3))
        case .numbers, .symbols:
            bottom.append(KeyDefinition(id: "to_letters", kind: .layerSwitch(.letters, "ABC"), primaryLabel: "ABC", row: 3))
        }

        if layer == .letters {
            switch keyboardType {
            case .URL:
                bottom.append(KeyDefinition(id: "url_dot", kind: .character("."), primaryLabel: ".", row: 3))
                bottom.append(KeyDefinition(id: "url_slash", kind: .character("/"), primaryLabel: "/", row: 3))
                bottom.append(KeyDefinition(id: "url_dotcom", kind: .character(".com"), primaryLabel: ".com", row: 3))
                bottom.append(KeyDefinition(id: "return", kind: .returnKey, primaryLabel: returnLabel, row: 3))
                return bottom
            case .emailAddress:
                bottom.append(KeyDefinition(id: "space", kind: .space, primaryLabel: "space", row: 3))
                bottom.append(KeyDefinition(id: "email_at", kind: .character("@"), primaryLabel: "@", row: 3))
                bottom.append(KeyDefinition(id: "email_dot", kind: .character("."), primaryLabel: ".", row: 3))
                bottom.append(KeyDefinition(id: "return", kind: .returnKey, primaryLabel: returnLabel, row: 3))
                return bottom
            case .webSearch:
                switch settings.bottomLeftKey {
                case .emoji: bottom.append(KeyDefinition(id: "bottom_left", kind: .emoji, primaryLabel: "", row: 3))
                case .comma: bottom.append(KeyDefinition(id: "bottom_left", kind: .character(","), primaryLabel: ",", row: 3))
                case .period, .hidden: break
                }
                bottom.append(KeyDefinition(id: "space", kind: .space, primaryLabel: "space", row: 3))
                bottom.append(KeyDefinition(id: "search_dot", kind: .character("."), primaryLabel: ".", row: 3))
                bottom.append(KeyDefinition(id: "return", kind: .returnKey, primaryLabel: returnLabel, row: 3))
                return bottom
            case .twitter:
                bottom.append(KeyDefinition(id: "space", kind: .space, primaryLabel: "space", row: 3))
                bottom.append(KeyDefinition(id: "tw_at", kind: .character("@"), primaryLabel: "@", row: 3))
                bottom.append(KeyDefinition(id: "tw_hash", kind: .character("#"), primaryLabel: "#", row: 3))
                bottom.append(KeyDefinition(id: "return", kind: .returnKey, primaryLabel: returnLabel, row: 3))
                return bottom
            default:
                break
            }
        }

        switch settings.bottomLeftKey {
        case .emoji: bottom.append(KeyDefinition(id: "bottom_left", kind: .emoji, primaryLabel: "", row: 3))
        case .comma: bottom.append(KeyDefinition(id: "bottom_left", kind: .character(","), primaryLabel: ",", row: 3))
        case .period: bottom.append(KeyDefinition(id: "bottom_left", kind: .character("."), primaryLabel: ".", row: 3))
        case .hidden: break
        }
        bottom.append(KeyDefinition(id: "space", kind: .space, primaryLabel: "space", row: 3))
        bottom.append(KeyDefinition(id: "return", kind: .returnKey, primaryLabel: returnLabel, row: 3))
        return bottom
    }

    private static func numericKeypadRows(for keyboardType: UIKeyboardType, layer: KeyboardLayer) -> [[KeyDefinition]] {
        func digit(_ d: String, sub: String? = nil, row: Int) -> KeyDefinition {
            KeyDefinition(id: "kp_\(d)", kind: .character(d), primaryLabel: d, row: row, sublabel: sub, isKeypadKey: true)
        }
        let back = KeyDefinition(id: "backspace", kind: .backspace, primaryLabel: "", row: 3, isKeypadKey: true, isBorderlessKeypadKey: true)

        if keyboardType == .phonePad && layer != .letters {
            return [
                [digit("*", row: 0), digit("#", row: 0), digit("+", row: 0)],
                [digit("(", row: 1), digit(")", row: 1), digit("-", row: 1)],
                [digit(",", row: 2), digit(";", row: 2), digit(".", row: 2)],
                [
                    KeyDefinition(id: "kp_digits", kind: .layerSwitch(.letters, "123"), primaryLabel: "123", row: 3, isKeypadKey: true, isBorderlessKeypadKey: true),
                    digit("0", sub: "+", row: 3),
                    back
                ]
            ]
        }

        let showLetters = keyboardType == .phonePad || keyboardType == .numberPad || keyboardType == .asciiCapableNumberPad
        var r3: [KeyDefinition] = []
        switch keyboardType {
        case .decimalPad:
            let sep = Locale.current.decimalSeparator ?? "."
            r3.append(KeyDefinition(id: "kp_dec", kind: .character(sep), primaryLabel: sep, row: 3, isKeypadKey: true, isBorderlessKeypadKey: true))
        case .phonePad:
            r3.append(KeyDefinition(id: "kp_sym", kind: .layerSwitch(.symbols, "+*#"), primaryLabel: "+*#", row: 3, isKeypadKey: true, isBorderlessKeypadKey: true))
        default:
            break
        }
        r3.append(digit("0", sub: keyboardType == .phonePad ? "+" : nil, row: 3))
        r3.append(back)

        return [
            [digit("1", sub: nil, row: 0), digit("2", sub: showLetters ? "ABC" : nil, row: 0), digit("3", sub: showLetters ? "DEF" : nil, row: 0)],
            [digit("4", sub: showLetters ? "GHI" : nil, row: 1), digit("5", sub: showLetters ? "JKL" : nil, row: 1), digit("6", sub: showLetters ? "MNO" : nil, row: 1)],
            [digit("7", sub: showLetters ? "PQRS" : nil, row: 2), digit("8", sub: showLetters ? "TUV" : nil, row: 2), digit("9", sub: showLetters ? "WXYZ" : nil, row: 2)],
            r3
        ]
    }

    /// Lays keys out on Apple's fixed key pitch: every letter key is the same width, the ASDF row is
    /// inset by half a key, Z–M sit centered under it, and shift/delete hug the edges.
    public static func computeKeyGeometries(
        in bounds: CGRect,
        layer: KeyboardLayer,
        returnLabel: String = "return",
        keyboardType: UIKeyboardType = .default,
        safeAreaInsets: UIEdgeInsets = .zero,
        showsGlobe: Bool = false,
        settings: KeyFlowSettings
    ) -> [KeyGeometry] {
        guard bounds.width > 20, bounds.height > 40 else { return [] }

        let isLandscape = bounds.width > 500 || (bounds.height > 0 && bounds.width / bounds.height > 2.4)
        var area = bounds
        let fallback = isLandscape && showsGlobe && bounds.width > 600 ? landscapeMinInset : 0
        let insetLeft = max(safeAreaInsets.left, fallback), insetRight = max(safeAreaInsets.right, fallback)
        if insetLeft > 0 || insetRight > 0 {
            area = CGRect(
                x: bounds.minX + insetLeft,
                y: bounds.minY,
                width: max(120, bounds.width - insetLeft - insetRight),
                height: bounds.height
            )
        }

        switch settings.oneHandedMode {
        case .off: break
        case .left: area = CGRect(x: area.minX, y: area.minY, width: area.width * 0.84, height: area.height)
        case .right:
            let w = area.width * 0.84
            area = CGRect(x: area.maxX - w, y: area.minY, width: w, height: area.height)
        }

        let rowsList = rows(for: layer, returnLabel: returnLabel, keyboardType: keyboardType, showsGlobe: showsGlobe, settings: settings)

        if isNumericKeypad(keyboardType: keyboardType, settings: settings) {
            return computeNumericKeypadGeometries(in: area, rows: rowsList, isLandscape: isLandscape)
        }

        let rowCount = CGFloat(rowsList.count)
        let gap = horizontalKeySpacing
        let vSpacing = isLandscape ? landscapeVerticalRowSpacing : verticalRowSpacing
        let topPad = isLandscape ? 5.0 : topPadding
        let botPad = isLandscape ? 2.0 : (showsGlobe ? homeButtonBottomPadding : bottomPadding)

        let inner = area.width - sideMargin * 2
        let keyW = (inner - 9 * gap) / 10
        let pitch = keyW + gap
        let fitted = (area.height - topPad - botPad - (rowCount - 1) * vSpacing) / rowCount
        let rowH = max(28, min(keyHeight * 1.25, fitted))
        let left = area.minX + sideMargin
        let right = area.maxX - sideMargin
        let edgeKeyW = keyW * edgeKeyUnits

        var out: [KeyGeometry] = []
        for (rowIndex, keys) in rowsList.enumerated() {
            let y = area.minY + topPad + CGFloat(rowIndex) * (rowH + vSpacing)
            func frame(_ x: CGFloat, _ w: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: rowH) }

            let isBottomRow = rowIndex == rowsList.count - 1
            let hasEdgeKeys = keys.first.map { if case .character = $0.kind { return false } else { return true } } ?? false

            if isBottomRow {
                let fnW = keyW * 1.3
                let returnW = pitch * 2.5 - gap
                let fieldPunctW = keyW * 1.1
                let hasSpace = keys.contains { $0.kind == .space }
                var x = left
                var frames: [(KeyDefinition, CGRect)] = []
                if hasSpace {
                    func nonSpaceWidth(_ k: KeyDefinition) -> CGFloat {
                        if k.kind == .returnKey { return returnW }
                        if case .character = k.kind, k.id != "bottom_left" { return fieldPunctW }
                        return fnW
                    }
                    let fixedWidth = keys.filter { $0.kind != .space }.reduce(CGFloat(0)) { $0 + nonSpaceWidth($1) }
                    let spaceW = max(keyW * 2, inner - fixedWidth - CGFloat(keys.count - 1) * gap)
                    for k in keys {
                        let w = k.kind == .space ? spaceW : nonSpaceWidth(k)
                        frames.append((k, frame(x, w)))
                        x += w + gap
                    }
                } else {
                    // URL bottom row: [123, ".", "/", ".com", return]
                    let remaining = max(keyW * 3, inner - fnW * (showsGlobe ? 2 : 1) - returnW - CGFloat(keys.count - 1) * gap)
                    for k in keys {
                        let w: CGFloat
                        switch k.kind {
                        case .returnKey: w = returnW
                        case .layerSwitch, .globe: w = fnW
                        case .character(let ch) where ch.count > 1: w = remaining * 0.46
                        default: w = remaining * 0.27
                        }
                        frames.append((k, frame(x, w)))
                        x += w + gap
                    }
                }
                out += frames.map { KeyGeometry(key: $0.0, frame: $0.1) }
            } else if hasEdgeKeys && keys.count >= 3 {
                let middle = Array(keys.dropFirst().dropLast())
                out.append(KeyGeometry(key: keys[0], frame: frame(left, edgeKeyW)))
                out.append(KeyGeometry(key: keys[keys.count - 1], frame: frame(right - edgeKeyW, edgeKeyW)))
                if layer == .letters {
                    // Z–M: standard width, centered.
                    let total = CGFloat(middle.count) * pitch - gap
                    var x = left + (inner - total) / 2
                    for k in middle {
                        out.append(KeyGeometry(key: k, frame: frame(x, keyW)))
                        x += pitch
                    }
                } else {
                    // Punctuation row: wider keys filling the space between the edge keys.
                    let spanLeft = left + edgeKeyW + gap + edgeGap
                    let span = (right - edgeKeyW - gap - edgeGap) - spanLeft
                    let w = (span - CGFloat(middle.count - 1) * gap) / CGFloat(middle.count)
                    var x = spanLeft
                    for k in middle {
                        out.append(KeyGeometry(key: k, frame: frame(x, w)))
                        x += w + gap
                    }
                }
            } else {
                let total = CGFloat(keys.count) * pitch - gap
                var x = left + (inner - total) / 2
                for k in keys {
                    out.append(KeyGeometry(key: k, frame: frame(x, keyW)))
                    x += pitch
                }
            }
        }
        return out
    }

    private static func computeNumericKeypadGeometries(
        in area: CGRect,
        rows: [[KeyDefinition]],
        isLandscape: Bool
    ) -> [KeyGeometry] {
        let hGap: CGFloat = 6.0
        let vGap: CGFloat = isLandscape ? 5.0 : 7.0
        let sidePad: CGFloat = 6.0
        let topPad: CGFloat = isLandscape ? 5.0 : 6.0
        let botPad: CGFloat = isLandscape ? 2.0 : 3.0
        let inner = area.width - sidePad * 2
        let colW = (inner - 2 * hGap) / 3
        let rowCount = CGFloat(rows.count)
        let rowH = max(28, (area.height - topPad - botPad - (rowCount - 1) * vGap) / rowCount)

        var out: [KeyGeometry] = []
        for (rowIndex, keys) in rows.enumerated() {
            let y = area.minY + topPad + CGFloat(rowIndex) * (rowH + vGap)
            if keys.count == 2 {
                // Bottom row with empty left cell (numberPad / asciiCapableNumberPad): center = 0, right = backspace.
                let xCenter = area.minX + sidePad + colW + hGap
                let xRight = area.minX + sidePad + 2 * (colW + hGap)
                out.append(KeyGeometry(key: keys[0], frame: CGRect(x: xCenter, y: y, width: colW, height: rowH)))
                out.append(KeyGeometry(key: keys[1], frame: CGRect(x: xRight, y: y, width: colW, height: rowH)))
            } else {
                for (colIndex, key) in keys.enumerated() {
                    let x = area.minX + sidePad + CGFloat(colIndex) * (colW + hGap)
                    out.append(KeyGeometry(key: key, frame: CGRect(x: x, y: y, width: colW, height: rowH)))
                }
            }
        }
        return out
    }

    public static func returnKeyLabel(for type: UIReturnKeyType) -> String {
        switch type {
        case .go: return "go"
        case .google, .search, .yahoo: return "search"
        case .join: return "join"
        case .next: return "next"
        case .route: return "route"
        case .send: return "send"
        case .done: return "done"
        case .emergencyCall: return "call"
        case .continue: return "continue"
        default: return "return"
        }
    }

    public static func isActionReturnKey(_ label: String) -> Bool {
        ["search", "go", "send", "done", "join", "route", "continue"].contains(label.lowercased())
    }
}
