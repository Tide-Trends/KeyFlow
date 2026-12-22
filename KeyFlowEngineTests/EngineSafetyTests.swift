import XCTest
import UIKit
@testable import KeyFlowEngine

final class EngineSafetyTests: XCTestCase {

    private var testDefaults: UserDefaults!
    private var settings: KeyFlowSettings!
    private var pasteboard: UIPasteboard!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "com.keyflow.safetytests.\(UUID().uuidString)")!
        settings = KeyFlowSettings()
        pasteboard = UIPasteboard.withUniqueName()
    }

    override func tearDown() {
        if let pasteboard { UIPasteboard.remove(withName: pasteboard.name) }
        pasteboard = nil
        testDefaults = nil
        super.tearDown()
    }

    private func ms(_ block: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        block()
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    // MARK: - Clipboard chip ×

    func testClipboardXClearsOnlyTheClipItWasShowing() {
        let store = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)

        pasteboard.string = "first"
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertEqual(store.activeBannerText, "first")
        XCTAssertEqual(store.activeBannerChangeCount, pasteboard.changeCount)
        XCTAssertTrue(store.dismissActiveClipboardPill(settings: settings))
        XCTAssertFalse(pasteboard.hasStrings, "× should clear the clip it was showing")
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertNil(store.activeBannerText)

        // Something newer was copied after the chip appeared: × only dismisses.
        pasteboard.string = "second"
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertEqual(store.activeBannerText, "second")
        pasteboard.string = "third"
        XCTAssertFalse(store.dismissActiveClipboardPill(clearSystemPasteboard: true))
        XCTAssertNil(store.activeBannerText)
        XCTAssertEqual(pasteboard.string, "third")

        // The newer clip shows up on the next refresh.
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertEqual(store.activeBannerText, "third")

        // Setting off: × never touches the clipboard.
        settings.clipboardXClearsSystemClipboard = false
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertFalse(store.dismissActiveClipboardPill(clearSystemPasteboard: true))
        XCTAssertEqual(pasteboard.string, "third")
    }

    func testBackgroundReadArrivesLaterAndNeverShowsTheOldClip() {
        let store = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        pasteboard.string = "old"
        store.refreshFromSystemPasteboard(settings: settings)
        pasteboard.string = "new"
        let loaded = expectation(description: "loaded")
        store.refreshFromSystemPasteboard(settings: settings) { loaded.fulfill() }
        XCTAssertNil(store.activeBannerText, "The old clip must not be offered while the new one loads")
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(store.activeBannerText, "new")

        // Holding the clipboard button while a read is pending gets the new text at once, and only once.
        pasteboard.string = "newest"
        store.refreshFromSystemPasteboard(settings: settings) { XCTFail("The direct read replaced this one") }
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertEqual(store.activeBannerText, "newest")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(store.items.filter { $0.text == "newest" }.count, 1)
    }

    func testChipWithoutAPasteboardReadNeverClearsTheClipboard() {
        let store = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        pasteboard.string = "someone else's clip"
        store.ingestText("typed in a test", settings: settings)
        XCTAssertNil(store.activeBannerChangeCount)
        XCTAssertFalse(store.dismissActiveClipboardPill())
        XCTAssertEqual(pasteboard.string, "someone else's clip")

        store.copyToPasteboard("copied from the keyboard", settings: settings)
        XCTAssertEqual(store.activeBannerText, "copied from the keyboard")
        XCTAssertTrue(store.dismissActiveClipboardPill(settings: settings))
        XCTAssertFalse(pasteboard.hasStrings)
    }

    func testChipChangeCountSurvivesKeyboardRelaunch() {
        pasteboard.string = "persisted"
        ClipboardStore(defaults: testDefaults, pasteboard: pasteboard).refreshFromSystemPasteboard(settings: settings)
        let relaunched = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        relaunched.refreshFromSystemPasteboard(settings: settings)
        XCTAssertEqual(relaunched.activeBannerText, "persisted")
        XCTAssertTrue(relaunched.dismissActiveClipboardPill(settings: settings))
        XCTAssertFalse(pasteboard.hasStrings)
    }

    // MARK: - Exact payloads

    func testClipboardKeepsExactPayloadAndTrimsOnlyPreviews() {
        let store = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        let code = "    let x = 1\n    print(x)\n"
        pasteboard.string = code
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertEqual(store.activeBannerText, code)
        XCTAssertEqual(store.items.first?.text, code)
        XCTAssertEqual(store.items.first?.compactPreview, "let x = 1 print(x)")

        store.ingestText("   \n  ", settings: settings)
        XCTAssertEqual(store.items.count, 1, "Whitespace-only clips are ignored")

        let huge = String(repeating: "word ", count: 200_000)
        let item = ClipboardItem(text: huge)
        let t = ms { _ = item.compactPreview }
        XCTAssertEqual(item.compactPreview.count, 26)
        XCTAssertLessThan(t, 5, "Previewing a 1 MB clip should be instant")
    }

    func testClearingHistoryRemovesThePersistedChip() {
        let store = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        pasteboard.string = "old secret"
        store.refreshFromSystemPasteboard(settings: settings)
        store.clearAllHistory()
        XCTAssertNil(store.activeBannerText)
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertNil(store.activeBannerText, "Same clipboard must not bring the cleared chip back")
        let relaunched = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        relaunched.refreshFromSystemPasteboard(settings: settings)
        XCTAssertNil(relaunched.activeBannerText)
        XCTAssertTrue(relaunched.items.isEmpty)

        pasteboard.string = "unpinned clip"
        store.refreshFromSystemPasteboard(settings: settings)
        store.clearUnpinnedHistory()
        store.refreshFromSystemPasteboard(settings: settings)
        XCTAssertNil(store.activeBannerText)

        pasteboard.string = "pinned clip"
        store.refreshFromSystemPasteboard(settings: settings)
        store.togglePin(store.items[0].id)
        store.clearUnpinnedHistory()
        XCTAssertEqual(store.activeBannerText, "pinned clip", "A pinned clip keeps its chip")
    }

    // MARK: - Link trackers

    func testLinkTrackerStripping() {
        let cases: [(String, String)] = [
            ("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=a1b2c3d4", "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"),
            ("https://youtu.be/dQw4w9WgXcQ?si=XyZ&t=42", "https://youtu.be/dQw4w9WgXcQ?t=42"),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&feature=share&list=PL1#t=1m", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL1#t=1m"),
            ("https://x.com/user/status/1?s=20&t=AbC", "https://x.com/user/status/1"),
            ("https://mobile.twitter.com/user/status/1?ref_src=twsrc%5Etfw&lang=en", "https://mobile.twitter.com/user/status/1?lang=en"),
            ("https://www.instagram.com/reel/Cxyz/?igsh=MWQ1ZGU&utm_source=ig_web", "https://www.instagram.com/reel/Cxyz/"),
            ("https://example.com/a?utm_source=x&utm_medium=y&id=7&fbclid=IwAR&gclid=Cj0#frag", "https://example.com/a?id=7#frag"),
            // `si`, `s` and `t` only count as trackers on the sites that use them that way.
            ("https://example.com/search?s=shoes&t=3&si=1", "https://example.com/search?s=shoes&t=3&si=1"),
            ("https://example.com/path?q=a%20b&page=2", "https://example.com/path?q=a%20b&page=2"),
            ("https://example.com/open?feature=share", "https://example.com/open?feature=share"),
            ("https://example.com/#/route?utm_source=x", "https://example.com/#/route?utm_source=x"),
            ("x.com/user/status/1?s=46", "x.com/user/status/1")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(LinkTrackerStripper.cleanURL(input), expected, input)
        }

        let message = "  Listen: https://open.spotify.com/track/abc?si=123.\nAnd https://example.com/?utm_campaign=z, ok\n"
        XCTAssertEqual(LinkTrackerStripper.strip(in: message), "  Listen: https://open.spotify.com/track/abc.\nAnd https://example.com/, ok\n")
        XCTAssertEqual(LinkTrackerStripper.strip(in: "no links here?"), "no links here?")
    }

    func testPasteChipAndHistoryUseCleanedLinksWhenOn() {
        let store = ClipboardStore(defaults: testDefaults, pasteboard: pasteboard)
        store.ingestText("https://open.spotify.com/track/abc?si=123\n", settings: settings)
        XCTAssertEqual(store.activeBannerText, "https://open.spotify.com/track/abc\n")
        XCTAssertEqual(store.items.first?.text, "https://open.spotify.com/track/abc\n")
        XCTAssertEqual(ClipboardStore.pastePayload("https://x.com/a/status/1?s=20", settings: settings), "https://x.com/a/status/1")

        settings.stripLinkTrackers = false
        store.ingestText("https://open.spotify.com/track/xyz?si=9", settings: settings)
        XCTAssertEqual(store.activeBannerText, "https://open.spotify.com/track/xyz?si=9")
        XCTAssertEqual(ClipboardStore.pastePayload("https://x.com/a/status/1?s=20", settings: settings), "https://x.com/a/status/1?s=20")
    }

    // MARK: - Long tokens

    func testVeryLongTokensSkipTheQuadraticSearch() {
        let lexicon = LexiconStore.shared
        lexicon.ensureLoaded()
        let long = [UInt8](repeating: 4, count: 3_000)
        var result: [LexiconStore.Match] = []
        let t = ms {
            result = lexicon.search(typed: long, budget: 4, subCost: { _, _ in 1 }, insertCost: { _, _, _ in 1 }, deleteCost: { _ in 1 })
        }
        XCTAssertTrue(result.isEmpty)
        XCTAssertLessThan(t, 5)
        let ok = lexicon.search(typed: LexiconStore.encode("helo")!, budget: 1.5, subCost: { _, _ in 1 }, insertCost: { _, _, _ in 1 }, deleteCost: { _ in 1 })
        XCTAssertTrue(ok.contains { $0.word == "hello" })

        // Whole-pipeline timing for a long run of letters (missed-space splitting lives in the autocorrect engine).
        let autocorrect = SpatialAutocorrectEngine(defaults: testDefaults)
        let letters = Array("etaoinshrdlucmfwypvbgkqjxz")
        var seed: UInt64 = 1
        for n in [41, 120, 400, 3_000] {
            let token = String((0..<n).map { _ -> Character in
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return letters[Int(seed >> 33) % 12]
            })
            let tt = ms { _ = autocorrect.bestAutocorrection(for: token, settings: settings) }
            print("LONG TOKEN \(n) letters: autocorrect \(String(format: "%.1f", tt)) ms")
            XCTAssertLessThan(tt, 250, "\(n)-letter token")
        }
    }

    // MARK: - Contractions

    func testRealWordsAreNotForcedIntoContractions() {
        for word in ["ill", "were", "well", "wed", "hell", "shell", "its", "your", "lets"] {
            XCTAssertNil(LexiconData.contractions[word], "\(word) is a real word and must not be force-contracted")
        }
        for (typed, fixed) in [("dont", "don't"), ("im", "I'm"), ("ive", "I've"), ("cant", "can't"), ("wont", "won't"), ("youre", "you're")] {
            XCTAssertEqual(LexiconData.contractions[typed], fixed)
        }
        XCTAssertEqual(LexiconData.contractionAlternatives(for: "ill"), ["I'll"])
        XCTAssertEqual(LexiconData.contractionAlternatives(for: "Its"), ["It's"])
        XCTAssertEqual(LexiconData.contractionAlternatives(for: "your"), ["you're"])
        XCTAssertEqual(LexiconData.contractionAlternatives(for: "WERE"), ["WE'RE"])
        XCTAssertEqual(LexiconData.contractionAlternatives(for: "it’s"), ["its"])
        XCTAssertTrue(LexiconData.contractionAlternatives(for: "hello").isEmpty)

        let autocorrect = SpatialAutocorrectEngine(defaults: testDefaults)
        XCTAssertNil(autocorrect.checkRetroactiveRepair(previousWord: "your", currentWord: "right", settings: settings), "on your right")
        XCTAssertEqual(autocorrect.checkRetroactiveRepair(previousWord: "Your", currentWord: "welcome", settings: settings)?.fixedPrevious, "You're")
        XCTAssertEqual(autocorrect.checkRetroactiveRepair(previousWord: "ill", currentWord: "be", settings: settings)?.fixedPrevious, "I'll")
        XCTAssertEqual(LexiconData.contextualPairSuggestions["your right"]?.0, "you're")

        var report: [String] = []
        for (word, prev) in [("ill", "feel"), ("your", "on"), ("were", "we"), ("well", "very"), ("its", "on"), ("hell", "the"), ("shell", "the")] {
            report.append("\(prev) \(word)->\(autocorrect.bestAutocorrection(for: word, previousWords: [prev], settings: settings) ?? word)")
        }
        print("REAL-WORD CONTRACTIONS (autocorrect engine): \(report)")
    }

    // MARK: - Swipe

    private func swipe(_ engine: SwipeTypingEngine, _ letters: String, previous: [String] = []) -> [String] {
        engine.decodeSwipe(normalizedPoints: engine.idealPath(for: letters), previousWords: previous, settings: settings).map(\.word)
    }

    func testSwipeReachesContractions() {
        let engine = SwipeTypingEngine()
        engine.buildAllTemplatesNow()
        XCTAssertEqual(swipe(engine, "dont").first, "don't")
        XCTAssertEqual(swipe(engine, "cant").first, "can't")
        XCTAssertEqual(swipe(engine, "im").first, "I'm")
        let its = swipe(engine, "its")
        XCTAssertTrue(its.contains("its") && its.contains("it's"), "Got \(its)")
        let were = swipe(engine, "were")
        XCTAssertEqual(were.first, "were", "Plain word wins without context, got \(were)")
        XCTAssertTrue(were.contains("we're"), "Got \(were)")
        XCTAssertEqual(swipe(engine, "lets").first, "let's")
        XCTAssertEqual(swipe(engine, "ive").first, "I've")
        let ill = swipe(engine, "ill")
        XCTAssertTrue(ill.contains("I'll"), "Got \(ill)")
        print("SWIPE CONTRACTIONS dont=\(swipe(engine, "dont")) its=\(its) were=\(were) ill=\(swipe(engine, "ill")) well=\(swipe(engine, "well"))")
    }

    func testColdFirstSwipeNeverWaitsForTheFullBuild() {
        LexiconStore.shared.ensureLoaded()
        let path = SwipeTypingEngine().idealPath(for: "hello")

        let cold = SwipeTypingEngine(templateStore: SwipeTemplateStore())
        var first: [SwipeCandidate] = []
        let coldMs = ms { first = cold.decodeSwipe(normalizedPoints: path, settings: settings) }
        XCTAssertEqual(first.first?.word, "hello")
        let warmMs = ms { _ = cold.decodeSwipe(normalizedPoints: path, settings: settings) }

        let preloading = SwipeTypingEngine(templateStore: SwipeTemplateStore())
        preloading.preloadAsync()
        let duringBuildMs = ms { _ = preloading.decodeSwipe(normalizedPoints: path, settings: settings) }

        // Words outside the most common few thousand decode right away too.
        let rare = SwipeTypingEngine(templateStore: SwipeTemplateStore())
        XCTAssertEqual(rare.decodeSwipe(normalizedPoints: rare.idealPath(for: "keyboard"), settings: settings).first?.word, "keyboard")

        let full = SwipeTypingEngine(templateStore: SwipeTemplateStore())
        let fullBuildMs = ms { full.buildAllTemplatesNow() }

        print("SWIPE COLD first swipe \(String(format: "%.1f", coldMs)) ms, next \(String(format: "%.1f", warmMs)) ms, during background build \(String(format: "%.1f", duringBuildMs)) ms; full 20k build (old first-swipe cost) \(String(format: "%.1f", fullBuildMs)) ms")
        XCTAssertLessThan(coldMs, max(40, fullBuildMs * 0.5))
        XCTAssertLessThan(duringBuildMs, max(40, fullBuildMs * 0.5))

        let deadline = Date().addingTimeInterval(10)
        while !cold.hasAllTemplates && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(cold.hasAllTemplates, "Background build finishes the full set")
        XCTAssertGreaterThan(cold.readyTemplateWordCount, 19_000)
    }

    func testFullyBuiltSwipeBenchmarksAndContractionCollisions() {
        BigramStore.shared.ensureLoaded()
        let engine = SwipeTypingEngine()
        engine.buildAllTemplatesNow()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let heads = LexiconStore.shared.topWords(limit: 250).map(\.word)
        func gauss(_ s: inout UInt64) -> Double {
            func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) }
            let u = max(1e-9, next()), v = next(); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
        }
        for useContext in [false, true] {
            var s: UInt64 = 99
            var ok = 0, total = 0, misses: [String] = []
            for h in heads {
                for (w, _) in BigramStore.shared.topFollowers(h).prefix(4) {
                    let ideal = engine.idealPath(for: w)
                    guard ideal.count >= 2, !w.contains("'") else { continue }
                    var corners: [CGPoint] = []
                    for c in ideal { corners.append(CGPoint(x: c.x + CGFloat(gauss(&s)) * 0.028, y: c.y + CGFloat(gauss(&s)) * 0.075)) }
                    var pts: [CGPoint] = []
                    for i in 1..<corners.count {
                        let a = corners[i - 1], b = corners[i]
                        for k in 0..<8 { let t = CGFloat(k) / 8; pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
                    }
                    pts.append(corners[corners.count - 1])
                    total += 1
                    let got = engine.decodeSwipe(normalizedPoints: pts, previousWords: useContext ? [h] : [], settings: settings).first?.word
                    if got == w { ok += 1 } else { misses.append("\(h) \(w)->\(got ?? "nil")") }
                }
            }
            print("CTXDIAG context=\(useContext) \(ok)/\(total) misses: \(misses)")
            if useContext { XCTAssertGreaterThan(Double(ok) / Double(total), 0.98) }
        }

        // Same noise model as the swipe benchmark: which plain words now lose to a contraction?
        var s: UInt64 = 42
        let contexts: [[String]] = [[], ["i"], ["the"], ["to"], ["you"]]
        var lostToContraction: [String] = []
        let words = LexiconStore.shared.topWords(limit: 1500).map(\.word).filter { $0.count >= 2 && !$0.contains("'") && Set($0).count > 1 }
        for (n, w) in words.enumerated() {
            let ideal = engine.idealPath(for: w)
            guard ideal.count >= 2 else { continue }
            var corners: [CGPoint] = []
            for c in ideal { corners.append(CGPoint(x: c.x + CGFloat(gauss(&s)) * 0.028, y: c.y + CGFloat(gauss(&s)) * 0.075)) }
            var pts: [CGPoint] = []
            for i in 1..<corners.count {
                let a = corners[i - 1], b = corners[i]
                for k in 0..<8 {
                    let t = CGFloat(k) / 8
                    let jx = CGFloat(gauss(&s)) * 0.006, jy = CGFloat(gauss(&s)) * 0.016
                    pts.append(CGPoint(x: a.x + (b.x - a.x) * t + jx, y: a.y + (b.y - a.y) * t + jy))
                }
            }
            pts.append(corners[corners.count - 1])
            if let got = engine.decodeSwipe(normalizedPoints: pts, previousWords: contexts[n % contexts.count], settings: settings).first?.word,
               got != w, got.contains("'") {
                lostToContraction.append("\(w)->\(got)")
            }
        }
        print("SWIPEDIAG plain words decoded as a contraction: \(lostToContraction)")
        XCTAssertLessThanOrEqual(lostToContraction.count, 6, "Contractions must not crowd out plain words")
    }

    // MARK: - Emoji

    func testEmojiSearchRanksTheObviousMatchFirst() {
        let engine = EmojiEngine(defaults: testDefaults)
        let expectations: [(String, String)] = [("salute", "🫡"), ("guitar", "🎸"), ("skull", "💀"), ("fire", "🔥"), ("heart", "❤️"), ("laugh", "😂")]
        for (query, glyph) in expectations {
            let results = engine.search(query).map(\.glyph)
            XCTAssertEqual(results.first, glyph, "\(query): \(results.prefix(6))")
        }
        XCTAssertTrue(engine.search("red heart").map(\.glyph).contains("❤️"))
        XCTAssertTrue(engine.search("thumbs").map(\.glyph).contains("👍"))
        XCTAssertEqual(engine.search("").count, engine.catalog.count)
        XCTAssertTrue(engine.search("zzzzqx").isEmpty)
    }

    func testEmojiSearchIsFastEnoughPerKeystroke() {
        let engine = EmojiEngine(defaults: testDefaults)
        var queries: [String] = []
        for word in ["salute", "guitar", "skull", "fire", "heart", "laugh", "smiling", "cat", "pizza", "flag"] {
            for n in 1...word.count { queries.append(String(word.prefix(n))) }
        }
        _ = engine.search("warmup")
        var worst = 0.0, total = 0.0
        for q in queries {
            let t = ms { _ = engine.search(q) }
            worst = max(worst, t)
            total += t
        }
        let avg = total / Double(queries.count)
        print("EMOJI SEARCH avg \(String(format: "%.2f", avg)) ms, worst \(String(format: "%.2f", worst)) ms over \(queries.count) keystrokes, catalog \(engine.catalog.count)")
        XCTAssertLessThan(avg, 5)
        XCTAssertLessThan(worst, 15)
    }

    func testEmojiSuggestionsAreStrongMatchesUpToThree() {
        let engine = EmojiEngine(defaults: testDefaults)
        let lmao = engine.recommendedEmojis(forWord: "lmao", limit: 3)
        XCTAssertEqual(lmao.count, 3)
        XCTAssertEqual(lmao.first, "😂")
        XCTAssertEqual(engine.recommendedEmojis(forWord: "skull", limit: 3).first, "💀")
        XCTAssertEqual(engine.recommendedEmojis(forWord: "salute", limit: 3).first, "🫡")
        XCTAssertEqual(engine.recommendedEmojis(forWord: "up", previousWord: "thumbs", limit: 3).first, "👍")
        for weak in ["big", "with", "medium", "button"] {
            XCTAssertTrue(engine.recommendedEmojis(forWord: weak, limit: 3).isEmpty, "\(weak) is not a strong emoji match")
        }
        XCTAssertEqual(engine.recommendedEmojis(forWord: "haha").count, 2, "Default limit stays 2")
    }
}
