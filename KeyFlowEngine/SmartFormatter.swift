import Foundation

/// Light-touch formatting help: list continuation on Return, and optional suggestions for
/// phone numbers, street addresses and relative dates. Nothing is rewritten without a tap,
/// except list markers, which continue the way they do in Notes.
public enum SmartFormatter {

    // UITextDocumentProxy inserts plain strings, not attributed text. Limit substitutions
    // to known alphabets so Plain never normalizes unrelated symbols or emoji.
    public enum Style: String, CaseIterable {
        case bold = "Bold"
        case italic = "Italic"
        case boldItalic = "Bold Italic"
        case underline = "Underline"
        case strike = "Strike"
        case mono = "Mono"
        case plain = "Plain"

        private var alphabet: UInt32? {
            switch self {
            case .bold: return 0x1D5D4
            case .italic: return 0x1D608
            case .boldItalic: return 0x1D63C
            case .mono: return 0x1D670
            default: return nil
            }
        }

        private static let alphabets = allCases.compactMap(\.alphabet)

        public func apply(to text: String) -> String {
            var result = ""
            for character in text {
                let scalars = character.unicodeScalars
                guard let first = scalars.first, first.properties.isAlphabetic || character.isNumber,
                      scalars.dropFirst().allSatisfy({ $0.value == 0x332 || $0.value == 0x336 }) else {
                    result.append(character)
                    continue
                }
                var base = first.value
                if let start = Self.alphabets.first(where: { ($0..<($0 + 52)).contains(base) }) {
                    let index = base - start
                    base = index < 26 ? 65 + index : 97 + index - 26
                }
                if self == .underline || self == .strike { base = first.value }
                if let alphabet, (65...90).contains(base) || (97...122).contains(base) {
                    base = alphabet + (base < 97 ? base - 65 : base - 97 + 26)
                }
                result.unicodeScalars.append(Unicode.Scalar(base)!)
                if self != .plain {
                    if self == .underline || scalars.contains("\u{332}") { result.append("\u{332}") }
                    if self == .strike || scalars.contains("\u{336}") { result.append("\u{336}") }
                }
            }
            return result
        }
    }

    public enum ReturnAction: Equatable {
        case none
        case continueList(String)
        /// The current line is an empty list item: remove this many characters to end the list.
        case endList(Int)
    }

    public static func returnAction(textBeforeCursor: String) -> ReturnAction {
        let line = String(textBeforeCursor.suffix(200).split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        let chars = Array(line)
        var i = 0
        while i < chars.count, chars[i] == " " { i += 1 }
        let indent = String(chars[..<i])
        guard i < chars.count else { return .none }
        var nextMarker: String
        if "-*•".contains(chars[i]) {
            nextMarker = String(chars[i])
            i += 1
        } else if chars[i].isNumber {
            var num = ""
            while i < chars.count, chars[i].isNumber, num.count < 3 { num.append(chars[i]); i += 1 }
            guard i < chars.count, chars[i] == "." || chars[i] == ")", let n = Int(num) else { return .none }
            nextMarker = "\(n + 1)" + String(chars[i])
            i += 1
        } else {
            return .none
        }
        guard i < chars.count, chars[i] == " " else { return .none }
        let content = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
        if content.isEmpty { return .endList(line.count) }
        return .continueList("\n" + indent + nextMarker + " ")
    }

    private static let addressRegex = try? NSRegularExpression(
        pattern: "(?:^|\\s)(\\d{1,6} (?:[a-z]+ ){1,3}(?:st|street|ave|avenue|rd|road|blvd|boulevard|dr|drive|ln|lane|ct|court|way|pl|place|hwy|highway))$"
    )
    private static let relativeDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }()

    /// A formatted version of what was just typed, offered as a suggestion.
    public static func suggestion(textBeforeCursor: String, now: Date = Date(), calendar: Calendar = .current) -> (replace: String, with: String)? {
        let tail = String(textBeforeCursor.suffix(60))

        // 10-digit phone number
        let digits = String(tail.reversed().prefix(while: { $0.isNumber }).reversed())
        if digits.count == 10 {
            let before = tail.dropLast(10).last
            if before == nil || before!.isWhitespace {
                let d = Array(digits)
                return (digits, "(\(String(d[0..<3]))) \(String(d[3..<6]))-\(String(d[6..<10]))")
            }
        }

        // Street address typed in lowercase
        if let regex = addressRegex,
           let m = regex.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)),
           let r = Range(m.range(at: 1), in: tail) {
            let raw = String(tail[r])
            let formatted = raw.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            return (raw, formatted)
        }

        // "72f", "10 miles": the converted value next to it
        if let c = CommandEngine.conversionOffer(textBeforeCursor: tail) { return c }

        // "in 3 days", "in 2 weeks", "next friday"
        if let (phrase, days) = relativePhrase(tail, now: now, calendar: calendar),
           let date = calendar.date(byAdding: .day, value: days, to: now) {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = "EEE, MMM d"
            return (phrase, f.string(from: date))
        }

        // Relative dates
        let word = String(tail.reversed().prefix(while: { $0.isLetter }).reversed())
        guard !word.isEmpty else { return nil }
        let lower = word.lowercased()
        var offset: Int?
        switch lower {
        case "today": offset = 0
        case "tomorrow": offset = 1
        case "yesterday": offset = -1
        default:
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            if let target = names.firstIndex(of: lower) {
                let current = calendar.component(.weekday, from: now) - 1
                let ahead = (target - current + 7) % 7
                offset = ahead == 0 ? 7 : ahead
            }
        }
        guard let days = offset, let date = calendar.date(byAdding: .day, value: days, to: now) else { return nil }
        if calendar == Calendar.current {
            return (word, relativeDateFormatter.string(from: date))
        }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "EEE, MMM d"
        return (word, f.string(from: date))
    }

    private static let relativePhraseRegex = try? NSRegularExpression(
        pattern: "(?:^|\\s)(in (\\d{1,3}|a) (day|week)s?|next (sunday|monday|tuesday|wednesday|thursday|friday|saturday))$",
        options: .caseInsensitive
    )

    private static func relativePhrase(_ tail: String, now: Date, calendar: Calendar) -> (String, Int)? {
        guard let m = relativePhraseRegex?.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: tail).map { String(tail[$0]) } }
        guard let phrase = group(1) else { return nil }
        if let name = group(4)?.lowercased() {
            // "Next friday" is the one in next week, weeks starting on Monday.
            let names = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
            guard let target = names.firstIndex(of: name) else { return nil }
            let today = (calendar.component(.weekday, from: now) + 5) % 7
            return (phrase, 7 - today + target)
        }
        guard let count = group(2), let unit = group(3)?.lowercased() else { return nil }
        let n = Int(count) ?? 1
        return n == 0 ? nil : (phrase, unit == "week" ? n * 7 : n)
    }

    /// True when the cursor is inside `inline code` or a ``` code block, where autocorrect should stay out of the way.
    public static func isInsideCode(_ textBeforeCursor: String) -> Bool {
        if (textBeforeCursor.components(separatedBy: "```").count - 1) % 2 == 1 { return true }
        let line = textBeforeCursor.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        return line.filter { $0 == "`" }.count % 2 == 1
    }
}
