import Foundation

/// A small online logistic model that decides whether a correction is applied by itself.
///
/// It starts out behaving exactly like KeyFlow's tuned defaults (the "prior" term), then learns from
/// what you do: every correction you keep is a "yes", every one you undo is a "no", and picking a
/// suggestion that wasn't applied is a "should have". Over time it learns, for you, how much the score
/// gap, how far the fix is from what you typed, how common the typed word is, word length and how
/// clearly your taps hit their keys should count. Its learned part is bounded so it can tune
/// decisions but never turn autocorrect wild.
public final class CorrectionDecisionModel {

    public static let featureNames = ["Score gap", "Edit size", "Typed a real word", "Typed word is common",
                                      "Word length", "Taps between keys", "Baseline"]
    private static let learningRate = 0.08
    private static let maxWeight = 1.5
    private static let maxLearnedLogit = 3.0
    private static let maxNonWordHoldBack = 0.6
    private static let priorWeight = 2.0

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    private(set) public var weights: [Double]
    private(set) public var kept = 0
    private(set) public var undone = 0

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults, storageKey: String = "kf.correctionDecisionModel") {
        self.defaults = defaults
        self.storageKey = storageKey
        weights = Array(repeating: 0, count: Self.featureNames.count)
        if let saved = defaults.dictionary(forKey: storageKey),
           let w = saved["w"] as? [Double], w.count == weights.count {
            weights = w
            kept = saved["kept"] as? Int ?? 0
            undone = saved["undone"] as? Int ?? 0
        }
    }

    /// Feature vector for one decision. `prior` is the signed slack of the tuned default rule
    /// (positive means the default would correct).
    public static func features(gap: Double, cost: Double, typedIsWord: Bool, typedLogProb: Double?,
                                length: Int, tapDisagreement: Double) -> [Double] {
        [
            max(-5, min(10, gap)) / 5,
            min(6, cost) / 3,
            typedIsWord ? 1 : 0,
            typedLogProb.map { max(0, min(2, ($0 + 12) / 6)) } ?? 0,
            Double(min(12, length)) / 6,
            min(4, tapDisagreement) / 2,
            1
        ]
    }

    private func learnedLogit(_ f: [Double]) -> Double {
        let raw = zip(weights, f).reduce(0) { $0 + $1.0 * $1.1 }
        // When what you typed isn't a word, leaving it alone is almost never what you want: what was
        // learned can hold back a borderline fix there, but not a clear one.
        let floor = f.count > 2 && f[2] == 0 ? -Self.maxNonWordHoldBack : -Self.maxLearnedLogit
        return max(floor, min(Self.maxLearnedLogit, raw))
    }

    public func logit(prior: Double, features f: [Double]) -> Double {
        lock.lock(); defer { lock.unlock() }
        return Self.priorWeight * prior + learnedLogit(f)
    }

    public func shouldCorrect(prior: Double, features f: [Double]) -> Bool {
        logit(prior: prior, features: f) >= 0
    }

    /// One step of logistic-regression gradient descent on an observed outcome.
    public func learn(prior: Double, features f: [Double], kept wasKept: Bool) {
        lock.lock()
        let z = Self.priorWeight * prior + learnedLogit(f)
        let p = 1 / (1 + exp(-max(-30, min(30, z))))
        let err = (wasKept ? 1.0 : 0.0) - p
        for i in weights.indices {
            weights[i] = max(-Self.maxWeight, min(Self.maxWeight, weights[i] + Self.learningRate * err * f[i]))
        }
        if wasKept { kept += 1 } else { undone += 1 }
        let snapshot: [String: Any] = ["w": weights, "kept": kept, "undone": undone]
        lock.unlock()
        defaults.set(snapshot, forKey: storageKey)
    }

    public func reset() {
        lock.lock()
        weights = Array(repeating: 0, count: Self.featureNames.count)
        kept = 0
        undone = 0
        lock.unlock()
        defaults.removeObject(forKey: storageKey)
    }
}
