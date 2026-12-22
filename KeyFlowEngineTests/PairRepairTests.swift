import XCTest
@testable import KeyFlowEngine

/// The space bar pressed one letter early or late ("th ebest", "an dthe"), or hit in place of a letter ("thi g").
final class PairRepairTests: XCTestCase {
    private typealias S = SentenceTypingTests
    private var settings = KeyFlowSettings()
    private var engine: SpatialAutocorrectEngine!

    override func setUp() {
        super.setUp()
        LexiconStore.shared.ensureLoaded()
        BigramStore.shared.ensureLoaded()
        engine = SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: "com.keyflow.tests.\(UUID().uuidString)")!)
    }

    private func centred(_ w: String) -> [TouchSample] { w.compactMap { ch in S.centers[ch].map { TouchSample(character: ch, normalizedPoint: $0) } } }

    enum Slip: CaseIterable { case early, late, inPlaceOfLetter, none }

    /// Types `a` then `b` like the keyboard does and returns what ends up in the field.
    private func type(_ a: String, _ b: String, previous: [String]) -> String {
        let first = engine.bestAutocorrection(for: a, touchSamples: centred(a), previousWords: previous, settings: settings) ?? a
        let second = engine.bestAutocorrection(for: b, touchSamples: centred(b), previousWords: previous + [first], settings: settings) ?? b
        if let fix = engine.repairedPair(a, b, shown: first, corrected: second, previous: previous.last, settings: settings) {
            return (fix.first.map { $0 + " " } ?? "") + fix.second
        }
        return first + " " + second
    }

    func run(_ sentences: [[String]], _ slip: Slip) -> (ok: Int, total: Int, misses: [String]) {
        var ok = 0, total = 0, misses: [String] = []
        for words in sentences {
            for i in words.indices {
                let before = Array(words[..<i].suffix(4)), w = words[i]
                var a = w, b = "", want = w
                switch slip {
                case .inPlaceOfLetter:
                    guard w.count >= 4, let k = w.indices.dropFirst().dropLast().first(where: { "cvbnm".contains(w[$0]) }) else { continue }
                    a = String(w[..<k]); b = String(w[w.index(after: k)...])
                case .early, .late, .none:
                    guard i + 1 < words.count else { continue }
                    b = words[i + 1]; want = w + " " + b
                    if slip == .early { guard a.count >= 2 else { continue }; b = String(a.removeLast()) + b }
                    if slip == .late { guard b.count >= 2 else { continue }; a.append(b.removeFirst()) }
                }
                total += 1
                let got = type(a, b, previous: before)
                if got.lowercased() == want { ok += 1 } else { misses.append("\(want): \(a) \(b) -> \(got)") }
            }
        }
        return (ok, total, misses)
    }

    func testNamesReport() {
        var changed: [String] = []
        for w in S.unknownWords { for (a, b) in [("the", w), ("my", w), (w, "is"), (w, "and"), ("a", w), (w, "a")] {
            let got = type(a, b, previous: ["like"])
            let alone = engine.bestAutocorrection(for: b, touchSamples: centred(b), previousWords: ["like", a], settings: settings) ?? b
            let head = engine.bestAutocorrection(for: a, touchSamples: centred(a), previousWords: ["like"], settings: settings) ?? a
            if got != head + " " + alone { changed.append("\(a) \(b) -> \(got)") }
        } }
        print("PAIR names moved \(changed.count)/\(S.unknownWords.count * 6): \(changed)")
        XCTAssertEqual(changed, [], "a name or a rare word was glued to its neighbour")
        // Letters and initials written on their own.
        var odd: [String] = []
        for line in ["vitamin d is good", "plan b was better", "a t shirt", "x y and z", "team a won", "i got a b on it", "size m please", "u r right", "a c unit", "grade c meat", "the b team", "e bike", "group c is next", "it is a d minus", "hep c test", "type o blood", "the g train", "a k run", "my p o box", "she has a d cup", "v neck", "exhibit a and b", "do re mi", "la la land", "uh huh", "ha ha", "go go go", "so so good", "no no no"] {
            let w = line.split(separator: " ").map(String.init)
            for i in 0..<(w.count - 1) {
                let got = type(w[i], w[i + 1], previous: Array(w[..<i]))
                if got.lowercased() != "\(w[i]) \(w[i + 1])" { odd.append("\(w[i]) \(w[i + 1]) -> \(got)") }
            }
        }
        print("PAIR initials changed \(odd)")
        XCTAssertLessThanOrEqual(odd.count, 4, "\(odd)")
    }

    /// Correct text the space bar had nothing to do with. Only single-word fixes may touch it.
    func testCorrectTextIsNeverRearranged() {
        let lines = """
        hes hot|i think hes at work|shes at home|hes old|whats hot|thats low|im any good|dont ask|cant eat|its hard|youre all set|theyre at it|wheres the|lets eat|didnt he|isnt it|whos there|ill be
        such a swell day|what a swell party|he wet his pants|kick his butt here|form any line|for many years|the wet hen|a new era|no win here|can the soup|car park|bath tub|her eyes|here yes|the men|an o in it|not o but e|the e key|go e or w
        there is no e in it|love you g|the word for e|with an s|plan c works|vitamin c helps|a big x|the letter n is|i got a c|see you n me|you n i|rock n roll|just a m|mr b said|k thanks|ok k|t shirt|u there|r u ok|y not
        la was fun|la show|the la river|uk trip|dr smith|mr hall|vs them|st louis|my bf said|her gf is|ai art|el paso|de la|jo said|al is|ed went|ny trip|pe class|er visit|un vote
        haha yeah|lol same|omg no|idk man|nah im good|gonna go|wanna eat|gotta run|kinda sad|sorta ok|yall come|yup it|bruh what|ugh fine|hmm ok|aint it|tryna eat
        """.split(whereSeparator: { $0 == "|" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init) }
        var moved: [String] = []
        for w in lines { for i in 0..<max(0, w.count - 1) {
            let before = Array(w[..<i].suffix(4))
            let first = engine.bestAutocorrection(for: w[i], touchSamples: centred(w[i]), previousWords: before, settings: settings) ?? w[i]
            let second = engine.bestAutocorrection(for: w[i + 1], touchSamples: centred(w[i + 1]), previousWords: before + [first], settings: settings) ?? w[i + 1]
            if let r = engine.repairedPair(w[i], w[i + 1], shown: first, corrected: second, previous: before.last, settings: settings) {
                moved.append("\(w[i]) \(w[i + 1]) -> \(r.first ?? "") \(r.second)")
            }
        } }
        print("PAIR correct text moved \(moved)")
        XCTAssertEqual(moved, [])
    }

    /// Every listed word beside common words: what still gets rearranged should be scraps, not words.
    func testListedWordsBesideCommonOnes() {
        let common = ["the", "is", "was", "and", "you", "he", "it", "at", "on", "in", "here", "to", "of", "all", "my", "his", "a", "for", "not", "are"]
        let listed = LexiconStore.shared.topWords(limit: 40_000).map(\.word)
        var moved: [String] = [], total = 0
        for (i, w) in listed.enumerated() where i % 3 == 0 && w.count >= 2 {
            let c = common[(i / 3) % common.count]
            for (a, b) in [(w, c), (c, w)] {
                total += 1
                // As if single-word autocorrect left both alone.
                if let r = engine.repairedPair(a, b, shown: a, corrected: b, settings: settings) { moved.append("\(a) \(b) -> \(r.first ?? "") \(r.second)") }
            }
        }
        print("PAIR listed words moved \(moved.count)/\(total): \(moved.prefix(80).joined(separator: " | "))")
        XCTAssertLessThan(Double(moved.count) / Double(total), 0.02)
    }

    func testReport() {
        for (name, set) in [("tuned", S.sentences), ("heldout", S.heldOut)] {
            for slip in Slip.allCases {
                let r = run(set, slip)
                print("PAIR \(name) \(slip) \(r.ok)/\(r.total) = \(100 * r.ok / max(1, r.total))%  \(name == "tuned" || slip == .none ? r.misses.prefix(25).joined(separator: " | ") : "")")
                let floor: Double
                switch slip { case .none: floor = 1; case .early: floor = 0.92; case .late: floor = 0.95; case .inPlaceOfLetter: floor = 0.85 }
                XCTAssertGreaterThanOrEqual(Double(r.ok) / Double(max(1, r.total)), floor, "\(name) \(slip): \(r.misses)")
            }
        }
    }
}
