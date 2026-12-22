import XCTest
import QuartzCore
@testable import KeyFlowEngine

/// Fast-typing simulation: real key canvas + controller, a host field whose reported text trails the
/// truth, and fingers that roll over. Every scenario must give the same document at every lag level.
final class FastTypingTests: XCTestCase {

    enum Step {
        case type(String)
        case pause(TimeInterval)
        /// The app empties the field (Messages' Send button).
        case send
        /// The whole document must equal this right now.
        case expect(String)
    }

    struct Scenario {
        let name: String
        let steps: [Step]
        let expected: String
        var shiftStyle: TypingDriver.ShiftStyle = .tap
        var configure: (FakeTextDocumentProxy) -> Void = { _ in }
    }

    /// A proxy behaviour: how far its text trails, plus quirks of some hosts.
    struct Host {
        let name: String
        let lag: FakeTextDocumentProxy.Lag
        var quirks: (FakeTextDocumentProxy) -> Void = { _ in }
    }

    static let hosts: [Host] = [
        Host(name: "0", lag: .none),
        Host(name: "2e", lag: .edits(2)),
        Host(name: "5e", lag: .edits(5)),
        Host(name: "30ms", lag: .time(0.03)),
        Host(name: "80ms", lag: .time(0.08)),
        Host(name: "150ms", lag: .time(0.15)),
        Host(name: "400ms", lag: .time(0.4)),
        Host(name: "echo80", lag: .echo(0.08)),
        Host(name: "para80", lag: .time(0.08), quirks: { $0.paragraphOnly = true; $0.contextLimit = 120 }),
        Host(name: "ctx24/5e", lag: .edits(5), quirks: { $0.contextLimit = 24 }),
        Host(name: "late5e", lag: .edits(5), quirks: { $0.callbacksBeforeUpdate = true }),
        Host(name: "nocb5e", lag: .edits(5), quirks: { $0.textCallbacks = false; $0.selectionCallbacks = false }),
    ]

    static let scenarios: [Scenario] = [
        Scenario(name: "sentences", steps: [
            .type("Hello there how are you doing today  I think we should meet at the park tomorrow  Sounds good to me ")
        ], expected: "Hello there how are you doing today. I think we should meet at the park tomorrow. Sounds good to me "),
        Scenario(name: "typos", steps: [
            .type("I think teh weather is realy nice today  Waht do you think about it ")
        ], expected: "I think the weather is really nice today. What do you think about it "),
        Scenario(name: "punctuation", steps: [
            .type("Wait, what? Yes! It's fine. Ok see you then ")
        ], expected: "Wait, what? Yes! It's fine. Ok see you then "),
        Scenario(name: "held-space", steps: [
            .type("I saw teh dog. Teh cat, too. It was realy . Ok ")
        ], expected: "I saw the dog. The cat, too. It was really. Ok "),
        Scenario(name: "send", steps: [
            .type("See you soon"), .pause(0.3), .expect("See you soon"), .send, .pause(0.35),
            .type("Ok cool  "), .pause(0.4), .expect("Ok cool. "), .send, .pause(0.3),
            .type("Teh end ")
        ], expected: "The end "),
        Scenario(name: "send-return", steps: [
            .type("On my way\n"), .pause(0.35), .expect(""),
            .type("Be there soon\n"), .pause(0.35), .expect(""),
            .type("Thanks ")
        ], expected: "Thanks ", configure: { $0.sendOnReturn = true; $0.returnKeyType = .send }),
        Scenario(name: "shift-rollover", steps: [
            .type("Then Bob and Alice went to Paris with Sam  ⇧Later I went home ")
        ], expected: "Then Bob and Alice went to Paris with Sam. Later I went home ", shiftStyle: .rollover),
        Scenario(name: "backspace", steps: [
            .type("Hello wrold⌫⌫⌫⌫orld how are yuo⌫⌫ou doing  Fine thanks⌫⌫⌫⌫⌫⌫thanks ")
        ], expected: "Hello world how are you doing. Fine thanks "),
        Scenario(name: "newlines", steps: [
            .type("Shopping list\nMilk and eggs\nBread ")
        ], expected: "Shopping list\nMilk and eggs\nBread "),
    ]

    struct Outcome {
        let scenario: String
        let lag: String
        let document: String
        let failures: [String]
        let handlerMs: [Double]
        let slowest: [(ms: Double, what: String)]
        let deferredMs: [Double]
        let callbackMs: [Double]
    }

    func run(_ scenario: Scenario, host: Host, seed: UInt64 = 7, phone: Phone = .pro) -> Outcome {
        let session = TypingSession(lag: host.lag, seed: seed, size: phone.keyboardSize, globe: phone.homeButton) { proxy in
            host.quirks(proxy)
            scenario.configure(proxy)
        }
        session.driver.shiftStyle = scenario.shiftStyle
        var failures: [String] = []
        for step in scenario.steps {
            switch step {
            case .type(let text): session.driver.type(text)
            case .pause(let t): session.driver.pause(t)
            case .send:
                session.driver.pause(0.05)
                session.proxy.hostClear()
                session.driver.noteIntended("")
            case .expect(let text):
                session.driver.pause(0.01)
                if session.proxy.document != text { failures.append("mid: expected \(text.debugDescription), got \(session.proxy.document.debugDescription)") }
            }
        }
        session.driver.pause(1.0)
        let doc = session.proxy.document
        if doc != scenario.expected { failures.append("expected \(scenario.expected.debugDescription), got \(doc.debugDescription)") }
        return Outcome(scenario: scenario.name, lag: host.name, document: doc, failures: failures,
                       handlerMs: session.driver.handlerMs, slowest: session.driver.slowest,
                       deferredMs: session.clock.durations["keyboard"] ?? [],
                       callbackMs: session.clock.durations["host"] ?? [])
    }

    func testFastTypingMatrix() {
        var outcomes: [Outcome] = []
        for scenario in Self.scenarios {
            for host in Self.hosts {
                outcomes.append(run(scenario, host: host))
            }
        }
        report(outcomes)
        for o in outcomes where !o.failures.isEmpty {
            XCTFail("[\(o.scenario) @ lag \(o.lag)] " + o.failures.joined(separator: "; "))
        }
    }

    /// Same scenarios, several random seeds (different timing and touch spots), at the worst lags.
    func testFastTypingSeeds() {
        var outcomes: [Outcome] = []
        for scenario in Self.scenarios {
            for host in Self.hosts where ["5e", "150ms", "echo80", "para80"].contains(host.name) {
                for seed in UInt64(20)..<UInt64(24) {
                    outcomes.append(run(scenario, host: host, seed: seed))
                }
            }
        }
        for o in outcomes where !o.failures.isEmpty {
            XCTFail("[\(o.scenario) @ lag \(o.lag)] " + o.failures.joined(separator: "; "))
        }
    }

    /// Fast typing must not lose or change letters on any iPhone, upright or sideways.
    func testFastTypingOnEveryIPhone() {
        for phone in Phone.all + Phone.all.map(\.sideways) {
            for scenario in Self.scenarios where ["sentences", "typos", "punctuation", "backspace"].contains(scenario.name) {
                for host in Self.hosts where ["0", "80ms"].contains(host.name) {
                    let o = run(scenario, host: host, phone: phone)
                    if !o.failures.isEmpty { XCTFail("[\(phone.name) \(scenario.name) @ lag \(host.name)] " + o.failures.joined(separator: "; ")) }
                }
            }
        }
    }

    private func stats(_ v: [Double]) -> String {
        guard !v.isEmpty else { return "-" }
        let s = v.sorted()
        let avg = s.reduce(0, +) / Double(s.count)
        return String(format: "avg %.2f  p95 %.2f  max %.2f ms (n=%d)", avg, s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last!, s.count)
    }

    private func report(_ outcomes: [Outcome]) {
        var lines = ["", "FAST TYPING MATRIX (scenario x proxy lag)"]
        let lagNames = Self.hosts.map(\.name)
        lines.append("scenario".padding(toLength: 16, withPad: " ", startingAt: 0) + lagNames.map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
        for scenario in Self.scenarios {
            let row = outcomes.filter { $0.scenario == scenario.name }
            lines.append(scenario.name.padding(toLength: 16, withPad: " ", startingAt: 0)
                         + row.map { ($0.failures.isEmpty ? "pass" : "FAIL").padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
        }
        for o in outcomes where !o.failures.isEmpty {
            lines.append("  \(o.scenario) @ \(o.lag): \(o.failures.joined(separator: "; "))")
        }
        lines.append("touch handler (canvas + controller): " + stats(outcomes.flatMap(\.handlerMs)))
        for e in outcomes.dropFirst().flatMap(\.slowest).sorted(by: { $0.ms > $1.ms }).prefix(25) {
            lines.append(String(format: "  slow: %.1f ms  %@", e.ms, e.what))
        }
        lines.append("deferred keyboard work (bar refresh, rechecks): " + stats(outcomes.flatMap(\.deferredMs)))
        lines.append("host callbacks (textDidChange/selectionDidChange): " + stats(outcomes.flatMap(\.callbackMs)))
        print(lines.joined(separator: "\n"))
    }

    /// Typing with months of learned words and learning switched on, the way the keyboard is really used:
    /// no key may take long enough to be felt.
    func testKeysStayQuickWithALongHistory() {
        let defaults = KeyFlowConstants.sharedDefaults
        let keys = [KeyFlowConstants.personalDictStorageKey, KeyFlowConstants.personalBigramsStorageKey]
        let saved = keys.map { defaults.data(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { if let v { defaults.set(v, forKey: k) } else { defaults.removeObject(forKey: k) } } }
        LexiconStore.shared.ensureLoaded()
        let top = LexiconStore.shared.topWords(limit: 6000).map(\.word)
        var dict: [String: Int] = [:], pairs: [String: [String: Int]] = [:]
        for (i, w) in top.prefix(3000).enumerated() { dict[w] = 1 + 3000 / (i + 1) }
        for w in top.suffix(600) { dict[w + "zo"] = 4 }
        for i in 0..<5000 { pairs[top[i]] = [top[(i * 7) % 3000]: 3, "zz": 2] }
        defaults.set(try! JSONEncoder().encode(dict), forKey: keys[0])
        defaults.set(try! JSONEncoder().encode(pairs), forKey: keys[1])

        let opened = CACurrentMediaTime()
        let session = TypingSession(lag: .time(0.08)) { _ in
            var s = TypingSession.testSettings()
            s.personalVocabularyLearningEnabled = true
            s.learnFromManualCorrectionsEnabled = true
            s.learnWritingStyleEnabled = true
            s.perFieldMemoryEnabled = true
            KeyFlowSettingsStore.shared.settings = s
        }
        let opening = (CACurrentMediaTime() - opened) * 1000
        for line in ["I think teh keyboardis feelign slow today  ", "Can you pickup somemilk onthe way home  ", "Its strugglng toseparate words it seems  ",
                     "We shouldprobably leave a little earlier  ", "Thanksfor helping me withthe move yesterday  "] {
            session.driver.type(line)
            session.driver.pause(0.4)
        }
        let typical = session.driver.handlerMs.sorted()
        #if DEBUG
        let limit = 8.0
        #else
        let limit = 3.0
        #endif
        // 95% of keys; the old engine took 5.5 ms here in a Release build.
        XCTAssertLessThan(typical[typical.count * 95 / 100], limit, "Typing got slow with a long history")
        let bar = session.clock.durations["keyboard"] ?? []
        print("PERF open \(String(format: "%.1f", opening)) ms\nPERF keys " + stats(session.driver.handlerMs) + "\nPERF bar " + stats(bar))
        for e in session.driver.slowest.sorted(by: { $0.ms > $1.ms }).prefix(12) { print(String(format: "PERF slow %.1f ms %@", e.ms, e.what)) }
        let again = CACurrentMediaTime()
        let second = TypingSession(lag: .none)
        print(String(format: "PERF reopen %.1f ms", (CACurrentMediaTime() - again) * 1000), second.proxy.document)
        print("PERF text \(session.proxy.document)")
        print("PERF breakdown \(Self.barBreakdown(session.vc))")
    }

    static func barBreakdown(_ vc: TestKeyboardViewController) -> String {
        var a: [Double] = [], b: [Double] = []
        for _ in 0..<40 {
            let t0 = CACurrentMediaTime(); _ = vc.buildTopBarState()
            let t1 = CACurrentMediaTime(); vc.refreshTopBarNow()
            a.append((t1 - t0) * 1000); b.append((CACurrentMediaTime() - t1) * 1000)
        }
        return String(format: "state %.2f ms, state+render %.2f ms", a.sorted()[20], b.sorted()[20])
    }

    /// Shift and layer changes happen mid-burst (auto-capitals, "123" for punctuation): they must be cheap.
    func testShiftAndLayerSwitchCost() {
        let session = TypingSession(lag: .none)
        let canvas = session.vc.keyCanvas
        func time(_ body: () -> Void) -> Double {
            let s = CACurrentMediaTime(); body(); return (CACurrentMediaTime() - s) * 1000
        }
        var shift: [Double] = [], layer: [Double] = []
        for _ in 0..<20 {
            shift.append(time { canvas.shiftState = .shifted })
            shift.append(time { canvas.shiftState = .off })
            layer.append(time { canvas.layerMode = .numbers })
            layer.append(time { canvas.layerMode = .letters })
        }
        print("SHIFT SWITCH: " + stats(shift) + "\nLAYER SWITCH: " + stats(Array(layer.dropFirst())))
    }

    /// Suggestion-bar refresh cost in the middle of words and between words.
    func testSuggestionBarRefreshCost() {
        let session = TypingSession(lag: .none)
        var ms: [Double] = []
        for word in "the quick brown fox jumps over teh lazy dog and then realy runs away".split(separator: " ") {
            for ch in word {
                session.driver.type(String(ch))
                session.driver.pause(0.01)
                let start = CACurrentMediaTime()
                session.vc.refreshTopBarNow()
                ms.append((CACurrentMediaTime() - start) * 1000)
            }
            session.driver.type(" ")
            session.driver.pause(0.01)
            let start = CACurrentMediaTime()
            session.vc.refreshTopBarNow()
            ms.append((CACurrentMediaTime() - start) * 1000)
        }
        print("SUGGESTION BAR REFRESH: " + stats(Array(ms.dropFirst(2))))
    }

    func testLongPressSuggestedEmojiChangesDefaultAndReplacesWord() {
        defer { EmojiEngine.shared.removeCustomDefault(forWord: "haha") }
        EmojiEngine.shared.removeCustomDefault(forWord: "haha")
        let session = TypingSession(lag: .none)
        session.driver.type("haha")
        session.driver.pause(0.2)
        session.vc.topBarDidLongPressEmoji("😂")
        session.vc.emojiPickerDidSelectEmoji("💀")
        XCTAssertEqual(session.proxy.document, "💀 ")
        XCTAssertEqual(EmojiEngine.shared.recommendedEmojis(forWord: "haha", limit: 1).first, "💀")
    }

    func testLiveInlineEmojiSearchDoesNotTypeIntoDocument() {
        let session = TypingSession(lag: .none)
        session.driver.type("hi ")
        session.driver.pause(0.2)
        session.vc.emojiPickerDidRequestSearch()
        session.driver.type("fire")
        session.driver.pause(0.2)
        // Search query stays out of the host text field.
        XCTAssertEqual(session.proxy.document, "Hi ")
        session.vc.topBarDidSelectEmoji("🔥")
        XCTAssertEqual(session.proxy.document, "Hi 🔥 ")
    }

    func testSmartSelectionWrappingWrapsSelectedText() {
        let session = TypingSession(lag: .none)
        session.proxy.resetSelection(before: "say ", selected: "hello", after: "")
        session.vc.textDidChange(nil)
        session.vc.canvasDidTapCharacter("(", normalizedPoint: nil)
        XCTAssertEqual(session.proxy.document, "say (hello)")
    }

    func testFormattingReplacesOnlySelectionAndCanUndo() {
        let session = TypingSession(lag: .none)
        session.proxy.resetSelection(before: "say ", selected: "Hi", after: "!")
        session.vc.textDidChange(nil)
        session.vc.topBarDidTrigger(.toggleFormat)
        session.vc.topBarDidTrigger(.format(.bold))
        XCTAssertEqual(session.proxy.document, "say 𝗛𝗶!")
        session.vc.topBarDidTapUndo()
        // Even .none delivers the host's selection callback on the next clock tick.
        session.driver.pause(0.25)
        XCTAssertEqual(session.proxy.document, "say Hi!")
        session.vc.topBarDidTapRedo()
        session.driver.pause(0.25)
        XCTAssertEqual(session.proxy.document, "say 𝗛𝗶!")
    }

    func testFormattingDoesNotOverwriteChangedSelection() {
        let session = TypingSession(lag: .none)
        session.proxy.resetSelection(before: "", selected: "old")
        session.vc.topBarDidTrigger(.toggleFormat)
        session.proxy.resetSelection(before: "", selected: "new")
        session.vc.topBarDidTrigger(.format(.italic))
        XCTAssertEqual(session.proxy.document, "new")
    }

    func testLongPressOTPClearsCodeWithoutInserting() {
        let session = TypingSession(lag: .none)
        ClipboardStore.shared.storeExternalOTP("918273")
        XCTAssertEqual(ClipboardStore.shared.activeOTPCode, "918273")
        session.vc.topBarDidLongPressAction(.pasteOTP("918273"))
        XCTAssertNil(ClipboardStore.shared.activeOTPCode)
        XCTAssertEqual(session.proxy.document, "")
    }
}
