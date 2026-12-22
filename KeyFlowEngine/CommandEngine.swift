import Foundation

/// Slash commands typed inline:
/// `/calc 75x1.07`, `/convert 60mph kph`, `/tip 85 20% 4`, `/date` (or `/date +3` / `/date +2w`),
/// `/time`, `/pass 16`, `/uuid`, `/len`, `/shrug`, `/tableflip`, `/check`, `/coin`, `/roll 20`.
public enum CommandEngine {

    public struct Result: Equatable {
        public let commandText: String
        public let output: String
    }

    /// One entry of the menu shown while typing "/".
    public struct Command: Equatable {
        public let name: String
        public let example: String
        public let symbol: String
        public let takesArgument: Bool
        /// What picking it types: commands that need something get a space to type it after.
        public var completion: String { "/" + name + (takesArgument ? " " : "") }
    }

    public static let commands: [Command] = [
        Command(name: "calc", example: "calc 75x1.07", symbol: "plus.forwardslash.minus", takesArgument: true),
        Command(name: "tip", example: "tip 85 20% 4", symbol: "dollarsign.circle", takesArgument: true),
        Command(name: "convert", example: "convert 60mph kph", symbol: "arrow.left.arrow.right", takesArgument: true),
        Command(name: "date", example: "date", symbol: "calendar", takesArgument: false),
        Command(name: "until", example: "until dec 25", symbol: "hourglass", takesArgument: true),
        Command(name: "time", example: "time", symbol: "clock", takesArgument: false),
        Command(name: "in", example: "in tokyo", symbol: "globe", takesArgument: true),
        Command(name: "pick", example: "pick pizza, tacos", symbol: "shuffle", takesArgument: true),
        Command(name: "pass", example: "password", symbol: "key", takesArgument: false),
        Command(name: "roll", example: "roll", symbol: "dice", takesArgument: false),
        Command(name: "coin", example: "coin", symbol: "circle.lefthalf.filled", takesArgument: false),
        Command(name: "shrug", example: "shrug", symbol: "face.smiling", takesArgument: false),
        Command(name: "lenny", example: "lenny", symbol: "face.smiling.inverse", takesArgument: false),
        Command(name: "flip", example: "flip", symbol: "table.furniture", takesArgument: false),
        Command(name: "len", example: "len", symbol: "textformat.123", takesArgument: false),
        Command(name: "uuid", example: "uuid", symbol: "number", takesArgument: false)
    ]

    /// The slash command being typed right before the caret ("/", "/ti"), with no argument yet.
    public static func partialCommand(textBeforeCursor: String) -> String? {
        let token = String(textBeforeCursor.suffix(16).reversed().prefix(while: { !$0.isWhitespace }).reversed())
        guard token.first == "/", token.dropFirst().allSatisfy({ $0.isLetter }) else { return nil }
        return token
    }

    public static func menu(for partial: String) -> [Command] {
        let typed = partial.dropFirst().lowercased()
        return commands.filter { $0.name.hasPrefix(typed) }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f
    }()

    public static func evaluate(textBeforeCursor: String, now: Date = Date()) -> Result? {
        let tail = String(textBeforeCursor.suffix(80))
        guard let slash = tail.lastIndex(of: "/") else { return nil }
        if slash != tail.startIndex, !tail[tail.index(before: slash)].isWhitespace { return nil }
        let cmd = String(tail[slash...])
        let parts = cmd.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        guard let name = parts.first?.lowercased() else { return nil }
        let arg = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        let out: String?
        switch name {
        case "calc", "c":
            out = calc(arg).map(format)
        case "convert", "conv":
            out = convert(arg)
        case "tip":
            out = tip(arg)
        case "date":
            out = formatDate(arg: arg, now: now)
        case "time":
            out = timeFormatter.string(from: now)
        case "pass", "pw":
            let len = Int(arg) ?? 16
            out = generatePassword(length: max(8, min(32, len)))
        case "uuid":
            out = UUID().uuidString.lowercased()
        case "shrug":
            out = "¯\\_(ツ)_/¯"
        case "tableflip", "flip":
            out = "(╯°□°)╯︵ ┻━┻"
        case "lenny":
            out = "( ͡° ͜ʖ ͡°)"
        case "until":
            out = until(arg, now: now)
        case "in":
            out = cityTime(arg, now: now)
        case "pick":
            let options = arg.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            out = options.count >= 2 ? options.randomElement() : nil
        case "check":
            out = "✓"
        case "len", "count":
            let beforeCmd = String(textBeforeCursor.dropLast(cmd.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let words = beforeCmd.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            out = "\(words) \(words == 1 ? "word" : "words") · \(beforeCmd.count) chars"
        case "coin":
            out = Bool.random() ? "Heads" : "Tails"
        case "roll":
            let sides = max(2, min(1000, Int(arg) ?? 6))
            out = "\(Int.random(in: 1...sides))"
        default:
            out = nil
        }
        return out.map { Result(commandText: cmd, output: $0) }
    }

    /// Evaluates inline math or quick unit conversion the instant the user types `=`, with no slash prefix:
    /// e.g. `75*1.07=` -> `80.25`, `(120+30)/3=` -> `50`, `72f=` -> `22.22°C`, `60mph=` -> `96.56 kph`.
    public static func evaluateInlineEquals(textBeforeCursor: String) -> Result? {
        guard textBeforeCursor.hasSuffix("=") else { return nil }
        // Don't trigger on "==" or "!=" or "<=" or ">=" in code.
        let withoutEq = textBeforeCursor.dropLast()
        if let prev = withoutEq.last, "=!<>".contains(prev) { return nil }

        let tail = String(withoutEq.suffix(48))
        let trimmedTail = tail.trimmingCharacters(in: .whitespaces)
        guard !trimmedTail.isEmpty else { return nil }

        // 1. Check inline unit conversion on the trailing token ("72f=", "60mph=", "180lbs=").
        let lastToken = String(trimmedTail.reversed().prefix(while: { !$0.isWhitespace }).reversed())
        if let unitOut = quickConvertSingleUnit(lastToken) {
            let span = String(tail.dropFirst(tail.count - lastToken.count)) + "="
            return Result(commandText: span, output: unitOut)
        }

        // 2. Scan backwards for a valid arithmetic expression containing at least one operator.
        let allowed = Set("0123456789.+-*/x×÷^%() ,")
        var exprRev: [Character] = []
        for ch in tail.reversed() {
            if allowed.contains(ch) {
                exprRev.append(ch)
            } else {
                break
            }
        }
        let rawExpr = String(exprRev.reversed())
        let trimmedExpr = rawExpr.trimmingCharacters(in: .whitespaces)
        // Must start with a digit, '(', or '-' and contain an operator so bare "5=" never triggers.
        guard let first = trimmedExpr.first, first.isNumber || first == "(" || first == "-",
              trimmedExpr.contains(where: { "+-*/x×÷^%".contains($0) }),
              trimmedExpr.dropFirst().contains(where: { "+-*/x×÷^%".contains($0) }),
              let value = calc(trimmedExpr), value.isFinite else {
            return nil
        }
        return Result(commandText: trimmedExpr + "=", output: format(value))
    }

    private static let defaultUnitPairs: [String: String] = [
        "f": "c", "c": "f",
        "mph": "kph", "kph": "mph", "kmh": "mph",
        "mi": "km", "miles": "km", "km": "mi",
        "lb": "kg", "lbs": "kg", "kg": "lbs",
        "oz": "g", "g": "oz",
        "ft": "m", "feet": "m", "m": "ft",
        "in": "cm", "inch": "cm", "inches": "cm", "cm": "in",
        "gal": "l", "l": "gal", "gb": "mb", "tb": "gb"
    ]

    private static func quickConvertSingleUnit(_ token: String) -> String? {
        let lower = token.lowercased()
        var num = ""
        var rest = Substring(lower)
        while let c = rest.first, c.isNumber || c == "." || c == "-" { num.append(c); rest.removeFirst() }
        let unit = String(rest)
        guard !num.isEmpty, Double(num) != nil, let target = defaultUnitPairs[unit] else { return nil }
        return convert("\(num)\(unit) \(target)")
    }

    static func format(_ v: Double) -> String {
        guard v.isFinite else { return "error" }
        var s = String(format: "%.2f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    /// `/until dec 25` -> "4 days until Dec 25". Always the next time that date comes round.
    static func until(_ arg: String, now: Date, calendar: Calendar = .current) -> String? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let holidays = ["christmas": (12, 25), "xmas": (12, 25), "halloween": (10, 31), "new year": (1, 1), "new years": (1, 1), "valentines": (2, 14)]
        let text = arg.lowercased().replacingOccurrences(of: "'", with: "")
        let month: Int, day: Int
        if let h = holidays[text] {
            (month, day) = h
        } else {
            let parts = text.split(whereSeparator: { $0 == " " || $0 == "/" }).map(String.init)
            guard parts.count == 2 else { return nil }
            func number(_ s: String) -> Int? { Int(s.prefix(while: \.isNumber)) }
            func monthNumber(_ s: String) -> Int? { s.count >= 3 ? months.firstIndex(of: String(s.prefix(3))).map { $0 + 1 } : nil }
            if let m = monthNumber(parts[0]), let d = number(parts[1]) { (month, day) = (m, d) }
            else if let d = number(parts[0]), let m = monthNumber(parts[1]) { (month, day) = (m, d) }
            else if let m = Int(parts[0]), let d = Int(parts[1]) { (month, day) = (m, d) }
            else { return nil }
        }
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let today = calendar.startOfDay(for: now)
        let year = calendar.component(.year, from: today)
        // Up to 8 years ahead, so Feb 29 finds its leap year; dates that don't exist never match.
        for y in year...(year + 8) {
            guard let date = calendar.date(from: DateComponents(year: y, month: month, day: day)),
                  calendar.component(.day, from: date) == day, date >= today,
                  let days = calendar.dateComponents([.day], from: today, to: date).day else { continue }
            let label = months[month - 1].capitalized + " \(day)"
            return days == 0 ? "\(label) is today" : "\(days) \(days == 1 ? "day" : "days") until \(label)"
        }
        return nil
    }

    private static let cityAliases: [String: String] = [
        "nyc": "America/New_York", "boston": "America/New_York", "miami": "America/New_York", "atlanta": "America/New_York",
        "la": "America/Los_Angeles", "sf": "America/Los_Angeles", "san francisco": "America/Los_Angeles",
        "seattle": "America/Los_Angeles", "las vegas": "America/Los_Angeles", "dallas": "America/Chicago",
        "houston": "America/Chicago", "austin": "America/Chicago", "nashville": "America/Chicago",
        "hawaii": "Pacific/Honolulu", "uk": "Europe/London", "japan": "Asia/Tokyo", "china": "Asia/Shanghai",
        "beijing": "Asia/Shanghai", "india": "Asia/Kolkata", "delhi": "Asia/Kolkata", "mumbai": "Asia/Kolkata",
        "korea": "Asia/Seoul", "germany": "Europe/Berlin", "france": "Europe/Paris", "spain": "Europe/Madrid",
        "italy": "Europe/Rome", "utc": "UTC", "gmt": "UTC"
    ]
    private static let cityZones: [String: String] = {
        var out: [String: String] = [:]
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let city = id.split(separator: "/").last else { continue }
            out[city.replacingOccurrences(of: "_", with: " ").lowercased()] = id
        }
        return out.merging(cityAliases) { _, alias in alias }
    }()

    /// `/in tokyo` -> "3:05 PM in Tokyo", with the weekday when it isn't today there.
    static func cityTime(_ arg: String, now: Date, here: TimeZone = .current) -> String? {
        let name = arg.lowercased()
        guard !name.isEmpty, let id = cityZones[name], let zone = TimeZone(identifier: id) else { return nil }
        let f = DateFormatter()
        f.timeZone = zone
        f.dateStyle = .none
        f.timeStyle = .short
        var there = Calendar(identifier: .gregorian), local = there
        there.timeZone = zone
        local.timeZone = here
        var text = f.string(from: now)
        if there.component(.weekday, from: now) != local.component(.weekday, from: now) {
            f.dateFormat = "EEE"
            text += " " + f.string(from: now)
        }
        return text + " in " + (name.count <= 3 ? name.uppercased() : name.capitalized)
    }

    /// "72f" -> "72°F (22°C)", "10 miles" -> "10 miles (16.1 km)": offered while typing, for units
    /// that can't be mistaken for words.
    public static func conversionOffer(textBeforeCursor: String) -> (replace: String, with: String)? {
        let tokens = textBeforeCursor.suffix(24).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard let last = tokens.last, !last.isEmpty else { return nil }
        var number = last.prefix(while: { $0.isNumber || $0 == "." })
        var unit = String(last.dropFirst(number.count))
        var typed = last
        if number.isEmpty, tokens.count >= 2 {
            number = Substring(tokens[tokens.count - 2])
            unit = last
            typed = number + " " + last
        }
        guard let value = Double(number), number.first?.isNumber == true, number.last != ".", value > 0 else { return nil }
        let lower = unit.lowercased()
        if lower == "f" || lower == "°f", typed == last {
            return (typed, "\(number)°F (\(Int(((value - 32) * 5 / 9).rounded()))°C)")
        }
        let targets = ["miles": "km", "mile": "km", "km": "miles", "mph": "km/h", "kmh": "mph", "kph": "mph",
                       "lbs": "kg", "lb": "kg", "kg": "lbs"]
        guard let to = targets[lower], let a = units[lower], let b = units[to] else { return nil }
        let converted = value * a.factor / b.factor
        return (typed, "\(typed) (\(format((converted * 10).rounded() / 10)) \(to))")
    }

    private static func formatDate(arg: String, now: Date) -> String? {
        if arg.isEmpty { return dateFormatter.string(from: now) }
        let lower = arg.lowercased()
        var numStr = lower
        var multiplier = 1
        if lower.hasSuffix("w") { multiplier = 7; numStr = String(lower.dropLast()) }
        else if lower.hasSuffix("d") { numStr = String(lower.dropLast()) }
        guard let offset = Int(numStr), abs(offset) <= 3650,
              let shifted = Calendar.current.date(byAdding: .day, value: offset * multiplier, to: now) else {
            return nil
        }
        return dateFormatter.string(from: shifted)
    }

    /// `/tip 85 20%` -> "$102.00 (tip $17.00)"
    /// `/tip 85 20% 4` -> "$102.00 ($25.50/ea)"
    static func tip(_ input: String) -> String? {
        let tokens = input.split(separator: " ").map { String($0).replacingOccurrences(of: "$", with: "") }
        guard !tokens.isEmpty, let bill = Double(tokens[0]), bill > 0 else { return nil }
        let pctStr = tokens.count >= 2 ? tokens[1].replacingOccurrences(of: "%", with: "") : "20"
        guard let pct = Double(pctStr), pct >= 0, pct <= 200 else { return nil }
        let tipAmt = bill * pct / 100.0
        let total = bill + tipAmt
        if tokens.count >= 3, let people = Int(tokens[2]), people > 1 {
            let each = total / Double(people)
            return String(format: "$%.2f ($%.2f/ea)", total, each)
        }
        return String(format: "$%.2f (tip $%.2f)", total, tipAmt)
    }

    static func generatePassword(length: Int) -> String {
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let digits = Array("23456789")
        let symbols = Array("!@#$%&*-_?")
        let all = lower + upper + digits + symbols
        var chars: [Character] = [
            lower.randomElement()!,
            upper.randomElement()!,
            digits.randomElement()!,
            symbols.randomElement()!
        ]
        while chars.count < length {
            chars.append(all.randomElement()!)
        }
        chars.shuffle()
        return String(chars)
    }

    // MARK: Calculator (recursive descent: + - * / ^ % and parentheses)

    static func calc(_ input: String) -> Double? {
        let cleaned = input.lowercased()
            .replacingOccurrences(of: "x", with: "*").replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: ",", with: "")
            .filter { !$0.isWhitespace }
        guard !cleaned.isEmpty else { return nil }
        var chars = Array(cleaned)[...]
        guard let v = expr(&chars), chars.isEmpty else { return nil }
        return v
    }

    private static func expr(_ s: inout ArraySlice<Character>) -> Double? {
        guard var v = term(&s) else { return nil }
        while let op = s.first, op == "+" || op == "-" {
            s.removeFirst()
            guard let r = term(&s) else { return nil }
            v = op == "+" ? v + r : v - r
        }
        return v
    }

    private static func term(_ s: inout ArraySlice<Character>) -> Double? {
        guard var v = power(&s) else { return nil }
        while let op = s.first, op == "*" || op == "/" {
            s.removeFirst()
            guard let r = power(&s) else { return nil }
            v = op == "*" ? v * r : v / r
        }
        return v
    }

    private static func power(_ s: inout ArraySlice<Character>) -> Double? {
        guard let base = unary(&s) else { return nil }
        if s.first == "^" {
            s.removeFirst()
            guard let e = power(&s) else { return nil }
            return pow(base, e)
        }
        return base
    }

    private static func unary(_ s: inout ArraySlice<Character>) -> Double? {
        if s.first == "-" { s.removeFirst(); return unary(&s).map { -$0 } }
        var v: Double
        if s.first == "(" {
            s.removeFirst()
            guard let inner = expr(&s), s.first == ")" else { return nil }
            s.removeFirst()
            v = inner
        } else {
            var num = ""
            while let c = s.first, c.isNumber || c == "." { num.append(c); s.removeFirst() }
            guard let parsed = Double(num) else { return nil }
            v = parsed
        }
        if s.first == "%" { s.removeFirst(); v /= 100 }
        return v
    }

    // MARK: Unit conversion

    private static let units: [String: (kind: Int, factor: Double)] = [
        "mm": (0, 0.001), "cm": (0, 0.01), "m": (0, 1), "km": (0, 1000), "in": (0, 0.0254), "inch": (0, 0.0254),
        "inches": (0, 0.0254), "ft": (0, 0.3048), "feet": (0, 0.3048), "yd": (0, 0.9144), "mi": (0, 1609.344),
        "mile": (0, 1609.344), "miles": (0, 1609.344),
        "g": (1, 0.001), "kg": (1, 1), "oz": (1, 0.0283495), "lb": (1, 0.453592), "lbs": (1, 0.453592),
        "mph": (2, 0.44704), "kph": (2, 0.2777778), "kmh": (2, 0.2777778), "km/h": (2, 0.2777778), "mps": (2, 1),
        "knots": (2, 0.514444),
        "ml": (3, 0.001), "l": (3, 1), "tsp": (3, 0.00492892), "tbsp": (3, 0.0147868), "cup": (3, 0.236588),
        "cups": (3, 0.236588), "floz": (3, 0.0295735), "pt": (3, 0.473176), "qt": (3, 0.946353), "gal": (3, 3.78541),
        // Data size (base: MB)
        "kb": (4, 1.0 / 1024.0), "mb": (4, 1), "gb": (4, 1024), "tb": (4, 1_048_576),
        // Time (base: seconds)
        "s": (5, 1), "sec": (5, 1), "min": (5, 60), "mins": (5, 60), "hr": (5, 3600), "hrs": (5, 3600), "day": (5, 86400), "days": (5, 86400)
    ]

    static func convert(_ input: String) -> String? {
        var number = ""
        var rest = Substring(input.lowercased())
        while let c = rest.first, c.isNumber || c == "." || c == "-" { number.append(c); rest.removeFirst() }
        let words = rest.split(separator: " ").map(String.init).filter { $0 != "to" && $0 != "in" || $0 == "in" && rest.split(separator: " ").count == 2 }
        guard let value = Double(number), words.count == 2 else { return nil }
        let from = words[0], to = words[1]
        let temps = ["c", "f", "k"]
        if temps.contains(from), temps.contains(to) {
            let celsius = from == "c" ? value : (from == "f" ? (value - 32) * 5 / 9 : value - 273.15)
            let out = to == "c" ? celsius : (to == "f" ? celsius * 9 / 5 + 32 : celsius + 273.15)
            return "\(format(out))°\(to.uppercased())"
        }
        guard let a = units[from], let b = units[to], a.kind == b.kind else { return nil }
        return "\(format(value * a.factor / b.factor)) \(to)"
    }
}
