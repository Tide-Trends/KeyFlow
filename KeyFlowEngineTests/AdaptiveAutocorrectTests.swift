import XCTest
@testable import KeyFlowEngine

final class AdaptiveAutocorrectTests: XCTestCase {

    private var testDefaults: UserDefaults!
    private var settings: KeyFlowSettings!
    private var autocorrect: SpatialAutocorrectEngine!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "com.keyflow.adaptivetests.\(UUID().uuidString)")!
        settings = KeyFlowSettings()
        BigramStore.shared.ensureLoaded()
        autocorrect = SpatialAutocorrectEngine(defaults: testDefaults)
    }

    func testRankerStartsNeutralAndStaysBounded() {
        let ranker = AdaptiveCandidateRanker(defaults: testDefaults, storageKey: "r")
        let f = AdaptiveCandidateRanker.features(typed: "teh", candidate: "the", cost: 1, logProb: -4, personalCount: 0, contextBonus: 0)
        XCTAssertEqual(ranker.bias(f), 0)
        let g = AdaptiveCandidateRanker.features(typed: "teh", candidate: "tech", cost: 1.4, logProb: -11, personalCount: 0, contextBonus: 0)
        for _ in 0..<500 { ranker.learn(preferred: g, over: f) }
        XCTAssertGreaterThan(ranker.bias(g), ranker.bias(f))
        XCTAssertLessThanOrEqual(abs(ranker.bias(g)), 2.5)
        XCTAssertLessThanOrEqual(abs(ranker.bias(f)), 2.5)
        // Saved and restored.
        let reloaded = AdaptiveCandidateRanker(defaults: testDefaults, storageKey: "r")
        XCTAssertEqual(reloaded.weights, ranker.weights)
        reloaded.reset()
        XCTAssertEqual(reloaded.bias(g), 0)
    }

    /// Picking the second suggestion for close calls teaches the engine to put that kind of fix first.
    func testPickingSecondSuggestionReordersCloseCalls() {
        let typos = ["wat", "thw", "hwo", "tge", "fo", "ot", "wsa", "jow", "taht", "becuse", "abd", "whn", "knwo", "rhe", "yhe", "si", "ti"]
        var tested = 0
        for typo in typos {
            let engine = SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: "com.keyflow.adaptivetests.\(UUID().uuidString)")!)
            // Corrections only: words that merely continue what was typed rank as completions.
            let fixes = engine.suggestions(for: typo, settings: settings).filter { !["literal", "completion", "exact"].contains($0.reason) && !$0.word.hasPrefix(typo) }
            guard fixes.count >= 2, fixes[0].score - fixes[1].score < 1.2 else { continue }
            let wanted = fixes[1].word
            for _ in 0..<20 {
                _ = engine.suggestions(for: typo, settings: settings)
                engine.recordCorrectionOutcome(typed: typo, correction: wanted, kept: true, settings: settings)
            }
            let after = engine.suggestions(for: typo, settings: settings).filter { !["literal", "completion", "exact"].contains($0.reason) && !$0.word.hasPrefix(typo) }
            XCTAssertEqual(after.first?.word, wanted, "\(typo): \(fixes.map { "\($0.word) \($0.score)" }) -> \(after.map { "\($0.word) \($0.score)" })")
            tested += 1
        }
        XCTAssertGreaterThan(tested, 0, "Found no close call to learn from")
    }

    func testUndoingCorrectionsOfRealWordsLowersThem() {
        let ranker = autocorrect.ranker
        XCTAssertEqual(ranker.updates, 0)
        let cands = autocorrect.suggestions(for: "form", previousWords: ["I", "came"], nextWord: "the", settings: settings)
        guard let fix = cands.first(where: { $0.word.lowercased() != "form" && $0.reason != "completion" && $0.reason != "literal" }) else {
            return XCTFail("No fix offered for form: \(cands)")
        }
        autocorrect.recordCorrectionOutcome(typed: "form", correction: fix.word, kept: false, settings: settings)
        XCTAssertEqual(ranker.updates, 1)
        autocorrect.clearPersonalDictionary()
        XCTAssertEqual(ranker.updates, 0)
    }

    func testAmbiguousWordsFindsCloseCallsInContext() {
        let found = autocorrect.ambiguousWords(in: "I came form the store yesterday.", settings: settings)
        let form = found.first { $0.typed == "form" }
        XCTAssertNotNil(form, "\(found)")
        XCTAssertEqual(form?.options.first, "form")
        XCTAssertTrue(form?.options.contains("from") == true, "\(found)")
        // Plain, clear sentences have nothing to ask about.
        XCTAssertTrue(autocorrect.ambiguousWords(in: "The weather is nice today.", settings: settings).isEmpty,
                      "\(autocorrect.ambiguousWords(in: "The weather is nice today.", settings: settings))")
        var off = settings!
        off.autocorrectEnabled = false
        XCTAssertTrue(autocorrect.ambiguousWords(in: "I came form the store yesterday.", settings: off).isEmpty)
    }

    func testApplyingChoicesKeepsPunctuationAndCapitals() {
        XCTAssertEqual(SpatialAutocorrectEngine.applyingChoices([2: "from"], to: "I came form the store."), "I came from the store.")
        XCTAssertEqual(SpatialAutocorrectEngine.applyingChoices([0: "from", 4: "store"], to: "Form there to the stoer!"), "From there to the store!")
        XCTAssertEqual(SpatialAutocorrectEngine.applyingChoices([1: "i'm"], to: "Yes im here"), "Yes I'm here")
        XCTAssertEqual(SpatialAutocorrectEngine.applyingChoices([0: "from"], to: "\"Form,"), "\"From,")
    }

    func testWordChoicePromptAndParsing() {
        let choices = [SpatialAutocorrectEngine.AmbiguousWord(index: 2, typed: "form", options: ["form", "from"]),
                       SpatialAutocorrectEngine.AmbiguousWord(index: 4, typed: "stoer", options: ["stoer", "store", "steer"])]
        let prompt = LocalAIEngine.wordChoicePrompt(sentence: "I came form the stoer.", choices: choices)
        XCTAssertTrue(prompt.contains("I came form[1] the stoer[2]."), prompt)
        XCTAssertTrue(prompt.contains("[2] options: stoer | store | steer"), prompt)
        XCTAssertEqual(LocalAIEngine.parseWordChoices("1: from\n2: store", choices: choices), [2: "from", 4: "store"])
        XCTAssertEqual(LocalAIEngine.parseWordChoices("[1]: \"From\"\n2) stoer", choices: choices), [2: "from"])
        // Anything that isn't one of the options is ignored.
        XCTAssertEqual(LocalAIEngine.parseWordChoices("1: frog\n2: shop\n3: hello\nSure! Here you go", choices: choices), [:])
    }
}

final class AutocorrectTrustTests: XCTestCase {

    private func freshDefaults() -> UserDefaults {
        let name = "kf.trust.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testKeptCorrectionsForgiveEarlierUndosInAField() {
        let memory = FieldMemoryStore(defaults: freshDefaults())
        let field = "0-0-0"
        XCTAssertFalse(memory.noteRejection(field))
        XCTAssertFalse(memory.noteRejection(field))
        // Many kept corrections in between: two undos weeks apart and one more must not switch it off.
        for _ in 0..<5 { memory.noteAcceptance(field) }
        XCTAssertFalse(memory.noteRejection(field))
        XCTAssertFalse(memory.isAutocorrectOff(field))
        // Three undos in a row still mean "stop correcting here".
        XCTAssertFalse(memory.noteRejection(field))
        XCTAssertTrue(memory.noteRejection(field))
        XCTAssertTrue(memory.isAutocorrectOff(field))
    }

    func testLearnedHoldBackCannotStopAClearFixOfANonWord() {
        let model = CorrectionDecisionModel(defaults: freshDefaults(), storageKey: "m")
        let nonWord = CorrectionDecisionModel.features(gap: 4, cost: 1, typedIsWord: false, typedLogProb: nil, length: 5, tapDisagreement: 0.5)
        let realWord = CorrectionDecisionModel.features(gap: 4, cost: 1, typedIsWord: true, typedLogProb: -9, length: 5, tapDisagreement: 0.5)
        // Lots of undo testing pushes the model hard toward leaving words alone.
        for _ in 0..<400 {
            model.learn(prior: 1, features: nonWord, kept: false)
            model.learn(prior: 1, features: realWord, kept: false)
        }
        XCTAssertTrue(model.shouldCorrect(prior: 1, features: nonWord), "a clear fix of a misspelling still applies")
        XCTAssertFalse(model.shouldCorrect(prior: 0.2, features: nonWord), "a borderline one can still be held back")
        XCTAssertFalse(model.shouldCorrect(prior: 1, features: realWord), "real words can still be left alone")
    }

    func testMKeyFlicksAnApostrophe() {
        var settings = KeyFlowSettings()
        settings.flickNumberDirection = .pullDown
        let rows = AppleKeyboardLayout.rows(for: .letters, settings: settings)
        let m = rows.flatMap { $0 }.first { $0.id == "k_m" }
        XCTAssertEqual(m?.flickSecondary, "'")
        settings.secondarySymbolFlickOnAllRows = true
        let m2 = AppleKeyboardLayout.rows(for: .letters, settings: settings).flatMap { $0 }.first { $0.id == "k_m" }
        XCTAssertEqual(m2?.flickSecondary, "'")

        let key = m!
        let size = CGSize(width: 33, height: 42)
        let pull = [CGPoint(x: 260, y: 150), CGPoint(x: 261, y: 166), CGPoint(x: 262, y: 184)]
        XCTAssertEqual(SwipeTypingEngine.classifyGesture(rawPointsInView: pull, startKey: key, keySize: size, rowPitch: 54, settings: settings), .flickNumber("'"))
        // Swiping "mom": straight up from M to O and back must still be a swipe.
        let mom = [CGPoint(x: 260, y: 150), CGPoint(x: 265, y: 120), CGPoint(x: 270, y: 80), CGPoint(x: 274, y: 46)]
        XCTAssertEqual(SwipeTypingEngine.classifyGesture(rawPointsInView: mom, startKey: key, keySize: size, rowPitch: 54, settings: settings), .swipe)
    }
}

final class WeakWordAutocorrectTests: XCTestCase {

    private func engine() -> SpatialAutocorrectEngine {
        BigramStore.shared.ensureLoaded()
        let name = "kf.weak.\(UUID().uuidString)"
        return SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: name)!)
    }

    func testTyposTheSpellCheckerAcceptsAreStillFixedOnTheirOwn() {
        let e = engine(), s = KeyFlowSettings()
        // Not dictionary words, but the system spell checker or the -ed/-ly rule lets them through.
        for (typo, fix) in [("droped", "dropped"), ("personaly", "personally"), ("warter", "water")] {
            XCTAssertFalse(e.isStrongWord(typo), typo)
            XCTAssertEqual(e.bestAutocorrection(for: typo, settings: s)?.lowercased(), fix, typo)
        }
        // Real dictionary words are still left alone.
        for w in ["water", "dropped", "personal", "excited"] {
            XCTAssertNil(e.bestAutocorrection(for: w, settings: s).flatMap { $0.lowercased() == w ? nil : $0 }, w)
        }
    }

    func testStretchedWordsStayButTypedOverRunsAreFixed() {
        let e = engine(), s = KeyFlowSettings()
        for w in ["sooo", "neeed", "yesss"] {
            let first = e.suggestions(for: w, settings: s).first
            XCTAssertFalse(first?.isAutoCommit == true && first?.word.lowercased() != w, "\(w) -> \(first?.word ?? "")")
        }
    }
}

final class SmarterAutocorrectTests: XCTestCase {

    private func engine() -> SpatialAutocorrectEngine {
        BigramStore.shared.ensureLoaded()
        let name = "kf.smart.\(UUID().uuidString)"
        return SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: name)!)
    }

    private func changed(_ e: SpatialAutocorrectEngine, _ w: String, _ s: KeyFlowSettings) -> String? {
        e.bestAutocorrection(for: w, settings: s).flatMap { $0.lowercased() == w ? nil : $0.lowercased() }
    }

    func testChatAndTechShorthandIsLeftAlone() {
        let e = engine()
        var s = KeyFlowSettings()
        for mode in [AutocorrectAggressiveness.balanced, .turboEyesClosed] {
            s.autocorrectAggressiveness = mode
            for w in ["lol", "lmao", "idk", "tbh", "ngl", "btw", "gpu", "ssd", "vpn", "lbs", "pr", "rn", "ty", "dm", "venmo", "costco"] {
                XCTAssertNil(changed(e, w, s), "\(mode) \(w)")
                XCTAssertTrue(e.isStrongWord(w), w)
            }
        }
    }

    func testNeverCutDownToOneLetter() {
        let e = engine()
        var s = KeyFlowSettings()
        s.autocorrectAggressiveness = .turboEyesClosed
        for w in ["xu", "qi", "iu", "uw"] {
            if let c = changed(e, w, s) { XCTAssertGreaterThan(c.count, 1, "\(w) -> \(c)") }
        }
    }

    func testPastedWordsCountAsWords() {
        let e = engine()
        var s = KeyFlowSettings()
        s.autocorrectAggressiveness = .turboEyesClosed
        let before = changed(e, "zorvex", s)
        e.noteDocumentWords(in: "Midnight Zorvex — Lumeria")
        XCTAssertNil(changed(e, "zorvex", s), "was \(before ?? "nil")")
        XCTAssertNil(changed(e, "lumeria", s))
        e.clearDocumentWords()
        XCTAssertFalse(e.isStrongWord("lumeria"))
    }

    func testNamesWrittenInTheFieldAreKept() {
        let e = engine()
        e.noteFieldNames(in: "dinner with Zoyara tonight. Teh end")
        XCTAssertTrue(e.isStrongWord("zoyara"))
        // Capitalized only because it starts a sentence: not a name.
        XCTAssertFalse(e.isStrongWord("teh"))
    }

    func testCommonShortWordMissingALetter() {
        let e = engine(), s = KeyFlowSettings()
        XCTAssertEqual(changed(e, "cn", s), "can")
    }

    func testTripledLetterInsideAWordIsFixed() {
        let e = engine(), s = KeyFlowSettings()
        XCTAssertEqual(changed(e, "hobbbies", s), "hobbies")
    }

    func testATypoFixedOnceIsFixedOnItsOwnNextTime() {
        let e = engine(), s = KeyFlowSettings()
        _ = e.recordManualCorrection(from: "freind", to: "friend", settings: s)
        XCTAssertEqual(changed(e, "freind", s), "friend")
    }
}
