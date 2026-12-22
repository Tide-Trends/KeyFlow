import Foundation

/// Learns, for you, which kind of correction you usually mean when several words fit what you typed.
///
/// Every candidate correction is described by a few traits (does it add a missed letter, drop an extra
/// one, swap letters, change the first letter, how far it is from your taps, how rare it is, whether
/// you use it, whether the sentence suggests it). Each time you pick a suggestion other than the one
/// KeyFlow put first, undo a correction, or keep one, the ranker nudges how much each trait counts
/// (pairwise logistic learning). The learned nudge starts at zero, so a fresh keyboard ranks exactly
/// like the tuned engine, and it stays bounded so it can reorder close calls but never overrule clear ones.
public final class AdaptiveCandidateRanker {

    public static let featureNames = ["Adds a missed letter", "Drops an extra letter", "Same length",
                                      "Changes the first letter", "Changes the last letter", "Distance from taps",
                                      "Rare word", "Word you use", "Fits the sentence", "Adds an apostrophe",
                                      "Splits into two words"]
    private static let learningRate = 0.15
    private static let maxWeight = 2.0
    private static let maxBias = 2.5

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    private(set) public var weights: [Double]
    private(set) public var updates = 0

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults, storageKey: String = "kf.candidateRanker") {
        self.defaults = defaults
        self.storageKey = storageKey
        weights = Array(repeating: 0, count: Self.featureNames.count)
        if let saved = defaults.dictionary(forKey: storageKey),
           let w = saved["w"] as? [Double], w.count == weights.count {
            weights = w
            updates = saved["n"] as? Int ?? 0
        }
    }

    /// Traits of `candidate` as a fix for `typed`. All values are roughly in 0...1.
    public static func features(typed: String, candidate: String, cost: Double, logProb: Double?,
                                personalCount: Int, contextBonus: Double) -> [Double] {
        let t = Array(typed), c = Array(candidate)
        let letters = c.filter { $0 != "'" && $0 != " " }.count
        let typedLetters = t.filter { $0 != "'" }.count
        return [
            letters > typedLetters ? 1 : 0,
            letters < typedLetters ? 1 : 0,
            letters == typedLetters ? 1 : 0,
            t.first != c.first ? 1 : 0,
            t.last != c.last ? 1 : 0,
            min(6, max(0, cost)) / 3,
            logProb.map { max(0, min(2, (-$0 - 8) / 6)) } ?? 1.2,
            min(1, log1p(Double(personalCount)) / 3),
            max(-0.5, min(1, contextBonus / 5)),
            c.contains("'") && !t.contains("'") ? 1 : 0,
            c.contains(" ") ? 1 : 0
        ]
    }

    private func rawBias(_ f: [Double]) -> Double {
        let raw = zip(weights, f).reduce(0) { $0 + $1.0 * $1.1 }
        return max(-Self.maxBias, min(Self.maxBias, raw))
    }

    /// Score adjustment (in the engine's log-probability units) for a candidate with traits `f`.
    public func bias(_ f: [Double]) -> Double {
        lock.lock(); defer { lock.unlock() }
        return rawBias(f)
    }

    /// One pairwise update: `preferred` should outrank `other`. Pass nil for the word exactly as typed,
    /// which never carries a bias of its own.
    public func learn(preferred: [Double]?, over other: [Double]?, strength: Double = 1) {
        let zero = Array(repeating: 0.0, count: weights.count)
        let a = preferred ?? zero, b = other ?? zero
        guard a.count == weights.count, b.count == weights.count, a != b else { return }
        lock.lock()
        let margin = rawBias(a) - rawBias(b)
        let p = 1 / (1 + exp(-max(-30, min(30, margin))))
        let step = Self.learningRate * strength * (1 - p)
        for i in weights.indices {
            weights[i] = max(-Self.maxWeight, min(Self.maxWeight, weights[i] + step * (a[i] - b[i])))
        }
        updates += 1
        let snapshot: [String: Any] = ["w": weights, "n": updates]
        lock.unlock()
        defaults.set(snapshot, forKey: storageKey)
    }

    public func reset() {
        lock.lock()
        weights = Array(repeating: 0, count: weights.count)
        updates = 0
        lock.unlock()
        defaults.removeObject(forKey: storageKey)
    }
}
