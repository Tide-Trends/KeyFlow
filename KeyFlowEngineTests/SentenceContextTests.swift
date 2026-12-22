import XCTest
@testable import KeyFlowEngine

/// Real words that don't fit the sentence, and correct sentences that must stay as typed.
final class SentenceContextTests: XCTestCase {
    static let cases: [(String, String, String, String?)] = [
        // previous words, typed, expected, next word
        ("i want to", "by", "buy", nil), ("i dont", "now", "know", nil), ("i will", "bee", "be", "there"),
        ("we are", "hear", "here", nil), ("it's", "bot", "not", "working"), ("the", "bext", "next", "day"),
        ("i want to", "fo", "go", nil), ("thank", "tou", "you", nil), ("see you", "soom", "soon", nil),
        ("what time is", "ot", "it", nil), ("how are", "yiu", "you", nil), ("i love", "yoi", "you", nil),
        ("on my", "wat", "way", nil), ("can you", "sned", "send", "me"), ("what are you", "doinf", "doing", nil),
        ("is it", "ture", "true", nil), ("i'll be there in a", "minite", "minute", nil), ("thanks for the", "hekp", "help", nil),
        ("lets go to the", "stor", "store", nil), ("i am", "goign", "going", "to"), ("call me", "wjen", "when", "you"),
        ("i", "no", "know", "that"), ("your", "welcome", "welcome", nil), ("did you", "gey", "get", "it"),
        ("i have a", "fog", "dog", nil), ("she is a", "gooe", "good", "friend"), ("let me", "jnow", "know", nil),
        ("i need to", "tak", "talk", "to"), ("what do you", "wabt", "want", nil), ("are you", "comming", "coming", nil),
        ("i", "thibk", "think", "so"), ("that is so", "cook", "cool", nil), ("i'm so", "tires", "tired", nil),
        ("have a good", "nught", "night", nil), ("see you", "latet", "later", nil), ("it was a", "gteat", "great", "day"),
        ("in the", "mornimg", "morning", nil), ("what", "of", "if", "i"), ("i", "cant", "can't", "wait"),
        ("going to the", "stoee", "store", nil), ("i miss", "tou", "you", nil), ("i'm at", "hime", "home", nil),
        ("are you", "fere", "free", "tonight"), ("he is in the", "hose", "house", nil), ("give me a", "cakl", "call", nil),
        ("we should", "hamg", "hang", "out"), ("i got", "ut", "it", nil), ("love", "tou", "you", nil),
        ("i", "lime", "like", "it"), ("this is", "sp", "so", "good"), ("i", "dont", "don't", "know"),
        ("what are", "tou", "you", "doing"), ("its", "fine", "fine", nil), ("they", "where", "were", "there"),
        ("is", "thst", "that", "you"), ("i", "jusy", "just", "got"), ("sounds", "giod", "good", nil),
    ]

    @discardableResult func run(_ s: KeyFlowSettings, label: String) -> Int {
        BigramStore.shared.ensureLoaded()
        let e = SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: "kf.probe.\(UUID())")!)
        var ok = 0, wrong: [String] = []
        for (prev, typed, want, next) in Self.cases {
            let p = prev.split(separator: " ").map(String.init)
            let out = (e.bestAutocorrection(for: typed, previousWords: p, nextWord: next, settings: s) ?? typed).lowercased()
            if out == want { ok += 1 } else { wrong.append("\(prev) [\(typed)->\(out) want \(want)]\(next.map { " " + $0 } ?? "")") }
        }
        print("CTXPROBE \(label) \(ok)/\(Self.cases.count)")
        for w in wrong { print("CTXMISS \(label) \(w)") }
        return ok
    }

    static let clean = [
        "i went by the store on my way home", "i know you are right about that", "no way that is not true",
        "i can hear you now", "where were you last night", "a lot of people were there", "what if we go tomorrow",
        "their car is in the shop", "your phone is ringing", "it's late and i'm tired", "the dog wagged its tail",
        "this is better than that", "and then we left", "i don't want to lose this", "the weather is nice today",
        "i need a piece of paper", "see you next week", "i ate the whole thing", "take a break", "our flight is in an hour",
        "can you write that down", "he threw the ball", "we passed the exam", "i will meet you there",
        "that one won the game", "the plane was late", "let's go to the sea", "my son is five", "wait for me",
        "which one do you want", "i would love to", "we have four kids", "i'm going to bed", "so i was thinking",
        "the cook made dinner", "there was fog this morning", "she has a dog and a cat", "it was so cool",
        "my tires are flat", "the garden hose is broken", "what of it", "i no longer care", "now i know",
        "too bad", "two of them", "i want to go too", "they're here now", "you're welcome", "we're on our way",
        "i'll be there soon", "who's coming", "whose bag is this", "lets see", "i feel ill", "well done",
        "i thought so", "it is what it is", "come here", "i miss you so much", "call me when you get home",
        "did you get my text", "i love you", "how are you doing", "good morning", "i'm on my way", "are you free tonight",
        "thanks for the help", "that sounds good", "i think so", "we should hang out", "i like it", "what are you doing",
        "is that you", "i just got home", "can you send me the file", "i'll call you later", "have a good night",
        "i was there yesterday", "the meeting is at noon", "bring your charger", "it's been a long day",
        "i can't wait", "he's so funny", "this is so good", "let me know", "i need to talk to you", "what do you want",
        "are you coming", "see you later", "it was a great day", "in the morning", "going to the store",
        "i'm at home", "he is in the house", "give me a call", "i got it", "love you", "she is a good friend",
        "i have a cold", "the bear ate the fish", "the sun is out", "i read the book", "the red car", "my left hand",
        "the fair was fun", "check the mail", "his role in the film", "the site is down", "which witch is which",
        "the wood is wet", "i won", "we went home", "i want that", "a few days", "for sure", "no one knows",
    ]

    @discardableResult func harm(_ s: KeyFlowSettings, label: String) -> Int {
        BigramStore.shared.ensureLoaded()
        let e = SpatialAutocorrectEngine(defaults: UserDefaults(suiteName: "kf.probe.\(UUID())")!)
        var changed: [String] = [], total = 0
        for sentence in Self.clean {
            let words = sentence.split(separator: " ").map(String.init)
            for (i, w) in words.enumerated() {
                total += 1
                let prev = Array(words[..<i])
                for next in [nil, i + 1 < words.count ? words[i + 1] : nil] as [String?] {
                    let out = (e.bestAutocorrection(for: w, previousWords: prev, nextWord: next, settings: s) ?? w).lowercased()
                    let why = e.suggestions(for: w, previousWords: prev, nextWord: next, settings: s).first?.reason ?? ""
                    if out != w { changed.append("\(sentence) [\(w)->\(out) \(why)\(next == nil ? " no-next" : "")]") }
                }
            }
        }
        print("CTXHARM \(label) \(changed.count) changes over \(total) words")
        for c in changed { print("CTXHARMED \(label) \(c)") }
        return changed.count
    }

    func testSentenceContextFixesRealWordsWithoutHarm() {
        var s = KeyFlowSettings()
        XCTAssertGreaterThanOrEqual(run(s, label: "balanced"), 52)
        XCTAssertLessThanOrEqual(harm(s, label: "balanced"), 3)
        s.autocorrectAggressiveness = .turboEyesClosed
        XCTAssertGreaterThanOrEqual(run(s, label: "turbo"), 52)
        XCTAssertLessThanOrEqual(harm(s, label: "turbo"), 3)
    }
}
