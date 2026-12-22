import Foundation
import UIKit

public struct TouchSample: Equatable {
    public let character: Character
    public let normalizedPoint: CGPoint
    public let timestamp: TimeInterval

    public init(character: Character, normalizedPoint: CGPoint, timestamp: TimeInterval = Date().timeIntervalSince1970) {
        self.character = character
        self.normalizedPoint = normalizedPoint
        self.timestamp = timestamp
    }
}

public struct AutocorrectCandidate: Equatable, Identifiable {
    public let id: String
    public let word: String
    public let score: Double
    public let isAutoCommit: Bool
    public let reason: String

    public init(word: String, score: Double, isAutoCommit: Bool = false, reason: String = "") {
        self.id = word.lowercased() + "|" + reason
        self.word = word
        self.score = score
        self.isAutoCommit = isAutoCommit
        self.reason = reason
    }
}

public struct RetroactiveRepair: Equatable {
    public let originalPrevious: String
    public let originalCurrent: String
    public let fixedPrevious: String
    public let fixedCurrent: String
}

public struct LearnedCorrection: Codable, Equatable, Identifiable {
    public var id: String { typo }
    public let typo: String
    public var correction: String
    public var count: Int
    public var lastUpdated: Date
    /// True for rules you added by hand in the app (kept even if they don't look like a typo fix).
    public var isManual: Bool?

    public init(typo: String, correction: String, count: Int = 1, lastUpdated: Date = Date(), isManual: Bool? = nil) {
        self.isManual = isManual
        self.typo = typo.lowercased()
        self.correction = correction
        self.count = count
        self.lastUpdated = lastUpdated
    }
}

/// Noisy-channel autocorrect: P(word | context) × P(what you typed | word).
///
/// - Language model: ~47k-word conversational frequency lexicon + handcrafted bigrams/trigrams
///   + your personal word and word-pair history.
/// - Channel model: your learned per-key touch geometry (where you actually hit each key),
///   physical QWERTY proximity, transpositions, doubled/omitted letters, and fat-finger double hits.
/// - Personal memory: words you go back and fix are remembered and applied first; corrections you
///   undo are never forced again.
public final class SpatialAutocorrectEngine {

    private let defaults: UserDefaults
    private let lexicon: LexiconStore
    public let touchModel: TouchModel
    private let textChecker = UITextChecker()
    private let keyDistanceMatrix: [[Double]]
    /// Proximity-based substitution cost for every typed/candidate letter pair (27 x 27, flattened).
    private var baseSubTable: [Double] = []
    /// Discount for your personal letter-miss habits (e.g. often hitting j for i), same layout.
    private var habitDiscount = [Double](repeating: 0, count: 27 * 27)

    private var personalDict: [String: Int] = [:]
    private var personalBigrams: [String: [String: Int]] = [:]
    private var learnedCorrections: [String: LearnedCorrection] = [:]
    private var charConfusionCounts: [String: Int] = [:]
    private var rejectedCorrections: [String: Set<String>] = [:]
    private var checkerCache: [String: Bool] = [:]
    /// Your words, arranged for quick lookups while you type. Rebuilt after the set of words changes.
    private var vocabularyIndex: (own: [(word: String, codes: [UInt8])], sorted: [String])?
    private var pendingSaves = 0
    private let bigrams = BigramStore.shared
    /// Neighbouring words for the lookup in progress (the word before, and the word after when re-reading).
    private var scoringPrev: String?
    private var scoringNext: String?
    /// Learns from kept and undone corrections when to correct on its own.
    public let decisionModel: CorrectionDecisionModel
    /// The inputs behind recent automatic-correction decisions, so their outcome can be learned.
    private var recentDecisions: [String: (prior: Double, features: [Double], correction: String)] = [:]
    /// Real words changed because of the words around them (typed -> fix), so a later word can undo it.
    var recentContextFixes: [String: String] = [:]
    /// Learns which kind of correction you mean when several fit (see AdaptiveCandidateRanker).
    public let ranker: AdaptiveCandidateRanker
    /// The traits of the candidates last offered for each typed word, so your choice can be learned.
    private var recentRankings: [String: (top: String, typedValid: Bool, traits: [String: [Double]])] = [:]

    /// Minimum times an unknown word must be typed (and kept) before it counts as a real word.
    private static let personalWordThreshold = 3
    private static let channelWeight = 2.4
    /// Edit cost of a letter that was meant but never registered (a finger that didn't land).
    /// Fast typists drop letters far more often than a clean tap lands on a distant key, so a left-out
    /// letter is cheap and reading a tap as a far-away key is expensive ("thm" -> "them", not "the").
    private static let omittedLetterCost = 1.4
    /// Most a single tap can cost to read as a different key, however far away it landed.
    private static let substitutionCap = 3.6
    /// Score cost per letter that a correction adds or removes.
    private static let lengthChangeCost = 0.4
    /// Edit cost of a stray extra letter that is neither a repeat nor a key next to its neighbours.
    private static let strayLetterCost = 3.2
    /// Edit cost of an extra letter from brushing the key right beside the one before or after it,
    /// and how fast that cost grows as the tap looks less like its neighbour.
    private static let brushedLetterCost = 1.5
    private static let brushSlope = 1.4
    /// Score cost of a thumb falling short of the space bar, before the tap position is weighed in.
    private static let spaceBarMissCost = 1.2
    /// Bottom-row keys that sit directly above the space bar.
    private static let keysAboveSpaceBar: Set<Character> = ["c", "v", "b", "n", "m"]

    public init(
        defaults: UserDefaults = KeyFlowConstants.sharedDefaults,
        lexicon: LexiconStore = .shared,
        touchModel: TouchModel? = nil
    ) {
        self.defaults = defaults
        self.lexicon = lexicon
        self.touchModel = touchModel ?? (defaults === KeyFlowConstants.sharedDefaults ? .shared : TouchModel(defaults: defaults))
        self.decisionModel = CorrectionDecisionModel(defaults: defaults)
        self.ranker = AdaptiveCandidateRanker(defaults: defaults)

        var matrix = Array(repeating: Array(repeating: 0.55, count: 27), count: 27)
        for (c1, p1) in AppleKeyboardLayout.normalizedQWERTYCenters {
            for (c2, p2) in AppleKeyboardLayout.normalizedQWERTYCenters {
                guard let a = LexiconStore.encode(String(c1))?.first, let b = LexiconStore.encode(String(c2))?.first else { continue }
                matrix[Int(a)][Int(b)] = hypot(Double(p1.x - p2.x), Double(p1.y - p2.y) * 0.4)
            }
        }
        self.keyDistanceMatrix = matrix
        var table = [Double](repeating: 2.2, count: 27 * 27)
        for a in 0..<27 {
            for b in 0..<27 where a != b {
                if a == 26 || b == 26 { continue }
                let d = matrix[a][b]
                table[a * 27 + b] = d <= 0.105 ? 1.4 : (d <= 0.16 ? 1.9 : min(2.6, 2.2 + (d - 0.16) * 2.0))
            }
        }
        self.baseSubTable = table
        loadUserData()
    }

    /// The system spell checker takes a moment to start; doing it ahead of time keeps the first typo quick.
    public static func warmUpSpellChecker() {
        DispatchQueue.global(qos: .utility).async {
            _ = UITextChecker().rangeOfMisspelledWord(in: "tgek", range: NSRange(location: 0, length: 4), startingAt: 0, wrap: false, language: "en_US")
        }
    }

    // MARK: - Adaptive hitboxes

    /// Resolves a raw tap to the most probable key, using your learned touch geometry and
    /// the probability of each next letter given what you've typed so far.
    public func resolveAdaptiveKey(
        at normalizedPoint: CGPoint,
        currentPrefix: String,
        previousWords: [String],
        settings: KeyFlowSettings,
        tappedKey: Character? = nil
    ) -> Character? {
        var prior: [Character: Double] = [:]
        if settings.adaptiveInvisibleHitboxesEnabled {
            let prefix = currentPrefix.lowercased()
            prior = prefix.isEmpty
                ? firstLetterPrior(previousWords: previousWords)
                : lexicon.nextLetterDistribution(prefix: prefix)
        }
        return touchModel.resolve(
            point: normalizedPoint,
            letterPrior: prior,
            priorStrength: settings.adaptiveInvisibleHitboxesEnabled ? 1.0 : 0.0,
            useLearnedGeometry: settings.spatialKeyProximityEnabled,
            tappedKey: tappedKey
        )
    }

    // MARK: - Suggestions & autocorrect

    /// Words that are always treated as real: contact names and iOS text-replacement entries.
    private var trustedWords: Set<String> = []
    // Explicit long-press choices, separate from contacts and passive frequency learning.
    private var protectedWords: Set<String> = []
    /// Names from your contacts (lowercased -> as written), offered as corrections and completions.
    private var contactNames: [String: String] = [:]
    /// The last few words you finished, to learn which word you put after a pair of words.
    private var acceptedTrail: [String] = []
    /// Goes up whenever the set of words you can slide (your own words and contact names) changes.
    private(set) public var vocabularyVersion = 0

    /// Real two-letter words. The frequency list also holds chat fragments ("ur", "ot", "jn") that would
    /// otherwise block fixes like "jn" -> "in", so two-letter words outside this list count as typos.
    static let twoLetterWords: Set<String> = ["am", "an", "as", "at", "be", "by", "do", "go", "he", "hi", "if", "in", "is", "it",
        "me", "my", "no", "of", "oh", "ok", "on", "or", "so", "to", "up", "us", "we", "ya", "yo", "ah", "eh", "ha", "hm", "uh",
        "um", "ow", "aw", "ex", "ma", "pa", "tv", "pm", "ad", "id", "ye", "mm"]

    private func isRealTwoLetter(_ w: String) -> Bool {
        Self.twoLetterWords.contains(w) || Self.chatWords.contains(w) || trustedWords.contains(w) || documentWords.contains(w)
            || (personalDict[w] ?? 0) >= Self.personalWordThreshold
    }

    /// Texting and tech shorthand the word list (built from film subtitles) doesn't have. They are real
    /// words when typed, never "fixed" into something else ("lol" -> "low", "gpu" -> "u").
    public static let chatWords: Set<String> = [
        "lol", "lmao", "lmfao", "rofl", "omg", "omfg", "idk", "idc", "tbh", "imo", "imho", "ngl", "smh", "fyi", "btw", "brb",
        "bc", "bcuz", "cuz", "pls", "plz", "thx", "ty", "tysm", "np", "wyd", "wbu", "hbu", "ikr", "irl", "dm", "dms", "ig",
        "fr", "frfr", "nvm", "iirc", "tldr", "afaik", "lmk", "gg", "ez", "rn", "fs", "ofc", "jk", "ttyl", "gtg", "g2g",
        "hmu", "wya", "otw", "omw", "istg", "iykyk", "fomo", "yolo", "bff", "bf", "gf", "bday", "convo", "pic", "pics",
        "vid", "vids", "insta", "snap", "selfie", "emoji", "emojis", "lowkey", "highkey", "bruh", "bro", "sis", "fam",
        "gpu", "cpu", "ssd", "hdd", "ram", "nfc", "vpn", "vps", "amd", "usb", "hdmi", "lbs", "pr", "prs", "api", "apis",
        "ui", "ux", "ios", "pdf", "pdfs", "url", "urls", "wifi", "faq", "eta", "diy", "aka", "asap", "rsvp", "ai",
        "llm", "app", "apps", "repo", "repos", "dev", "devs", "config", "admin", "npm", "json", "css", "html", "sql",
        "github", "iphone", "ipad", "macbook", "airpods", "android", "google", "uber", "venmo", "zelle", "paypal",
        "spotify", "netflix", "youtube", "tiktok", "instagram", "facetime", "imessage", "costco", "doordash", "ubereats"
    ]

    /// Words already in the text field (pasted, inserted, or a name written there): treated as real words.
    private var documentWords: Set<String> = []

    /// Words from text the keyboard didn't type letter by letter (a pasted song, a name in the field):
    /// they are never corrected while you keep writing here.
    public func noteDocumentWords(in text: String) {
        for raw in text.split(whereSeparator: { !$0.isLetter && $0 != "'" }) {
            let w = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            guard w.count >= 2, w.count <= 24 else { continue }
            documentWords.insert(w)
        }
        if documentWords.count > 400 { documentWords = Set(documentWords.prefix(300)) }
    }

    public func clearDocumentWords() { documentWords.removeAll() }

    /// Names already written in the field (capitalized mid-sentence and not in the word list, like
    /// "Zoya" or "Kyiv") are real words here.
    public func noteFieldNames(in text: String) {
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count >= 2 else { return }
        for i in 1..<tokens.count {
            let prev = tokens[i - 1]
            guard let pl = prev.last, pl.isLetter || pl == "," else { continue }
            let word = tokens[i].trimmingCharacters(in: .punctuationCharacters)
            guard word.count >= 3, word.first?.isUppercase == true, word.allSatisfy(\.isLetter) else { continue }
            let lower = word.lowercased()
            if !lexicon.contains(lower) { documentWords.insert(lower) }
        }
    }

    public func addTrustedWords(_ words: [String]) {
        for w in words where w.count >= 2 { trustedWords.insert(w.lowercased()) }
    }

    /// Names from your contacts (as iOS hands them to keyboards). They are never corrected, and a slip
    /// on one is corrected to it, written the way the contact card writes it.
    public func setContactNames(_ names: [String]) {
        var map: [String: String] = [:]
        for raw in names {
            let name = raw.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            let lower = name.lowercased()
            guard lower.count >= 2, lower.count <= 24, lower.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) else { continue }
            map[lower] = name
            trustedWords.insert(lower)
        }
        if map != contactNames { contactNames = map; vocabularyVersion += 1 }
    }

    /// Your own words and contact names to add to slide-to-type, with how likely each is (ln probability).
    public func swipeVocabulary() -> [(word: String, display: String, logProb: Double)] {
        var out: [String: (String, Double)] = [:]
        for (w, c) in personalDict where c >= Self.personalWordThreshold && w.count >= 2 && w.count <= 20
            && w.allSatisfy({ $0.isLetter || $0 == "'" }) {
            out[w] = (displayForm(w), max(lexicon.logProb(w) ?? -.infinity, Self.personalWordLogProb(count: c)))
        }
        for (w, name) in contactNames where w.allSatisfy({ $0.isLetter || $0 == "'" }) {
            let lp = max(lexicon.logProb(w) ?? -.infinity, -11.0, out[w]?.1 ?? -.infinity)
            out[w] = (lexicon.logProb(w) == nil ? name : (out[w]?.0 ?? w), lp)
        }
        return out.map { ($0.key, $0.value.0, $0.value.1) }
    }

    /// How likely a word you've typed `count` times (and kept) is, when the word list doesn't know it.
    static func personalWordLogProb(count: Int) -> Double {
        -11.5 + min(3.0, log1p(Double(count)) * 0.9)
    }

    /// How strongly you personally type `word` after `previous` (for slide-to-type ranking).
    public func personalPairBoost(previous: String, word: String) -> Double {
        min(3, log1p(Double(personalBigrams[previous]?[word] ?? 0)))
    }

    /// How strongly you personally use a word (for slide-to-type ranking).
    public func personalBoost(_ word: String) -> Double {
        min(2.5, log1p(Double(personalDict[word] ?? 0)) * 0.6)
    }

    public func suggestions(
        for rawWord: String,
        touchSamples: [TouchSample] = [],
        previousWords: [String] = [],
        nextWord: String? = nil,
        settings: KeyFlowSettings
    ) -> [AutocorrectCandidate] {
        // A pasted run of letters longer than any word: correcting it (and trying every missed-space
        // split) would cost hundreds of millions of steps, so leave it exactly as typed.
        let trimmedWord = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        // A word you taught KeyFlow, or one from text you pasted or fixed by hand in this field, stays as it is.
        let bare = trimmedWord.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if trimmedWord.count > LexiconStore.maxSearchLength || protectedWords.contains(trimmedWord.lowercased())
            || (!bare.isEmpty && documentWords.contains(bare)) {
            return [AutocorrectCandidate(word: trimmedWord, score: 0, reason: "literal")]
        }
        let opening = trimmedWord.prefix { Self.openingPunctuation.contains($0) }
        if !opening.isEmpty, opening.count < trimmedWord.count {
            let core = String(trimmedWord.dropFirst(opening.count))
            return suggestions(for: core, touchSamples: Array(touchSamples.suffix(core.count)),
                               previousWords: previousWords, nextWord: nextWord, settings: settings).map {
                AutocorrectCandidate(word: String(opening) + $0.word, score: $0.score,
                                     isAutoCommit: $0.isAutoCommit, reason: $0.reason)
            }
        }
        var out = rawSuggestions(for: rawWord, touchSamples: touchSamples, previousWords: previousWords, nextWord: nextWord, settings: settings)
        // Final safety check: a correction that doesn't look like a fix of what was typed is only offered, never applied.
        if let first = out.first, first.isAutoCommit,
           !passesSanity(typed: rawWord.trimmingCharacters(in: .whitespacesAndNewlines), candidate: first) {
            out[0] = AutocorrectCandidate(word: first.word, score: first.score, isAutoCommit: false, reason: first.reason)
        }
        return out
    }

    private static let openingPunctuation = "([{\"'“‘"

    private func passesSanity(typed: String, candidate: AutocorrectCandidate) -> Bool {
        let t = typed.lowercased(), c = candidate.word.lowercased()
        // Checked against the sentence already (and never shrinks a word to one letter).
        if candidate.reason == "context" { return c.count >= 2 && t.count >= 2 }
        switch candidate.reason {
        case "contraction", "direct-override", "snippet", "number-row": return true
        case "missed-space-split": return true // Weighed against the letters typed when the split was made.
        case "learned-miss" where learnedCorrections[t]?.isManual == true || !isValidWord(t): return true
        default: break
        }
        // One-letter words are never changed; two-letter words only when the letters were swapped.
        if t.count <= 1 { return false }
        // A word is never cut down to a single letter ("gpu" -> "u", "btw" -> "w").
        if c.count <= 1 { return false }
        if t.count == 2 {
            if c == String(t.reversed()) { return true }
            // A letter left out of a very common short word ("cn" -> "can", "ll" -> "all").
            if !isRealTwoLetter(t), c.count == 3, (lexicon.logProb(c) ?? -.infinity) > -8.5,
               (0..<3).contains(where: { i in var x = Array(c); x.remove(at: i); return String(x) == t }) { return true }
            // One neighbouring-key slip into a real two-letter word ("jn" -> "in", "ny" -> "my").
            let diffs = zip(t, c).filter { $0 != $1 }
            return c.count == 2 && isRealTwoLetter(c) && diffs.count == 1 && diffs.allSatisfy { keyDistance($0.0, $0.1) < 0.17 }
        }
        // Acronyms (NASA) and stretched words (sooo) are left alone.
        if typed.count <= 5, typed == typed.uppercased(), typed != typed.lowercased(), typed.count >= 2, candidate.word != typed { return false }
        var run = 1
        let chars = Array(t)
        for i in 1..<chars.count {
            run = chars[i] == chars[i - 1] ? run + 1 : 1
            if run >= 3 {
                if isBouncedDouble(chars, runEnd: i, candidate: c) { return true }
                // "sooo", "neeed": a word stretched for effect. A run that doesn't shrink back to a word
                // ("kkkling", "diffeeeny") is just fast typing and is fixed like any other typo.
                if isStretchedWord(chars) { return false }
                break
            }
        }
        // Same length and every changed letter is a neighbouring key: a plain fat-finger slip.
        if t.count == c.count, zip(t, c).allSatisfy({ $0 == $1 || keyDistance($0, $1) < 0.17 }) { return true }
        return isPlausibleFix(typo: t, correction: c)
    }

    /// The word with each run of three or more letters squeezed to two, or to one, is a word.
    private func isStretchedWord(_ chars: [Character]) -> Bool {
        for keep in [2, 1] {
            var out: [Character] = []
            var run = 0
            for (i, ch) in chars.enumerated() {
                run = i > 0 && chars[i - 1] == ch ? run + 1 : 1
                let total = chars[i...].prefix { $0 == ch }.count + run - 1
                if total >= 3 && run > keep { continue }
                out.append(ch)
            }
            let w = String(out)
            if lexicon.contains(w) || isRealTwoLetter(w) || (personalDict[w] ?? 0) > 0 || trustedWords.contains(w) { return true }
        }
        return false
    }

    /// A consonant typed three times where the word has it twice ("willl", "gettting") is a key that
    /// bounced. Stretched vowels ("sooo", "goood") are meant, and so is any longer run.
    private func isBouncedDouble(_ typed: [Character], runEnd: Int, candidate: String) -> Bool {
        guard typed.count >= 5, !"aeiouy".contains(typed[runEnd]),
              runEnd + 1 == typed.count || typed[runEnd + 1] != typed[runEnd] else { return false }
        var collapsed = typed
        collapsed.remove(at: runEnd)
        // Inside a word ("hobbbies") a tripled consonant is never for effect; at the end ("willl") the
        // shorter word must be a common one.
        let midWord = runEnd + 1 < typed.count
        return String(collapsed) == candidate && (midWord || (lexicon.logProb(candidate) ?? -.infinity) > -12.5)
    }

    /// Extra cost for candidates that change the first letter or the length of what was typed.
    private func shapePenalty(typed: String, candidate: String) -> Double {
        var p = Double(abs(typed.count - candidate.count)) * Self.lengthChangeCost
        if let a = typed.first, let b = candidate.first, a != b { p += keyDistance(a, b) < 0.12 ? 0.8 : 2.5 }
        return p
    }

    private func rawSuggestions(
        for rawWord: String,
        touchSamples: [TouchSample] = [],
        previousWords: [String] = [],
        nextWord: String? = nil,
        settings: KeyFlowSettings
    ) -> [AutocorrectCandidate] {
        let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return settings.nextWordPredictionEnabled ? nextWordPredictions(previousWords: previousWords) : []
        }

        let lower = trimmed.lowercased()
        let isAllCaps = trimmed.count > 1 && trimmed == trimmed.uppercased() && trimmed != lower
        let isCapitalized = !isAllCaps && trimmed.first?.isUppercase == true
        // A new sentence doesn't continue the last word of the previous one.
        let afterSentence = previousWords.last.map { $0.hasSuffix(".") || $0.hasSuffix("!") || $0.hasSuffix("?") } ?? false
        let prevClean = afterSentence ? [] : previousWords.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }

        // Never touch URLs, emails, handles, numbers or mixed-case identifiers.
        let looksLikeToken = trimmed.contains(where: { $0.isNumber || "@/._#:".contains($0) })
            || (trimmed.dropFirst().contains(where: \.isUppercase) && !isAllCaps)
        // The exception is a digit that reads as a finger landing on the number above a top-row letter ("2ater").
        let slip = looksLikeToken && settings.autocorrectEnabled && settings.fixNumberRowSlips ? numberRowSlip(in: trimmed) : nil
        if looksLikeToken && slip == nil {
            return [AutocorrectCandidate(word: trimmed, score: 0, reason: "literal")]
        }
        // The letters matched against the dictionary: what was typed, with slipped digits read as the keys below them.
        let core = slip?.letters ?? lower
        let fixReason = slip == nil ? "spatial" : "number-row"
        // Something you have typed and kept before, or a contact or text-replacement entry, is never replaced.
        let slipKnown = slip != nil && ((personalDict[lower] ?? 0) > 0 || trustedWords.contains(lower))
        // A slip on the first key of a sentence also used up its automatic capital.
        let capitalizeSlip = slip?.digitPositions.first == 0 && (afterSentence || previousWords.isEmpty) && settings.autoCapitalizationEnabled

        func cased(_ w: String, preserveProper: Bool = true) -> String {
            applyCasing(w, isCapitalized: isCapitalized || capitalizeSlip, isAllCaps: isAllCaps, preserveProper: preserveProper)
        }

        // Fixes you've made before and common typos are evidence for a candidate, weighed together
        // with your taps and the sentence, not rules that fire on their own.
        var evidence: [(word: String, bonus: Double, reason: String)] = []
        var displayOverride: [String: String] = [:]
        if settings.autocorrectEnabled && settings.learnFromManualCorrectionsEnabled,
           let learned = learnedCorrections[lower],
           !isRejected(typed: lower, correction: learned.correction.lowercased()),
           learned.isManual == true || isPlausibleFix(typo: lower, correction: learned.correction) {
            // Each time you confirm a fix it counts for more.
            // A typo you've fixed by hand before (one that isn't a word) is fixed for you from then on.
            let typoIsWord = isValidWord(lower)
            let bonus = learned.isManual == true ? 12 : max(typoIsWord ? 0 : 7, 3 + 1.6 * log1p(Double(learned.count)))
            evidence.append((learned.correction.lowercased(), bonus, "learned-miss"))
            displayOverride[learned.correction.lowercased()] = learned.correction
        }

        // 2. Contractions (im -> I'm, dont -> don't).
        if settings.smartContractionsEnabled, let contraction = LexiconData.contractions[lower],
           !isRejected(typed: lower, correction: contraction.lowercased()), contraction.lowercased() != lower || contraction != trimmed {
            var out = [AutocorrectCandidate(word: cased(contraction), score: 190, isAutoCommit: settings.autocorrectEnabled, reason: "contraction")]
            if contraction.lowercased() != lower {
                out.append(AutocorrectCandidate(word: trimmed, score: 0, reason: "literal"))
            }
            return out
        }

        if settings.autocorrectEnabled, let direct = LexiconData.directTypoOverrides[lower],
           !(direct.contains(" ") && !settings.autoSplitMissedSpacesEnabled),
           !isRejected(typed: lower, correction: direct.lowercased()),
           lower != "form" || ["coming", "away", "back", "different", "hear", "heard", "far", "home"].contains(prevClean.last ?? "") {
            evidence.append((direct.lowercased(), 9, "direct-override"))
            displayOverride[direct.lowercased()] = direct
        }

        guard let typedCodes = LexiconStore.encode(core) else {
            return [AutocorrectCandidate(word: trimmed, score: 0, reason: "literal")]
        }

        let context = settings.contextSentenceAutocorrectEnabled ? contextualNextWordMap(prevClean) : [:]
        scoringPrev = settings.contextSentenceAutocorrectEnabled ? prevClean.last : nil
        scoringNext = settings.contextSentenceAutocorrectEnabled ? nextWord?.lowercased().trimmingCharacters(in: .punctuationCharacters) : nil
        let typedValid = slip == nil && isValidWord(lower)
        // A word only the system spell checker (or the -ed/-ly/-ing rule) vouches for is a weak word: that
        // checker accepts plenty of typos ("hame", "dight", "droped"), so it is kept only against weak fixes.
        let typedStrong = typedValid && isStrongWord(lower)
        let coreValid = slip == nil ? typedValid : isValidWord(core)
        let alignedSamples = (slip == nil && settings.spatialKeyProximityEnabled && touchSamples.count == lower.count) ? touchSamples : []
        let typedScore = typedValid
            ? languageScore(lower, context: context) - typedChannelCost(lower, samples: alignedSamples) * Self.channelWeight
            : -Double.infinity
        let midSentenceProperNoun = isCapitalized && !prevClean.isEmpty && !(previousWords.last.map { $0.hasSuffix(".") || $0.hasSuffix("!") || $0.hasSuffix("?") } ?? true)

        var scored: [String: (score: Double, cost: Double, reason: String)] = [:]
        if typedValid {
            scored[lower] = (typedScore, 0, "exact")
        }

        // 4. Bounded spatial search over the lexicon.
        if settings.autocorrectEnabled {
            let budget = editBudget(length: typedCodes.count, settings: settings) * (midSentenceProperNoun ? 0.6 : 1.0)
            let samples = (slip == nil && settings.spatialKeyProximityEnabled && touchSamples.count == typedCodes.count) ? touchSamples : []
            let table = editTable(typedCodes, samples: samples)
            // Words more than this far below the best one can't be lifted back up by the sentence or your habits.
            let matches = lexicon.search(typed: typedCodes, table: table, budget: budget, slack: 15)
            for match in matches where match.word != lower {
                if isRejected(typed: lower, correction: match.word) { continue }
                // Real words are never "fixed" just by adding an apostrophe (its, were, well).
                if coreValid && match.word.contains("'") && match.word.replacingOccurrences(of: "'", with: "") == core { continue }
                // Single-letter outputs only for real single-letter words.
                if match.word.count == 1 && match.word != "a" && match.word != "i" { continue }
                if match.word.count == 2 && !isRealTwoLetter(match.word) { continue }
                let s = languageScore(match.word, context: context) - match.cost * Self.channelWeight - shapePenalty(typed: core, candidate: match.word)
                if (scored[match.word]?.score ?? -.infinity) < s {
                    scored[match.word] = (s, match.cost, fixReason)
                }
            }
            // The plain letter reading of a slip is always on offer, even when the word list doesn't have it ("pro2" -> "prow").
            if slip != nil, coreValid, scored[core] == nil, !isRejected(typed: lower, correction: core) {
                scored[core] = (languageScore(core, context: context), 0, fixReason)
            }

            for e in evidence where e.word != lower {
                let cost = e.word.contains(" ") ? 1.0 : spatialDamerauLevenshtein(typed: Array(lower), touchSamples: samples, candidate: Array(e.word))
                let s = languageScore(e.word, context: context) - cost * Self.channelWeight + e.bonus
                if (scored[e.word]?.score ?? -.infinity) < s { scored[e.word] = (s, min(cost, 1.4), e.reason) }
            }

            // Personal words you use often (not in the lexicon).
            for (word, codes) in vocabulary().own where abs(codes.count - typedCodes.count) <= 2 && word != lower {
                let cost = editDistance(typedCodes, codes, taps: tapLikelihoods(samples), limit: budget)
                guard cost <= budget else { continue }
                let s = languageScore(word, context: context) - cost * Self.channelWeight
                if (scored[word]?.score ?? -.infinity) < s { scored[word] = (s, cost, slip == nil ? "personal" : fixReason) }
            }

            // Names from your contacts.
            for (word, name) in contactNames where abs(word.count - lower.count) <= 2 && word != lower && lexicon.logProb(word) == nil {
                guard !isRejected(typed: lower, correction: word) else { continue }
                let cost = spatialDamerauLevenshtein(typed: Array(core), touchSamples: samples, candidate: Array(word))
                guard cost <= budget else { continue }
                let s = languageScore(word, context: context) - cost * Self.channelWeight
                if (scored[word]?.score ?? -.infinity) < s {
                    scored[word] = (s, cost, slip == nil ? "contact" : fixReason)
                    displayOverride[word] = name
                }
            }

            // 5. Missed spaces: the letters read as two or more words, any of which may be mistyped, where
            // the space bar wasn't pressed ("inthe") or the key above it was hit ("youbare").
            if slip == nil, settings.autoSplitMissedSpacesEnabled, !typedStrong, typedCodes.count >= 3,
               !typedCodes.contains(LexiconStore.apostropheCode) || typedCodes.count >= 5 {
                let single = scored.filter { $0.key != lower }.map(\.value.score).max() ?? -.infinity
                if let split = splitIntoWords(typedCodes, table: table, samples: samples, toBeat: single),
                   !isRejected(typed: lower, correction: split.phrase) {
                    scored[split.phrase] = (split.score, split.cost, "missed-space-split")
                }
            }
            // A long word with several slips in it ("audotoxrrect") is still recognizable when nothing else fits.
            if slip == nil, !typedValid, typedCodes.count >= 8, (scored.values.map(\.score).max() ?? -.infinity) < -26 {
                for match in lexicon.search(typed: typedCodes, table: table, budget: budget * 1.5, slack: 8, maxResults: 5)
                where scored[match.word] == nil && !isRejected(typed: lower, correction: match.word) {
                    let s = languageScore(match.word, context: context) - match.cost * Self.channelWeight - shapePenalty(typed: core, candidate: match.word)
                    scored[match.word] = (s, match.cost, fixReason)
                }
            }
        }

        // What you've picked and undone before reorders close calls between candidates.
        var traits: [String: [Double]] = [:]
        for (word, entry) in scored where word != lower {
            let f = AdaptiveCandidateRanker.features(
                typed: lower, candidate: word, cost: entry.cost, logProb: word.contains(" ") ? nil : lexicon.logProb(word),
                personalCount: personalDict[word] ?? 0, contextBonus: contextBonus(word, context: context))
            traits[word] = f
            let b = ranker.bias(f)
            if b != 0 { scored[word] = (entry.score + b, entry.cost, entry.reason) }
        }

        var ranked = scored.map { (word: $0.key, score: $0.value.score, cost: $0.value.cost, reason: $0.value.reason) }
            .sorted { $0.score > $1.score }
        if let top = ranked.first(where: { $0.word != lower }) {
            if recentRankings.count > 60 { recentRankings.removeAll() }
            recentRankings[lower] = (top.word, typedValid, traits)
        }
        // For a slip, words that only read the digits as letters come before ones that change more.
        var slipFits: [String: Int] = [:]
        if let slip {
            for item in ranked { slipFits[item.word] = slipFit(item.word, to: slip) }
            ranked.sort { (slipFits[$0.word] ?? 0, $0.score) > (slipFits[$1.word] ?? 0, $1.score) }
        }

        // Decide whether to auto-replace on space/punctuation.
        // The decision itself comes from the learned model, which starts from these tuned defaults.
        var autoCommit = false
        if settings.autocorrectEnabled, let top = ranked.first, top.word != lower {
            let prior: Double?
            let gap: Double
            if let slip {
                gap = ranked.dropFirst().map(\.score).max().map { top.score - $0 } ?? 10
                prior = slipKnown ? nil : numberRowSlipPrior(
                    slip, score: top.score, cost: top.cost, gap: gap, fit: slipFits[top.word] ?? 0,
                    contextBonus: contextBonus(top.word, context: context), previous: scoringPrev,
                    pairLift: scoringPrev.flatMap { bigrams.lift($0, top.word) }, settings: settings)
            } else if typedStrong, scoringPrev == nil, nextWord == nil,
                      let end = lower.last, "aeiou".contains(end),
                      lower.dropLast().last == end, lower.dropLast() == top.word,
                      top.reason == "spatial" {
                // Frequency alone isn't evidence of a bounce in a valid word like "thee".
                gap = top.score - typedScore
                prior = nil
            } else if typedValid {
                var margin: Double
                switch settings.autocorrectAggressiveness {
                case .conservative: margin = typedStrong ? 7.0 : 3.6
                case .balanced: margin = typedStrong ? 4.8 : 2.6
                case .turboEyesClosed: margin = typedStrong ? 3.4 : 1.8
                }
                // The rarer the word you landed on, the less it takes to believe you meant a common one.
                if typedStrong, let lp = lexicon.logProb(lower), (personalDict[lower] ?? 0) == 0 {
                    margin -= min(1.5, max(0, (-lp - 12.5) * 0.5))
                }
                gap = top.score - typedScore
                prior = min(gap - margin - ((lexicon.logProb(lower) ?? -20) > -9.5 ? 1.0 : 0),
                            editBudget(length: typedCodes.count, settings: settings) * 0.7 - top.cost)
            } else {
                gap = ranked.count < 2 ? 10 : top.score - ranked[1].score
                // Not a word: the closer the best fix is to what you tapped, the more readily it's applied.
                let (gapShift, floor): (Double, Double)
                switch settings.autocorrectAggressiveness {
                case .conservative: (gapShift, floor) = (0.9, 1.2)
                case .balanced: (gapShift, floor) = (0.6, 1.5)
                case .turboEyesClosed: (gapShift, floor) = (0.2, 2.2)
                }
                prior = min(top.score + 34, max(ranked.count < 2 ? 1.2 : gap - gapShift, floor - top.cost))
            }
            // No prior: the word could just as well be meant as typed, so the fix is only ever offered.
            if let prior {
                let features = CorrectionDecisionModel.features(
                    gap: gap, cost: top.cost, typedIsWord: typedStrong, typedLogProb: lexicon.logProb(lower),
                    length: lower.count, tapDisagreement: typedChannelCost(lower, samples: alignedSamples))
                autoCommit = decisionModel.shouldCorrect(prior: prior, features: features)
                if recentDecisions.count > 60 { recentDecisions.removeAll() }
                recentDecisions[lower] = (prior, features, top.word)
            }
        }

        // A real word that doesn't fit the sentence: the words before and after decide.
        if settings.autocorrectEnabled, settings.contextSentenceAutocorrectEnabled, !autoCommit, slip == nil, typedStrong,
           let fix = contextRealWordFix(typed: lower, samples: alignedSamples, prev: scoringPrev, next: scoringNext, settings: settings) {
            let topScore = max(ranked.first?.score ?? typedScore, typedScore)
            ranked.removeAll { $0.word == fix.word }
            if fix.apply {
                ranked.insert((fix.word, topScore + 1, fix.channel, "context"), at: 0)
                autoCommit = true
                if recentContextFixes.count > 60 { recentContextFixes.removeAll() }
                recentContextFixes[lower] = fix.word
            } else {
                ranked.insert((fix.word, topScore - 0.05, fix.channel, "context-offer"), at: min(1, ranked.count))
            }
        }

        // Completions are useful suggestions while mid-word (never auto-committed): common words, the words
        // the sentence and your own habits predict next, words you use and contact names.
        if !core.isEmpty {
            var pool = Set(lexicon.completions(prefix: core, limit: lower.count >= 2 ? 5 : 3).map(\.word))
            if slip == nil {
                pool.formUnion(predictedNextWords(prevClean).filter { $0.hasPrefix(lower) })
                pool.formUnion(ownCompletions(of: lower))
                for (w, name) in contactNames where w.count > lower.count && w.hasPrefix(lower) && lexicon.logProb(w) == nil {
                    pool.insert(w)
                    displayOverride[w] = name
                }
            }
            for w in pool where w != lower && !isRejected(typed: lower, correction: w) {
                let s = languageScore(w, context: context) - 1.2 - Double(w.count - lower.count) * 0.35
                    + personalNextBonus(prevClean, w)
                if scored[w] == nil {
                    ranked.append((w, s, 0, "completion"))
                    if slip != nil { slipFits[w] = 1 }
                } else if let i = ranked.firstIndex(where: { $0.word == w }), i > 0 || !autoCommit, ranked[i].score < s {
                    // A word that starts with what you've typed is a completion first, not a correction.
                    ranked[i].score = s
                }
            }
            if !autoCommit {
                ranked.sort { $0.score > $1.score }
            } else if let first = ranked.first {
                let rest = ranked.dropFirst().sorted { $0.score > $1.score }
                ranked = [first] + rest
            }
            if slip != nil {
                let rest = ranked.dropFirst(autoCommit ? 1 : 0).sorted { (slipFits[$0.word] ?? 0, $0.score) > (slipFits[$1.word] ?? 0, $1.score) }
                ranked = Array(ranked.prefix(autoCommit ? 1 : 0)) + rest
            }
        }

        var output: [AutocorrectCandidate] = []
        for (idx, item) in ranked.prefix(3).enumerated() {
            output.append(AutocorrectCandidate(
                word: cased(displayOverride[item.word] ?? displayForm(item.word), preserveProper: true),
                score: item.score,
                isAutoCommit: idx == 0 && autoCommit,
                reason: item.reason
            ))
        }
        if !output.contains(where: { $0.word.lowercased() == lower }) {
            let literal = AutocorrectCandidate(word: trimmed, score: -999, reason: "literal")
            if output.count >= 3 { output[2] = literal } else { output.append(literal) }
        }
        return output
    }

    /// A word in a finished sentence that could reasonably be another word, with the options to choose from
    /// (the word as typed first when it is a real word).
    public struct AmbiguousWord: Equatable {
        public let index: Int
        public let typed: String
        public let options: [String]
    }

    /// Words in `sentence` where KeyFlow's candidates are close calls: a real word with a near-equal
    /// alternative ("form"/"from") or a non-word autocorrect didn't fix. At most `limit`, closest first.
    public func ambiguousWords(in sentence: String, settings: KeyFlowSettings, limit: Int = 4) -> [AmbiguousWord] {
        guard settings.autocorrectEnabled else { return [] }
        let tokens = sentence.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        // Scanning must not disturb what is waiting to be learned from the words just typed.
        let savedDecisions = recentDecisions, savedRankings = recentRankings
        defer { recentDecisions = savedDecisions; recentRankings = savedRankings }
        var found: [(word: AmbiguousWord, closeness: Double)] = []
        for (i, token) in tokens.enumerated() {
            let core = token.trimmingCharacters(in: .punctuationCharacters)
            let lower = core.lowercased()
            guard lower.count >= 2, lower.count <= 20, lower.allSatisfy({ $0.isLetter || $0 == "'" }),
                  !(core.count > 1 && core == core.uppercased()) else { continue }
            let previous = Array(tokens[..<i])
            let next = i + 1 < tokens.count ? tokens[i + 1] : nil
            let cands = suggestions(for: core, previousWords: previous, nextWord: next, settings: settings)
            let typedValid = isValidWord(lower)
            let typedScore = cands.first(where: { $0.word.lowercased() == lower && $0.reason == "exact" })?.score
            let fixes = cands.filter { !["literal", "exact", "completion", "contraction", "missed-space-split"].contains($0.reason)
                && $0.word.lowercased() != lower && !$0.word.contains(" ") }
            guard let best = fixes.first else { continue }
            let options: [String]
            let closeness: Double
            if typedValid {
                guard let ts = typedScore, best.score >= ts - 2.5 else { continue }
                options = [lower] + fixes.filter { $0.score >= ts - 2.5 }.prefix(2).map { $0.word.lowercased() }
                closeness = abs(best.score - ts)
            } else {
                options = [lower] + fixes.filter { $0.score >= best.score - 3 }.prefix(3).map { $0.word.lowercased() }
                closeness = 0
            }
            var seen = Set<String>()
            let unique = options.filter { seen.insert($0).inserted }
            guard unique.count >= 2 else { continue }
            found.append((AmbiguousWord(index: i, typed: lower, options: unique), closeness))
        }
        return found.sorted { $0.closeness < $1.closeness }.prefix(limit).map(\.word).sorted { $0.index < $1.index }
    }

    /// `sentence` with the words at the given token indexes replaced, keeping each word's punctuation and capitals.
    public static func applyingChoices(_ picks: [Int: String], to sentence: String) -> String {
        var tokens = sentence.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for (i, pick) in picks where i < tokens.count {
            let token = tokens[i]
            guard let start = token.firstIndex(where: { $0.isLetter }),
                  let end = token.lastIndex(where: { $0.isLetter || $0 == "'" }) else { continue }
            let core = token[start...end]
            var word = pick
            if core == core.uppercased() && core.count > 1 { word = word.uppercased() }
            else if core.first?.isUppercase == true, let f = word.first { word = String(f).uppercased() + word.dropFirst() }
            if word == "i" { word = "I" } else if word.hasPrefix("i'") { word = "I" + word.dropFirst() }
            tokens[i] = String(token[..<start]) + word + String(token[token.index(after: end)...])
        }
        return tokens.joined(separator: " ")
    }

    public func bestAutocorrection(
        for rawWord: String,
        touchSamples: [TouchSample] = [],
        previousWords: [String] = [],
        nextWord: String? = nil,
        settings: KeyFlowSettings
    ) -> String? {
        guard settings.autocorrectEnabled || settings.smartContractionsEnabled else { return nil }
        let cands = suggestions(for: rawWord, touchSamples: touchSamples, previousWords: previousWords, nextWord: nextWord, settings: settings)
        guard let first = cands.first, first.isAutoCommit, first.word != rawWord else { return nil }
        return first.word
    }

    public func checkRetroactiveRepair(previousWord: String, currentWord: String, settings: KeyFlowSettings) -> RetroactiveRepair? {
        guard settings.autocorrectEnabled && settings.contextSentenceAutocorrectEnabled && settings.retroactiveWordFixEnabled else { return nil }
        let key = "\(previousWord.lowercased()) \(currentWord.lowercased())"
        guard let (fixedPrev, fixedCurr) = LexiconData.contextualPairRepairs[key] else { return nil }
        for (typed, fixed) in [(previousWord, fixedPrev), (currentWord, fixedCurr)] {
            let lower = typed.lowercased()
            if lower != fixed.lowercased(),
               protectedWords.contains(lower) || documentWords.contains(lower)
                || isRejected(typed: lower, correction: fixed.lowercased()) { return nil }
        }
        let casedPrev = applyCasing(fixedPrev, isCapitalized: previousWord.first?.isUppercase == true, isAllCaps: false, preserveProper: true)
        let casedCurr = applyCasing(fixedCurr, isCapitalized: currentWord.first?.isUppercase == true, isAllCaps: false, preserveProper: true)
        if casedPrev == previousWord && casedCurr == currentWord { return nil }
        return RetroactiveRepair(originalPrevious: previousWord, originalCurrent: currentWord, fixedPrevious: casedPrev, fixedCurrent: casedCurr)
    }

    /// Stands in for "start of a sentence" in your personal word pairs.
    static let sentenceStartToken = "<s>"
    private static let sentenceStarters = ["I", "The", "It", "Thanks", "Yeah", "That", "What", "We", "So", "Just"]

    /// Words that follow what you've written: your own habits first, then common English pairs.
    /// At the start of a sentence it predicts how you usually start one, not what follows the last
    /// sentence's final word. When nothing is known it predicts nothing rather than random common words.
    public func nextWordPredictions(previousWords: [String]) -> [AutocorrectCandidate] {
        let sentenceStart = previousWords.last.map { $0.hasSuffix(".") || $0.hasSuffix("!") || $0.hasSuffix("?") || $0.hasSuffix("\n") } ?? true
        let prev = sentenceStart ? [] : previousWords.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        var map: [String: Double] = [:]
        if let last = prev.last {
            map = contextualNextWordMap(prev)
            for (w, cond) in bigrams.topFollowers(last) {
                map[w] = max(map[w] ?? 0, 10 + max(0.4, 4.5 + cond * 0.8))
            }
            // Your own habits count for more here than in autocorrect: these are suggestions, never applied.
            for (w, c) in personalBigrams[last] ?? [:] where c >= 2 {
                map[w, default: 10] += min(4, log1p(Double(c)) * 1.2)
            }
            // A word that also fits two words back ("going to be") ranks a little higher.
            if prev.count >= 2 {
                let before = prev[prev.count - 2]
                for (w, v) in map where w != last {
                    if let tri = LexiconData.bigrams["\(before) \(last)"]?.first(where: { $0.0 == w }) { map[w] = v + tri.1 * 0.4 }
                }
            }
            map.removeValue(forKey: last)
            // "what are you are" never: the word two back doesn't come straight back.
            if prev.count >= 2, ["are", "is", "do", "you", "i", "the", "a", "to", "and", "it"].contains(prev[prev.count - 2]) {
                map.removeValue(forKey: prev[prev.count - 2])
            }
        } else {
            for (w, c) in personalBigrams[Self.sentenceStartToken] ?? [:] where c >= 2 {
                map[w.lowercased()] = 14 + min(4, log1p(Double(c)))
            }
            for (i, w) in Self.sentenceStarters.enumerated() {
                map[w.lowercased()] = max(map[w.lowercased()] ?? 0, 13 - Double(i) * 0.2)
            }
        }
        return map.sorted { $0.value > $1.value }.prefix(3).map { item in
            var w = displayForm(item.key)
            if sentenceStart, let f = w.first { w = String(f).uppercased() + w.dropFirst() }
            return AutocorrectCandidate(word: w, score: item.value, reason: "next-word")
        }
    }

    // MARK: - Number-row slips

    /// The top-row letter under each number key. A finger that lands on, or flicks to, the number row
    /// types the digit instead of the letter below it.
    static let numberRowLetters: [Character: Character] = ["1": "q", "2": "w", "3": "e", "4": "r", "5": "t",
                                                           "6": "y", "7": "u", "8": "i", "9": "o", "0": "p"]

    /// What follows a single digit in a quantity or an ordinal ("5k", "4pm", "3d", "2nd").
    static let unitSuffixes: Set<String> = ["k", "m", "g", "d", "x", "p", "h", "b", "w", "v", "l", "c", "am", "pm",
        "kg", "km", "mm", "cm", "mg", "ml", "lb", "lbs", "oz", "ft", "in", "mi", "hz", "khz", "mhz", "ghz", "kb", "mb", "gb", "tb",
        "px", "pt", "pts", "ms", "ns", "sec", "secs", "min", "mins", "hr", "hrs", "mph", "kph", "kmh", "fps", "rpm", "kw", "kwh",
        "mah", "mp", "yo", "yr", "yrs", "mo", "wk", "wks", "pc", "pcs", "st", "nd", "rd", "th", "ish", "er", "ers"]

    /// Names, abbreviations and chat spellings that are written with a digit on purpose.
    static let literalAlphanumerics: Set<String> = ["b2b", "b2c", "c2c", "d2c", "p2p", "e2e", "g2g", "h2h", "m2m", "i2c",
        "h2o", "co2", "mp3", "mp4", "m4a", "3ds", "ps2", "ps3", "ps4", "ps5", "2fa", "k8s", "w3c", "s3", "u2", "y2k", "c3po",
        "r2d2", "web3", "gpt3", "gpt4", "gpt5", "se7en", "7up", "2pac", "4chan", "9gag", "4ever", "4eva", "4get", "4got",
        "4give", "2day", "2nite", "2night", "2morrow", "2moro", "2gether", "b4", "gr8", "l8r", "l8er", "m8", "h8", "w8",
        "sk8", "sk8er", "sk8r", "str8", "any1", "some1", "every1", "no1", "l33t", "n00b", "t3h", "pwn3d", "2some", "3some",
        "4some", "3way"]

    /// Words that are followed by a number-and-letter label ("seat 9f", "size 8s", "figure 8s").
    static let labelWords: Set<String> = ["seat", "seats", "row", "gate", "room", "apt", "apartment", "unit", "suite", "size",
        "level", "floor", "section", "flight", "bus", "line", "platform", "terminal", "track", "exit", "lot", "bay", "door",
        "box", "page", "chapter", "figure", "table", "item", "step", "part", "type", "class", "grade", "model", "version",
        "number", "no", "iphone", "galaxy", "pixel", "series", "code", "id", "cell", "square"]

    /// How a digit is read aloud when it stands in for part of a word ("gr8", "2day", "4get").
    static let spokenDigits: [Character: [String]] = ["1": ["one", "won"], "2": ["to", "too", "two"], "3": ["three"],
                                                      "4": ["for", "fore", "four"], "8": ["ate", "eat", "ait", "eight"]]

    /// A typed word read as a number-row slip.
    private struct NumberRowSlip {
        enum Kind {
            /// Letters with a digit among them that is unlikely to be meant ("2ater", "h0w", "th3").
            case word
            /// One digit then one letter ("8s"): fixed only into a very common word.
            case digitThenLetter
            /// One letter then one digit ("t9"): fixed only when the words before it call for the word.
            case letterThenDigit
            /// A real word with a digit after it ("pro2"): as likely meant as typed, so the fix is only offered.
            case ambiguous
        }
        /// The word in lowercase with each digit read as the letter key below it.
        let letters: String
        let chars: [Character]
        /// Where the digits were typed.
        let digitPositions: [Int]
        let letterCount: Int
        let kind: Kind
    }

    /// Reads `token` as a word typed with one or two number-row slips, or returns nil when it is a number, a
    /// quantity, a code, a name or anything else that has to stay exactly as typed.
    private func numberRowSlip(in token: String) -> NumberRowSlip? {
        let typed = Array(token)
        guard typed.count >= 2, typed.count <= 16 else { return nil }
        var chars: [Character] = []
        var digitPositions: [Int] = []
        var letterCount = 0, hasLowercase = false
        for (i, ch) in typed.enumerated() {
            if let below = Self.numberRowLetters[ch] {
                // Two digits together are a number, not two slips ("covid19", "10am", "i18n").
                if digitPositions.last == i - 1 { return nil }
                digitPositions.append(i)
                chars.append(below)
            } else if ch == "'" || ch == "’" {
                chars.append("'")
            } else if ch.isASCII, ch.isLetter {
                // Capitals after the first letter mean a name or a code ("FSD15", "iPhone15").
                if ch.isUppercase, i > 0 { return nil }
                hasLowercase = hasLowercase || ch.isLowercase
                letterCount += 1
                chars.append(Character(ch.lowercased()))
            } else {
                return nil
            }
        }
        // "M3" has no lowercase letter; two slips need at least three letters around them.
        guard !digitPositions.isEmpty, hasLowercase, digitPositions.count == 1 || (digitPositions.count == 2 && letterCount >= 3) else { return nil }
        // A digit at both ends is a size or a score ("4x4", "1v1").
        if digitPositions.first == 0, digitPositions.last == typed.count - 1 { return nil }
        let lower = token.lowercased()
        if Self.literalAlphanumerics.contains(lower) { return nil }
        if digitPositions == [0], Self.unitSuffixes.contains(String(lower.dropFirst())) { return nil }
        let letters = String(chars)
        // A digit standing in for a syllable ("l8r" = later, "in2" = into), unless the letter reading is far more common.
        if digitPositions.count == 1, !(typed.count == 2 && digitPositions[0] == 0), let sounds = Self.spokenDigits[typed[digitPositions[0]]] {
            let at = digitPositions[0]
            let head = String(chars[..<at]), tail = String(chars[(at + 1)...])
            let floor = max(-14.5, (lexicon.logProb(letters) ?? -.infinity) - 3)
            for sound in sounds {
                if let lp = lexicon.logProb(head + sound + tail), lp > floor { return nil }
            }
        }
        var kind = NumberRowSlip.Kind.word
        if typed.count == 2 {
            kind = digitPositions[0] == 0 ? .digitThenLetter : .letterThenDigit
        } else if digitPositions.last == typed.count - 1 {
            // A real word before the digit, unless the letter reading is far more common ("tha5": "that" over "tha").
            let stem = String(chars.dropLast())
            if isValidWord(stem), (lexicon.logProb(letters) ?? -.infinity) < (lexicon.logProb(stem) ?? -13) + 4 { kind = .ambiguous }
        }
        return NumberRowSlip(letters: letters, chars: chars, digitPositions: digitPositions, letterCount: letterCount, kind: kind)
    }

    /// How well `candidate` fits a slip. 2: only the digits changed, into the letter below or the key beside it.
    /// 1: other typos on top, with the letter under each digit still in place. 0: neither.
    private func slipFit(_ candidate: String, to slip: NumberRowSlip) -> Int {
        var cand = Array(candidate)
        if cand.count != slip.chars.count { cand.removeAll { $0 == "'" } }
        // The word without the digit is a different reading (the digit was extra), not a slip ("4real" is not "real").
        if cand.count == slip.chars.count - 1, slip.digitPositions.contains(where: { p in
            cand.elementsEqual(slip.chars[..<p] + slip.chars[(p + 1)...])
        }) { return 0 }
        if cand.count == slip.chars.count, slip.chars.indices.allSatisfy({ i in
            slip.chars[i] == cand[i] || (slip.digitPositions.contains(i) && keyDistance(slip.chars[i], cand[i]) <= 0.105)
        }) { return 2 }
        for p in slip.digitPositions {
            let below = slip.chars[p]
            let inPlace = p < cand.count && (cand[p] == below || keyDistance(cand[p], below) <= 0.105)
            let beside = (p > 0 && p - 1 < cand.count && cand[p - 1] == below) || (p + 1 < cand.count && cand[p + 1] == below)
            if !inPlace && !beside { return 0 }
        }
        return 1
    }

    /// The tuned default for applying a number-row fix without asking: how far past the bar it is (negative
    /// means it is only offered). Nil when the word could just as well be meant as typed.
    private func numberRowSlipPrior(_ slip: NumberRowSlip, score: Double, cost: Double, gap: Double, fit: Int,
                                    contextBonus: Double, previous: String?, pairLift: Double?, settings: KeyFlowSettings) -> Double? {
        guard fit > 0 else { return nil }
        let afterLabel = previous.map { Self.labelWords.contains($0) } ?? false
        // How likely the fixed word has to be, given the words around it. Short tokens are more often meant
        // as typed, so only common words replace them; long ones can hardly be anything but a slip.
        var bar: Double
        switch slip.kind {
        case .ambiguous:
            return nil
        case .digitThenLetter:
            // Not after a word it rarely follows ("the 8s", "in 8s").
            guard cost == 0, (pairLift ?? 0) > -1, !afterLabel else { return nil }
            bar = -5.5
        case .letterThenDigit:
            guard cost == 0, contextBonus >= 1.5, !afterLabel else { return nil }
            bar = -5.5
        case .word:
            if slip.letterCount <= 2 {
                bar = slip.digitPositions.last == slip.chars.count - 1 ? -8 : -10.5
            } else {
                bar = -12 - 0.5 * Double(min(4, max(0, slip.letterCount - 5)))
            }
            if slip.digitPositions.count > 1 { bar += 2 }
        }
        switch settings.autocorrectAggressiveness {
        case .conservative: bar += 1.2
        case .balanced: bar += 0.3
        case .turboEyesClosed: break
        }
        if fit == 2 { return min(score - bar, max(gap - 0.6, 1.5 - cost)) }
        // Other typos on top of the slip need a longer word and a clear winner.
        guard slip.letterCount >= 4, slip.digitPositions.count == 1 else { return nil }
        return min(score - bar, gap - 1.6)
    }

    // MARK: - Learning

    public func recordAcceptedWord(
        _ word: String,
        touchSamples: [TouchSample] = [],
        previousWord: String? = nil,
        settings: KeyFlowSettings
    ) {
        let lower = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        guard lower.count >= 1, lower.allSatisfy({ $0.isLetter || $0 == "'" }) else {
            // A word with a digit that you typed and kept ("pro2") is remembered, so it is never taken for a number-row slip later.
            if settings.personalVocabularyLearningEnabled, settings.autocorrectEnabled, settings.fixNumberRowSlips,
               numberRowSlip(in: word.trimmingCharacters(in: .punctuationCharacters)) != nil {
                personalDict[lower, default: 0] += 1
                scheduleSave()
            }
            return
        }

        if settings.personalVocabularyLearningEnabled {
            personalDict[lower, default: 0] += 1
            if let n = personalDict[lower], n == 2 || n == Self.personalWordThreshold { vocabularyIndex = nil }
            if personalDict[lower] == Self.personalWordThreshold && lexicon.logProb(lower) == nil { vocabularyVersion += 1 }
            let raw = previousWord?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let startsSentence = raw.isEmpty || raw.last.map { ".!?".contains($0) } == true
            let prev = startsSentence ? Self.sentenceStartToken : raw.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if !prev.isEmpty {
                personalBigrams[prev, default: [:]][lower, default: 0] += 1
                // And which word you put after the two before it ("see you" -> "later").
                var trail = acceptedTrail
                if trail.last == lower, trail.count >= 2, trail[trail.count - 2] == prev { trail.removeLast() }
                if !startsSentence, trail.last == prev, trail.count >= 2 {
                    personalBigrams["\(trail[trail.count - 2]) \(prev)", default: [:]][lower, default: 0] += 1
                }
                acceptedTrail = Array(((startsSentence ? [] : trail.last == prev ? trail : [prev]) + [lower]).suffix(3))
                if personalBigrams.count > 6000 { pruneBigrams() }
            }
            scheduleSave()
        }

        // Learn your real touch positions (only when the touches align with the final word).
        if settings.spatialKeyProximityEnabled && touchSamples.count == lower.count {
            for (sample, ch) in zip(touchSamples, lower) {
                touchModel.record(point: sample.normalizedPoint, intended: ch, registered: sample.character)
            }
        }
    }

    /// Teaches the decision model and the touch model what happened to a correction:
    /// kept (you carried on typing), undone, or picked from the bar after it wasn't applied.
    /// Undone corrections also teach the hitboxes that your taps meant exactly the letters they hit.
    public func recordCorrectionOutcome(typed: String, correction: String, kept: Bool, touchSamples: [TouchSample] = [], settings: KeyFlowSettings) {
        let t = typed.lowercased()
        learnRanking(typed: t, correction: correction.lowercased(), kept: kept, settings: settings)
        guard let d = recentDecisions[t], d.correction == correction.lowercased() else { return }
        recentDecisions.removeValue(forKey: t)
        guard settings.learnFromManualCorrectionsEnabled else { return }
        decisionModel.learn(prior: d.prior, features: d.features, kept: kept)
        if !kept, settings.spatialKeyProximityEnabled, touchSamples.count == t.count {
            for (sample, ch) in zip(touchSamples, t) { touchModel.record(point: sample.normalizedPoint, intended: ch, registered: sample.character) }
        }
    }

    /// Teaches the ranker from a correction's outcome: a suggestion picked over the one KeyFlow put
    /// first should rank higher; a fix undone on a real word should rank below the word; one kept, above it.
    private func learnRanking(typed t: String, correction c: String, kept: Bool, settings: KeyFlowSettings) {
        guard settings.learnFromManualCorrectionsEnabled, let r = recentRankings[t], let fc = r.traits[c] else { return }
        recentRankings.removeValue(forKey: t)
        if kept {
            if c != r.top, let top = r.traits[r.top] {
                ranker.learn(preferred: fc, over: top)
            } else if r.typedValid {
                ranker.learn(preferred: fc, over: nil, strength: 0.3)
            }
        } else if r.typedValid {
            ranker.learn(preferred: nil, over: fc)
        }
    }

    public func recordRejectedCorrection(typed: String, rejectedCorrection: String) {
        let opening = typed.prefix { Self.openingPunctuation.contains($0) }
        let skip = rejectedCorrection.hasPrefix(opening) ? opening.count : 0
        let t = typed.dropFirst(skip).lowercased()
        let r = rejectedCorrection.dropFirst(skip).lowercased()
        rejectedCorrections[t, default: []].insert(r)
        if learnedCorrections[t]?.correction.lowercased() == r {
            learnedCorrections.removeValue(forKey: t)
        }
        // An explicit undo means you meant this word.
        personalDict[t] = max(personalDict[t] ?? 0, Self.personalWordThreshold)
        saveUserData()
    }

    /// Explicitly marks a word as valid/trusted (triggered by pressing and holding the quoted literal in the bar).
    public func learnTrustedWord(_ word: String) {
        let lower = word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        guard lower.count >= 2 else { return }
        protectedWords.insert(lower)
        personalDict[lower] = max(personalDict[lower] ?? 0, Self.personalWordThreshold)
        learnedCorrections.removeValue(forKey: lower)
        vocabularyVersion += 1
        vocabularyIndex = nil
        saveUserData()
    }

    /// Removes a learned word or unwanted suggestion from personal history (triggered by pressing and holding a suggestion).
    public func forgetLearnedWord(_ word: String, forTyped typed: String? = nil) {
        let lower = word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        guard !lower.isEmpty else { return }
        personalDict.removeValue(forKey: lower)
        protectedWords.remove(lower)
        for key in Array(personalBigrams.keys) {
            personalBigrams[key]?.removeValue(forKey: lower)
        }
        if let typed = typed?.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)),
           !typed.isEmpty, typed != lower {
            rejectedCorrections[typed, default: []].insert(lower)
            if learnedCorrections[typed]?.correction.lowercased() == lower {
                learnedCorrections.removeValue(forKey: typed)
            }
        }
        vocabularyVersion += 1
        vocabularyIndex = nil
        saveUserData()
    }

    @discardableResult
    public func recordManualCorrection(from rawTypo: String, to rawCorrection: String, settings: KeyFlowSettings, force: Bool = false) -> Bool {
        guard force || settings.learnFromManualCorrectionsEnabled else { return false }
        let typo = rawTypo.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
        let correctionTrimmed = rawCorrection.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        let correctionLower = correctionTrimmed.lowercased()
        guard typo.count >= 2, correctionLower.count >= 2, typo != correctionLower else { return false }
        guard !protectedWords.contains(typo) else { return false }
        // Picking the letters for a word typed with a digit ("pro2" -> "prow") shows it was a slip, not a word of yours.
        if typo.contains(where: { Self.numberRowLetters[$0] != nil }), correctionLower.allSatisfy({ $0.isLetter || $0 == "'" }) {
            let forgotten = personalDict.removeValue(forKey: typo) != nil
            let unrejected = rejectedCorrections[typo]?.remove(correctionLower) != nil
            if forgotten || unrejected { saveUserData() }
            return false
        }
        guard typo.allSatisfy({ $0.isLetter || $0 == "'" }), correctionLower.allSatisfy({ $0.isLetter || $0 == "'" }) else { return false }

        if !force {
            // Only keep a fix that makes sense as a typo fix: a small slip away from a real word.
            // Replacing a word with a different word altogether is an edit, not a miss.
            guard isPlausibleFix(typo: typo, correction: correctionLower), isValidWord(correctionLower) else { return false }
            if let lp = lexicon.logProb(typo), lp > -9.5 { return false }
        }

        let hasInternalCaps = correctionTrimmed.dropFirst().contains(where: \.isUppercase)
        let stored = hasInternalCaps ? correctionTrimmed : correctionLower
        if var existing = learnedCorrections[typo], existing.correction.lowercased() == correctionLower {
            existing.count += 1
            existing.lastUpdated = Date()
            learnedCorrections[typo] = existing
        } else {
            learnedCorrections[typo] = LearnedCorrection(typo: typo, correction: stored, isManual: force ? true : nil)
        }
        rejectedCorrections[typo]?.remove(correctionLower)
        // A fixed typo must never be treated as a real word.
        personalDict.removeValue(forKey: typo)

        if typo.count == correctionLower.count {
            for (a, b) in zip(typo, correctionLower) where a != b {
                charConfusionCounts["\(a)->\(b)", default: 0] += 1
            }
        }
        personalDict[correctionLower, default: 0] += 1
        rebuildHabitTable()
        saveUserData()
        return true
    }

    /// Called when you delete a letter mid-word and type a different one: the keyboard learns that a
    /// touch at that spot meant the new letter, and that you tend to confuse the two.
    public func recordInWordFix(typed: Character, intended: Character, point: CGPoint, settings: KeyFlowSettings) {
        guard settings.learnFromManualCorrectionsEnabled, typed != intended, typed.isLetter, intended.isLetter else { return }
        guard keyDistance(typed, intended) < 0.17 else { return }
        charConfusionCounts["\(typed)->\(intended)", default: 0] += 1
        rebuildHabitTable()
        if settings.spatialKeyProximityEnabled { touchModel.record(point: point, intended: intended, registered: typed) }
        scheduleSave()
    }

    /// Whether changing `typo` into `correction` looks like fixing a slip (one or two small edits),
    /// rather than swapping in an unrelated word.
    public func isPlausibleFix(typo: String, correction: String) -> Bool {
        guard abs(typo.count - correction.count) <= 2 else { return false }
        let budget = typo.count <= 3 ? 2.4 : (typo.count <= 5 ? 3.8 : (typo.count <= 8 ? 5.0 : 8.0))
        return spatialDamerauLevenshtein(typed: Array(typo), touchSamples: [], candidate: Array(correction.lowercased())) <= budget
    }

    /// Letter pairs you tend to confuse ("j->i"), most frequent first.
    public func letterHabits() -> [(pair: String, count: Int)] {
        charConfusionCounts.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    /// A 2–3 word continuation you personally type often after the last word (never auto-inserted).
    public func phrasePrediction(previousWords: [String]) -> String? {
        guard let last = previousWords.last?.lowercased().trimmingCharacters(in: .punctuationCharacters), !last.isEmpty,
              let first = personalBigrams[last]?.max(by: { $0.value < $1.value }), first.value >= 3 else { return nil }
        var phrase = [first.key]
        var current = first.key
        for _ in 0..<2 {
            guard let next = personalBigrams[current]?.max(by: { $0.value < $1.value }), next.value >= 3, !phrase.contains(next.key) else { break }
            phrase.append(next.key)
            current = next.key
        }
        return phrase.count >= 2 ? phrase.map(displayForm).joined(separator: " ") : nil
    }

    public func allLearnedCorrections() -> [LearnedCorrection] {
        learnedCorrections.values.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.lastUpdated > $1.lastUpdated
        }
    }

    public func deleteLearnedCorrection(typo: String) {
        learnedCorrections.removeValue(forKey: typo.lowercased())
        saveUserData()
    }

    public func replaceLearnedCorrections(_ items: [LearnedCorrection]) {
        learnedCorrections = Dictionary(items.map { ($0.typo.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        saveUserData()
    }

    public func reloadUserData() {
        loadUserData()
        touchModel.reload()
    }

    /// Writes what was learned since the last save, before the keyboard closes.
    public func flush() {
        if pendingSaves > 0 { saveUserData(wait: true) } else { Self.saveQueue.sync {} }
        touchModel.save()
    }

    public func learnedWords() -> [(word: String, count: Int)] {
        personalDict.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    public func clearPersonalDictionary() {
        // A save still being written would bring the cleared words back.
        Self.saveQueue.sync {}
        protectedWords.removeAll()
        personalDict.removeAll()
        personalBigrams.removeAll()
        learnedCorrections.removeAll()
        charConfusionCounts.removeAll()
        rejectedCorrections.removeAll()
        rebuildHabitTable()
        touchModel.reset()
        ranker.reset()
        acceptedTrail.removeAll()
        vocabularyVersion += 1
        vocabularyIndex = nil
        recentRankings.removeAll()
        for key in [KeyFlowConstants.personalDictStorageKey, KeyFlowConstants.personalBigramsStorageKey,
                    KeyFlowConstants.learnedCorrectionsStorageKey, KeyFlowConstants.charConfusionStorageKey,
                    KeyFlowConstants.rejectedCorrectionsKey, KeyFlowConstants.protectedWordsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// A word in the dictionary, one you use, a contact, or a text-replacement entry: not just one the
    /// system spell checker accepts.
    public func isStrongWord(_ word: String) -> Bool {
        let lower = word.lowercased()
        if lower.count == 2 { return isRealTwoLetter(lower) }
        return lexicon.contains(lower) || trustedWords.contains(lower) || contactNames[lower] != nil
            || Self.chatWords.contains(lower) || documentWords.contains(lower)
            || (personalDict[lower] ?? 0) >= Self.personalWordThreshold
    }

    public func isValidWord(_ word: String) -> Bool {
        let lower = word.lowercased()
        if lower.count == 2 { return isRealTwoLetter(lower) }
        if lexicon.contains(lower) { return true }
        if trustedWords.contains(lower) || Self.chatWords.contains(lower) || documentWords.contains(lower) { return true }
        // Inflected forms of known words (plurals, -ed, -ing, -ly) count as real words.
        if lower.count >= 6 {
            for suffix in ["s", "es", "ed", "ing", "ly", "er", "est"] where lower.hasSuffix(suffix) {
                let stem = String(lower.dropLast(suffix.count))
                if stem.count >= 4, lexicon.contains(stem) || lexicon.contains(stem + "e") { return true }
            }
        }
        if (personalDict[lower] ?? 0) >= Self.personalWordThreshold { return true }
        guard lower.count >= 4 else { return false }
        if let cached = checkerCache[lower] { return cached }
        let range = NSRange(location: 0, length: lower.utf16.count)
        let valid = textChecker.rangeOfMisspelledWord(in: lower, range: range, startingAt: 0, wrap: false, language: "en_US").location == NSNotFound
        if checkerCache.count > 500 { checkerCache.removeAll() }
        checkerCache[lower] = valid
        return valid
    }

    /// `own`: words you use that the dictionary doesn't have. `sorted`: all words you've used at least twice.
    private func vocabulary() -> (own: [(word: String, codes: [UInt8])], sorted: [String]) {
        if let v = vocabularyIndex { return v }
        var own: [(word: String, codes: [UInt8])] = [], sorted: [String] = []
        for (w, n) in personalDict where n >= 2 {
            sorted.append(w)
            if n >= Self.personalWordThreshold, lexicon.logProb(w) == nil, let codes = LexiconStore.encode(w) { own.append((w, codes)) }
        }
        sorted.sort()
        // Until the word list has loaded every word looks like one of your own.
        if lexicon.isLoaded { vocabularyIndex = (own, sorted) }
        return (own, sorted)
    }

    /// Your most used words that start with what you've typed.
    private func ownCompletions(of prefix: String) -> [String] {
        let words = vocabulary().sorted
        var lo = 0, hi = words.count
        while lo < hi { let mid = (lo + hi) / 2; if words[mid] < prefix { lo = mid + 1 } else { hi = mid } }
        var out: [(String, Int)] = []
        while lo < words.count, words[lo].hasPrefix(prefix) {
            if words[lo] != prefix { out.append((words[lo], personalDict[words[lo]] ?? 0)) }
            lo += 1
        }
        return out.sorted { $0.1 > $1.1 }.prefix(4).map(\.0)
    }

    // MARK: - Channel model

    public func keyDistance(_ a: Character, _ b: Character) -> Double {
        guard let ca = LexiconStore.encode(String(a))?.first, let cb = LexiconStore.encode(String(b))?.first else { return 0.55 }
        return codeDistance(ca, cb)
    }

    private func codeDistance(_ a: UInt8, _ b: UInt8) -> Double {
        a == b ? 0 : keyDistanceMatrix[Int(a)][Int(b)]
    }

    /// How well each tap of the word fits each letter, kept for the lookups that follow with the same taps.
    private var tapCache: (samples: [TouchSample], version: Int, table: [Double])?

    private func tapLikelihoods(_ samples: [TouchSample]) -> [Double] {
        if samples.isEmpty { return [] }
        if let c = tapCache, c.version == touchModel.version, c.samples == samples { return c.table }
        let table = touchModel.logLikelihoods(of: samples.map(\.normalizedPoint))
        tapCache = (samples, touchModel.version, table)
        return table
    }

    /// Everything the dictionary search needs to know about the taps, worked out once per lookup.
    private func editTable(_ codes: [UInt8], samples: [TouchSample]) -> LexiconStore.EditTable {
        let taps = tapLikelihoods(samples)
        var sub = [Double](repeating: 0, count: codes.count * 27)
        for i in codes.indices { for c in 0..<27 { sub[i * 27 + c] = substitutionCost(typed: codes, index: i, candidate: UInt8(c), taps: taps) } }
        // A stray extra letter is a repeat or a brush of the key beside the one before or after it;
        // a clean tap on a key far from both was almost certainly meant.
        let extra = codes.indices.map { i -> Double in
            if i > 0 && codes[i] == codes[i - 1] { return 0.9 }
            if codes[i] == LexiconStore.apostropheCode { return 0.3 }
            var brush = Double.infinity
            for j in [i - 1, i + 1] where j >= 0 && j < codes.count && codes[j] != LexiconStore.apostropheCode {
                brush = min(brush, baseSubTable[Int(codes[i]) * 27 + Int(codes[j])])
            }
            return max(Self.brushedLetterCost, min(Self.strayLetterCost, Self.brushedLetterCost + (brush - 1.4) * Self.brushSlope))
        }
        return LexiconStore.EditTable(sub: sub, extra: extra, omitted: Self.omittedLetterCost, weight: Self.channelWeight)
    }

    private func substitutionCost(typed: [UInt8], index i: Int, candidate code: UInt8, taps: [Double]) -> Double {
        let typedCode = typed[i]
        let idx = Int(typedCode) * 27 + Int(code)
        var cost: Double
        if i * 27 < taps.count && code != LexiconStore.apostropheCode && typedCode != LexiconStore.apostropheCode {
            let delta = taps[i * 27 + Int(typedCode)] - taps[i * 27 + Int(code)]
            // True likelihood ratio of the touch, in the same units as the language score.
            cost = min(Self.substitutionCap, max(0.1, delta / Self.channelWeight))
        } else {
            cost = baseSubTable[idx]
        }
        let discount = habitDiscount[idx]
        return discount > 0 ? max(0.1, cost - discount) : cost
    }

    private func rebuildHabitTable() {
        var table = [Double](repeating: 0, count: 27 * 27)
        for (key, count) in charConfusionCounts {
            let parts = key.components(separatedBy: "->")
            guard parts.count == 2, let a = LexiconStore.encode(parts[0])?.first, let b = LexiconStore.encode(parts[1])?.first else { continue }
            table[Int(a) * 27 + Int(b)] = min(0.25, Double(count) * 0.06)
        }
        habitDiscount = table
    }

    /// How much the raw touches disagree with the letters that registered: if a touch was actually
    /// closer to another key, the typed word itself is less certain than it looks.
    private func typedChannelCost(_ word: String, samples: [TouchSample]) -> Double {
        guard !samples.isEmpty else { return 0 }
        guard let codes = LexiconStore.encode(word) else { return 0 }
        let taps = tapLikelihoods(samples)
        var cost = 0.0
        for i in 0..<min(codes.count, samples.count) where codes[i] < 26 {
            let row = taps[(i * 27)..<(i * 27 + 26)]
            cost += min(2.6, ((row.max() ?? 0) - taps[i * 27 + Int(codes[i])]) / Self.channelWeight)
        }
        return cost
    }

    /// Spatial edit distance between two strings (used for small candidate sets and validation).
    public func spatialDamerauLevenshtein(typed: [Character], touchSamples: [TouchSample], candidate: [Character]) -> Double {
        guard let t = LexiconStore.encode(String(typed)), let c = LexiconStore.encode(String(candidate)) else {
            return Double(max(typed.count, candidate.count))
        }
        return editDistance(t, c, taps: tapLikelihoods(touchSamples.count == t.count ? touchSamples : []), limit: .infinity)
    }

    /// Stops early (returning infinity) once the distance is sure to be over `limit`.
    private func editDistance(_ t: [UInt8], _ c: [UInt8], taps: [Double], limit: Double) -> Double {
        let m = t.count, n = c.count
        if m == 0 { return Double(n) * 0.9 }
        if n == 0 { return Double(m) * 0.9 }
        var older = [Double](repeating: 0, count: n + 1), above = (0...n).map { Double($0) * 0.9 }
        var row = older
        var aboveMin = 0.0
        for i in 1...m {
            row[0] = Double(i) * 0.9
            var rowMin = row[0]
            for j in 1...n {
                let sub = t[i - 1] == c[j - 1] ? 0 : substitutionCost(typed: t, index: i - 1, candidate: c[j - 1], taps: taps)
                let del = (i >= 2 && t[i - 1] == t[i - 2]) ? 0.9 : 2.3
                let ins = (j >= 2 && c[j - 1] == c[j - 2]) ? 0.9 : (c[j - 1] == LexiconStore.apostropheCode ? 0.12 : Self.omittedLetterCost)
                var best = min(above[j] + del, min(row[j - 1] + ins, above[j - 1] + sub))
                if i > 1 && j > 1 && t[i - 1] == c[j - 2] && t[i - 2] == c[j - 1] { best = min(best, older[j - 2] + 1.0) }
                row[j] = best
                rowMin = min(rowMin, best)
            }
            if rowMin > limit && aboveMin > limit { return .infinity }
            aboveMin = rowMin
            swap(&older, &above)
            swap(&above, &row)
        }
        return above[n]
    }

    // MARK: - Language model

    private func editBudget(length: Int, settings: KeyFlowSettings) -> Double {
        let base: Double
        switch length {
        case ...2: base = 2.0
        case 3: base = 2.6
        case 4...5: base = 3.8
        case 6...7: base = 4.8
        default: base = 5.8
        }
        switch settings.autocorrectAggressiveness {
        case .conservative: return base * 0.65
        case .balanced: return base * 0.85
        case .turboEyesClosed: return base
        }
    }

    private func languageScore(_ word: String, context: [String: Double]) -> Double {
        var score: Double
        if word.contains(" ") {
            score = word.split(separator: " ").reduce(0.0) { $0 + (lexicon.logProb(String($1)) ?? -16) }
        } else {
            score = lexicon.logProb(word)
                ?? ((personalDict[word] ?? 0) >= Self.personalWordThreshold ? Self.personalWordLogProb(count: personalDict[word]!)
                    : contactNames[word] != nil ? -11.0
                    : Self.chatWords.contains(word) || documentWords.contains(word) ? -10.5 : -15.5)
        }
        let personal = Double(personalDict[word] ?? 0)
        if personal > 0 { score += min(4.0, log1p(personal) * 0.7) }
        return score + contextBonus(word, context: context)
    }

    /// How much the words around the one being typed favour `word` (negative when they make it unlikely).
    private func contextBonus(_ word: String, context: [String: Double]) -> Double {
        var bonus = context[word].map { min(6.0, max(0, $0 - 10.0)) } ?? 0
        if scoringPrev != nil || scoringNext != nil {
            let parts = word.split(separator: " ")
            let first = parts.first.map(String.init) ?? word, last = parts.last.map(String.init) ?? word
            if let p = scoringPrev {
                if let l = bigrams.lift(p, first) { bonus = max(bonus, min(5, max(-1.5, l)) * 0.85) }
                else if bonus == 0 && bigrams.isLoaded { bonus -= 0.6 }
            }
            if let n = scoringNext {
                if let l = bigrams.lift(last, n) { bonus += min(5, max(-1.5, l)) * 0.85 }
                else if bigrams.isLoaded { bonus -= 0.6 }
            }
        }
        return bonus
    }

    /// How often you yourself put `word` after the words before it (for completing a word you've started).
    private func personalNextBonus(_ prev: [String], _ word: String) -> Double {
        guard let last = prev.last else { return min(2, log1p(Double(personalBigrams[Self.sentenceStartToken]?[word] ?? 0)) * 0.8) }
        var c = Double(personalBigrams[last]?[word] ?? 0)
        if prev.count >= 2 { c += 2 * Double(personalBigrams["\(prev[prev.count - 2]) \(last)"]?[word] ?? 0) }
        return c >= 2 ? min(7, log1p(c) * 3.2) : 0
    }

    /// Words likely to come next (for completing a word you've started): the sentence's and your own.
    private func predictedNextWords(_ prev: [String]) -> [String] {
        guard let last = prev.last else {
            return (personalBigrams[Self.sentenceStartToken] ?? [:]).filter { $0.value >= 2 }.map(\.key)
        }
        var words = Array(contextualNextWordMap(prev).keys)
        words += bigrams.topFollowers(last).map(\.word)
        return words
    }

    /// Next-word scores keyed by word, combining handcrafted n-grams with your personal history.
    private func contextualNextWordMap(_ prev: [String]) -> [String: Double] {
        var map: [String: Double] = [:]
        guard let last = prev.last else { return map }
        if prev.count >= 2 {
            let pair = "\(prev[prev.count - 2]) \(last)"
            if let tri = LexiconData.bigrams[pair] {
                for (w, s) in tri { map[w, default: 10] += s * 1.2 }
            }
            // What you yourself put after these two words counts most.
            for (w, c) in personalBigrams[pair] ?? [:] where c >= 2 {
                map[w, default: 10] += min(7, log1p(Double(c)) * 2.6)
            }
        }
        if let bi = LexiconData.bigrams[last] {
            for (w, s) in bi { map[w, default: 10] += s * 0.9 }
        }
        if let personal = personalBigrams[last] {
            for (w, c) in personal where c >= 2 {
                map[w, default: 10] += min(4.5, log1p(Double(c)) * 1.3)
            }
        }
        return map
    }

    private func firstLetterPrior(previousWords: [String]) -> [Character: Double] {
        let prev = previousWords.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        var dist = lexicon.nextLetterDistribution(prefix: "")
        let ctx = contextualNextWordMap(prev)
        guard !ctx.isEmpty else { return dist }
        var ctxDist: [Character: Double] = [:]
        var total = 0.0
        for (w, s) in ctx {
            guard let f = w.first else { continue }
            let v = exp(min(8, s - 10))
            ctxDist[f, default: 0] += v
            total += v
        }
        guard total > 0 else { return dist }
        for (k, v) in ctxDist { dist[k] = (dist[k] ?? 0) * 0.5 + (v / total) * 0.5 }
        return dist
    }

    /// How much less likely the tap that typed `code` is as that letter than as a short reach for the
    /// space bar below it, plus the base cost of such a miss. Nil for keys that aren't above the space bar.
    private func spaceBarMissPenalty(code: UInt8, sample: TouchSample?) -> Double? {
        let ch = LexiconStore.character(for: code)
        guard Self.keysAboveSpaceBar.contains(ch) else { return nil }
        guard let sample, let center = touchModel.expectedCenter(for: ch) else { return Self.spaceBarMissCost + 1.8 }
        let sy = touchModel.sigma(for: ch).y
        let asLetter = (Double(sample.normalizedPoint.y) - Double(center.y)) / sy
        let asSpace = (Double(sample.normalizedPoint.y) - Double(center.y) - 0.34) / sy
        return Self.spaceBarMissCost + max(0, min(5, 0.5 * (asSpace * asSpace - asLetter * asLetter)))
    }

    /// What a missing space costs, before the words around it are weighed in.
    private static let missingSpaceCost = 1.2
    /// Cost of two words that aren't known to follow each other.
    private static let unknownPairCost = 0.7
    /// Most edit cost one word of a split may have, by how many letters it covers.
    private static func segmentBudget(_ letters: Int) -> Double {
        switch letters {
        case 1: return 1.0
        case 2: return 1.5
        case 3: return 2.6
        case 4...5: return 3.0
        default: return 3.8
        }
    }

    private struct SplitStep {
        let score: Double, cost: Double
        let word: String
        let end: Int, words: Int, previous: Int
    }

    /// Reads a run of letters as several words with the spaces between them missed, choosing the words that
    /// best explain the taps and best fit each other and the sentence (a beam search over every way to cut
    /// the letters, "isnotfixing" -> "is not fixing"). Nil unless that beats `toBeat`, the best single word.
    private func splitIntoWords(_ codes: [UInt8], table: LexiconStore.EditTable, samples: [TouchSample], toBeat: Double)
        -> (phrase: String, score: Double, cost: Double)? {
        let m = codes.count
        guard m <= 32 else { return nil }
        // A run nothing explains well is a name or gibberish: leave it alone.
        let floor = max(toBeat + 0.2, -(13 + 1.5 * Double(m)))
        let maxWords = min(6, 1 + m / 2)
        let beam = 4
        var steps: [SplitStep] = []
        var at = [[Int]](repeating: [], count: m + 1)

        func pairFit(_ a: String, _ b: String) -> Double {
            let x = a.contains("'") ? Self.contextTokens(a).last : a, y = b.contains("'") ? Self.contextTokens(b).first : b
            if let l = bigrams.lift(x, y) { return max(-1.5, min(5, l)) * 0.9 }
            return bigrams.isLoaded ? -Self.unknownPairCost : 0
        }
        func add(_ s: SplitStep) {
            var list = at[s.end]
            if let same = list.firstIndex(where: { steps[$0].word == s.word && steps[$0].words == s.words }) {
                guard steps[list[same]].score < s.score else { return }
                list.remove(at: same)
            }
            guard list.count < beam || s.score > steps[list[list.count - 1]].score else { return }
            steps.append(s)
            let i = list.firstIndex { steps[$0].score < s.score } ?? list.count
            list.insert(steps.count - 1, at: i)
            if list.count > beam { list.removeLast() }
            at[s.end] = list
        }

        for start in 0..<m {
            // Where this word can begin: right after another one, or after a letter that was the space bar.
            var sources: [(step: Int, score: Double, cost: Double)] = []
            if start == 0 {
                sources = [(-1, 0, 0)]
            } else {
                for i in at[start] where steps[i].words < maxWords { sources.append((i, steps[i].score - Self.missingSpaceCost, 0)) }
                if start >= 2, let miss = spaceBarMissPenalty(code: codes[start - 1], sample: start - 1 < samples.count ? samples[start - 1] : nil) {
                    for i in at[start - 1] where steps[i].words < maxWords { sources.append((i, steps[i].score - miss, 0)) }
                }
            }
            guard let top = sources.map(\.score).max() else { continue }
            // The best few words for each length of the run.
            var found = [[(word: Int, cost: Double, score: Double)]](repeating: [], count: m - start + 1)
            lexicon.segments(typed: codes, from: start, table: table, budget: 3.8, minLogProb: -13.2,
                             bound: floor - top - 5) { len, word, cost, lp in
                guard cost <= Self.segmentBudget(len), lp > (len >= 5 ? -13.2 : -11.5) else { return }
                let s = lp - cost * Self.channelWeight
                guard s + top + 5 >= floor else { return }
                if found[len].count < 6 { found[len].append((word, cost, s)) }
                else if let worst = found[len].indices.min(by: { found[len][$0].score < found[len][$1].score }), found[len][worst].score < s {
                    found[len][worst] = (word, cost, s)
                }
            }
            var options: [(len: Int, word: String, cost: Double, score: Double)] = []
            for len in 1..<found.count {
                for f in found[len] {
                    let w = lexicon.word(at: f.word)
                    if w.count == 1 && w != "a" && w != "i" { continue }
                    if w.count == 2 && !isRealTwoLetter(w) { continue }
                    let habit = min(1.2, log1p(Double(personalDict[w] ?? 0)) * 0.3)
                    options.append((len, w, f.cost, f.score - Double(abs(w.count - len) - (w.contains("'") ? 1 : 0)).magnitude * Self.lengthChangeCost + habit))
                }
            }
            for (w, wc) in vocabulary().own where wc.count >= 3 && wc.count <= m - start && codes[start..<(start + wc.count)].elementsEqual(wc) {
                options.append((wc.count, w, 0, Self.personalWordLogProb(count: personalDict[w] ?? 3)))
            }
            for o in options {
                for src in sources {
                    var s = src.score + o.score
                    if src.step >= 0 { s += pairFit(steps[src.step].word, o.word) }
                    else if let p = scoringPrev { s += pairFit(p, o.word) }
                    let end = start + o.len
                    if end == m, let n = scoringNext { s += pairFit(o.word, n) }
                    guard s + 5 >= floor else { continue }
                    let cost = (src.step >= 0 ? steps[src.step].cost : 0) + o.cost
                    add(SplitStep(score: s, cost: cost, word: o.word, end: end,
                                  words: (src.step >= 0 ? steps[src.step].words : 0) + 1, previous: src.step))
                }
            }
        }
        for i in at[m] where steps[i].words >= 2 {
            // Missing a space and mistyping letters too takes more to believe than just missing the space.
            let doubt = steps[i].cost == 0 ? 0 : 0.8 + 0.4 * steps[i].cost
            guard steps[i].score - doubt >= floor else { continue }
            var parts: [String] = []
            var k = i
            while k >= 0 { parts.append(displayForm(steps[k].word)); k = steps[k].previous }
            // How far from the letters typed, per word, on the same scale as a single word's fix.
            return (parts.reversed().joined(separator: " "), steps[i].score, min(2.0, steps[i].cost / Double(steps[i].words)))
        }
        return nil
    }

    /// Two halves of one word with a stray space between them ("th ey", "tomor row"), when neither the
    /// halves nor the pair make sense and the joined letters are a common word.
    public func joinedWord(_ first: String, _ second: String, settings: KeyFlowSettings) -> String? {
        guard settings.autocorrectEnabled, settings.autoSplitMissedSpacesEnabled else { return nil }
        let a = first.lowercased(), b = second.lowercased(), joined = a + b
        guard joined.count >= 3, joined.allSatisfy({ $0.isLetter || $0 == "'" }), second == b,
              let lp = lexicon.logProb(joined), lp > (joined.count >= 6 ? -13 : -10.5),
              !protectedWords.contains(a), !protectedWords.contains(b), !documentWords.contains(a), !documentWords.contains(b),
              !isRejected(typed: "\(a) \(b)", correction: joined) else { return nil }
        func stands(_ w: String) -> Bool { w.count == 1 ? w == "a" || w == "i" : isStrongWord(w) }
        // At least one half isn't a word, and the two never follow each other.
        guard !stands(a) || !stands(b), bigrams.lift(a, b) == nil else { return nil }
        return first.first?.isUppercase == true ? joined.prefix(1).uppercased() + joined.dropFirst() : displayForm(joined)
    }

    /// Two pieces of typing whose space landed in the wrong place, put right.
    public struct PairRepair: Equatable {
        /// The first word, or nil when the pieces are one word.
        public let first: String?
        public let second: String
    }

    /// Reads two pieces typed one after the other as if the space bar had been hit a letter early
    /// ("th ebest" -> "the best"), a letter late ("ont he" -> "on the"), in the middle of a word
    /// ("tomor row") or instead of a letter above it ("goi g" -> "going"). `shown` and `corrected` are
    /// what the pieces were turned into on their own; the space only moves when that reads clearly better.
    public func repairedPair(_ first: String, _ second: String, shown: String, corrected: String, previous: String? = nil,
                             settings: KeyFlowSettings) -> PairRepair? {
        let whole = isRejected(typed: "\(shown.lowercased()) \(second)", correction: first.lowercased() + second)
            ? nil : joinedWord(first, second, settings: settings)
        let asOne = whole.map { PairRepair(first: nil, second: $0) }
        guard settings.autocorrectEnabled, settings.autoSplitMissedSpacesEnabled, bigrams.isLoaded, lexicon.isLoaded else { return asOne }
        let a = first.lowercased(), b = second
        guard b == b.lowercased(), a.count + b.count >= 3, a.count + b.count <= 24, (a + b).allSatisfy({ $0.isASCII && $0.isLetter }),
              first.dropFirst().allSatisfy(\.isLowercase), !isOwnWord(a), !isOwnWord(b) else { return asOne }

        let before = settings.contextSentenceAutocorrectEnabled
            ? previous.flatMap { p in p.last.map { ".!?".contains($0) } == true ? nil : p.lowercased().trimmingCharacters(in: .punctuationCharacters) } : nil
        func fit(_ x: String, _ y: String) -> Double { bigrams.lift(x, y).map { max(-1.5, min(5, $0)) * 0.9 } ?? -Self.unknownPairCost }
        func reading(_ words: [String]) -> Double {
            var s = before.map { fit($0, words[0]) } ?? 0
            for (i, w) in words.enumerated() {
                s += lexicon.logProb(w) ?? -16
                if i > 0 { s += fit(words[i - 1], w) }
            }
            return s
        }
        func change(_ typed: String, _ to: String) -> Double {
            typed == to ? 0 : max(1.8, spatialDamerauLevenshtein(typed: Array(typed), touchSamples: [], candidate: Array(to))) * Self.channelWeight
        }
        // How much of a word each piece is: a real one, a rare list entry (half of them scraps like "goi"
        // and "oft"), or no word at all. "hes" and "lets" are words that only lack their apostrophe.
        enum Standing: Int { case scrap, rare, real }
        func standing(_ w: String) -> Standing {
            if w.count == 1 { return w == "a" || w == "i" ? .real : .scrap }
            if Self.shortNames.contains(w) || LexiconData.contractions[w] != nil || !LexiconData.contractionAlternatives(for: w).isEmpty { return .real }
            guard isStrongWord(w) else { return .scrap }
            return w.count == 2 || lexicon.logProb(w) ?? 0 > -12.5 ? .real : .rare
        }
        let sa = standing(a), sb = standing(b)
        let weakest = min(sa.rawValue, sb.rawValue)
        // Words known to follow each other were meant. "a swell day", "i many": nothing moves into "a" or "i".
        if weakest > 0, bigrams.lift(a, b) != nil || a.count == 1 || b.count == 1 { return asOne }
        // A letter on its own beside a real word is meant ("the word for e", "love you g"), unless the two
        // are one of the most common words with a letter missed ("so e" -> "some", "a d" -> "and").
        let loneLetter = a.count == 1 && sa == .scrap && sb == .real || b.count == 1 && sb == .scrap && sa == .real
        let asShown = (shown.lowercased() + " " + corrected.lowercased()).split(separator: " ").map(String.init)
        var bar = reading(asShown) - change(a, shown.lowercased()) - change(b, corrected.lowercased()) + 1.0
        // The better both pieces stand on their own, the more it takes: "oft he" -> "of the", but "wet his",
        // "hes hot" and "butt here" stay.
        if weakest > 0 { bar = max(bar, reading([a, b])) + (weakest == 1 ? 2.0 : 5.0) }

        var best: (words: [String], score: Double)?
        func consider(_ words: [String], cost: Double, floor: Double) {
            guard words.allSatisfy({ w in w.count == 1 ? w == "a" || w == "i" : isStrongWord(w) && (lexicon.logProb(w) ?? -20) > floor }),
                  !isRejected(typed: "\(a) \(b)", correction: words.joined(separator: " ")),
                  !isRejected(typed: "\(shown.lowercased()) \(b)", correction: words.joined(separator: " ")) else { return }
            if weakest > 0 || loneLetter, words.count == 2 {
                // Only a pair people really write, and next to a lone letter only the most common ("got o" -> "go to").
                guard !loneLetter || words[0].count > 1 && words[1].count > 1, bigrams.lift(words[0], words[1]) != nil,
                      (lexicon.logProb(words[0]) ?? -16) + (lexicon.logProb(words[1]) ?? -16) + fit(words[0], words[1]) > (loneLetter ? -8.5 : weakest == 1 ? -11.5 : -10) else { return }
            }
            let s = reading(words) - cost
            if s > bar, s > best?.score ?? -.infinity { best = (words, s) }
        }
        if a.count >= 2 { consider([String(a.dropLast()), String(a.last!) + b], cost: Self.movedSpaceCost, floor: -13) }
        if b.count >= 2 { consider([a + String(b.first!), String(b.dropFirst())], cost: Self.movedSpaceCost, floor: -13) }
        if weakest < 2, bigrams.lift(a, b) == nil {
            let floor = loneLetter ? -7.5 : a.count + b.count >= 5 ? -13.0 : (a.count + b.count == 2 ? -8 : -10.5)
            for c in Self.keysAboveSpaceBar { consider([a + String(c) + b], cost: Self.spaceForLetterCost, floor: weakest == 1 ? max(floor, -10.5) : floor) }
        }
        // The two pieces simply put together, unless another reading fits better.
        if let asOne, reading([a + b]) - Self.movedSpaceCost >= best?.score ?? -.infinity { return asOne }
        guard let words = best?.words else { return nil }
        var out = words.map(displayForm)
        if first.first?.isUppercase == true { out[0] = out[0].prefix(1).uppercased() + out[0].dropFirst() }
        return PairRepair(first: out.count == 2 ? out[0] : nil, second: out[out.count - 1])
    }

    /// Short names and abbreviations that are complete on their own ("la was fun").
    private static let shortNames: Set<String> = ["la", "el", "al", "ed", "jo", "bo", "mo", "ai", "pi", "ox", "uk", "eu", "ny", "nj", "dc", "sf", "dj", "cd",
        "mr", "ms", "dr", "st", "jr", "sr", "vs", "ft", "lb", "kg", "km", "cm", "mm", "hr", "pt", "tx", "fl", "bf", "gf", "de", "un", "pc", "ps", "pe", "er", "hq", "hp"]

    /// Score cost of a space bar pressed one letter early or late, and of one hit instead of the letter above it.
    private static let movedSpaceCost = 2.4
    private static let spaceForLetterCost = 3.2

    /// A word you taught KeyFlow, use often, have as a contact, or that is part of text already in the field.
    private func isOwnWord(_ w: String) -> Bool {
        if protectedWords.contains(w) || documentWords.contains(w) || trustedWords.contains(w) || Self.chatWords.contains(w) { return true }
        return (personalDict[w] ?? 0) >= Self.personalWordThreshold && lexicon.logProb(w) == nil
    }

    /// `word` stops short of a word that very likely goes on with `next`: "goi" before N, "hav" before E.
    /// Real words never count, but a rare word-list entry that is mostly the start of a common word does ("goi", "alo").
    public func isUnfinished(_ word: String, before next: Character) -> Bool {
        let w = word.lowercased()
        guard w.count >= 2, w.allSatisfy(\.isLetter), !isOwnWord(w),
              let share = lexicon.nextLetterDistribution(prefix: w)[next] else { return false }
        guard isValidWord(w) else { return share >= 0.2 }
        guard w.count >= 3, share >= 0.5, let own = lexicon.logProb(w), own < -13.8,
              let longer = lexicon.completions(prefix: w + String(next), limit: 1).first else { return false }
        return longer.logProb > own + 3.4
    }

    /// Half a word that was finished by a stray space and put right a moment later isn't a word you use.
    public func forgetPiece(_ piece: String) {
        for w in piece.lowercased().split(separator: " ").map(String.init) where lexicon.logProb(w) == nil {
            guard let n = personalDict[w], n < Self.personalWordThreshold else { continue }
            personalDict[w] = n > 1 ? n - 1 : nil
            vocabularyIndex = nil
        }
    }

    /// You put a moved space back: that pair is left alone from now on.
    public func recordRejectedPair(typed: String, repaired: String) {
        guard typed.split(separator: " ").count == 2, typed.count <= 40 else { return }
        rejectedCorrections[typed.lowercased(), default: []].insert(repaired.lowercased())
        scheduleSave()
    }

    private func displayForm(_ word: String) -> String {
        if word == "i" { return "I" }
        if word.hasPrefix("i'") { return "I" + word.dropFirst() }
        return word
    }

    private func isRejected(typed: String, correction: String) -> Bool {
        rejectedCorrections[typed]?.contains(correction.lowercased()) == true
    }

    private func applyCasing(_ word: String, isCapitalized: Bool, isAllCaps: Bool, preserveProper: Bool) -> String {
        if isAllCaps { return word.uppercased() }
        if preserveProper && word.first?.isUppercase == true { return word }
        if isCapitalized, let first = word.first { return String(first).uppercased() + word.dropFirst() }
        return word
    }

    // MARK: - Persistence

    private func pruneBigrams() {
        let ranked = personalBigrams.map { ($0.key, $0.value.values.reduce(0, +)) }.sorted { $0.1 > $1.1 }
        personalBigrams = Dictionary(uniqueKeysWithValues: ranked.prefix(4000).map { ($0.0, personalBigrams[$0.0]!) })
    }

    private func scheduleSave() {
        pendingSaves += 1
        if pendingSaves >= 20 { saveUserData() }
    }

    /// Writing everything learned takes long enough to make a key late, so it happens off the main thread.
    /// One queue for all engines: a keyboard that opens right after another closes reads what that one wrote.
    private static let saveQueue = DispatchQueue(label: "keyflow.learned.save", qos: .utility)

    private func loadUserData() {
        func decode<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        Self.saveQueue.sync {}
        vocabularyIndex = nil
        personalDict = decode(KeyFlowConstants.personalDictStorageKey, [String: Int].self) ?? [:]
        protectedWords = decode(KeyFlowConstants.protectedWordsKey, Set<String>.self) ?? []
        personalBigrams = decode(KeyFlowConstants.personalBigramsStorageKey, [String: [String: Int]].self) ?? [:]
        learnedCorrections = decode(KeyFlowConstants.learnedCorrectionsStorageKey, [String: LearnedCorrection].self) ?? [:]
        charConfusionCounts = decode(KeyFlowConstants.charConfusionStorageKey, [String: Int].self) ?? [:]
        rejectedCorrections = (decode(KeyFlowConstants.rejectedCorrectionsKey, [String: [String]].self) ?? [:]).mapValues { Set($0) }
        rebuildHabitTable()
        // Drop rules learned earlier that don't make sense as typo fixes (e.g. "gt" -> "biopsy").
        let before = learnedCorrections.count
        learnedCorrections = learnedCorrections.filter { $0.value.isManual == true || isPlausibleFix(typo: $0.key, correction: $0.value.correction) }
        if learnedCorrections.count != before { saveUserData() }
    }

    private func saveUserData(wait: Bool = false) {
        pendingSaves = 0
        vocabularyIndex = nil
        let defaults = self.defaults
        let (dict, protected, pairs, fixes, habits, rejected) =
            (personalDict, protectedWords, personalBigrams, learnedCorrections, charConfusionCounts, rejectedCorrections)
        let write = {
            func encode<T: Encodable>(_ value: T, _ key: String) {
                if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
            }
            encode(dict, KeyFlowConstants.personalDictStorageKey)
            encode(protected, KeyFlowConstants.protectedWordsKey)
            encode(pairs, KeyFlowConstants.personalBigramsStorageKey)
            encode(fixes, KeyFlowConstants.learnedCorrectionsStorageKey)
            encode(habits, KeyFlowConstants.charConfusionStorageKey)
            encode(rejected.mapValues { Array($0) }, KeyFlowConstants.rejectedCorrectionsKey)
        }
        if wait { Self.saveQueue.sync(execute: write) } else { Self.saveQueue.async(execute: write) }
    }
}

// MARK: - Sentence context

extension SpatialAutocorrectEngine {

    /// Words people swap for each other: sound-alikes and words one apostrophe apart. A real word from
    /// one of these sets is checked against the words around it.
    static let confusionGroups: [[String]] = [
        ["by", "buy", "bye"], ["no", "know"], ["now", "know"], ["new", "knew"], ["hear", "here"],
        ["where", "were", "wear", "we're"], ["there", "their", "they're"], ["your", "you're"], ["to", "too", "two"],
        ["its", "it's"], ["then", "than"], ["lose", "loose"], ["weather", "whether"], ["piece", "peace"],
        ["weak", "week"], ["whole", "hole"], ["brake", "break"], ["our", "are", "hour"], ["right", "write"],
        ["threw", "through"], ["passed", "past"], ["accept", "except"], ["affect", "effect"], ["aloud", "allowed"],
        ["meat", "meet"], ["one", "won"], ["plain", "plane"], ["road", "rode"], ["sea", "see"], ["son", "sun"],
        ["tail", "tale"], ["waist", "waste"], ["wait", "weight"], ["which", "witch"], ["would", "wood"],
        ["for", "four"], ["fair", "fare"], ["flour", "flower"], ["bare", "bear"], ["mail", "male"], ["role", "roll"],
        ["sight", "site"], ["steal", "steel"], ["whose", "who's"], ["lets", "let's"], ["ill", "i'll"],
        ["well", "we'll"], ["wed", "we'd"], ["hell", "he'll"], ["shell", "she'll"], ["of", "off"], ["of", "if"],
        ["dose", "does"], ["than", "that"], ["form", "from"], ["quite", "quiet"], ["were", "we're"], ["wont", "won't"],
        ["cant", "can't"], ["dont", "don't"], ["thing", "think"], ["want", "went"], ["want", "wanna"], ["lie", "like"],
        ["sow", "so"], ["sew", "so"], ["ate", "eight"], ["made", "maid"], ["pair", "pear"], ["seen", "scene"],
        ["some", "sum"], ["stair", "stare"], ["way", "weigh"], ["red", "read"], ["knot", "not"], ["higher", "hire"]
    ]

    /// Contractions typed without the apostrophe, as they read in the pair table.
    static let bareContractionTokens: [String: (String, String)] = [
        "dont": ("do", "not"), "cant": ("can", "not"), "wont": ("will", "not"), "didnt": ("did", "not"),
        "doesnt": ("does", "not"), "isnt": ("is", "not"), "wasnt": ("was", "not"), "arent": ("are", "not"),
        "couldnt": ("could", "not"), "shouldnt": ("should", "not"), "wouldnt": ("would", "not"),
        "havent": ("have", "not"), "im": ("i", "am"), "ive": ("i", "have"), "youre": ("you", "are"),
        "theyre": ("they", "are"), "thats": ("that", "is"), "whats": ("what", "is"), "hes": ("he", "is"),
        "shes": ("she", "is"), "youll": ("you", "will"), "theyll": ("they", "will")
    ]

    static let subjectPronouns: Set<String> = ["i", "you", "he", "she", "we", "they", "it"]

    /// Pairs that are a key slip rather than a sound-alike.
    static let slipPairs: Set<String> = ["of if", "if of", "lie like", "like lie", "want went", "went want",
                                         "thing think", "think thing", "than that", "that than", "form from", "from form"]

    static let confusionIndex: [String: Set<String>] = {
        var out: [String: Set<String>] = [:]
        for g in confusionGroups { for w in g { out[w, default: []].formUnion(g.filter { $0 != w }) } }
        return out
    }()

    /// The pair table has no apostrophes: "don't" reads as "do … not", "you're" as "you … are".
    static func contextTokens(_ w: String) -> (first: String, last: String) {
        if let bare = bareContractionTokens[w] { return bare }
        guard let i = w.firstIndex(where: { $0 == "'" || $0 == "\u{2019}" }) else { return (w, w) }
        let base = String(w[..<i]), suf = String(w[w.index(after: i)...])
        switch suf {
        case "t":
            let first = base == "won" ? "will" : base == "can" ? "can" : base == "ain" ? "is"
                : base.hasSuffix("n") ? String(base.dropLast()) : base
            return (first, "not")
        case "s": return (base, base == "let" ? "us" : "is")
        case "re": return (base, "are")
        case "ll": return (base, "will")
        case "ve": return (base, "have")
        case "d": return (base, "would")
        case "m": return (base, "am")
        default: return (base, base)
        }
    }

    /// Real words one slip away from what was typed (a neighbouring key, a doubled or dropped letter, two
    /// letters swapped), with how unlikely that slip is. Taps on the edge toward the other key cost less.
    func realWordNeighbors(_ typed: String, samples: [TouchSample]) -> [(word: String, channel: Double)] {
        let chars = Array(typed)
        guard chars.count >= 3, chars.allSatisfy({ $0.isLetter && $0.isASCII }) else { return [] }
        let centers = AppleKeyboardLayout.normalizedQWERTYCenters
        let aligned = samples.count == chars.count ? samples : []
        func dist(_ p: CGPoint, _ c: Character) -> Double {
            guard let k = centers[c] else { return 9 }
            return hypot(Double(p.x - k.x), Double(p.y - k.y) * 0.41)
        }
        func adjacent(_ a: Character, _ b: Character) -> Bool {
            guard a != b, let ka = centers[a], let kb = centers[b] else { return false }
            return hypot(Double(ka.x - kb.x), Double(ka.y - kb.y) * 0.41) <= 0.16
        }
        var out: [String: Double] = [:]
        func add(_ w: [Character], _ cost: Double) {
            let s = String(w)
            guard s != typed, let lp = lexicon.logProb(s), lp > -12.5 else { return }
            out[s] = min(out[s] ?? .infinity, cost)
        }
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        for i in chars.indices {
            for b in letters where adjacent(chars[i], b) {
                var w = chars; w[i] = b
                var cost = 2.0
                if !aligned.isEmpty {
                    let p = aligned[i].normalizedPoint
                    cost = max(1.2, min(3.5, 1.2 + max(0, dist(p, b) - dist(p, chars[i])) / 0.05 * 0.8))
                }
                add(w, cost)
            }
            var del = chars; del.remove(at: i)
            add(del, i > 0 && chars[i - 1] == chars[i] ? 1.8 : 2.3)
            if i + 1 < chars.count, chars[i] != chars[i + 1] {
                var sw = chars; sw.swapAt(i, i + 1)
                add(sw, 2.0)
            }
        }
        for i in 0...chars.count {
            var near = Set<Character>()
            if i > 0 { near.insert(chars[i - 1]); near.formUnion(letters.filter { adjacent(chars[i - 1], $0) }) }
            if i < chars.count { near.insert(chars[i]); near.formUnion(letters.filter { adjacent(chars[i], $0) }) }
            for b in near { var w = chars; w.insert(b, at: i); add(w, 2.3) }
        }
        return out.map { ($0.key, $0.value) }
    }

    struct ContextFix { let word: String; let apply: Bool; let channel: Double }

    /// A real word the sentence around it says is the wrong one ("i want to by" -> "buy", "they where
    /// there" -> "were", "so cook" -> "cool"). Only the words before and after count as evidence: a word
    /// is never changed just for being more common.
    func contextRealWordFix(typed lower: String, samples: [TouchSample], prev: String?, next: String?,
                            settings: KeyFlowSettings) -> ContextFix? {
        guard bigrams.isLoaded, prev != nil || next != nil, lower.count >= 2,
              !protectedWords.contains(lower), !documentWords.contains(lower), !trustedWords.contains(lower),
              contactNames[lower] == nil else { return nil }
        var cands: [String: Double] = [:]
        for c in Self.confusionIndex[lower] ?? [] {
            // Leaving out an apostrophe is the most common slip of all.
            let apostrophe = c.replacingOccurrences(of: "'", with: "") == lower || lower.replacingOccurrences(of: "'", with: "") == c
            cands[c] = apostrophe ? 0.7 : Self.slipPairs.contains("\(lower) \(c)") ? 2.0 : 1.0
        }
        for (w, cost) in realWordNeighbors(lower, samples: samples) where cands[w] == nil { cands[w] = cost }
        guard !cands.isEmpty else { return nil }

        let prevTok = prev.map { Self.contextTokens($0).last }
        let nextTok = next.map { Self.contextTokens($0).first }
        let prevIsHead = prevTok.map { bigrams.hasFollowers($0) } ?? false
        func read(_ x: String) -> (lp: Double, prev: Double, next: Double, seen: Double, poorFit: Bool)? {
            guard let lp = lexicon.logProb(x) else { return nil }
            let t = Self.contextTokens(x)
            var pl = 0.0, nl = 0.0, seen = -Double.infinity, poor = false
            if let p = prevTok, prevIsHead {
                if let l = bigrams.lift(p, t.first) { pl = max(-4, min(5, l)); seen = max(seen, l) } else { pl = -1.5 }
                poor = poor || pl < 0.3
            }
            if let n = nextTok, bigrams.hasFollowers(t.last) {
                if let l = bigrams.lift(t.last, n) { nl = max(-4, min(5, l)); seen = max(seen, l) } else { nl = -1.5 }
                // "we're you" isn't "are you": a contraction is never followed by a subject pronoun.
                if t.first != t.last, Self.subjectPronouns.contains(n) { nl = -3; seen = min(seen, 0) }
                poor = poor || nl < 0.3
            }
            return (lp, pl, nl, seen, poor)
        }
        // Only a word that sits badly with its neighbours is looked at: "where were you" is fine as typed.
        guard let typed = read(lower), typed.poorFit else { return nil }
        var threshold: Double
        switch settings.autocorrectAggressiveness {
        case .conservative: threshold = 4.5
        case .balanced: threshold = 3.2
        case .turboEyesClosed: threshold = 2.4
        }
        // With only the word before it, wait for more of the sentence unless the case is clear.
        if next == nil { threshold += 0.8 }
        let used = Double(personalDict[lower] ?? 0)
        if used >= 3 { threshold += min(3, log(used)) }

        var best: (word: String, margin: Double, channel: Double)?
        for (c, channel) in cands where c != lower && c.count >= 2 && !isRejected(typed: lower, correction: c) {
            guard let r = read(c), r.seen >= 0.8 else { continue }
            let contextGain = (r.prev - typed.prev) + (r.next - typed.next)
            guard contextGain >= 2.0 else { continue }
            let margin = contextGain + 0.6 * (r.lp - typed.lp) - channel - threshold
            if margin > (best?.margin ?? -1.2) { best = (c, margin, channel) }
        }
        guard let best else { return nil }
        return ContextFix(word: best.word, apply: best.margin >= 0, channel: best.channel)
    }

    /// Whether `fixed` replaced `typed` only because of the words around it (so the next word can undo it).
    public func isContextFix(typed: String, fixed: String) -> Bool {
        recentContextFixes[typed.lowercased()] == fixed.lowercased()
    }

    /// Words from pasted or inserted text, names already in the field and words you fixed by hand here.
    public func isDocumentWord(_ word: String) -> Bool {
        documentWords.contains(word.lowercased().trimmingCharacters(in: .punctuationCharacters))
    }
}
