import XCTest
@testable import KeyFlowEngine

/// Fast-typing mistakes other than landing on the key next door: a letter left out, a second key
/// brushed on the way, two letters in the wrong order, a doubled letter, and a thumb that lands on
/// the bottom row instead of the space bar. Each kind is typed over the common words and scored on its own.
final class TypoKindBenchmarkTests: XCTestCase {

    private var testDefaults: UserDefaults!
    private var settings: KeyFlowSettings!
    private var autocorrect: SpatialAutocorrectEngine!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "com.keyflow.tests.\(UUID().uuidString)")!
        settings = KeyFlowSettings()
        BigramStore.shared.ensureLoaded()
        autocorrect = SpatialAutocorrectEngine(defaults: testDefaults)
    }

    private struct LCG {
        var s: UInt64
        mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) }
        mutating func gauss() -> Double { let u = max(1e-9, next()), v = next(); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) }
        mutating func int(_ n: Int) -> Int { min(n - 1, Int(next() * Double(n))) }
    }

    enum Kind: String, CaseIterable { case omitted, extra, swapped, doubled, undoubled, spaceOnLetter, spaceOnLetterTypo }

    private static let centers = AppleKeyboardLayout.normalizedQWERTYCenters

    /// A tap aimed at `ch`, landing a little off (far tighter than the sloppy-typing benchmark, so the
    /// mistake being measured is the only one in most words).
    private func tap(_ ch: Character, _ rng: inout LCG, spread: Double = 0.45) -> TouchSample {
        let c = Self.centers[ch]!
        let p = CGPoint(x: c.x + CGFloat(rng.gauss() * 0.036 * spread), y: c.y + CGFloat(rng.gauss() * 0.09 * spread))
        return registered(p)
    }

    private func registered(_ p: CGPoint) -> TouchSample {
        let hit = Self.centers.min { hypot($0.value.x - p.x, ($0.value.y - p.y) * 0.41) < hypot($1.value.x - p.x, ($1.value.y - p.y) * 0.41) }!.key
        return TouchSample(character: hit, normalizedPoint: p)
    }

    private func neighbours(of ch: Character) -> [Character] {
        let c = Self.centers[ch]!
        return Self.centers.filter { $0.key != ch && hypot($0.value.x - c.x, ($0.value.y - c.y) * 0.41) < 0.145 }.map(\.key).sorted()
    }

    /// A thumb aiming for the space bar that lands on the lower half of a bottom-row key instead.
    private func spaceMiss(_ rng: inout LCG) -> TouchSample {
        let key = Array("cvbnm")[rng.int(5)]
        let c = Self.centers[key]!
        return registered(CGPoint(x: c.x + CGFloat(rng.gauss() * 0.02), y: 0.93 + CGFloat(abs(rng.gauss()) * 0.03)))
    }

    private func mistype(_ w: String, kind: Kind, _ rng: inout LCG) -> [TouchSample]? {
        let chars = Array(w)
        var out: [TouchSample] = []
        switch kind {
        case .omitted:
            guard chars.count >= 4 else { return nil }
            let skip = 1 + rng.int(chars.count - 1)
            for (i, ch) in chars.enumerated() where i != skip { out.append(tap(ch, &rng)) }
        case .extra:
            guard chars.count >= 4 else { return nil }
            let at = rng.int(chars.count)
            let near = neighbours(of: chars[at])
            guard !near.isEmpty else { return nil }
            let other = near[rng.int(near.count)]
            let before = rng.next() < 0.5
            for (i, ch) in chars.enumerated() {
                if i == at && before { out.append(tap(other, &rng)) }
                out.append(tap(ch, &rng))
                if i == at && !before { out.append(tap(other, &rng)) }
            }
        case .swapped:
            guard chars.count >= 4 else { return nil }
            let spots = (0..<(chars.count - 1)).filter { chars[$0] != chars[$0 + 1] }
            guard !spots.isEmpty else { return nil }
            let at = spots[rng.int(spots.count)]
            var c = chars
            c.swapAt(at, at + 1)
            for ch in c { out.append(tap(ch, &rng)) }
        case .doubled:
            guard chars.count >= 3 else { return nil }
            let at = rng.int(chars.count)
            for (i, ch) in chars.enumerated() {
                let t = tap(ch, &rng)
                out.append(t)
                if i == at { out.append(t) }
            }
        case .undoubled:
            guard let at = (1..<chars.count).first(where: { chars[$0] == chars[$0 - 1] }) else { return nil }
            for (i, ch) in chars.enumerated() where i != at { out.append(tap(ch, &rng)) }
        case .spaceOnLetter, .spaceOnLetterTypo:
            return nil
        }
        return out
    }

    private func typed(_ samples: [TouchSample]) -> String { String(samples.map(\.character)) }

    struct Result { var fixed = 0, total = 0, misses: [String] = [] }

    func runKinds() -> [Kind: Result] {
        let words = LexiconStore.shared.topWords(limit: 3000).map(\.word).filter { $0.count >= 3 && !$0.contains("'") }
        var results: [Kind: Result] = [:]
        for kind in Self.kinds {
            var rng = LCG(s: 1234)
            var r = Result()
            if kind == .spaceOnLetter || kind == .spaceOnLetterTypo {
                for head in LexiconStore.shared.topWords(limit: 400).map(\.word) where !head.contains("'") && head.count >= 2 {
                    for (next, _) in BigramStore.shared.topFollowers(head).prefix(4) where !next.contains("'") && next.count >= 2 {
                        let spread = kind == .spaceOnLetterTypo ? 1.0 : 0.45
                        let samples = head.map { tap($0, &rng, spread: spread) } + [spaceMiss(&rng)] + next.map { tap($0, &rng, spread: spread) }
                        let t = typed(samples)
                        let want = "\(head) \(next)"
                        let got = (autocorrect.bestAutocorrection(for: t, touchSamples: samples, settings: settings) ?? t).lowercased()
                        r.total += 1
                        if got == want { r.fixed += 1 } else if r.misses.count < 30 { r.misses.append("\(want):\(t)->\(got)") }
                    }
                }
            } else {
                for w in words {
                    guard let samples = mistype(w, kind: kind, &rng) else { continue }
                    let t = typed(samples)
                    // The slip happened to spell another word: nothing to tell it from typing that word.
                    if t != w, autocorrect.isValidWord(t), LexiconStore.shared.contains(t) { continue }
                    let got = (autocorrect.bestAutocorrection(for: t, touchSamples: samples, settings: settings) ?? t).lowercased()
                    r.total += 1
                    if got == w { r.fixed += 1 } else if r.misses.count < 30 { r.misses.append("\(w):\(t)->\(got)") }
                    if Self.diag, got != w, r.total % 3 == 0 {
                        let s = autocorrect.suggestions(for: t, touchSamples: samples, settings: settings)
                        print("DIAG \(kind.rawValue) \(w):\(t) valid=\(autocorrect.isValidWord(t)) lp=\(LexiconStore.shared.logProb(t) ?? 0) wlp=\(LexiconStore.shared.logProb(w) ?? 0) :: " + s.map { "\($0.word)|\(String(format: "%.1f", $0.score))|\($0.reason)|\($0.isAutoCommit)" }.joined(separator: "  "))
                    }
                }
            }
            results[kind] = r
        }
        return results
    }

    static var diag = false
    static var kinds = Kind.allCases

    /// The sloppy-typing benchmark from KeyFlowEngineTests (neighbouring-key slips only).
    func sloppy() -> (fixed: Int, harmed: Int, total: Int) {
        var rng = LCG(s: 7)
        let words = LexiconStore.shared.topWords(limit: 3000).map(\.word).filter { $0.count >= 3 && !$0.contains("'") }
        var correct = 0, harmed = 0
        for w in words {
            let samples = w.map { tap($0, &rng, spread: 1) }
            let t = typed(samples)
            if (autocorrect.bestAutocorrection(for: t, touchSamples: samples, settings: settings) ?? t).lowercased() == w { correct += 1 }
            if let changed = autocorrect.bestAutocorrection(for: w, settings: settings), changed.lowercased() != w { harmed += 1 }
        }
        return (correct, harmed, words.count)
    }

    /// Left-out letters, brushed extra keys, bounced doubles and a thumb landing above the space bar
    /// are each fixed most of the time.
    func testFastTypingSlipsAreFixed() {
        Self.kinds = [.omitted, .extra, .doubled, .spaceOnLetter]
        let results = runKinds()
        let floors: [Kind: Double] = [.omitted: 0.72, .extra: 0.94, .doubled: 0.91, .spaceOnLetter: 0.95]
        for (kind, floor) in floors {
            let r = results[kind]!
            let rate = Double(r.fixed) / Double(max(1, r.total))
            XCTAssertGreaterThanOrEqual(rate, floor, "\(kind.rawValue) fixed \(r.fixed)/\(r.total); misses: \(r.misses)")
        }
    }

    func testTypoKindBenchmark() {
        Self.kinds = Kind.allCases
        let results = runKinds()
        for kind in Kind.allCases {
            let r = results[kind]!
            print("TYPOKIND \(kind.rawValue) fixed \(r.fixed)/\(r.total) = \(String(format: "%.1f", 100 * Double(r.fixed) / Double(max(1, r.total))))%  misses: \(r.misses)")
        }
    }
}
