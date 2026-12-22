import XCTest
@testable import KeyFlowEngine

final class PersonalPredictionTests: XCTestCase {

    private var settings: KeyFlowSettings!
    private var engine: SpatialAutocorrectEngine!

    override func setUp() {
        super.setUp()
        BigramStore.shared.ensureLoaded()
        LexiconStore.shared.ensureLoaded()
        settings = KeyFlowSettings()
        engine = SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: "com.keyflow.personaltests.\(UUID().uuidString)")!)
    }

    /// Suggestions for the text before the caret ("let me " predicts the next word; "how are y" completes "y").
    private func bar(_ text: String) -> [String] {
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let current = words.removeLast()
        return engine.suggestions(for: current, previousWords: words, settings: settings)
            .filter { $0.reason != "literal" && $0.reason != "exact" }.map(\.word)
    }

    private func type(_ sentence: String, times: Int = 1) {
        for _ in 0..<times {
            var previous: String?
            for w in sentence.split(separator: " ").map(String.init) {
                engine.recordAcceptedWord(w, previousWord: previous, settings: settings)
                previous = w
            }
        }
    }

    func testPredictionsUseTheTwoWordsBefore() {
        XCTAssertEqual(bar("let me ").first, "know")
        XCTAssertTrue(bar("see you ").prefix(3).contains("later"), "\(bar("see you "))")
        XCTAssertTrue(bar("can you ").prefix(3).contains("send") || bar("can you ").prefix(3).contains("help"), "\(bar("can you "))")
        let afterAreYou = bar("what are you ")
        XCTAssertFalse(afterAreYou.contains("are"), "\(afterAreYou)")
        XCTAssertEqual(afterAreYou.first, "doing")
    }

    func testCompletesFromTheFirstLetter() {
        XCTAssertTrue(bar("how are y").prefix(2).contains("you"), "\(bar("how are y"))")
        XCTAssertTrue(bar("thank y").prefix(2).contains("you"), "\(bar("thank y"))")
        XCTAssertTrue(bar("I'm on my w").prefix(2).contains("way"), "\(bar("I'm on my w"))")
        XCTAssertTrue(bar("I'll be th").prefix(2).contains("there"), "\(bar("I'll be th"))")
    }

    func testLearnsWhatYouSay() {
        XCTAssertNotEqual(bar("sounds good ").first, "bro")
        for s in ["yo bro what are you doing tonight", "bro im heading to the gym", "lmk when you are free",
                  "heading to the gym now", "yo bro wanna grab food", "im down for that", "sounds good bro"] {
            type(s, times: 4)
        }
        XCTAssertEqual(bar("sounds good ").first, "bro")
        XCTAssertEqual(bar("heading to the ").first, "gym")
        XCTAssertEqual(bar("yo ").first, "bro")
        XCTAssertTrue(bar("wanna g").prefix(2).contains("grab"), "\(bar("wanna g"))")
        XCTAssertTrue(bar("im d").prefix(2).contains("down"), "\(bar("im d"))")
        XCTAssertTrue(bar("lm").prefix(2).contains("lmk"), "\(bar("lm"))")
        engine.clearPersonalDictionary()
        XCTAssertNotEqual(bar("sounds good ").first, "bro")
    }

    func testWordsYouKeepTypingCanBeSlid() {
        let swipe = SwipeTypingEngine()
        swipe.buildAllTemplatesNow()
        func slide(_ word: String) -> String? {
            swipe.decodeSwipe(normalizedPoints: swipe.idealPath(for: word), settings: settings).first?.word
        }
        swipe.setExtraWords(engine.swipeVocabulary())
        XCTAssertNotEqual(slide("lmk"), "lmk")
        let before = engine.vocabularyVersion
        type("lmk", times: 3)
        XCTAssertGreaterThan(engine.vocabularyVersion, before, "Reaching the threshold refreshes slide-to-type")
        swipe.setExtraWords(engine.swipeVocabulary())
        XCTAssertEqual(slide("lmk"), "lmk")
        // Common words still slide as before.
        for w in ["the", "hello", "will", "good", "link"] { XCTAssertEqual(slide(w), w) }
        swipe.setExtraWords([])
    }

    func testContactNames() {
        engine.setContactNames(["Kaelan", "Brielle", "Will", "Okonkwo"])
        XCTAssertEqual(bar("I saw kaelna").first, "Kaelan")
        XCTAssertEqual(bar("okonkow").first, "Okonkwo")
        XCTAssertTrue(bar("hey kae").prefix(2).contains("Kaelan"), "\(bar("hey kae"))")
        XCTAssertNil(engine.bestAutocorrection(for: "Kaelan", settings: settings), "A contact's name is never corrected")
        // A name that is also a common word stays a word.
        XCTAssertNil(engine.bestAutocorrection(for: "will", settings: settings))
        let swipe = SwipeTypingEngine()
        swipe.buildAllTemplatesNow()
        swipe.setExtraWords(engine.swipeVocabulary())
        XCTAssertEqual(swipe.decodeSwipe(normalizedPoints: swipe.idealPath(for: "kaelan"), settings: settings).first?.word, "Kaelan")
        XCTAssertEqual(swipe.decodeSwipe(normalizedPoints: swipe.idealPath(for: "will"), settings: settings).first?.word, "will")
        swipe.setExtraWords([])
    }
}
