import XCTest
@testable import KeyFlowEngine

/// A finger that lands on, or flicks to, the number above a top-row letter types the digit instead
/// (1/q 2/w 3/e 4/r 5/t 6/y 7/u 8/i 9/o 0/p). Autocorrect has to fix those and leave real
/// numbers, units, codes and names alone.
final class NumberRowSlipTests: XCTestCase {

    private var testDefaults: UserDefaults!
    private var settings: KeyFlowSettings!
    private var autocorrect: SpatialAutocorrectEngine!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "com.keyflow.tests.\(UUID().uuidString)")!
        settings = KeyFlowSettings()
        // Most cases check the letters chosen; the sentence-start capital has its own test.
        settings.autoCapitalizationEnabled = false
        BigramStore.shared.ensureLoaded()
        autocorrect = SpatialAutocorrectEngine(defaults: testDefaults)
    }

    override func tearDown() {
        testDefaults = nil
        super.tearDown()
    }

    private func fix(_ typed: String, after previous: [String] = []) -> String? {
        autocorrect.bestAutocorrection(for: typed, previousWords: previous, settings: settings)
    }

    private func offered(_ typed: String, after previous: [String] = []) -> [AutocorrectCandidate] {
        autocorrect.suggestions(for: typed, previousWords: previous, settings: settings)
    }

    /// Asserts that `token` is left exactly as typed and stays in the suggestion list.
    private func assertKept(_ token: String, after previous: [String] = [], file: StaticString = #filePath, line: UInt = #line) {
        let candidates = offered(token, after: previous)
        XCTAssertNil(fix(token, after: previous), "'\(token)' must not be changed", file: file, line: line)
        XCTAssertFalse(candidates.contains(where: \.isAutoCommit), "'\(token)' must not have a pending correction", file: file, line: line)
        XCTAssertTrue(candidates.contains { $0.word == token }, "'\(token)' must stay available as typed", file: file, line: line)
    }

    // MARK: - Slips that are fixed

    func testNumberRowSlipsAreCorrected() {
        let cases: [(typed: String, expected: String)] = [
            ("2ater", "water"),
            ("h0w", "how"),
            ("1uick", "quick"),
            ("th3", "the"),
            ("y0u", "you"),
            ("8s", "is")
        ]
        for (typed, expected) in cases {
            XCTAssertEqual(fix(typed), expected, "Expected '\(typed)' to autocorrect to '\(expected)'")
        }
    }

    func testSlipsAnywhereInAWordAndWithACapital() {
        let cases: [(typed: String, expected: String)] = [
            ("wat3r", "water"),
            ("5he", "the"),
            ("b3cause", "because"),
            ("pe9ple", "people"),
            ("tak3", "take"),
            ("Th3", "The"),
            ("H0w", "How"),
            ("th3r3", "there")
        ]
        for (typed, expected) in cases {
            XCTAssertEqual(fix(typed), expected, "Expected '\(typed)' to autocorrect to '\(expected)'")
        }
    }

    func testSlipWithAnotherTypoOnTopIsStillFixed() {
        XCTAssertEqual(fix("2atre"), "water")
        XCTAssertEqual(fix("b3cuase"), "because")
        XCTAssertEqual(fix("tom9row"), "tomorrow")
    }

    func testSlipOnFirstKeyOfASentenceGetsItsCapitalBack() {
        settings.autoCapitalizationEnabled = true
        XCTAssertEqual(fix("2ater", after: ["all", "done."]), "Water")
        XCTAssertEqual(fix("2ater"), "Water", "The first word of a message is a sentence start too")
        XCTAssertEqual(fix("2ater", after: ["some"]), "water")
        settings.autoCapitalizationEnabled = false
        XCTAssertEqual(fix("2ater", after: ["all", "done."]), "water")
    }

    func testBalancedStrengthAlsoFixesSlips() {
        settings.autocorrectAggressiveness = .balanced
        for (typed, expected) in [("2ater", "water"), ("h0w", "how"), ("1uick", "quick"), ("th3", "the"), ("y0u", "you"), ("8s", "is")] {
            XCTAssertEqual(fix(typed), expected, typed)
        }
        // Still fixed when the word before is one the pair statistics have never seen.
        XCTAssertEqual(fix("h0w", after: ["zolaah"]), "how")
        XCTAssertEqual(fix("8s", after: ["zolaah"]), "is")
        settings.autocorrectAggressiveness = .conservative
        for (typed, expected) in [("2ater", "water"), ("1uick", "quick"), ("th3", "the"), ("y0u", "you")] {
            XCTAssertEqual(fix(typed), expected, typed)
        }
    }

    // MARK: - Tokens that are never changed

    func testPureNumbersDecimalsTimesDatesAndPricesAreKept() {
        for token in ["7", "15", "2024", "10:30", "3.5", "$20", "2/14", "1,000", "50%", "+1"] { assertKept(token) }
    }

    func testOrdinalsAreKept() {
        for token in ["1st", "2nd", "3rd", "4th", "21st"] { assertKept(token) }
    }

    func testUnitsAndSizesAreKept() {
        for token in ["5k", "10am", "4pm", "2x", "4x4", "1080p", "60fps", "5g", "128gb", "3d", "5mm", "2kg", "10km", "6am", "4am", "2in"] {
            assertKept(token)
        }
    }

    func testCommonAlphanumericsAndSlangAreKept() {
        for token in ["b2b", "mp3", "covid19", "2fa", "4ever", "gr8", "l8r", "h2o", "3ds", "ps5", "iphone15"] { assertKept(token) }
        // Digits standing in for a syllable, beyond the fixed list.
        for token in ["2day", "m8s", "w8ing", "in2", "b4", "sk8er", "e2e", "k8s"] { assertKept(token) }
    }

    func testUppercaseCodesAreKept() {
        for token in ["FSD15", "A320", "M3", "RTX4090", "CO2", "B2B", "iPhone15", "H2O", "PS5"] { assertKept(token) }
    }

    func testHandlesHashtagsEmailsAndURLsAreKept() {
        for token in ["@user99", "@h0w", "#top10", "#th3", "me@site2.com", "https://t.co/a1b2", "www.site2go.com",
                      "user_42", "th3_one", "zolaah99", "john2doe"] {
            assertKept(token)
        }
    }

    func testTokensYouTypedBeforeOrAddedAreKept() {
        // Typed and kept before.
        XCTAssertEqual(fix("wat3r"), "water")
        autocorrect.recordAcceptedWord("wat3r", settings: settings)
        assertKept("wat3r")
        XCTAssertTrue(offered("wat3r").contains { $0.word == "water" }, "the letter version is still offered")
        // Picking the letter version afterwards means it was a slip after all.
        autocorrect.recordManualCorrection(from: "wat3r", to: "water", settings: settings)
        XCTAssertEqual(fix("wat3r"), "water")

        // Undone once: never forced again.
        XCTAssertEqual(fix("th3"), "the")
        autocorrect.recordRejectedCorrection(typed: "th3", rejectedCorrection: "the")
        assertKept("th3")

        // Contact names and text-replacement shortcuts.
        XCTAssertEqual(fix("1uick"), "quick")
        autocorrect.addTrustedWords(["1uick"])
        assertKept("1uick")

        // Learned words survive a reload from storage.
        autocorrect.flush()
        let reloaded = SpatialAutocorrectEngine(defaults: testDefaults)
        XCTAssertNil(reloaded.bestAutocorrection(for: "th3", settings: settings))
    }

    // MARK: - Real ambiguity: offered, never applied

    func testWordFollowedByADigitIsOnlyOffered() {
        assertKept("pro2")
        let candidates = offered("pro2")
        XCTAssertTrue(candidates.contains { $0.word == "prow" && !$0.isAutoCommit }, "got \(candidates.map(\.word))")
        for token in ["her3", "to9", "win7", "no2", "you4", "the6", "note8"] { assertKept(token) }
        XCTAssertTrue(offered("her3").contains { $0.word == "here" })
        // The word without the digit is not a slip fix either.
        assertKept("4real")
    }

    func testOriginalTokenAlwaysStaysAvailable() {
        for typed in ["2ater", "h0w", "1uick", "th3", "y0u", "8s"] {
            let candidates = offered(typed)
            XCTAssertEqual(candidates.first?.isAutoCommit, true, typed)
            XCTAssertEqual(candidates.first?.reason, "number-row", typed)
            XCTAssertTrue(candidates.contains { $0.word == typed && $0.reason == "literal" && !$0.isAutoCommit }, typed)
        }
    }

    // MARK: - Sentence context

    func testSameTokenIsFixedInOneSentenceAndKeptInAnother() {
        XCTAssertEqual(fix("8s", after: ["what"]), "is")
        assertKept("8s", after: ["the"])
        assertKept("8s", after: ["in"])

        XCTAssertEqual(fix("7s", after: ["join"]), "us")
        assertKept("7s", after: ["iphone"])
        assertKept("7s")

        XCTAssertEqual(fix("t9", after: ["going"]), "to")
        XCTAssertEqual(fix("m3", after: ["tell"]), "me")
        assertKept("t9", after: ["press"])
        assertKept("m3", after: ["bmw"])
        assertKept("t9")
        XCTAssertTrue(offered("t9").contains { $0.word == "to" })

        // A number-and-letter label after the word that announces it.
        assertKept("9f", after: ["seat"])
        assertKept("8s", after: ["figure"])
        assertKept("8s", after: ["size"])

        settings.contextSentenceAutocorrectEnabled = false
        assertKept("t9", after: ["going"])
    }

    // MARK: - Settings

    func testToggleDefaultsOnAndTurnsTheFixOff() {
        XCTAssertTrue(KeyFlowSettings().fixNumberRowSlips)
        settings.fixNumberRowSlips = false
        for typed in ["2ater", "h0w", "1uick", "th3", "y0u", "8s"] {
            XCTAssertNil(fix(typed), typed)
            XCTAssertEqual(offered(typed).map(\.word), [typed])
        }
        settings.fixNumberRowSlips = true
        settings.autocorrectEnabled = false
        XCTAssertNil(fix("2ater"))
    }

    func testTogglePersistsAndOlderSavedSettingsKeepItOn() throws {
        var saved = KeyFlowSettings()
        saved.fixNumberRowSlips = false
        let data = try JSONEncoder().encode(saved)
        XCTAssertFalse(KeyFlowSettings.resilientDecode(from: data).fixNumberRowSlips)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(KeyFlowSettings())) as? [String: Any])
        legacy.removeValue(forKey: "fixNumberRowSlips")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertTrue(KeyFlowSettings.resilientDecode(from: legacyData).fixNumberRowSlips)

        let store = KeyFlowSettingsStore(defaults: testDefaults)
        store.settings.fixNumberRowSlips = false
        XCTAssertFalse(KeyFlowSettingsStore(defaults: testDefaults).settings.fixNumberRowSlips)
    }

    // MARK: - Speed

    func testSlipSuggestionsStayFast() {
        let tokens = ["2ater", "h0w", "1uick", "th3", "y0u", "8s", "b3cause", "tom9rrow", "pro2", "FSD15", "covid19", "10:30"]
        _ = offered("warmup")
        _ = offered("pro2")
        let start = CFAbsoluteTimeGetCurrent()
        var calls = 0
        for token in tokens {
            for length in 1...token.count {
                _ = offered(String(token.prefix(length)), after: ["i", "think"])
                calls += 1
            }
        }
        let avgMs = (CFAbsoluteTimeGetCurrent() - start) / Double(calls) * 1000
        print("NUMROW average suggestion latency: \(String(format: "%.2f", avgMs)) ms over \(calls) calls")
        XCTAssertLessThan(avgMs, 5)
    }

    // MARK: - Wider sweeps

    func testCommonSlipsAcrossTheTopRow() {
        let cases: [(typed: String, expected: String)] = [
            ("2as", "was"), ("2ith", "with"), ("2ill", "will"), ("2hat", "what"), ("2hen", "when"), ("2ould", "would"),
            ("2ant", "want"), ("2ell", "well"), ("2ork", "work"), ("2ay", "way"), ("2ho", "who"), ("2hy", "why"),
            ("2ere", "were"), ("2here", "where"), ("2hich", "which"), ("2eek", "week"), ("2orld", "world"), ("2ait", "wait"),
            ("t2o", "two"), ("al2ays", "always"), ("ans2er", "answer"), ("bet2een", "between"), ("po2er", "power"),
            ("do2n", "down"), ("kno2n", "known"), ("o2n", "own"), ("kno2", "know"), ("follo2", "follow"),
            ("3ven", "even"), ("3very", "every"), ("3ach", "each"), ("th3y", "they"), ("th3m", "them"), ("th3n", "then"),
            ("wh3n", "when"), ("w3ll", "well"), ("h3r", "her"), ("y3s", "yes"), ("g3t", "get"), ("sh3", "she"),
            ("wer3", "were"), ("mor3", "more"), ("som3", "some"), ("lik3", "like"), ("hav3", "have"), ("mak3", "make"),
            ("4eally", "really"), ("4ight", "right"), ("4un", "run"), ("4ead", "read"), ("a4e", "are"), ("the4e", "there"),
            ("whe4e", "where"), ("eve4y", "every"), ("ve4y", "very"), ("wo4k", "work"), ("fo4", "for"), ("ou4", "our"),
            ("ove4", "over"), ("afte4", "after"),
            ("5hat", "that"), ("5his", "this"), ("5hey", "they"), ("5hen", "then"), ("5ime", "time"), ("wi5h", "with"),
            ("bu5", "but"), ("ge5", "get"), ("ou5", "out"), ("wha5", "what"), ("tha5", "that"), ("jus5", "just"),
            ("abou5", "about"), ("righ5", "right"),
            ("6ou", "you"), ("6es", "yes"), ("6ear", "year"), ("6our", "your"), ("wh6", "why"), ("sa6", "say"), ("da6", "day"),
            ("7se", "use"), ("7ntil", "until"), ("7nder", "under"), ("o7t", "out"), ("yo7", "you"), ("b7t", "but"),
            ("j7st", "just"), ("m7ch", "much"), ("abo7t", "about"), ("yo7r", "your"),
            ("8ts", "its"), ("8nto", "into"), ("w8th", "with"), ("th8s", "this"), ("h8m", "him"), ("l8ke", "like"),
            ("t8me", "time"), ("wh8ch", "which"), ("th8nk", "think"), ("w8ll", "will"), ("d8d", "did"),
            ("9ut", "out"), ("9ne", "one"), ("9ur", "our"), ("9nly", "only"), ("9ver", "over"), ("9ther", "other"),
            ("y9u", "you"), ("n9t", "not"), ("f9r", "for"), ("kn9w", "know"), ("g9od", "good"), ("wh9", "who"),
            ("als9", "also"), ("int9", "into"), ("d9nt", "don't"),
            ("0lease", "please"), ("0eople", "people"), ("0lay", "play"), ("0art", "part"), ("hel0", "help"),
            ("kee0", "keep"), ("sto0", "stop"), ("n0t", "not"), ("f0r", "for")
        ]
        var wrong: [String] = []
        for (typed, expected) in cases where fix(typed) != expected { wrong.append("\(typed)->\(fix(typed) ?? "(kept)") not \(expected)") }
        print("NUMROW SLIPS fixed \(cases.count - wrong.count)/\(cases.count)  wrong: \(wrong)")
        XCTAssertTrue(wrong.isEmpty, "\(wrong)")
    }

    func testRealWorldAlphanumericsStayAsTyped() {
        let tokens = "win7 ios7 gta5 html5 utf8 md5 sha1 ipv6 h264 x86 gen5 vol3 ch3 nh3 ft2 pt2 rx7 gt3 mk2 cs2 bf4 mw3 ac3 ds9 db9 a1 a4 a5 b6 b12 i5 i7 m1 m2 o2 q3 t1 v8 k9 f1 u2 s3 c4 r2 e3 g7 h1 9k 7p 8d 3x 9h 2pac 7up 3way 4chan se7en h4x0r l33t n00b w00t pwn3d r0fl t00 g00d xbox1 note8 pixel7 galaxy5 fifa22 area51 catch22 blink182 sum41 wd40 2girls 3some 4runner 4play 2much 4real 2u 4u me2 any1 no1 sum1 every1 2moro 2mrw 2nite l8 d8 g8 m8 str8 h8r h8ers sk8 sk8r w8 gr8ful b4n c4d l4d t2i m4m a2z o2o u2u f4f r4r h2h c2c i2p x2y w2w m2m 3am 5pm 7am 9pm 12am 5min 3hrs 2yr 6mo 9mm 5ft 6in 8oz 4lb 7kg 2ml 5cm 3km 1mi 4gb 2tb 8mb 5kb 9hz 4x 8x 2d 4k 8k 3g 4g 1x 2p 5c 6w 3v 7l 4b hunter2 pass1 abc1 test1 user1 admin1 qwerty1 player1 day1 week2 part2 step3 level4 room5 gate7 page9 top5 big3 final4 super8 apollo11 john3 mark2 luke5 ch4 tv2 bb8 3po q1 h2 s1 e4 d4 g6 c3 a3 a2 b2 b3 d3 f5 f9 f12 g1 g5 j2 k2 n9 p3 r5 s9 t5 w3 x5 z4 y2 1a 2b 3c 4d 6f 7g 2a 3b 4a 2c 1b mp5 ak4 m16 b52s i18n g2a v2x p2e a2a e3d ex2 no1s 4eyes 2faced 3peat 4sight 2step 1up 8ball 9lives 7seas 3d2 1am 1pm i8 ps4 xr7 gt5 q7 x3 z3 her3 you4 no5 the6 h8 4est 3nd"
            .split(separator: " ").map(String.init)
        let changed = tokens.compactMap { token in fix(token).map { "\(token)->\($0)" } }
        print("NUMROW SWEEP changed \(changed.count)/\(tokens.count): \(changed)")
        XCTAssertTrue(changed.isEmpty, "\(changed)")
    }

    /// Prints what the main examples become and what is offered for them, for the test log.
    func testReportOfExamples() {
        let tokens = ["2ater", "h0w", "1uick", "th3", "y0u", "8s", "wat3r", "th3r3", "2atre", "pro2", "her3", "7s", "t9", "FSD15", "5k", "ps5"]
        let report = tokens.map { token -> String in
            "\(token) -> \(fix(token) ?? "(kept)")  offered \(offered(token).map { $0.word + ($0.isAutoCommit ? "*" : "") })"
        }
        print("NUMROW REPORT\n" + report.joined(separator: "\n"))
    }
}
