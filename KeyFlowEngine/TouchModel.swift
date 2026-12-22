import Foundation
import CoreGraphics

/// Learned statistics for where *you* actually touch when you mean a given key.
public struct KeyTouchStats: Codable, Equatable {
    public var count: Int = 0
    public var sumDX: Double = 0
    public var sumDY: Double = 0
    public var sumSqDX: Double = 0
    public var sumSqDY: Double = 0
    /// Joint x/y spread: a tilted (rotated) touch cloud, e.g. a thumb reaching diagonally.
    public var sumDXDY: Double?
    /// Taps meant for this key that registered as a different key.
    public var misses: Int?
    /// Most recent touch points (normalized letter-area coordinates) for the hitbox map.
    public var recentX: [Float] = []
    public var recentY: [Float] = []

    public init() {}
}

/// Personalized spatial touch model + real-time adaptive hitboxes.
///
/// Each key is modelled as a full 2D Gaussian (center, spread and tilt) learned from every word you
/// type and every mistake you fix. Keys with few samples borrow the offset learned for their part of
/// the keyboard (each thumb drifts its own way), so the whole model adapts within a few sentences. On every tap the keyboard
/// combines this with the probability of each next letter (from the lexicon trie and the
/// words already typed), so the invisible hitbox of a likely next letter grows and an
/// unlikely one shrinks — without moving the visible keys.
public final class TouchModel {

    public static let shared = TouchModel()

    /// Default spread in normalized letter-area units (key pitch is 0.1 wide, rows ~0.34 apart).
    public static let defaultSigmaX: Double = 0.042
    public static let defaultSigmaY: Double = 0.13
    private static let priorWeight: Double = 12
    private static let maxRecent = 48
    private static let maxCount = 400
    /// v2 repairs keys corrupted by v1's count-halving migration (which doubled center drift on saturated keys like o and n).
    private static let spreadFixKey = "keyflow.touchmodel.spreadfix.v2"
    /// Hard safety bounds on how far any key's learned center may drift from its physical keycap center.
    /// Always stays strictly inside the key's own half (< 0.05 key pitch) so no key can swallow a neighbour.
    private static let maxCenterDriftX: Double = 0.036
    private static let maxCenterDriftY: Double = 0.095

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var stats: [String: KeyTouchStats] = [:]
    private var pendingSaves = 0
    private var regionCache: [Int: (dx: Double, dy: Double)] = [:]
    /// Everything a likelihood needs for one key, worked out once and reused until something is learned.
    private struct KeyShape { var cx = 0.0, cy = 0.0, sx = 1.0, sy = 1.0, r = 0.0, logNorm = 0.0 }
    private var shapes: [KeyShape]?
    /// Goes up whenever the learned geometry changes.
    private(set) var version = 0

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        load()
    }

    // MARK: - Learned geometry

    public func learnedStats() -> [Character: KeyTouchStats] {
        lock.lock(); defer { lock.unlock() }
        var out: [Character: KeyTouchStats] = [:]
        for (k, v) in stats { if let c = k.first { out[c] = v } }
        return out
    }

    /// Keyboard thirds: left thumb, middle, right thumb.
    private static func region(_ x: CGFloat) -> Int { x < 0.37 ? 0 : (x < 0.63 ? 1 : 2) }

    /// Average offset of all taps in a part of the keyboard, shrunk toward zero until there's data.
    private func regionOffsetLocked(_ region: Int) -> (dx: Double, dy: Double) {
        if let cached = regionCache[region] { return cached }
        var sx = 0.0, sy = 0.0, n = 0.0
        for (k, v) in stats {
            guard let c = k.first, let base = AppleKeyboardLayout.normalizedQWERTYCenters[c], Self.region(base.x) == region else { continue }
            sx += v.sumDX; sy += v.sumDY; n += Double(v.count)
        }
        let dx = max(-0.020, min(0.020, sx / (n + 30)))
        let dy = max(-0.060, min(0.060, sy / (n + 30)))
        let out = (dx, dy)
        regionCache[region] = out
        return out
    }

    /// Learned center of a key: its own taps, shrunk toward the offset of its part of the keyboard,
    /// and clamped so no key's hitbox can ever migrate onto a neighbour (e.g. "o" swallowing "p").
    public func expectedCenter(for char: Character) -> CGPoint? {
        guard let base = AppleKeyboardLayout.normalizedQWERTYCenters[char] else { return nil }
        lock.lock(); defer { lock.unlock() }
        let prior = regionOffsetLocked(Self.region(base.x))
        let k = Self.priorWeight
        let s = stats[String(char)] ?? KeyTouchStats()
        let n = Double(s.count)
        let dx = max(-Self.maxCenterDriftX, min(Self.maxCenterDriftX, (s.sumDX + prior.dx * k) / (n + k)))
        let dy = max(-Self.maxCenterDriftY, min(Self.maxCenterDriftY, (s.sumDY + prior.dy * k) / (n + k)))
        return CGPoint(x: base.x + CGFloat(dx), y: base.y + CGFloat(dy))
    }

    /// Correlation between horizontal and vertical miss (-0.6...0.6); non-zero means the hitbox is tilted.
    public func correlation(for char: Character) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard let s = stats[String(char)], s.count > 8, let sxy = s.sumDXDY else { return 0 }
        let n = Double(s.count)
        let mx = s.sumDX / n, my = s.sumDY / n
        let cov = sxy / n - mx * my
        let vx = max(1e-6, s.sumSqDX / n - mx * mx), vy = max(1e-6, s.sumSqDY / n - my * my)
        // Shrunk toward no tilt until there are plenty of taps.
        return max(-0.6, min(0.6, cov / sqrt(vx * vy) * n / (n + 40)))
    }

    /// Tilt of a key's hitbox in degrees (for the Hitbox Map).
    public func tiltDegrees(for char: Character) -> Double {
        let s = sigma(for: char), r = correlation(for: char)
        let sx = s.x * 10, sy = s.y / 0.34
        return 0.5 * atan2(2 * r * sx * sy, sx * sx - sy * sy) * 180 / .pi
    }

    public func sigma(for char: Character) -> (x: Double, y: Double) {
        lock.lock(); defer { lock.unlock() }
        guard let s = stats[String(char)], s.count > 2 else { return (Self.defaultSigmaX, Self.defaultSigmaY) }
        let k = Self.priorWeight
        let n = Double(s.count)
        let meanX = s.sumDX / n
        let meanY = s.sumDY / n
        let varX = max(0, s.sumSqDX / n - meanX * meanX)
        let varY = max(0, s.sumSqDY / n - meanY * meanY)
        let sx = sqrt((Self.defaultSigmaX * Self.defaultSigmaX * k + varX * n) / (k + n))
        let sy = sqrt((Self.defaultSigmaY * Self.defaultSigmaY * k + varY * n) / (k + n))
        // Never tighter than most of the default spread: a too-confident hitbox makes every near miss
        // look intended, and autocorrect stops fixing it.
        return (min(0.08, max(0.034, sx)), min(0.22, max(0.10, sy)))
    }

    private func keyShapes() -> [KeyShape] {
        lock.lock()
        if let s = shapes { lock.unlock(); return s }
        let v = version
        lock.unlock()
        let out = (0..<26).map { code -> KeyShape in
            let ch = LexiconStore.character(for: UInt8(code))
            guard let c = expectedCenter(for: ch) else { return KeyShape() }
            let s = sigma(for: ch), r = correlation(for: ch)
            return KeyShape(cx: Double(c.x), cy: Double(c.y), sx: s.x, sy: s.y, r: r,
                            logNorm: log(s.x * s.y * sqrt(1 - r * r) / (Self.defaultSigmaX * Self.defaultSigmaY)))
        }
        lock.lock()
        if version == v { shapes = out }
        lock.unlock()
        return out
    }

    private static func likelihood(_ p: CGPoint, _ k: KeyShape) -> Double {
        let dx = (Double(p.x) - k.cx) / k.sx, dy = (Double(p.y) - k.cy) / k.sy
        return -0.5 * (dx * dx - 2 * k.r * dx * dy + dy * dy) / (1 - k.r * k.r) - k.logNorm
    }

    /// Gaussian log-likelihood (unnormalized) of a touch for an intended key.
    public func logLikelihood(of point: CGPoint, for char: Character) -> Double {
        guard let code = LexiconStore.encode(String(char))?.first, code < 26 else { return -50 }
        return Self.likelihood(point, keyShapes()[Int(code)])
    }

    /// The likelihood of every touch for every letter: 27 values per touch, in letter-code order.
    func logLikelihoods(of points: [CGPoint]) -> [Double] {
        let keys = keyShapes()
        var out = [Double](repeating: -50, count: points.count * 27)
        for (i, p) in points.enumerated() { for c in 0..<26 { out[i * 27 + c] = Self.likelihood(p, keys[c]) } }
        return out
    }

    /// Resolves a raw tap to the most probable key using learned geometry and next-letter probabilities.
    /// - Parameter letterPrior: probability of each next letter (may be empty).
    /// - Parameter priorStrength: 0 disables adaptive hitboxes, 1 = full Bayesian weighting.
    /// - Parameter tappedKey: the physical key under the finger; taps squarely inside its core are never hijacked.
    public func resolve(
        point: CGPoint,
        letterPrior: [Character: Double],
        priorStrength: Double,
        useLearnedGeometry: Bool = true,
        tappedKey: Character? = nil
    ) -> Character? {
        // Core-tap guard: a tap landing clearly inside the inner ~55% of a physical keycap
        // ALWAYS produces that key. Adaptive hitboxes only assist borderline taps near key edges.
        if let tapped = tappedKey, let base = AppleKeyboardLayout.normalizedQWERTYCenters[tapped] {
            if abs(point.x - base.x) < 0.028 && abs(point.y - base.y) < 0.09 {
                return tapped
            }
        }
        let tappedBase = tappedKey.flatMap { AppleKeyboardLayout.normalizedQWERTYCenters[$0] }
        var best: Character?
        var bestScore = -Double.infinity
        for (ch, center) in AppleKeyboardLayout.normalizedQWERTYCenters {
            // Only consider keys reasonably near the touch for speed.
            if abs(point.x - center.x) > 0.2 || abs(point.y - center.y) > 0.5 { continue }
            if let tb = tappedBase, abs(center.x - tb.x) > 0.13 || abs(center.y - tb.y) > 0.36 { continue }
            var score: Double
            if useLearnedGeometry {
                score = logLikelihood(of: point, for: ch)
            } else {
                let dx = Double(point.x - center.x) / Self.defaultSigmaX
                let dy = Double(point.y - center.y) / Self.defaultSigmaY
                score = -0.5 * (dx * dx + dy * dy)
            }
            if priorStrength > 0, !letterPrior.isEmpty {
                let p = letterPrior[ch] ?? 0
                // Smoothed and clipped so the prior can tip close calls but never overrule a clear tap.
                let lp = log(p * 0.94 + 0.06 / 26.0) - log(1.0 / 26.0)
                score += priorStrength * max(-1.2, min(1.2, lp)) * 0.6
            }
            if score > bestScore {
                bestScore = score
                best = ch
            }
        }
        return best
    }

    // MARK: - Learning

    /// Records where the user touched for an intended key (called after a word is committed).
    public func record(point: CGPoint, intended char: Character, registered: Character? = nil) {
        guard let base = AppleKeyboardLayout.normalizedQWERTYCenters[char] else { return }
        let dx = Double(point.x - base.x)
        let dy = Double(point.y - base.y)
        // Reject misaligned samples (more than ~1.5 keys away).
        guard abs(dx) < 0.15, abs(dy) < 0.45 else { return }
        lock.lock()
        var s = stats[String(char)] ?? KeyTouchStats()
        // Exponential forgetting keeps the model current as habits change. The sums are shrunk to
        // exactly what 399 taps would add up to, so they stay consistent with the count (shrinking them
        // further left every key looking about twice as precise as your taps really are).
        if s.count >= Self.maxCount {
            let f = Double(Self.maxCount - 1) / Double(s.count)
            s.sumDX *= f; s.sumDY *= f; s.sumSqDX *= f; s.sumSqDY *= f
            s.sumDXDY = (s.sumDXDY ?? 0) * f
            s.count = Self.maxCount - 1
        }
        s.count += 1
        if let r = registered, r != char { s.misses = (s.misses ?? 0) + 1 }
        s.sumDX += dx
        s.sumDY += dy
        s.sumSqDX += dx * dx
        s.sumSqDY += dy * dy
        s.sumDXDY = (s.sumDXDY ?? 0) + dx * dy
        regionCache.removeAll(); shapes = nil; version += 1
        s.recentX.append(Float(point.x))
        s.recentY.append(Float(point.y))
        if s.recentX.count > Self.maxRecent {
            s.recentX.removeFirst(s.recentX.count - Self.maxRecent)
            s.recentY.removeFirst(s.recentY.count - Self.maxRecent)
        }
        stats[String(char)] = s
        pendingSaves += 1
        let shouldSave = pendingSaves >= 12
        lock.unlock()
        if shouldSave { save() }
    }

    public func reset() {
        lock.lock()
        stats.removeAll()
        regionCache.removeAll(); shapes = nil; version += 1
        lock.unlock()
        defaults.removeObject(forKey: KeyFlowConstants.touchBiasStorageKey)
    }

    public func reload() {
        load()
    }

    public func save() {
        lock.lock()
        let snapshot = stats
        pendingSaves = 0
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: KeyFlowConstants.touchBiasStorageKey)
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: KeyFlowConstants.touchBiasStorageKey),
              let decoded = try? JSONDecoder().decode([String: KeyTouchStats].self, from: data) else { return }
        lock.lock()
        stats = decoded
        // v2 cleanup: v1 halved `count` on saturated keys (e.g. o, n, e, t) without scaling sums,
        // which doubled their learned offset and caused neighbours (like p) to turn into o.
        // Drop any entry whose count hit v1's exact half-cap or whose mean drifted outside sane bounds.
        var repaired = false
        if defaults.integer(forKey: Self.spreadFixKey) < 1 {
            for (k, v) in stats {
                let n = max(1, Double(v.count))
                let mx = v.sumDX / n
                let my = v.sumDY / n
                if v.count == Self.maxCount / 2 || abs(mx) > 0.032 || abs(my) > 0.10 {
                    stats.removeValue(forKey: k)
                    repaired = true
                }
            }
            repaired = true
        }
        regionCache.removeAll(); shapes = nil; version += 1
        lock.unlock()
        if repaired {
            defaults.set(1, forKey: Self.spreadFixKey)
            save()
        }
    }
}
