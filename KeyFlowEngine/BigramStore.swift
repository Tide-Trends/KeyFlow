import Foundation

/// Word-pair statistics (about 153k common English pairs) used to read the words around the one
/// being typed: which word tends to follow which, and how much more often than chance.
///
/// Backed by a memory-mapped binary table (`bigrams_en.bin`) so cold launch is < 1 ms and adds
/// effectively zero dirty heap memory inside the keyboard extension's tight Jetsam budget.
public final class BigramStore {

    public static let shared = BigramStore()

    private struct MappedTable {
        let data: Data
        let pairCount: Int
        let headCount: Int
        let pairKeysOffset: Int
        let pairLiftsOffset: Int
        let headHashesOffset: Int
        let headRangesOffset: Int
        let followerEntriesOffset: Int
        let stringPoolOffset: Int

        init?(url: URL) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 24 else { return nil }
            let magic = Self.readUInt32(data, at: 0)
            let version = Self.readUInt32(data, at: 4)
            guard magic == 0x4742464B, version == 1 else { return nil }
            let pairCount = Int(Self.readUInt32(data, at: 8))
            let headCount = Int(Self.readUInt32(data, at: 12))
            let followersOffset = Int(Self.readUInt32(data, at: 16))
            let stringPoolOffset = Int(Self.readUInt32(data, at: 20))
            let pairKeysOffset = 24
            let pairLiftsOffset = pairKeysOffset + pairCount * 8
            let headHashesOffset = followersOffset
            let headRangesOffset = headHashesOffset + headCount * 8
            let followerEntriesOffset = headRangesOffset + headCount * 4
            guard pairLiftsOffset + pairCount * 2 <= followersOffset,
                  followerEntriesOffset <= stringPoolOffset,
                  stringPoolOffset <= data.count else { return nil }
            self.data = data
            self.pairCount = pairCount
            self.headCount = headCount
            self.pairKeysOffset = pairKeysOffset
            self.pairLiftsOffset = pairLiftsOffset
            self.headHashesOffset = headHashesOffset
            self.headRangesOffset = headRangesOffset
            self.followerEntriesOffset = followerEntriesOffset
            self.stringPoolOffset = stringPoolOffset
        }

        func lift(for key: UInt64) -> Double? {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
                var lo = 0
                var hi = pairCount
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    let k = base.loadUnaligned(fromByteOffset: pairKeysOffset + mid * 8, as: UInt64.self).littleEndian
                    if k < key {
                        lo = mid + 1
                    } else if k > key {
                        hi = mid
                    } else {
                        let q = Int16(littleEndian: base.loadUnaligned(fromByteOffset: pairLiftsOffset + mid * 2, as: Int16.self))
                        return Double(q) / 256.0
                    }
                }
                return nil
            }
        }

        func hasHead(_ headHash: UInt64) -> Bool {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                var lo = 0, hi = headCount
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    let h = base.loadUnaligned(fromByteOffset: headHashesOffset + mid * 8, as: UInt64.self).littleEndian
                    if h < headHash { lo = mid + 1 } else if h > headHash { hi = mid } else { return true }
                }
                return false
            }
        }

        func topFollowers(for headHash: UInt64) -> [(word: String, logProb: Double)] {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return [] }
                var lo = 0
                var hi = headCount
                var found = -1
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    let h = base.loadUnaligned(fromByteOffset: headHashesOffset + mid * 8, as: UInt64.self).littleEndian
                    if h < headHash {
                        lo = mid + 1
                    } else if h > headHash {
                        hi = mid
                    } else {
                        found = mid
                        break
                    }
                }
                guard found >= 0 else { return [] }
                let packed = base.loadUnaligned(fromByteOffset: headRangesOffset + found * 4, as: UInt32.self).littleEndian
                let start = Int(packed >> 4)
                let count = Int(packed & 0xF)
                guard count > 0 else { return [] }
                var out: [(word: String, logProb: Double)] = []
                out.reserveCapacity(count)
                for i in start..<(start + count) {
                    let off = followerEntriesOffset + i * 8
                    let wordOff = Int(base.loadUnaligned(fromByteOffset: off, as: UInt32.self).littleEndian)
                    let wordLen = Int(base.loadUnaligned(fromByteOffset: off + 4, as: UInt16.self).littleEndian)
                    let condQ8 = Int16(littleEndian: base.loadUnaligned(fromByteOffset: off + 6, as: Int16.self))
                    let poolStart = stringPoolOffset + wordOff
                    guard poolStart + wordLen <= raw.count else { continue }
                    let slice = UnsafeBufferPointer(start: raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: poolStart), count: wordLen)
                    let word = String(decoding: slice, as: UTF8.self)
                    out.append((word, Double(condQ8) / 256.0))
                }
                return out
            }
        }

        private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
            data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
            }
        }
    }

    /// Guards the published tables. Only ever held briefly: lookups run on the main thread per keypress.
    private let lock = NSLock()
    /// Serializes the one-time load, which runs without `lock` held.
    private let loadLock = NSLock()
    private var loaded = false
    private var mapped: MappedTable?
    private var pairs: [UInt64: (cond: Float, lift: Float)] = [:]
    private var followers: [String: [(String, Float)]] = [:]
    private static let followersPerWord = 8

    public init() {}

    public var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return loaded
    }

    public func preloadAsync() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.ensureLoaded() }
    }

    public func ensureLoaded() {
        loadLock.lock()
        defer { loadLock.unlock() }
        guard !isLoaded else { return }

        let bundle = Bundle(for: BigramStore.self)
        if let binURL = bundle.url(forResource: "bigrams_en", withExtension: "bin"),
           let table = MappedTable(url: binURL) {
            lock.lock()
            self.mapped = table
            self.loaded = true
            lock.unlock()
            return
        }

        // Fallback to plain text if binary resource is unavailable.
        var pairs: [UInt64: (cond: Float, lift: Float)] = [:]
        var followers: [String: [(String, Float)]] = [:]
        if let url = bundle.url(forResource: "bigrams_en", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            pairs.reserveCapacity(160_000)
            text.enumerateLines { line, _ in
                let parts = line.split(separator: "\t")
                guard parts.count == 4, let cond = Float(parts[2]), let lift = Float(parts[3]) else { return }
                let a = String(parts[0]), b = String(parts[1])
                let k = Self.key(a, b)
                guard pairs[k] == nil else { return }
                pairs[k] = (cond, lift)
                if (followers[a]?.count ?? 0) < Self.followersPerWord, b.count > 1 || b == "a" || b == "i" {
                    followers[a, default: []].append((b, cond))
                }
            }
        }
        lock.lock()
        self.pairs = pairs
        self.followers = followers
        self.loaded = true
        lock.unlock()
    }

    /// How much more likely `b` is after `a` than on its own (natural log). Nil when the pair is unseen
    /// or the data has not finished loading.
    public func lift(_ a: String, _ b: String) -> Double? {
        lock.lock()
        let isReady = loaded
        let table = mapped
        if !isReady {
            lock.unlock()
            return nil
        }
        if let table {
            lock.unlock()
            return table.lift(for: Self.key(a, b))
        }
        let v = pairs[Self.key(a, b)]
        lock.unlock()
        return v.map { Double($0.lift) }
    }

    /// Whether the table lists words that follow `a` (so a pair starting with `a` that isn't listed is rare).
    public func hasFollowers(_ a: String) -> Bool {
        lock.lock()
        let isReady = loaded
        let table = mapped
        let fallback = table == nil ? followers[a] != nil : false
        lock.unlock()
        guard isReady else { return false }
        return table?.hasHead(Self.wordHash(a)) ?? fallback
    }

    /// Most common words after `a`, with ln P(word | a).
    public func topFollowers(_ a: String) -> [(word: String, logProb: Double)] {
        lock.lock()
        let isReady = loaded
        let table = mapped
        if !isReady {
            lock.unlock()
            return []
        }
        if let table {
            lock.unlock()
            return table.topFollowers(for: Self.wordHash(a))
        }
        let list = followers[a] ?? []
        lock.unlock()
        return list.map { ($0.0, Double($0.1)) }
    }

    private static func wordHash(_ a: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in a.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        return h
    }

    private static func key(_ a: String, _ b: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in a.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        h = (h ^ 0x20) &* 0x100000001b3
        for byte in b.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        return h
    }
}
