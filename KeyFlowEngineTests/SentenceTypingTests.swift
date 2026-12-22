import XCTest
@testable import KeyFlowEngine

/// Whole sentences typed the way thumbs really type: a bit off-centre, with letters dropped, doubled
/// or swapped, and with the space bar missed (not pressed at all, or a letter above it hit instead).
/// Each word is corrected with the corrected words before it as context, like in the keyboard.
final class SentenceTypingTests: XCTestCase {

    private var settings: KeyFlowSettings!
    private var engine: SpatialAutocorrectEngine!

    override func setUp() {
        super.setUp()
        settings = KeyFlowSettings()
        LexiconStore.shared.ensureLoaded()
        BigramStore.shared.ensureLoaded()
        engine = SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: "com.keyflow.tests.\(UUID().uuidString)")!)
    }

    static let sentences = """
    the keyboard is feeling kind of slow and it is not fixing my words
    can you pick up some milk on the way home from work
    i think we should leave a little earlier so we miss the traffic
    did you see what happened at the end of the game last night
    let me know when you get there and i will come outside
    i was going to call you but my phone died on the train
    we are having dinner with my parents on friday if you want to come
    the meeting got moved to three so i have some free time now
    she said the package should be here by tomorrow morning
    please send me the address again because i lost it
    it was really good to see you and everyone else today
    i need to finish this report before the end of the day
    do you want to watch a movie or just go to bed early
    my car is making a weird noise again and i hate it
    what time does the store close on sunday
    thank you so much for helping me with the move
    they told me it would only take a couple of minutes
    we could go for a walk after lunch if the weather is nice
    i have no idea where i put my keys this morning
    make sure you lock the door when you leave the house
    he is running late but he should be there in ten minutes
    this is the best pizza i have ever had in my life
    are you still coming over tonight or did something come up
    i will let you know as soon as i hear back from them
    the kids are finally asleep so we can talk now
    you should try to get some rest before the big day
    i just want to make sure that everything is working properly
    there are a lot of people waiting in line right now
    how much did you pay for the new couch in the living room
    we need to fix the problem and then test it again
    """.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }

    /// Kept apart from the list above, which the engine's constants were tuned on.
    static let heldOut = """
    my sister is getting married in the spring and i am so excited
    could you please turn the music down a little bit
    i forgot to bring my lunch so i am going to order something
    the doctor said that i should drink more water every day
    is there any chance we can meet up later this week
    they are building a new school right next to our house
    i really like the color you picked for the bedroom
    we stayed up way too late talking about old times
    can someone tell me how to change the settings on this thing
    he always forgets to take out the trash on tuesday
    i do not think that is what she meant when she said it
    the food was great but the service was pretty slow
    you can stay with us for as long as you need to
    i have been trying to reach you since yesterday afternoon
    remember to charge your phone before we go on the trip
    it looks like it might rain so bring a jacket with you
    our flight was delayed for two hours because of the snow
    i am at the front of the building next to the parking lot
    that sounds like a great plan so count me in
    would you mind if i borrowed your truck this weekend
    """.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }

    struct LCG {
        var s: UInt64
        mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) }
        mutating func gauss() -> Double { let u = max(1e-9, next()), v = next(); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) }
    }

    static let centers = AppleKeyboardLayout.normalizedQWERTYCenters

    static func registered(_ p: CGPoint) -> TouchSample {
        let hit = centers.min { hypot($0.value.x - p.x, ($0.value.y - p.y) * 0.41) < hypot($1.value.x - p.x, ($1.value.y - p.y) * 0.41) }!.key
        return TouchSample(character: hit, normalizedPoint: p)
    }

    /// One word, tapped `sloppiness` times as loosely as a careful typist, with dropped, doubled and swapped letters.
    static func tapped(_ word: String, sloppiness: Double, slips: Double, _ rng: inout LCG) -> [TouchSample] {
        var chars = Array(word)
        if chars.count >= 4, rng.next() < 0.05 * slips { let i = min(chars.count - 2, Int(rng.next() * Double(chars.count - 1))); chars.swapAt(i, i + 1) }
        if chars.count >= 4, rng.next() < 0.05 * slips { chars.remove(at: 1 + min(chars.count - 2, Int(rng.next() * Double(chars.count - 1)))) }
        if chars.count >= 3, rng.next() < 0.03 * slips { let i = min(chars.count - 1, Int(rng.next() * Double(chars.count))); chars.insert(chars[i], at: i) }
        return chars.map { ch in
            let c = centers[ch]!
            return registered(CGPoint(x: c.x + CGFloat(rng.gauss() * 0.036 * sloppiness), y: c.y + CGFloat(rng.gauss() * 0.09 * sloppiness)))
        }
    }

    enum Join: String, CaseIterable { case none, dropped, onLetter, droppedTwice }

    struct Score { var ok = 0, total = 0, misses: [String] = []; var rate: Double { Double(ok) / Double(max(1, total)) } }

    /// Types every sentence; every third word or so is run into the next the way `join` says.
    func run(_ sentences: [[String]], join: Join, sloppiness: Double, slips: Double, seed: UInt64) -> Score {
        var rng = LCG(s: seed)
        var out = Score()
        for words in sentences {
            var i = 0
            var previous: [String] = []
            while i < words.count {
                var parts = [words[i]]
                if join != .none, rng.next() < 0.5 {
                    if i + 1 < words.count { parts.append(words[i + 1]) }
                    if join == .droppedTwice, i + 2 < words.count { parts.append(words[i + 2]) }
                }
                var samples: [TouchSample] = []
                for (k, w) in parts.enumerated() {
                    if k > 0, join == .onLetter {
                        let c = Self.centers[Array("cvbnm")[min(4, Int(rng.next() * 5))]]!
                        samples.append(Self.registered(CGPoint(x: c.x + CGFloat(rng.gauss() * 0.02), y: 0.93 + CGFloat(abs(rng.gauss()) * 0.03))))
                    }
                    samples += Self.tapped(w, sloppiness: sloppiness, slips: slips, &rng)
                }
                let typed = String(samples.map(\.character))
                let want = parts.joined(separator: " ")
                let got = (engine.bestAutocorrection(for: typed, touchSamples: samples, previousWords: Array(previous.suffix(4)), settings: settings) ?? typed).lowercased()
                if parts.count > 1 || join == .none {
                    out.total += 1
                    if got == want { out.ok += 1 } else if out.misses.count < 40 { out.misses.append("\(want):\(typed)->\(got)") }
                }
                previous += parts
                i += parts.count
            }
        }
        return out
    }

    func testSentenceReport() {
        for (name, set) in [("tuned", Self.sentences), ("heldout", Self.heldOut)] {
            for join in Join.allCases {
                for (label, sloppy, slips) in [("clean", 0.4, 0.0), ("typical", 0.8, 0.6), ("fast", 1.0, 1.5)] {
                    let r = run(set, join: join, sloppiness: sloppy, slips: slips, seed: 99)
                    print("SENT \(name) \(join.rawValue) \(label) \(r.ok)/\(r.total) = \(String(format: "%.1f", 100 * r.rate))%  \(name == "tuned" ? r.misses.prefix(14).joined(separator: "  ") : "")")
                }
            }
        }
    }

    /// Time per lookup with a year of learned words, in this build configuration.
    func testLookupTime() {
        let defaults = UserDefaults(suiteName: "com.keyflow.tests.\(UUID().uuidString)")!
        var dict: [String: Int] = [:], pairs: [String: [String: Int]] = [:]
        let top = LexiconStore.shared.topWords(limit: 6000).map(\.word)
        for (i, w) in top.prefix(3000).enumerated() { dict[w] = 1 + 3000 / (i + 1) }
        for w in top.suffix(600) { dict[w + "zo"] = 4 }
        for i in 0..<5000 { pairs[top[i]] = [top[(i * 7) % 3000]: 3, "zz": 2] }
        defaults.set(try! JSONEncoder().encode(dict), forKey: KeyFlowConstants.personalDictStorageKey)
        defaults.set(try! JSONEncoder().encode(pairs), forKey: KeyFlowConstants.personalBigramsStorageKey)
        let e = SpatialAutocorrectEngine(defaults: defaults)
        var rng = LCG(s: 5)
        SpatialAutocorrectEngine.warmUpSpellChecker()
        Thread.sleep(forTimeInterval: 0.3)
        var slow: [(String, Double)] = []
        var times: [Double] = [], commits: [Double] = [], worst = ("", 0.0)
        for words in Self.sentences.prefix(12) {
            var previous: [String] = []
            var i = 0
            while i < words.count {
                var samples = Self.tapped(words[i], sloppiness: 1, slips: 1, &rng)
                if rng.next() < 0.3, i + 1 < words.count { samples += Self.tapped(words[i + 1], sloppiness: 1, slips: 1, &rng) }
                let typed = Array(samples.map(\.character))
                for n in 1...typed.count {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    _ = e.suggestions(for: String(typed[..<n]), touchSamples: Array(samples[..<n]), previousWords: previous, settings: settings)
                    let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    times.append(dt)
                    slow.append((String(typed[..<n]), dt))
                    if dt > worst.1 { worst = (String(typed[..<n]), dt) }
                }
                let t0 = CFAbsoluteTimeGetCurrent()
                let fixed = e.bestAutocorrection(for: String(typed), touchSamples: samples, previousWords: previous, settings: settings) ?? String(typed)
                e.recordAcceptedWord(fixed.components(separatedBy: " ").last!, touchSamples: [], previousWord: previous.last, settings: settings)
                commits.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
                previous = Array((previous + [fixed]).suffix(4))
                i += 1
            }
        }
        let checker = UITextChecker()
        let t1 = CFAbsoluteTimeGetCurrent()
        for w in ["tgek", "wofk", "milkon", "gsme", "sonething"] { _ = checker.rangeOfMisspelledWord(in: w, range: NSRange(location: 0, length: w.count), startingAt: 0, wrap: false, language: "en_US") }
        print("PERF checker ms each \((CFAbsoluteTimeGetCurrent() - t1) * 200)")
        print("PERF slowest \(slow.sorted { $0.1 > $1.1 }.prefix(25).map { "\($0.0) \(String(format: "%.1f", $0.1))" })")
        func p(_ a: [Double], _ q: Double) -> String { String(format: "%.1f", a.sorted()[min(a.count - 1, Int(Double(a.count) * q))]) }
        print("PERF per key ms: median \(p(times, 0.5)) p90 \(p(times, 0.9)) p99 \(p(times, 0.99)) max \(String(format: "%.1f", worst.1)) (\(worst.0)); per finished word: median \(p(commits, 0.5)) p90 \(p(commits, 0.9)) max \(p(commits, 1))")
    }

    /// Names, brands and jargon the dictionary doesn't have, typed exactly.
    static let unknownWords = """
    dropbox figma notion vercel supabase tailwind kubernetes webhook swiftui xcode grafana postgres redis nginx airtable
    samsung lenovo logitech garmin sonos roku hulu peacock crunchyroll patreon substack medium quora yelp zillow redfin
    robinhood coinbase fidelity chime klarna affirm instacart grubhub postmates wendys arbys popeyes panera cheesecake
    zoya kyiv siobhan nguyen aaliyah mateo ximena joaquin saoirse kaisa priya anjali rohan yusuf fatima okonkwo adeyemi
    schwarzkopf kowalski lindqvist tikamoon moreau delacroix villanueva castellanos oyelaran papadopoulos brzezinski
    gracias buenos manana bonjour merci guten schadenfreude hygge ikigai gochujang tonkotsu shakshuka chimichurri
    hydrochlorothiazide acetaminophen lisinopril metformin sertraline escitalopram semaglutide
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)

    func testUnknownWordReport() {
        var changed: [String] = []
        for w in Self.unknownWords {
            if let c = engine.bestAutocorrection(for: w, previousWords: ["i", "like"], settings: settings), c.lowercased() != w { changed.append("\(w)->\(c)") }
        }
        print("SENT unknown words changed \(changed.count)/\(Self.unknownWords.count): \(changed.joined(separator: "  "))")
    }

    private func fixed(_ typed: String, after: String = "") -> String {
        // Taps in the middle of each key, as the keyboard would record them.
        engine.bestAutocorrection(for: typed, touchSamples: typed.lowercased().compactMap { ch in Self.centers[ch].map { TouchSample(character: ch, normalizedPoint: $0) } },
                                  previousWords: after.split(separator: " ").map(String.init), settings: settings) ?? typed
    }

    func testRealSlips() {
        for (typed, want, before) in [
            ("typi", "typo", "that"), ("Audotoxrrect", "Autocorrect", ""), ("seperste", "separate", "struggling to"),
            ("hsould", "should", "it"), ("keyboadr", "keyboard", "apple"), ("tadk", "task", "every single"),
            ("autocorect", "autocorrect", "the"), ("yhe", "the", "in"), ("wprds", "words", "the"),
            ("isnotfixing", "is not fixing", "it"), ("thekeyboard", "the keyboard", "using"), ("canyoupick", "can you pick", ""),
            ("Ithinkwe", "I think we", ""), ("imgoing", "I'm going", ""), ("dontknow", "don't know", "i"),
            ("alot", "a lot", "thanks"), ("infact", "in fact", ""), ("wantro", "want to", "i"),
            ("otwas", "it was", "and"), ("onthe", "on the", "it is"), ("youbare", "you are", "think")
        ] { XCTAssertEqual(fixed(typed, after: before), want, "after \"\(before)\"") }
    }

    func testStraySpaceInsideAWord() {
        for (a, b, want) in [("th", "ey", "they"), ("tomor", "row", "tomorrow"), ("keybo", "ard", "keyboard"), ("Wo", "rk", "Work"), ("a", "nd", "and")] {
            XCTAssertEqual(engine.joinedWord(a, b, settings: settings), want, "\(a) \(b)")
        }
        // Real words side by side stay apart, whatever they would spell together.
        for (a, b) in [("some", "thing"), ("in", "to"), ("a", "way"), ("may", "be"), ("i", "t"), ("to", "day"), ("can", "not"), ("every", "one")] {
            XCTAssertNil(engine.joinedWord(a, b, settings: settings), "\(a) \(b)")
        }
    }

    /// Words run together come apart, on sentences the constants weren't tuned on.
    func testMissedSpacesAreFixed() {
        for (join, floor) in [(Join.none, 0.96), (.dropped, 0.86), (.onLetter, 0.90), (.droppedTwice, 0.80)] {
            let r = run(Self.heldOut, join: join, sloppiness: 0.8, slips: 0.6, seed: 99)
            XCTAssertGreaterThanOrEqual(r.rate, floor, "\(join.rawValue) \(r.ok)/\(r.total): \(r.misses)")
        }
    }

    /// Names and jargon are never cut into pieces.
    func testUnknownWordsAreNotSplit() {
        let split = Self.unknownWords.filter { fixed($0, after: "i like").contains(" ") }
        XCTAssertLessThanOrEqual(split.count, 2, "\(split)")
    }

    /// Nothing typed correctly is changed.
    func testCorrectSentencesAreLeftAlone() {
        for words in Self.sentences + Self.heldOut {
            for (i, w) in words.enumerated() where w != "i" {
                let got = engine.bestAutocorrection(for: w, previousWords: Array(words[..<i].suffix(4)), settings: settings)
                XCTAssertTrue(got == nil || got == w, "\(words[..<i].suffix(2).joined(separator: " ")) \(w) -> \(got ?? "")")
            }
        }
    }
}
