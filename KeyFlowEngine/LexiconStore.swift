import Foundation

/// Compact, memory-efficient trie over a ~47k word English frequency lexicon (OpenSubtitles-derived,
/// so it reflects conversational/texting language). Stored as flat arrays (~2–3 MB) so it fits
/// comfortably inside the keyboard extension memory limit and supports:
/// - O(len) frequency lookup
/// - next-letter probability distributions for adaptive hitboxes
/// - bounded, spatially-weighted edit-distance search for autocorrect
/// - frequency-ranked prefix completions
public final class LexiconStore {

    public static let shared = LexiconStore()

    public struct Match {
        public let word: String
        public let cost: Double
        public let logProb: Double
    }

    /// Longest token the edit-distance search will look at. The search keeps a (length + 5) × (length + 1)
    /// cost matrix, so a pasted 3,000-letter run would need ~69 MiB, fatal in a keyboard extension.
    /// Nothing that long is a word anyway.
    public static let maxSearchLength = 40

    private let lock = NSLock()
    private var loaded = false
    /// Mirrors `loaded` behind its own lock so `isLoaded` never waits for a build in progress.
    private let flagLock = NSLock()
    private var loadedFlag = false

    private var words: [String] = []
    private var wordLogProb: [Float] = []
    private var lookup: [String: Int32] = [:]

    // Trie (flat arrays). Node 0 is the root.
    private var nodeChar: [UInt8] = []
    private var nodeFirstChild: [Int32] = []
    private var nodeChildCount: [UInt8] = []
    private var nodeWord: [Int32] = []
    private var nodeSubtreeCount: [Float] = []
    private var nodeBestLogProb: [Float] = []

    private(set) public var totalCount: Double = 1

    public static let apostropheCode: UInt8 = 26

    public init() {}

    /// Loads in the background so the keyboard appears instantly.
    public func preloadAsync() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.ensureLoaded()
        }
    }

    /// Non-blocking: returns false while the lexicon is still being built on another thread.
    public var isLoaded: Bool {
        flagLock.lock(); defer { flagLock.unlock() }
        return loadedFlag
    }

    /// When false, a query made before the background load finishes answers as if the lexicon were
    /// empty instead of waiting for it. The keyboard turns this off so a keypress never stalls on the build.
    public var waitsForLoad = true

    private func ready() -> Bool {
        if isLoaded { return true }
        guard waitsForLoad else { return false }
        ensureLoaded()
        return true
    }

    public func ensureLoaded() {
        lock.lock()
        defer { lock.unlock() }
        guard !loaded else { return }
        build(from: ModernWords.added(to: Self.loadEntries()))
        markLoaded()
    }

    /// Test/override hook: replace the lexicon with a custom word list.
    public func load(entries: [(String, Double)]) {
        lock.lock()
        defer { lock.unlock() }
        build(from: entries)
        markLoaded()
    }

    private func markLoaded() {
        loaded = true
        flagLock.lock(); loadedFlag = true; flagLock.unlock()
    }

    // MARK: - Queries

    public func contains(_ word: String) -> Bool {
        guard ready() else { return false }
        return lookup[word.lowercased()] != nil
    }

    /// Natural-log unigram probability, or nil if unknown.
    public func logProb(_ word: String) -> Double? {
        guard ready() else { return nil }
        guard let idx = lookup[word.lowercased()] else { return nil }
        return Double(wordLogProb[Int(idx)])
    }

    /// Rank-like score in 0…10 (10 = most frequent) for UI and legacy heuristics.
    public func frequencyScore(_ word: String) -> Double? {
        guard let lp = logProb(word) else { return nil }
        return max(0, min(10, (lp + 17.0) * (10.0 / 14.0)))
    }

    /// Words ordered by frequency (most frequent first).
    public func topWords(limit: Int) -> [(word: String, logProb: Double)] {
        guard ready() else { return [] }
        let n = min(limit, words.count)
        return (0..<n).map { (words[$0], Double(wordLogProb[$0])) }
    }

    /// Probability distribution of the next letter (a–z) after `prefix`.
    /// Returns an empty dictionary when the prefix is not in the lexicon.
    public func nextLetterDistribution(prefix: String) -> [Character: Double] {
        guard ready() else { return [:] }
        guard let node = walk(prefix.lowercased()) else { return [:] }
        let first = Int(nodeFirstChild[node])
        let count = Int(nodeChildCount[node])
        guard count > 0 else { return [:] }
        var total: Double = 0
        var result: [Character: Double] = [:]
        for c in first..<(first + count) {
            let code = nodeChar[c]
            guard code < 26 else { continue }
            let v = Double(nodeSubtreeCount[c])
            result[Character(UnicodeScalar(97 + code))] = v
            total += v
        }
        guard total > 0 else { return [:] }
        for (k, v) in result { result[k] = v / total }
        return result
    }

    /// Top completions for a prefix ranked by frequency.
    public func completions(prefix: String, limit: Int) -> [(word: String, logProb: Double)] {
        guard ready() else { return [] }
        guard limit > 0, let start = walk(prefix.lowercased()) else { return [] }
        // Best-first search: a node's best-in-subtree log prob bounds everything beneath it,
        // so words pop out in exact frequency order.
        var heap = MaxHeap()
        heap.push(nodeBestLogProb[start], node: start, emit: false)
        var results: [(String, Double)] = []
        var expansions = 0
        while let item = heap.pop(), results.count < limit, expansions < 4000 {
            expansions += 1
            let w = Int(nodeWord[item.node])
            if item.emit {
                results.append((words[w], Double(wordLogProb[w])))
                continue
            }
            if w >= 0 && item.node != start {
                heap.push(wordLogProb[w], node: item.node, emit: true)
            }
            let first = Int(nodeFirstChild[item.node])
            for c in first..<(first + Int(nodeChildCount[item.node])) {
                heap.push(nodeBestLogProb[c], node: c, emit: false)
            }
        }
        return results
    }

    /// Bounded weighted Damerau-Levenshtein search over the trie.
    /// - Parameters:
    ///   - typed: typed characters (lowercase a–z or apostrophe)
    ///   - budget: maximum allowed edit cost
    ///   - subCost: cost of substituting typed[i] with candidate letter code
    ///   - insertCost: cost of the candidate having an extra letter (user omitted it)
    ///   - deleteCost: cost of typed[i] being extra (user hit an extra key)
    public func search(
        typed: [UInt8],
        budget: Double,
        maxResults: Int = 60,
        subCost: (Int, UInt8) -> Double,
        insertCost: (Int, UInt8, UInt8?) -> Double,
        deleteCost: (Int) -> Double,
        transposeCost: Double = 1.0
    ) -> [Match] {
        let m = typed.count
        guard m > 0, m <= Self.maxSearchLength, ready() else { return [] }
        let maxDepth = m + 3
        let width = m + 1

        var rows = [Double](repeating: 0, count: (maxDepth + 2) * width)
        for i in 0...m {
            var acc = 0.0
            for k in 0..<i { acc += deleteCost(k) }
            rows[i] = acc
        }

        var pathChars = [UInt8](repeating: 0, count: maxDepth + 2)
        var results: [Match] = []

        // Iterative DFS: (node, depth)
        var stack: [(Int32, Int32)] = []
        let rootFirst = Int(nodeFirstChild[0])
        for c in stride(from: rootFirst + Int(nodeChildCount[0]) - 1, through: rootFirst, by: -1) {
            stack.append((Int32(c), 1))
        }

        while let (nodeI32, depthI32) = stack.popLast() {
            let node = Int(nodeI32)
            let depth = Int(depthI32)
            guard depth <= maxDepth else { continue }
            let ch = nodeChar[node]
            pathChars[depth] = ch
            let prevChar: UInt8? = depth >= 2 ? pathChars[depth - 1] : nil

            let base = depth * width
            let prevBase = (depth - 1) * width
            rows[base] = rows[prevBase] + insertCost(0, ch, prevChar)
            var rowMin = rows[base]
            if m > 0 {
                for i in 1...m {
                    let ins = rows[prevBase + i] + insertCost(i, ch, prevChar)
                    let del = rows[base + i - 1] + deleteCost(i - 1)
                    let sub = rows[prevBase + i - 1] + (typed[i - 1] == ch ? 0 : subCost(i - 1, ch))
                    var best = min(ins, min(del, sub))
                    if depth >= 2 && i >= 2 && typed[i - 1] == pathChars[depth - 1] && typed[i - 2] == ch {
                        best = min(best, rows[(depth - 2) * width + i - 2] + transposeCost)
                    }
                    rows[base + i] = best
                    if best < rowMin { rowMin = best }
                }
            }

            let w = Int(nodeWord[node])
            if w >= 0 && rows[base + m] <= budget {
                results.append(Match(word: words[w], cost: rows[base + m], logProb: Double(wordLogProb[w])))
            }

            if rowMin <= budget {
                let first = Int(nodeFirstChild[node])
                let count = Int(nodeChildCount[node])
                if count > 0 {
                    for c in stride(from: first + count - 1, through: first, by: -1) {
                        stack.append((Int32(c), Int32(depth + 1)))
                    }
                }
            }
        }

        if results.count > maxResults {
            results.sort { ($0.logProb - $0.cost * 2.2) > ($1.logProb - $1.cost * 2.2) }
            results = Array(results.prefix(maxResults))
        }
        return results
    }

    /// Costs for a table-driven search: everything that depends on what was typed, worked out beforehand.
    struct EditTable {
        /// typed.count × 27: reading typed letter i as each letter.
        var sub: [Double]
        /// Typed letter i being extra.
        var extra: [Double]
        var apostrophe = 0.12
        var doubled = 0.9
        var omitted: Double
        var swapped = 1.0
        /// Score lost per unit of edit cost (so weak branches can be dropped early).
        var weight: Double
    }

    /// Same results as `search` for every word that could still win: branches whose best possible score is
    /// more than `slack` below the best word found so far are skipped, which is most of the dictionary.
    func search(typed: [UInt8], table: EditTable, budget: Double, slack: Double, maxResults: Int = 60) -> [Match] {
        let m = typed.count
        guard m > 0, m <= Self.maxSearchLength, ready() else { return [] }
        var found: [(word: Int, cost: Double, score: Double)] = []
        var best = -Double.infinity
        scan(typed: typed, from: 0, length: m, table: table, budget: budget, band: 5, minLogProb: -.infinity,
             bound: { best - slack }) { end, word, cost, lp in
            guard end == m else { return }
            let score = lp - cost * table.weight
            found.append((word, cost, score))
            if score > best { best = score }
        }
        found.sort { $0.score > $1.score }
        return found.prefix(maxResults).map { Match(word: words[$0.word], cost: $0.cost, logProb: Double(wordLogProb[$0.word])) }
    }

    /// Every word that can be read at `from`, however far it reaches, in one pass over the dictionary:
    /// `emit` gets how many letters it covers, its index, its edit cost and its log probability.
    func segments(typed: [UInt8], from: Int, table: EditTable, budget: Double, minLogProb: Double, bound: Double,
                  emit: (Int, Int, Double, Double) -> Void) {
        guard from < typed.count, typed.count <= Self.maxSearchLength, ready() else { return }
        scan(typed: typed, from: from, length: min(16, typed.count - from), table: table, budget: budget, band: 3,
             minLogProb: minLogProb, bound: { bound }, emit: emit)
    }

    func word(at index: Int) -> String { words[index] }

    private func scan(typed: [UInt8], from: Int, length m: Int, table: EditTable, budget: Double, band: Int, minLogProb: Double,
                      bound: () -> Double, emit: (Int, Int, Double, Double) -> Void) {
        let maxDepth = m + 3, width = m + 1
        var rows = [Double](repeating: .infinity, count: (maxDepth + 1) * width)
        rows[0] = 0
        for i in 1...m { rows[i] = rows[i - 1] + table.extra[from + i - 1] }
        var path = [UInt8](repeating: 0, count: maxDepth + 1)
        var stack: [(node: Int32, depth: Int32)] = []
        stack.reserveCapacity(256)
        let minLP = Float(max(minLogProb, -1e30))
        rows.withUnsafeMutableBufferPointer { rows in
        path.withUnsafeMutableBufferPointer { path in
        typed.withUnsafeBufferPointer { typed in
        table.sub.withUnsafeBufferPointer { sub in
        table.extra.withUnsafeBufferPointer { extra in
        nodeChar.withUnsafeBufferPointer { nodeChar in
        nodeFirstChild.withUnsafeBufferPointer { nodeFirstChild in
        nodeChildCount.withUnsafeBufferPointer { nodeChildCount in
        nodeWord.withUnsafeBufferPointer { nodeWord in
        nodeBestLogProb.withUnsafeBufferPointer { nodeBest in
            func pushChildren(of node: Int, depth: Int) {
                let first = Int(nodeFirstChild[node])
                for c in first..<(first + Int(nodeChildCount[node])) where nodeBest[c] >= minLP { stack.append((Int32(c), Int32(depth))) }
            }
            pushChildren(of: 0, depth: 1)
            while let (n, d) = stack.popLast() {
                let node = Int(n), depth = Int(d)
                let ch = nodeChar[node]
                path[depth] = ch
                let base = depth * width, up = base - width
                let insert = ch == Self.apostropheCode ? table.apostrophe
                    : depth >= 2 && path[depth - 1] == ch ? table.doubled : table.omitted
                let lo = max(0, depth - band), hi = min(m, depth + band)
                if lo > 0 { rows[base + lo - 1] = .infinity }
                if hi < m { rows[base + hi + 1] = .infinity }
                var rowMin = Double.infinity
                if lo <= hi {
                    for i in lo...hi {
                        var v = rows[up + i] + insert
                        if i > 0 {
                            let t = typed[from + i - 1]
                            v = min(v, rows[base + i - 1] + extra[from + i - 1])
                            v = min(v, rows[up + i - 1] + (t == ch ? 0 : sub[(from + i - 1) * 27 + Int(ch)]))
                            if depth >= 2, i >= 2, t == path[depth - 1], typed[from + i - 2] == ch, t != ch {
                                v = min(v, rows[up - width + i - 2] + table.swapped)
                            }
                        }
                        rows[base + i] = v
                        if v < rowMin { rowMin = v }
                    }
                }
                let w = Int(nodeWord[node])
                if w >= 0, lo <= hi {
                    let lp = wordLogProb[w]
                    if lp >= minLP { for i in max(1, lo)...max(1, hi) where i <= hi && rows[base + i] <= budget { emit(i, w, rows[base + i], Double(lp)) } }
                }
                if rowMin <= budget, depth < maxDepth, Double(nodeBest[node]) - rowMin * table.weight >= bound() {
                    pushChildren(of: node, depth: depth + 1)
                }
            }
        }}}}}}}}}}
    }

    public static func encode(_ word: String) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(word.count)
        for scalar in word.lowercased().unicodeScalars {
            let v = scalar.value
            if v >= 97 && v <= 122 {
                out.append(UInt8(v - 97))
            } else if scalar == "'" || scalar == "’" {
                out.append(apostropheCode)
            } else {
                return nil
            }
        }
        return out
    }

    public static func character(for code: UInt8) -> Character {
        code == apostropheCode ? "'" : Character(UnicodeScalar(97 + code))
    }

    // MARK: - Build

    private func walk(_ prefix: String) -> Int? {
        guard let codes = Self.encode(prefix) else { return nil }
        var node = 0
        for code in codes {
            let first = Int(nodeFirstChild[node])
            let count = Int(nodeChildCount[node])
            var found = -1
            for c in first..<(first + count) where nodeChar[c] == code {
                found = c
                break
            }
            if found < 0 { return nil }
            node = found
        }
        return node
    }

    private static func loadEntries() -> [(String, Double)] {
        let bundle = Bundle(for: LexiconStore.self)
        guard let url = bundle.url(forResource: "lexicon_en", withExtension: "txt"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return LexiconData.frequencyOrderedWords.enumerated().map { ($0.element, 1_000_000.0 / Double($0.offset + 1)) }
        }
        var entries: [(String, Double)] = []
        entries.reserveCapacity(48_000)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = bytes.count
            var lineStart = 0
            var tabPos = -1
            for i in 0...n {
                let isEnd = i == n || bytes[i] == 10
                if !isEnd {
                    if bytes[i] == 9 && tabPos < 0 { tabPos = i }
                    continue
                }
                if tabPos > lineStart {
                    var lineEnd = i
                    if lineEnd > tabPos + 1 && bytes[lineEnd - 1] == 13 { lineEnd -= 1 }
                    let wordSlice = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: lineStart), count: tabPos - lineStart)
                    let word = String(decoding: wordSlice, as: UTF8.self)
                    var count: Double = 0
                    var valid = false
                    for k in (tabPos + 1)..<lineEnd {
                        let b = bytes[k]
                        if b >= 48 && b <= 57 {
                            count = count * 10 + Double(b - 48)
                            valid = true
                        } else {
                            valid = false
                            break
                        }
                    }
                    if !valid {
                        let numSlice = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: tabPos + 1), count: lineEnd - tabPos - 1)
                        count = Double(String(decoding: numSlice, as: UTF8.self)) ?? 1
                    }
                    entries.append((word, max(1, count)))
                }
                lineStart = i + 1
                tabPos = -1
            }
        }
        return entries
    }

    private func build(from rawEntries: [(String, Double)]) {
        var seen = Set<String>(minimumCapacity: rawEntries.count)
        var entries: [(String, Double, [UInt8])] = []
        entries.reserveCapacity(rawEntries.count)
        for (w, c) in rawEntries {
            let lw = w.utf8.allSatisfy { $0 < 65 || $0 > 90 } ? w : w.lowercased()
            guard !lw.isEmpty, seen.insert(lw).inserted, let codes = Self.encode(lw) else { continue }
            entries.append((lw, max(1, c), codes))
        }
        entries.sort { $0.1 > $1.1 }

        let total = entries.reduce(0.0) { $0 + $1.1 }
        totalCount = max(1, total)

        words = entries.map { $0.0 }
        wordLogProb = entries.map { Float(log($0.1 / totalCount)) }
        lookup = [:]
        lookup.reserveCapacity(entries.count)
        for (i, e) in entries.enumerated() { lookup[e.0] = Int32(i) }

        // Sorted lexicographic order of word indices for contiguous-children trie construction.
        let order = (0..<entries.count).sorted { a, b in
            entries[a].2.lexicographicallyPrecedes(entries[b].2)
        }

        let estimatedNodes = max(64, entries.count * 3)
        nodeChar = []; nodeChar.reserveCapacity(estimatedNodes); nodeChar.append(0)
        nodeFirstChild = []; nodeFirstChild.reserveCapacity(estimatedNodes); nodeFirstChild.append(0)
        nodeChildCount = []; nodeChildCount.reserveCapacity(estimatedNodes); nodeChildCount.append(0)
        nodeWord = []; nodeWord.reserveCapacity(estimatedNodes); nodeWord.append(-1)
        nodeSubtreeCount = []; nodeSubtreeCount.reserveCapacity(estimatedNodes); nodeSubtreeCount.append(0)
        nodeBestLogProb = []; nodeBestLogProb.reserveCapacity(estimatedNodes); nodeBestLogProb.append(-Float.infinity)

        // BFS: (nodeIndex, range in `order`, depth)
        var queue: [(Int, Range<Int>, Int)] = []
        queue.reserveCapacity(estimatedNodes)
        queue.append((0, 0..<order.count, 0))
        var head = 0
        while head < queue.count {
            let (node, range, depth) = queue[head]
            head += 1

            var i = range.lowerBound
            // Words that end exactly at this depth make this node terminal.
            while i < range.upperBound && entries[order[i]].2.count == depth {
                nodeWord[node] = Int32(order[i])
                i += 1
            }
            var groups: [(UInt8, Range<Int>)] = []
            while i < range.upperBound {
                let code = entries[order[i]].2[depth]
                var j = i + 1
                while j < range.upperBound && entries[order[j]].2[depth] == code { j += 1 }
                groups.append((code, i..<j))
                i = j
            }
            nodeFirstChild[node] = Int32(nodeChar.count)
            nodeChildCount[node] = UInt8(min(255, groups.count))
            for (code, r) in groups {
                let child = nodeChar.count
                nodeChar.append(code)
                nodeFirstChild.append(0)
                nodeChildCount.append(0)
                nodeWord.append(-1)
                nodeSubtreeCount.append(0)
                nodeBestLogProb.append(-Float.infinity)
                queue.append((child, r, depth + 1))
            }
        }

        // Aggregate subtree counts / best log prob bottom-up (children always have larger indices).
        for node in stride(from: nodeChar.count - 1, through: 0, by: -1) {
            var count: Float = 0
            var best: Float = -Float.infinity
            let w = Int(nodeWord[node])
            if w >= 0 {
                count += Float(entries[w].1)
                best = wordLogProb[w]
            }
            let first = Int(nodeFirstChild[node])
            for c in first..<(first + Int(nodeChildCount[node])) {
                count += nodeSubtreeCount[c]
                best = max(best, nodeBestLogProb[c])
            }
            nodeSubtreeCount[node] = count
            nodeBestLogProb[node] = best
        }
    }
}

/// Small binary max-heap used for best-first completion search.
private struct MaxHeap {
    private var items: [(priority: Float, node: Int, emit: Bool)] = []

    mutating func push(_ priority: Float, node: Int, emit: Bool) {
        items.append((priority, node, emit))
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard items[i].priority > items[parent].priority else { break }
            items.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> (priority: Float, node: Int, emit: Bool)? {
        guard !items.isEmpty else { return nil }
        items.swapAt(0, items.count - 1)
        let top = items.removeLast()
        var i = 0
        while true {
            let l = 2 * i + 1, r = l + 1
            var largest = i
            if l < items.count && items[l].priority > items[largest].priority { largest = l }
            if r < items.count && items[r].priority > items[largest].priority { largest = r }
            if largest == i { break }
            items.swapAt(i, largest)
            i = largest
        }
        return top
    }
}
