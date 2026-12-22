import XCTest
import UIKit
@testable import KeyFlowEngine

final class CommandMenuTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    /// Monday, December 21, 2026, 15:00 UTC.
    private var now: Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 15))! }

    func testMenuOnlyForASlashAtTheStartOfAWord() {
        XCTAssertEqual(CommandEngine.partialCommand(textBeforeCursor: "/"), "/")
        XCTAssertEqual(CommandEngine.partialCommand(textBeforeCursor: "hey /ti"), "/ti")
        for text in ["", "and/or", "hey", "/tip ", "https://", "1/2", "/2"] {
            XCTAssertNil(CommandEngine.partialCommand(textBeforeCursor: text), text)
        }
        XCTAssertEqual(CommandEngine.menu(for: "/ti").map(\.name), ["tip", "time"])
        XCTAssertEqual(CommandEngine.menu(for: "/").count, CommandEngine.commands.count)
        XCTAssertTrue(CommandEngine.menu(for: "/zz").isEmpty)
    }

    /// Everything in the menu does something: complete commands run, the others run as in the example.
    func testEveryMenuCommandWorks() {
        for c in CommandEngine.commands {
            let text = c.takesArgument ? "/" + c.example : c.completion
            XCTAssertNotNil(CommandEngine.evaluate(textBeforeCursor: (c.name == "len" ? "some words " : "") + text), text)
        }
    }

    func testUntil() {
        XCTAssertEqual(CommandEngine.until("dec 25", now: now, calendar: utc), "4 days until Dec 25")
        XCTAssertEqual(CommandEngine.until("25 december", now: now, calendar: utc), "4 days until Dec 25")
        XCTAssertEqual(CommandEngine.until("12/22", now: now, calendar: utc), "1 day until Dec 22")
        XCTAssertEqual(CommandEngine.until("dec 21", now: now, calendar: utc), "Dec 21 is today")
        XCTAssertEqual(CommandEngine.until("new year", now: now, calendar: utc), "11 days until Jan 1")
        XCTAssertEqual(CommandEngine.until("feb 29", now: now, calendar: utc), "435 days until Feb 29")
        for bad in ["", "feb 30", "13/45", "soon", "de 5"] { XCTAssertNil(CommandEngine.until(bad, now: now, calendar: utc), bad) }
    }

    func testCityTime() {
        let here = TimeZone(identifier: "UTC")!
        let tokyo = CommandEngine.cityTime("tokyo", now: now, here: here)
        XCTAssertTrue(tokyo?.contains("Tue") == true && tokyo?.hasSuffix("in Tokyo") == true, tokyo ?? "nil")
        XCTAssertTrue(CommandEngine.cityTime("nyc", now: now, here: here)?.hasSuffix("in NYC") == true)
        XCTAssertNil(CommandEngine.cityTime("nowhereville", now: now))
    }

    func testPickChoosesOneOfTheOptions() {
        let out = CommandEngine.evaluate(textBeforeCursor: "/pick pizza, tacos")?.output
        XCTAssertTrue(["pizza", "tacos"].contains(out))
        XCTAssertNil(CommandEngine.evaluate(textBeforeCursor: "/pick pizza"))
    }

    func testConversionOffers() {
        func offer(_ s: String) -> String? { SmartFormatter.suggestion(textBeforeCursor: s, now: now, calendar: utc)?.with }
        XCTAssertEqual(offer("it's 72f"), "72°F (22°C)")
        XCTAssertEqual(offer("ran 10 miles"), "10 miles (16.1 km)")
        XCTAssertEqual(offer("180lbs"), "180lbs (81.6 kg)")
        for text in ["i ran miles", "10 cats", "f", "plan b", "call me in 5", "5.f", "2 in"] { XCTAssertNil(offer(text), text) }
    }

    func testDatePhrases() {
        func offer(_ s: String) -> [String]? {
            SmartFormatter.suggestion(textBeforeCursor: s, now: now, calendar: utc).map { [$0.replace, $0.with] }
        }
        XCTAssertEqual(offer("see you in 3 days"), ["in 3 days", "Thu, Dec 24"])
        XCTAssertEqual(offer("back in a week"), ["in a week", "Mon, Dec 28"])
        XCTAssertEqual(offer("Next Friday"), ["Next Friday", "Fri, Jan 1"])
        XCTAssertEqual(offer("on friday"), ["friday", "Fri, Dec 25"])
        XCTAssertNil(offer("for 3 days"))
    }

    func testRepliesAreParsed() {
        XCTAssertEqual(LocalAIEngine.parseReplies("1. Sounds good!\n2) \"On my way\"\n\n- Can't tonight, sorry\nextra"),
                       ["Sounds good!", "On my way", "Can't tonight, sorry"])
        XCTAssertEqual(LocalAIEngine.parseReplies("7 works for me\n7 works for me"), ["7 works for me"])
        XCTAssertTrue(LocalAIEngine.parseReplies("").isEmpty)
    }

    func testTranslatingTextAlreadyInTheLanguageGoesToEnglish() {
        XCTAssertEqual(AIWritingAction.translationTarget(for: "nos vemos mañana en la oficina", chosen: .spanish), .english)
        XCTAssertEqual(AIWritingAction.translationTarget(for: "running late, be there in ten minutes", chosen: .spanish), .spanish)
        XCTAssertEqual(AIWritingAction.translationTarget(for: "nos vemos mañana en la oficina", chosen: .french), .french)
    }

    /// Runs the real on-device model where there is one.
    func testRealModelRepliesAndTranslation() async throws {
        let engine = LocalAIEngine.shared
        try XCTSkipUnless(engine.isAppleIntelligenceAvailable, "No Apple Intelligence here")
        var settings = KeyFlowSettings()
        settings.aiEnabled = true
        for message in ["hey are you still coming to dinner tonight?", "I got the job!!"] {
            let replies = await engine.replies(to: message, settings: settings)
            print("REPLIES", message, replies)
            XCTAssertGreaterThanOrEqual(replies.count, 2)
        }
        let translated = await engine.perform(action: .translate, on: "nos vemos mañana en la oficina", settings: settings)
        print("TRANSLATED", translated?.text ?? "nil")
        XCTAssertTrue(translated?.text.lowercased().contains("tomorrow") == true)
    }

    func testStatsSpeedStreakAndOldData() throws {
        let name = "stats-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        // What earlier versions saved.
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: noon)!
        let old = "{\"\(f.string(from: yesterday))\":{\"words\":500,\"corrected\":3,\"undone\":1,\"swiped\":2}}"
        defaults.set(Data(old.utf8), forKey: "keyflow.usagestats.v1")
        let stats = UsageStatsStore(defaults: defaults)
        XCTAssertEqual(stats.streak(endingOn: noon), 1)
        for i in 0..<31 { stats.record(.word, on: noon.addingTimeInterval(Double(i) * 1.5)) }
        stats.record(.word, on: noon.addingTimeInterval(600))
        XCTAssertEqual(stats.streak(endingOn: noon), 2)
        XCTAssertEqual(stats.bestDay, 500)
        XCTAssertEqual(stats.lastWeek(endingOn: noon).words, 532)
        XCTAssertEqual(stats.lastWeek(endingOn: noon).wordsPerMinute, 40)
        XCTAssertEqual(stats.recentDays(3, endingOn: noon).map(\.day.words), [0, 500, 32])
    }

    /// Letters, the return key and links stay readable in every theme.
    func testThemesAreReadable() {
        func luminance(_ c: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            func lin(_ v: CGFloat) -> Double { v <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        func contrast(_ a: UIColor, _ b: UIColor) -> Double {
            let x = luminance(a), y = luminance(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for mode in KeyboardThemeMode.allCases {
            guard let p = ColorTheme.of(mode)?.palette else { continue }
            for key in [p.regularKeyBackground, p.specialKeyBackground, p.activeShiftBackground, p.popupBackground, p.background] {
                XCTAssertGreaterThan(contrast(p.keyText, key), 4.5, mode.rawValue)
            }
            XCTAssertGreaterThan(contrast(.white, p.accentBlue), 3, mode.rawValue)
            XCTAssertGreaterThan(contrast(p.accentBlue, p.background), 3, mode.rawValue)
        }
    }
}
