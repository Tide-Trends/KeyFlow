import Foundation
import CoreGraphics

public enum GestureClassification: Equatable {
    /// Still ambiguous (or a plain tap) — do nothing yet.
    case tap
    case flickNumber(String)
    case swipe
}

public struct SwipeCandidate: Equatable, Identifiable {
    public let id: String
    public let word: String
    public let score: Double

    public init(word: String, score: Double) {
        self.id = word
        self.word = word
        self.score = score
    }
}

/// One swipe template: the ideal path through a word's keys.
struct SwipeTemplate {
    /// Lexicon spelling, used for context lookups ("i'm").
    let word: String
    /// What gets typed ("I'm").
    let display: String
    let lastChar: Character
    let end: SIMD2<Float>
    let location: [SIMD2<Float>]
    let shape: [SIMD2<Float>]
    let length: Float
    let logProb: Float
}

/// Swipe templates for the lexicon's 20,000 most common words, shared by every `SwipeTypingEngine`.
/// They're built per first letter in the background; a swipe that arrives first builds just the
/// letters it starts near (a few ms) on the calling thread. The lock guards a few fields only and is
/// never held while building, so a swipe on the main thread never waits for the background build.
final class SwipeTemplateStore {

    static let shared = SwipeTemplateStore()

    static let fullWordLimit = 20_000
    /// ln-probability handicap for a contraction whose letters also spell a word ("we're" / "were"):
    /// the plain word wins unless the contraction is much more common ("it's") or the sentence wants it.
    static var contractionPenalty: Float = 1.5
    /// ln-probability discount for every contraction. The lexicon's contraction counts are estimates that
    /// run well above the corpus (all "'ve" forms add up to twice the corpus's "'ve" tokens), and at full
    /// strength a contraction ("I've", 35x "ice") overrides a clearly closer plain word next to its path.
    /// This keeps each contraction first on its own path while sloppy swipes go to the nearer plain word.
    static var contractionDiscount: Float = 2

    private let lock = NSLock()
    private var buckets: [Character: [SwipeTemplate]] = [:]
    private var builtLetters = Set<Character>()
    private var complete = false
    private var buildStarted = false
    private var wordsByLetter: [Character: [(word: String, logProb: Double)]]?
    private var listedWords: Set<String> = []
    /// Your own words and contact names, by first letter.
    private var extraTemplates: [Character: [SwipeTemplate]] = [:]
    private var fallbackTemplates: [Character: [SwipeTemplate]]?

    private static let bigramLock = NSLock()
    private static var bigramsLoaded = false

    var readyWordCount: Int {
        lock.lock(); defer { lock.unlock() }
        return buckets.values.reduce(0) { $0 + $1.count }
    }

    var isComplete: Bool {
        lock.lock(); defer { lock.unlock() }
        return complete
    }

    private static var bigramsReady: Bool {
        bigramLock.lock(); defer { bigramLock.unlock() }
        return bigramsLoaded
    }

    func startBackgroundBuild() {
        lock.lock()
        let start = !buildStarted
        buildStarted = true
        lock.unlock()
        guard start else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            // In the keyboard, word-list queries answer empty until the lexicon has loaded; wait for it
            // here (off the main thread) or the build would record every letter as having no words.
            LexiconStore.shared.ensureLoaded()
            buildAllNow()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            BigramStore.shared.ensureLoaded()
            Self.bigramLock.lock(); Self.bigramsLoaded = true; Self.bigramLock.unlock()
        }
    }

    /// Builds every remaining letter on the calling thread (background build, tests).
    func buildAllNow() {
        let groups = groupedWords()
        for letter in groups.keys.sorted(by: { groups[$0]!.count > groups[$1]!.count }) {
            lock.lock(); let done = builtLetters.contains(letter); lock.unlock()
            if !done { publish(letter, Self.buildTemplates(groups[letter]![...])) }
        }
        lock.lock(); complete = !groups.isEmpty; lock.unlock()
    }

    /// Templates for words starting with any of `letters`, building missing letters now if needed,
    /// without waiting for the background build.
    func templates(startingWith letters: [Character]) -> (table: [Character: [SwipeTemplate]], bigramsReady: Bool) {
        startBackgroundBuild()
        let bigrams = Self.bigramsReady
        lock.lock()
        var table = buckets
        let missing = letters.filter { !builtLetters.contains($0) }
        let fallback = fallbackTemplates
        lock.unlock()
        if missing.isEmpty { return (table, bigrams) }
        guard LexiconStore.shared.isLoaded else {
            // The lexicon itself is still loading: use the small built-in word list.
            if let fallback { return (fallback, bigrams) }
            let builtIn = Self.builtInWords
            let known = Set(builtIn.map(\.word))
            let map = Self.buildTemplates(builtIn[...], isWord: known.contains)
            lock.lock(); fallbackTemplates = map; lock.unlock()
            return (map, bigrams)
        }
        let groups = groupedWords()
        for letter in missing {
            let list = Self.buildTemplates((groups[letter] ?? [])[...])
            publish(letter, list)
            table[letter] = list
        }
        return (table, bigrams)
    }

    private func publish(_ letter: Character, _ list: [SwipeTemplate]) {
        lock.lock(); defer { lock.unlock() }
        guard builtLetters.insert(letter).inserted else { return }
        buckets[letter] = list
    }

    /// The top words grouped by the first letter you swipe from. Waits for the lexicon, so callers on
    /// the main thread check `LexiconStore.shared.isLoaded` first.
    private func groupedWords() -> [Character: [(word: String, logProb: Double)]] {
        lock.lock()
        if let wordsByLetter { lock.unlock(); return wordsByLetter }
        lock.unlock()
        var groups: [Character: [(word: String, logProb: Double)]] = [:]
        for entry in LexiconStore.shared.topWords(limit: Self.fullWordLimit) {
            guard let first = entry.word.first(where: { $0 != "'" }) else { continue }
            groups[first, default: []].append(entry)
        }
        // An empty answer means the lexicon wasn't ready yet: never keep it.
        if groups.isEmpty { return groups }
        lock.lock(); defer { lock.unlock() }
        if wordsByLetter == nil {
            wordsByLetter = groups
            listedWords = Set(groups.values.flatMap { $0.map(\.word) })
        }
        return wordsByLetter!
    }

    /// Adds words the word list leaves out (your own words, contact names) to slide-to-type.
    func setExtraWords(_ words: [(word: String, display: String, logProb: Double)]) {
        LexiconStore.shared.ensureLoaded()
        _ = groupedWords()
        lock.lock(); let listed = listedWords; lock.unlock()
        let missing = words.filter { !listed.contains($0.word) }
        var map = Self.buildTemplates(missing.map { ($0.word, $0.logProb) }[...], isWord: { _ in false })
        let displays = Dictionary(missing.map { ($0.word, $0.display) }, uniquingKeysWith: { a, _ in a })
        for (k, list) in map {
            map[k] = list.map { t in
                SwipeTemplate(word: t.word, display: displays[t.word] ?? t.display, lastChar: t.lastChar, end: t.end,
                              location: t.location, shape: t.shape, length: t.length, logProb: t.logProb)
            }
        }
        lock.lock(); extraTemplates = map; lock.unlock()
    }

    var extras: [Character: [SwipeTemplate]] {
        lock.lock(); defer { lock.unlock() }
        return extraTemplates
    }

    private static func buildTemplates(_ words: ArraySlice<(word: String, logProb: Double)>) -> [SwipeTemplate] {
        buildTemplates(words, isWord: LexiconStore.shared.contains).values.flatMap { $0 }
    }

    private static let builtInWords: [(word: String, logProb: Double)] = {
        var seen = Set<String>()
        return LexiconData.frequencyOrderedWords.filter { seen.insert($0).inserted }.enumerated().map { ($0.element, log(0.05 / Double($0.offset + 1))) }
    }()

    private static func buildTemplates(_ words: ArraySlice<(word: String, logProb: Double)>, isWord: (String) -> Bool) -> [Character: [SwipeTemplate]] {
        var map: [Character: [SwipeTemplate]] = [:]
        for (word, lp) in words {
            // Contractions are swiped through their letters alone; the apostrophe has no key.
            let letters = word.contains("'") ? word.replacingOccurrences(of: "'", with: "") : word
            guard letters.count >= 2, let first = letters.first, let last = letters.last else { continue }
            let raw = SwipeTypingEngine.idealPath(for: letters).map(SwipeTypingEngine.iso)
            guard raw.count >= 2 else { continue }
            let resampled = SwipeTypingEngine.resample(raw, count: SwipeTypingEngine.sampleCount)
            let loc = resampled.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
            var logProb = Float(lp)
            if letters != word {
                logProb -= contractionDiscount
                if isWord(letters) { logProb -= contractionPenalty }
            }
            map[first, default: []].append(SwipeTemplate(
                word: word,
                display: word.hasPrefix("i'") ? "I" + word.dropFirst() : word,
                lastChar: last,
                end: loc.last!,
                location: loc,
                shape: SwipeTypingEngine.normalizeShape(loc),
                length: Float(SwipeTypingEngine.totalLength(raw)),
                logProb: logProb
            ))
        }
        return map
    }
}

/// Shape-writing decoder (SHARK²-style) + the flick-vs-swipe disambiguator.
public final class SwipeTypingEngine {

    static let sampleCount = 24
    private static let keyCenters: [Character: CGPoint] = AppleKeyboardLayout.normalizedQWERTYCenters
    private var keyCenters: [Character: CGPoint] { Self.keyCenters }
    private let templates: SwipeTemplateStore

    /// Extra score for words you use often.
    public var personalBoost: ((String) -> Double)?

    static var wErr = 150.0, wFreq = 2.5, wLen = 27.0, wCtx = 0.5, wUnseen = 0.6
    /// How often you personally type `word` after `previous`.
    public var personalContext: ((String, String) -> Double)?

    public init() {
        templates = .shared
    }

    init(templateStore: SwipeTemplateStore) {
        templates = templateStore
    }

    public func preloadAsync() {
        templates.startBackgroundBuild()
    }

    /// Makes your own words and contact names slidable (words already in the word list are skipped).
    /// Call off the main thread when the list is long; templates are built here.
    public func setExtraWords(_ words: [(word: String, display: String, logProb: Double)]) {
        templates.setExtraWords(words)
    }

    /// How many lexicon words currently have swipe templates.
    public var readyTemplateWordCount: Int { templates.readyWordCount }

    var hasAllTemplates: Bool { templates.isComplete }

    /// Builds every template on the calling thread. For tests and background work, not the main thread.
    public func buildAllTemplatesNow() {
        templates.buildAllNow()
        templates.startBackgroundBuild()
    }

    // MARK: - Flick vs swipe

    /// Decides whether a gesture that began on a key is a tap, a number flick, or a swipe word.
    ///
    /// Number flicks never get mistaken for swipes: on keys with a flick number, nothing is treated as a
    /// swipe until the finger leaves the vertical "flick lane" (more than ~0.8 key widths sideways, or
    /// past the row below). Plain keys only become swipes once the finger clearly leaves the starting key,
    /// so fast sloppy taps never turn into swipe words.
    public static func classifyGesture(
        rawPointsInView points: [CGPoint],
        startKey: KeyDefinition?,
        keySize: CGSize,
        rowPitch: CGFloat,
        settings: KeyFlowSettings
    ) -> GestureClassification {
        guard let first = points.first, let last = points.last else { return .tap }
        let dx = last.x - first.x
        let dy = last.y - first.y
        var maxAbsDx: CGFloat = 0
        var maxDist: CGFloat = 0
        for p in points {
            maxAbsDx = max(maxAbsDx, abs(p.x - first.x))
            maxDist = max(maxDist, hypot(p.x - first.x, p.y - first.y))
        }
        let keyW = max(20, keySize.width)
        let threshold = CGFloat(settings.flickThresholdPoints)

        if settings.flickNumberDirection != .off, let key = startKey, let flickChar = key.flickSecondary {
            let laneHalfWidth = keyW * 0.8
            // Below the top row, heading up when flicks pull down is the start of a swipe ("mom" goes
            // up from M and back), not a flick: don't hold it in the lane.
            let headingUpFromLowerRow = settings.flickNumberDirection == .pullDown && key.row > 0 && dy < -rowPitch * 0.4
            let inLane = !headingUpFromLowerRow && maxAbsDx <= laneHalfWidth && dy <= rowPitch * 0.92
            if inLane {
                let pull = dy >= threshold
                let lift = -dy >= threshold
                let allowed: Bool
                switch settings.flickNumberDirection {
                case .off: allowed = false
                case .pullDown: allowed = pull
                case .liftUp: allowed = lift
                case .both: allowed = pull || lift
                }
                if allowed && abs(dy) > abs(dx) { return .flickNumber(flickChar) }
                // Still inside the flick lane: never classify as swipe.
                return .tap
            }
        }

        guard settings.swipeTypingEnabled else { return .tap }
        let leaveDistance = max(keyW * (1.25 - CGFloat(settings.swipeSensitivity) * 0.4), 26)
        if maxDist >= leaveDistance && hypot(dx, dy) >= keyW * 0.45 {
            return .swipe
        }
        return .tap
    }

    // MARK: - Decoding

    public func decodeSwipe(normalizedPoints: [CGPoint], previousWords: [String] = [], settings: KeyFlowSettings) -> [SwipeCandidate] {
        let normalizedPoints = Self.smooth(normalizedPoints.map(Self.iso))
        guard normalizedPoints.count >= 2, let startPt = normalizedPoints.first, let endPt = normalizedPoints.last else { return [] }
        let inputLength = Self.totalLength(normalizedPoints)
        guard inputLength >= 0.06 else { return [] }

        let input = Self.resample(normalizedPoints, count: Self.sampleCount).map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        let inputShape = Self.normalizeShape(input)
        let endV = SIMD2<Float>(Float(endPt.x), Float(endPt.y))

        let starts = nearestKeys(to: startPt, maxDistance: 0.22, limit: 4)
        let ends = Set(nearestKeys(to: endPt, maxDistance: 0.25, limit: 5).map(\.0))
        let prev = previousWords.last?.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let bigram: [String: Double] = prev.flatMap { p in LexiconData.bigrams[p].map { Dictionary($0, uniquingKeysWith: max) } } ?? [:]

        func score(table: [Character: [SwipeTemplate]], bigramsReady: Bool) -> [SwipeCandidate] {
            var results: [SwipeCandidate] = []
            for (startChar, startDist) in starts {
                for t in table[startChar] ?? [] where ends.contains(t.lastChar) {
                    let endDist = Double(simd_distance_f(endV, t.end))
                    if endDist > 0.26 { continue }
                    let ratio = Double(Float(inputLength) / max(t.length, 0.01))
                    if ratio < 0.42 || ratio > 2.45 { continue }
                    let locErr = Self.meanDistance(input, t.location)
                    let shapeErr = Self.meanDistance(inputShape, t.shape)
                    let err = locErr * 1.45 + shapeErr * 0.42 + startDist * 1.25 + endDist * 1.25 + abs(log(ratio)) * 0.12
                    if err > 0.45 { continue }
                    let corpusLift: Double = prev.map { p in
                        guard bigramsReady else { return 0 }
                        return BigramStore.shared.lift(p, t.word).map { max(-1.5, min(5, $0)) * Self.wCtx } ?? -Self.wUnseen
                    } ?? 0
                    let ctx = settings.contextSentenceAutocorrectEnabled ? (bigram[t.word] ?? 0) + corpusLift + (prev.flatMap { p in personalContext?(p, t.word) } ?? 0) : 0
                    let total = 60 - err * Self.wErr + Double(t.logProb) * Self.wFreq + ctx * 3.0 + (personalBoost?(t.word) ?? 0) - abs(log(ratio)) * Self.wLen
                    results.append(SwipeCandidate(word: t.display, score: total))
                }
            }
            return results
        }

        let (table, bigramsReady) = templates.templates(startingWith: starts.map(\.0))
        var results = score(table: table, bigramsReady: bigramsReady)
        let extras = templates.extras
        if !extras.isEmpty { results += score(table: extras, bigramsReady: bigramsReady) }
        results.sort { $0.score > $1.score }
        var seen = Set<String>()
        return results.filter { seen.insert($0.word).inserted }.prefix(3).map { $0 }
    }

    public func idealPath(for word: String) -> [CGPoint] {
        Self.idealPath(for: word)
    }

    static func idealPath(for word: String) -> [CGPoint] {
        var pts: [CGPoint] = []
        for ch in word.lowercased() {
            if let pt = keyCenters[ch], pts.last != pt { pts.append(pt) }
        }
        return pts
    }

    // MARK: - Geometry

    /// Normalized letter coordinates stretch rows apart (one row = 0.34, one key = 0.1). Scaling y
    /// makes distances match real finger travel, so vertical wobble isn't over-penalized.
    static func iso(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: p.y * 0.41) }

    /// Light smoothing removes finger jitter, which otherwise inflates path length and favors longer words.
    private static func smooth(_ pts: [CGPoint]) -> [CGPoint] {
        // Only dense finger tracks are smoothed; sparse paths would lose their corners.
        guard pts.count >= 5, totalLength(pts) / CGFloat(pts.count - 1) < 0.03 else { return pts }
        var out = pts
        for i in 1..<(pts.count - 1) {
            let a = pts[max(0, i - 2)], b = pts[i - 1], c = pts[i], d = pts[i + 1], e = pts[min(pts.count - 1, i + 2)]
            out[i] = CGPoint(x: (a.x + 2 * b.x + 3 * c.x + 2 * d.x + e.x) / 9, y: (a.y + 2 * b.y + 3 * c.y + 2 * d.y + e.y) / 9)
        }
        return out
    }

    private func nearestKeys(to point: CGPoint, maxDistance: Double, limit: Int) -> [(Character, Double)] {
        var list: [(Character, Double)] = []
        for (ch, raw) in keyCenters {
            let c = Self.iso(raw)
            let d = hypot(Double(point.x - c.x), Double(point.y - c.y))
            if d <= maxDistance { list.append((ch, d)) }
        }
        return Array(list.sorted { $0.1 < $1.1 }.prefix(limit))
    }

    public static func totalLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count { total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        return total
    }

    public static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count >= 2, count >= 2 else { return Array(repeating: points.first ?? .zero, count: max(1, count)) }
        let total = totalLength(points)
        guard total > 0.0001 else { return Array(repeating: points[0], count: count) }
        let step = total / CGFloat(count - 1)
        var result: [CGPoint] = [points[0]]
        var acc: CGFloat = 0
        var prev = points[0]
        var idx = 1
        while idx < points.count && result.count < count {
            let curr = points[idx]
            let seg = hypot(curr.x - prev.x, curr.y - prev.y)
            if acc + seg >= step {
                let t = seg > 0 ? (step - acc) / seg : 0
                let p = CGPoint(x: prev.x + t * (curr.x - prev.x), y: prev.y + t * (curr.y - prev.y))
                result.append(p)
                prev = p
                acc = 0
            } else {
                acc += seg
                prev = curr
                idx += 1
            }
        }
        while result.count < count { result.append(points.last!) }
        return result
    }

    static func normalizeShape(_ pts: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard !pts.isEmpty else { return [] }
        var minV = pts[0], maxV = pts[0], sum = SIMD2<Float>(0, 0)
        for p in pts {
            minV = simd_min_f(minV, p)
            maxV = simd_max_f(maxV, p)
            sum += p
        }
        let center = sum / Float(pts.count)
        let size = maxV - minV
        let scale = max(size.x, size.y, 0.05)
        return pts.map { ($0 - center) / scale }
    }

    private static func meanDistance(_ a: [SIMD2<Float>], _ b: [SIMD2<Float>]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 1 }
        var sum: Float = 0
        for i in 0..<n { sum += simd_distance_f(a[i], b[i]) }
        return Double(sum / Float(n))
    }
}

@inline(__always) private func simd_distance_f(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
    let d = a - b
    return (d.x * d.x + d.y * d.y).squareRoot()
}

@inline(__always) private func simd_min_f(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(min(a.x, b.x), min(a.y, b.y))
}

@inline(__always) private func simd_max_f(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(max(a.x, b.x), max(a.y, b.y))
}
