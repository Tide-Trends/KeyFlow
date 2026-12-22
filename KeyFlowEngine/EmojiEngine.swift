import Foundation

public enum EmojiCategory: String, CaseIterable, Identifiable {
    case frequent = "Frequently Used"
    case smileys = "Smileys & People"
    case animals = "Animals & Nature"
    case food = "Food & Drink"
    case activities = "Activity"
    case travel = "Travel & Places"
    case objects = "Objects"
    case symbols = "Symbols"
    case flags = "Flags"

    public var id: String { rawValue }

    public var iconSymbol: String {
        switch self {
        case .frequent: return "clock"
        case .smileys: return "face.smiling"
        case .animals: return "pawprint"
        case .food: return "fork.knife"
        case .activities: return "basketball"
        case .travel: return "car"
        case .objects: return "lightbulb"
        case .symbols: return "heart"
        case .flags: return "flag"
        }
    }

    static func fromResource(_ key: String) -> EmojiCategory? {
        switch key {
        case "smileys": return .smileys
        case "animals": return .animals
        case "food": return .food
        case "activities": return .activities
        case "travel": return .travel
        case "objects": return .objects
        case "symbols": return .symbols
        case "flags": return .flags
        default: return nil
        }
    }
}

private struct EmojiUsage: Codable {
    var score: Double
    var lastUsed: Date
}

public struct EmojiEntry: Equatable, Identifiable {
    public let id: String
    public let glyph: String
    public let category: EmojiCategory
    public let keywords: [String]

    public init(_ glyph: String, _ category: EmojiCategory, _ keywords: [String]) {
        self.id = glyph
        self.glyph = glyph
        self.category = category
        self.keywords = keywords
    }
}

public final class EmojiEngine {
    public static let shared = EmojiEngine()

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let loadLock = NSLock()
    private var fullCatalogLoaded = false

    /// Strong matches only (hand-tuned keywords and one-word emoji names), used for suggestions.
    private var keywordToEmojis: [String: [String]] = [:]
    /// Two-word emoji names ("thumbs up", "red heart") for previous-word + word suggestions.
    private var phraseToEmojis: [String: [String]] = [:]
    private var usage: [String: EmojiUsage] = [:]
    /// User-chosen default emoji per word (set by press-and-hold on a suggested emoji or in the app).
    private var customWordDefaults: [String: String] = [:]

    // Search index & category caches over `catalog` (built lazily/async so keyboard cold launch stays instant).
    private var _catalog: [EmojiEntry] = []
    private var emojisByCategory: [EmojiCategory: [EmojiEntry]] = [:]
    private var glyphLookup: [String: EmojiEntry] = [:]
    private var searchKeys: [String] = []
    private var searchPostings: [[Int32]] = []
    private var curatedKeywordSets: [Set<String>] = []
    private var searchNames: [String] = []
    /// Tie-break for equally good search matches: the emoji people use most.
    private static let popularity: [String: Int] = Dictionary(
        ["😂", "❤️", "🤣", "😍", "😭", "🙏", "😘", "🥰", "😊", "👍", "🔥", "💀", "😁", "🥺", "✨", "😅", "🙌", "🎉", "😎", "💯",
         "👀", "🤔", "😉", "🫡", "🎸", "🎶", "☀️", "🌙", "🎂", "🥳"].enumerated().map { ($0.element, $0.offset) },
        uniquingKeysWith: { a, _ in a })
    private static let nameStopWords: Set<String> = ["with", "and", "the", "of", "a", "an", "in", "on", "face", "flag"]
    private static let usageHalfLifeDays = 10.0

    /// Every emoji in Apple's keyboard order (Unicode CLDR ordering), without skin-tone variants.
    public var catalog: [EmojiEntry] {
        ensureFullCatalogLoaded()
        lock.lock(); defer { lock.unlock() }
        return _catalog
    }

    /// Hand-tuned keywords for top-bar suggestions (e.g. "haha" -> face with tears of joy).
    private let curated: [EmojiEntry] = [
        // Smileys & Emotions
        EmojiEntry("😂", .smileys, ["haha", "hahaha", "laugh", "lol", "lmao", "lmfao", "funny", "hilarious", "crying", "tears", "joy", "rofl", "dead"]),
        EmojiEntry("🤣", .smileys, ["haha", "lmao", "lmfao", "rofl", "rolling", "hilarious", "dying", "funny"]),
        EmojiEntry("😀", .smileys, ["happy", "smile", "grin", "glad", "yay", "cheerful"]),
        EmojiEntry("😃", .smileys, ["happy", "smile", "excited", "great"]),
        EmojiEntry("😄", .smileys, ["smile", "happy", "glad", "laugh", "hehe"]),
        EmojiEntry("😁", .smileys, ["grin", "cheese", "happy", "smile"]),
        EmojiEntry("😆", .smileys, ["hehe", "haha", "xd", "laugh"]),
        EmojiEntry("😅", .smileys, ["phew", "sweat", "nervous", "awkward", "oops", "relieved"]),
        EmojiEntry("😊", .smileys, ["blush", "sweet", "cute", "thanks", "thank", "warm", "happy"]),
        EmojiEntry("😇", .smileys, ["angel", "innocent", "blessed", "halo"]),
        EmojiEntry("🙂", .smileys, ["fine", "ok", "okay", "smile", "polite"]),
        EmojiEntry("🙃", .smileys, ["sarcasm", "upside", "silly", "welp"]),
        EmojiEntry("😉", .smileys, ["wink", "flirt", "joke", "kidding"]),
        EmojiEntry("😌", .smileys, ["relieved", "calm", "peace", "zen"]),
        EmojiEntry("😍", .smileys, ["love", "crush", "gorgeous", "beautiful", "obsessed", "heart"]),
        EmojiEntry("🥰", .smileys, ["love", "adore", "aww", "cute", "sweet", "hearts"]),
        EmojiEntry("😘", .smileys, ["kiss", "mwah", "babe", "love", "xoxo"]),
        EmojiEntry("😋", .smileys, ["yum", "yummy", "delicious", "tasty", "hungry", "food"]),
        EmojiEntry("😜", .smileys, ["crazy", "silly", "goofy", "tongue", "jk"]),
        EmojiEntry("🤪", .smileys, ["crazy", "wild", "unhinged", "goofy", "insane"]),
        EmojiEntry("🤨", .smileys, ["sus", "suspicious", "really", "doubt", "hmm"]),
        EmojiEntry("🧐", .smileys, ["inspect", "hmm", "interesting", "smart", "curious"]),
        EmojiEntry("🤓", .smileys, ["nerd", "geek", "smart", "actually", "study", "code"]),
        EmojiEntry("😎", .smileys, ["cool", "awesome", "lit", "chill", "sunglasses", "boss", "vibe"]),
        EmojiEntry("🤩", .smileys, ["amazing", "wow", "incredible", "star", "excited", "fantastic"]),
        EmojiEntry("🥳", .smileys, ["party", "birthday", "celebrate", "congrats", "congratulations", "woohoo"]),
        EmojiEntry("😏", .smileys, ["smirk", "sly", "smooth", "flirt"]),
        EmojiEntry("😒", .smileys, ["ugh", "annoyed", "bruh", "unamused", "whatever"]),
        EmojiEntry("😞", .smileys, ["sad", "disappointed", "bummer", "sorry"]),
        EmojiEntry("😔", .smileys, ["sad", "sorry", "sigh", "pensive", "miss"]),
        EmojiEntry("😟", .smileys, ["worried", "concerned", "nervous"]),
        EmojiEntry("😕", .smileys, ["confused", "idk", "dunno", "hmm"]),
        EmojiEntry("🙁", .smileys, ["sad", "frown", "unhappy"]),
        EmojiEntry("😣", .smileys, ["struggle", "ugh", "pain"]),
        EmojiEntry("😖", .smileys, ["frustrated", "cringe", "yikes"]),
        EmojiEntry("😫", .smileys, ["tired", "exhausted", "ugh", "done"]),
        EmojiEntry("😩", .smileys, ["tired", "weary", "please", "nooo"]),
        EmojiEntry("🥺", .smileys, ["please", "pls", "plz", "puppy", "cute", "aww", "beg"]),
        EmojiEntry("😢", .smileys, ["cry", "crying", "sad", "tear", "hurt"]),
        EmojiEntry("😭", .smileys, ["cry", "crying", "sob", "sobbing", "sad", "dead", "lmao", "omg", "bruh"]),
        EmojiEntry("😤", .smileys, ["mad", "angry", "huff", "determined", "frustrated"]),
        EmojiEntry("😠", .smileys, ["angry", "mad", "annoyed"]),
        EmojiEntry("😡", .smileys, ["furious", "rage", "angry", "mad", "hate"]),
        EmojiEntry("🤬", .smileys, ["swear", "curse", "wtf", "furious", "angry"]),
        EmojiEntry("🤯", .smileys, ["mindblown", "insane", "crazy", "whoa", "woah", "shocked", "wtf"]),
        EmojiEntry("😳", .smileys, ["shocked", "embarrassed", "oops", "whoa", "flushed"]),
        EmojiEntry("🥵", .smileys, ["hot", "sweating", "spicy", "heat"]),
        EmojiEntry("🥶", .smileys, ["cold", "freezing", "freeze", "ice", "chilly"]),
        EmojiEntry("😱", .smileys, ["scared", "omg", "scream", "terrified", "shocked", "no"]),
        EmojiEntry("😨", .smileys, ["fear", "scared", "afraid", "nervous"]),
        EmojiEntry("🤔", .smileys, ["think", "thinking", "hmm", "wonder", "maybe", "idk"]),
        EmojiEntry("🤭", .smileys, ["oops", "giggle", "secret", "whoops"]),
        EmojiEntry("🤫", .smileys, ["shh", "quiet", "secret", "silent"]),
        EmojiEntry("🫡", .smileys, ["salute", "respect", "yes", "sir", "roger", "copy"]),
        EmojiEntry("😐", .smileys, ["meh", "bruh", "neutral", "deadpan"]),
        EmojiEntry("🙄", .smileys, ["eyeroll", "whatever", "ugh", "seriously", "smh"]),
        EmojiEntry("😬", .smileys, ["yikes", "awkward", "oof", "cringe", "oops"]),
        EmojiEntry("😴", .smileys, ["sleep", "sleeping", "sleepy", "tired", "goodnight", "nap", "zzz"]),
        EmojiEntry("🤒", .smileys, ["sick", "ill", "fever", "flu"]),
        EmojiEntry("🤢", .smileys, ["gross", "nauseous", "sick", "ew", "yuck"]),
        EmojiEntry("🤮", .smileys, ["vomit", "puke", "gross", "disgusting"]),
        EmojiEntry("🤧", .smileys, ["sneeze", "cold", "allergy", "sick"]),
        EmojiEntry("😵‍💫", .smileys, ["dizzy", "confused", "overwhelmed"]),
        EmojiEntry("🤠", .smileys, ["cowboy", "yeehaw", "yall", "country"]),
        EmojiEntry("🤡", .smileys, ["clown", "fool", "joke", "silly"]),
        EmojiEntry("👻", .smileys, ["ghost", "boo", "spooky", "halloween"]),
        EmojiEntry("💀", .smileys, ["dead", "skull", "lmao", "dying", "rip", "bruh", "hilarious"]),
        EmojiEntry("👽", .smileys, ["alien", "ufo", "space"]),
        EmojiEntry("🤖", .smileys, ["robot", "ai", "bot", "model", "tech"]),
        EmojiEntry("💩", .smileys, ["poop", "crap", "shit"]),
        EmojiEntry("🫶", .smileys, ["love", "heart", "appreciate", "thanks", "tysm"]),

        // People & Gestures
        EmojiEntry("👋", .smileys, ["hi", "hello", "hey", "bye", "wave", "goodbye"]),
        EmojiEntry("👍", .smileys, ["yes", "ok", "okay", "good", "great", "nice", "sure", "agree", "cool", "thumbs", "bet", "yep"]),
        EmojiEntry("👎", .smileys, ["no", "bad", "nope", "nah", "dislike"]),
        EmojiEntry("👏", .smileys, ["clap", "bravo", "congrats", "congratulations", "applause", "well"]),
        EmojiEntry("🙌", .smileys, ["yay", "woohoo", "praise", "celebrate", "awesome", "hooray", "letsgo"]),
        EmojiEntry("🙏", .smileys, ["please", "pls", "plz", "thanks", "thank", "tysm", "pray", "hope", "appreciate", "sorry"]),
        EmojiEntry("🤝", .smileys, ["deal", "agree", "handshake", "partner", "team"]),
        EmojiEntry("👌", .smileys, ["ok", "okay", "perfect", "nice", "good", "chef"]),
        EmojiEntry("✌️", .smileys, ["peace", "bye", "chill", "two"]),
        EmojiEntry("🤞", .smileys, ["luck", "hope", "hopefully", "fingers", "wish"]),
        EmojiEntry("🤟", .smileys, ["rock", "love", "metal"]),
        EmojiEntry("🤘", .smileys, ["rock", "metal", "concert", "music"]),
        EmojiEntry("🤙", .smileys, ["call", "chill", "hang", "shaka", "bro"]),
        EmojiEntry("💪", .smileys, ["strong", "gym", "workout", "fitness", "muscle", "power", "grind"]),
        EmojiEntry("👀", .smileys, ["eyes", "look", "see", "watch", "wait", "tea", "ooo", "sus"]),
        EmojiEntry("🧠", .smileys, ["brain", "smart", "genius", "think", "ai", "mind"]),
        EmojiEntry("💅", .smileys, ["slay", "nails", "fabulous", "queen"]),
        EmojiEntry("🤦", .smileys, ["smh", "facepalm", "bruh", "oops", "ugh"]),
        EmojiEntry("🤷", .smileys, ["idk", "shrug", "dunno", "whatever", "maybe"]),
        EmojiEntry("🏃", .smileys, ["run", "running", "omw", "hurry", "fast"]),
        EmojiEntry("💃", .smileys, ["dance", "dancing", "party", "fun"]),

        // Animals & Nature
        EmojiEntry("🐶", .animals, ["dog", "puppy", "pup", "pet", "woof"]),
        EmojiEntry("🐱", .animals, ["cat", "kitty", "kitten", "meow", "pet"]),
        EmojiEntry("🐻", .animals, ["bear", "teddy"]),
        EmojiEntry("🐼", .animals, ["panda"]),
        EmojiEntry("🦊", .animals, ["fox"]),
        EmojiEntry("🦁", .animals, ["lion", "king"]),
        EmojiEntry("🐯", .animals, ["tiger"]),
        EmojiEntry("🐵", .animals, ["monkey"]),
        EmojiEntry("🐸", .animals, ["frog", "ribbit"]),
        EmojiEntry("🦋", .animals, ["butterfly"]),
        EmojiEntry("🐝", .animals, ["bee", "honey"]),
        EmojiEntry("🦅", .animals, ["eagle", "bird"]),
        EmojiEntry("🦆", .animals, ["duck", "ducking"]),
        EmojiEntry("🦈", .animals, ["shark"]),
        EmojiEntry("🐙", .animals, ["octopus"]),
        EmojiEntry("🦄", .animals, ["unicorn", "magic"]),
        EmojiEntry("🐐", .animals, ["goat", "greatest"]),
        EmojiEntry("🌸", .animals, ["flower", "spring", "blossom", "pink"]),
        EmojiEntry("🌹", .animals, ["rose", "romance", "flower"]),
        EmojiEntry("🌻", .animals, ["sunflower", "summer"]),
        EmojiEntry("🌳", .animals, ["tree", "nature", "park", "forest"]),
        EmojiEntry("☀️", .animals, ["sun", "sunny", "morning", "warm", "bright", "weather"]),
        EmojiEntry("🌙", .animals, ["moon", "night", "goodnight", "tonight"]),
        EmojiEntry("⭐", .animals, ["star", "favorite", "best"]),
        EmojiEntry("🌈", .animals, ["rainbow", "colorful"]),
        EmojiEntry("☁️", .animals, ["cloud", "cloudy"]),
        EmojiEntry("🌧️", .animals, ["rain", "rainy", "raining"]),
        EmojiEntry("❄️", .animals, ["snow", "snowing", "winter", "cold"]),
        EmojiEntry("⚡", .animals, ["fast", "lightning", "electric", "quick", "energy", "zap"]),
        EmojiEntry("🔥", .animals, ["fire", "lit", "hot", "awesome", "sick", "banger", "amazing", "insane", "goat"]),
        EmojiEntry("💧", .animals, ["water", "drop", "sweat"]),
        EmojiEntry("🌊", .animals, ["ocean", "beach", "wave", "surf", "sea"]),

        // Food & Drink
        EmojiEntry("🍕", .food, ["pizza", "slice", "dinner", "food"]),
        EmojiEntry("🍔", .food, ["burger", "hamburger", "lunch", "food"]),
        EmojiEntry("🍟", .food, ["fries", "french"]),
        EmojiEntry("🌭", .food, ["hotdog"]),
        EmojiEntry("🌮", .food, ["taco", "tacos", "mexican"]),
        EmojiEntry("🌯", .food, ["burrito", "wrap"]),
        EmojiEntry("🍣", .food, ["sushi", "japanese"]),
        EmojiEntry("🍜", .food, ["ramen", "noodles", "soup"]),
        EmojiEntry("🍝", .food, ["pasta", "spaghetti", "italian"]),
        EmojiEntry("🥗", .food, ["salad", "healthy"]),
        EmojiEntry("🥪", .food, ["sandwich", "lunch"]),
        EmojiEntry("🍗", .food, ["chicken", "wings"]),
        EmojiEntry("🥩", .food, ["steak", "meat", "bbq"]),
        EmojiEntry("🥑", .food, ["avocado", "guac"]),
        EmojiEntry("🍎", .food, ["apple", "fruit"]),
        EmojiEntry("🍌", .food, ["banana"]),
        EmojiEntry("🍓", .food, ["strawberry", "berry"]),
        EmojiEntry("🍑", .food, ["peach"]),
        EmojiEntry("🍰", .food, ["cake", "dessert", "sweet"]),
        EmojiEntry("🎂", .food, ["birthday", "cake", "bday"]),
        EmojiEntry("🍪", .food, ["cookie", "cookies"]),
        EmojiEntry("🍫", .food, ["chocolate"]),
        EmojiEntry("🍦", .food, ["icecream", "ice", "cream", "dessert"]),
        EmojiEntry("☕", .food, ["coffee", "espresso", "latte", "morning", "cafe", "caffeine"]),
        EmojiEntry("🍵", .food, ["tea", "matcha"]),
        EmojiEntry("🍺", .food, ["beer", "drinks", "bar", "cheers"]),
        EmojiEntry("🍷", .food, ["wine", "dinner"]),
        EmojiEntry("🥂", .food, ["cheers", "celebrate", "champagne", "toast"]),
        EmojiEntry("🍸", .food, ["cocktail", "drink", "martini"]),

        // Travel & Places
        EmojiEntry("🚗", .travel, ["car", "drive", "driving", "omw", "traffic", "road"]),
        EmojiEntry("✈️", .travel, ["flight", "plane", "airplane", "fly", "travel", "airport", "vacation"]),
        EmojiEntry("🚆", .travel, ["train", "subway", "commute"]),
        EmojiEntry("🚀", .travel, ["rocket", "launch", "ship", "fast", "moon", "space", "startup"]),
        EmojiEntry("🏠", .travel, ["home", "house"]),
        EmojiEntry("🏢", .travel, ["office", "work", "building"]),
        EmojiEntry("🏖️", .travel, ["beach", "vacation", "summer"]),
        EmojiEntry("🏔️", .travel, ["mountain", "mountains", "hike", "hiking", "ski"]),
        EmojiEntry("🌆", .travel, ["city", "downtown", "evening"]),
        EmojiEntry("🗺️", .travel, ["map", "directions", "trip"]),

        // Activities & Music
        EmojiEntry("🎸", .activities, ["guitar", "chords", "tabs", "rock", "music", "song", "acoustic", "band"]),
        EmojiEntry("🎵", .activities, ["music", "song", "melody", "listen", "spotify", "playing", "tune"]),
        EmojiEntry("🎶", .activities, ["music", "song", "sing", "singing", "chords", "playlist", "vibe"]),
        EmojiEntry("🎹", .activities, ["piano", "keys", "keyboard", "music"]),
        EmojiEntry("🎤", .activities, ["sing", "singing", "mic", "karaoke", "concert", "podcast"]),
        EmojiEntry("🎧", .activities, ["headphones", "music", "listen", "listening", "podcast", "audio"]),
        EmojiEntry("🥁", .activities, ["drums", "beat", "rhythm"]),
        EmojiEntry("⚽", .activities, ["soccer", "football", "goal"]),
        EmojiEntry("🏀", .activities, ["basketball", "nba", "hoops"]),
        EmojiEntry("🏈", .activities, ["football", "nfl", "touchdown"]),
        EmojiEntry("⚾", .activities, ["baseball", "mlb"]),
        EmojiEntry("🎾", .activities, ["tennis"]),
        EmojiEntry("⛳", .activities, ["golf"]),
        EmojiEntry("🏋️", .activities, ["gym", "lift", "workout", "weights"]),
        EmojiEntry("🎮", .activities, ["game", "gaming", "video", "xbox", "playstation", "play"]),
        EmojiEntry("🎬", .activities, ["movie", "film", "cinema", "watch"]),
        EmojiEntry("🎨", .activities, ["art", "design", "paint", "draw", "creative"]),
        EmojiEntry("🏆", .activities, ["win", "winner", "trophy", "champion", "best", "first"]),
        EmojiEntry("🎉", .activities, ["party", "celebrate", "congrats", "congratulations", "yay", "awesome", "launch"]),

        // Objects
        EmojiEntry("📱", .objects, ["phone", "iphone", "mobile", "text", "call", "app"]),
        EmojiEntry("💻", .objects, ["laptop", "mac", "computer", "code", "coding", "work", "dev"]),
        EmojiEntry("⌨️", .objects, ["keyboard", "type", "typing"]),
        EmojiEntry("📧", .objects, ["email", "mail", "inbox", "alias"]),
        EmojiEntry("📩", .objects, ["email", "message", "envelope"]),
        EmojiEntry("🔐", .objects, ["password", "otp", "code", "security", "lock", "private", "privacy", "hide"]),
        EmojiEntry("📋", .objects, ["clipboard", "paste", "copy", "list", "notes"]),
        EmojiEntry("✂️", .objects, ["cut", "scissors", "trim"]),
        EmojiEntry("💡", .objects, ["idea", "smart", "tip", "bright", "lightbulb"]),
        EmojiEntry("📚", .objects, ["book", "books", "study", "school", "read", "reading"]),
        EmojiEntry("📝", .objects, ["note", "notes", "write", "writing", "draft"]),
        EmojiEntry("📅", .objects, ["calendar", "date", "schedule", "meeting", "tomorrow"]),
        EmojiEntry("⏰", .objects, ["alarm", "clock", "time", "late", "early", "morning", "wake"]),
        EmojiEntry("💰", .objects, ["money", "cash", "rich", "pay", "paid", "dollar", "budget"]),
        EmojiEntry("💳", .objects, ["card", "credit", "buy", "pay", "shopping"]),
        EmojiEntry("🎁", .objects, ["gift", "present", "birthday", "surprise"]),
        EmojiEntry("📸", .objects, ["photo", "camera", "pic", "picture", "selfie"]),
        EmojiEntry("🔑", .objects, ["key", "password", "unlock", "access"]),
        EmojiEntry("⚙️", .objects, ["settings", "setting", "config", "toggle", "gear"]),

        // Symbols
        EmojiEntry("❤️", .symbols, ["love", "heart", "babe", "crush", "ily", "adore", "xoxo"]),
        EmojiEntry("🧡", .symbols, ["heart", "orange"]),
        EmojiEntry("💛", .symbols, ["heart", "yellow"]),
        EmojiEntry("💚", .symbols, ["heart", "green"]),
        EmojiEntry("💙", .symbols, ["heart", "blue"]),
        EmojiEntry("💜", .symbols, ["heart", "purple"]),
        EmojiEntry("🖤", .symbols, ["heart", "black"]),
        EmojiEntry("🤍", .symbols, ["heart", "white"]),
        EmojiEntry("💔", .symbols, ["heartbreak", "broken", "sad", "hurt"]),
        EmojiEntry("💯", .symbols, ["100", "perfect", "facts", "true", "accurate", "real", "agree"]),
        EmojiEntry("✨", .symbols, ["ai", "magic", "sparkle", "sparkles", "shiny", "new", "clean", "polish", "fancy"]),
        EmojiEntry("💥", .symbols, ["boom", "bang", "explode", "impact"]),
        EmojiEntry("💬", .symbols, ["chat", "text", "message", "talk", "reply"]),
        EmojiEntry("✅", .symbols, ["done", "check", "yes", "complete", "finished", "fixed", "pass", "verified"]),
        EmojiEntry("❌", .symbols, ["no", "wrong", "cancel", "clear", "delete", "fail", "error"]),
        EmojiEntry("⚠️", .symbols, ["warning", "careful", "alert", "caution"]),
        EmojiEntry("❓", .symbols, ["question", "what", "why", "how"]),
        EmojiEntry("❗", .symbols, ["important", "urgent", "wow"]),
        EmojiEntry("♻️", .symbols, ["recycle", "green"]),
        EmojiEntry("🔝", .symbols, ["top", "best"]),

        // Flags
        EmojiEntry("🇺🇸", .flags, ["usa", "us", "america", "american", "united"]),
        EmojiEntry("🇬🇧", .flags, ["uk", "britain", "british", "england", "london"]),
        EmojiEntry("🇨🇦", .flags, ["canada", "canadian"]),
        EmojiEntry("🇦🇺", .flags, ["australia", "aussie"]),
        EmojiEntry("🇯🇵", .flags, ["japan", "japanese", "tokyo"]),
        EmojiEntry("🇫🇷", .flags, ["france", "french", "paris"]),
        EmojiEntry("🇩🇪", .flags, ["germany", "german"]),
        EmojiEntry("🇮🇹", .flags, ["italy", "italian"]),
        EmojiEntry("🇪🇸", .flags, ["spain", "spanish"]),
        EmojiEntry("🇲🇽", .flags, ["mexico", "mexican"]),
        EmojiEntry("🇧🇷", .flags, ["brazil", "brazilian"]),
        EmojiEntry("🇰🇷", .flags, ["korea", "korean"]),
        EmojiEntry("🇮🇳", .flags, ["india", "indian"]),
        EmojiEntry("🏁", .flags, ["finish", "race", "done"])
    ]

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        var map: [String: [String]] = [:]
        for entry in curated {
            for kw in entry.keywords where !(map[kw]?.contains(entry.glyph) ?? false) {
                map[kw.lowercased(), default: []].append(entry.glyph)
            }
        }
        keywordToEmojis = map
        reloadUserData()
    }

    /// Loads the full 1,900-emoji catalog and inverted search index on a background thread
    /// so keyboard cold start never parses `emoji_ordered.txt` on the main thread.
    public func preloadAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.ensureFullCatalogLoaded()
        }
    }

    public func ensureFullCatalogLoaded() {
        lock.lock()
        let already = fullCatalogLoaded
        lock.unlock()
        if already { return }

        loadLock.lock()
        defer { loadLock.unlock() }
        lock.lock()
        if fullCatalogLoaded { lock.unlock(); return }
        lock.unlock()

        var map: [String: [String]] = [:]
        var curatedKeywords: [String: [String]] = [:]
        for entry in curated {
            curatedKeywords[entry.glyph, default: []] += entry.keywords
            for kw in entry.keywords where !(map[kw]?.contains(entry.glyph) ?? false) {
                map[kw.lowercased(), default: []].append(entry.glyph)
            }
        }

        var full: [EmojiEntry] = []
        var names: [String] = []
        var phrases: [String: [String]] = [:]
        if let url = Bundle(for: EmojiEngine.self).url(forResource: "emoji_ordered", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            full.reserveCapacity(1950)
            names.reserveCapacity(1950)
            text.enumerateLines { line, _ in
                let parts = line.components(separatedBy: "\t")
                guard parts.count == 3, let cat = EmojiCategory.fromResource(parts[0]) else { return }
                let name = parts[2].lowercased()
                let nameTokens = name
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty && !Self.nameStopWords.contains($0) }
                let nameWords = nameTokens.filter { $0.count >= 3 }
                full.append(EmojiEntry(parts[1], cat, (curatedKeywords[parts[1]] ?? []) + nameWords))
                names.append(name)
                if nameTokens.count == 1, nameTokens[0].count >= 3,
                   map[nameTokens[0]].map({ $0.count < 3 && !$0.contains(parts[1]) }) ?? true {
                    map[nameTokens[0], default: []].append(parts[1])
                } else if nameTokens.count == 2 {
                    phrases[nameTokens.joined(separator: " "), default: []].append(parts[1])
                }
            }
        }
        if full.isEmpty {
            full = curated
            names = curated.map { _ in "" }
        }

        var byCat: [EmojiCategory: [EmojiEntry]] = [:]
        var lookup: [String: EmojiEntry] = [:]
        lookup.reserveCapacity(full.count)
        for entry in full {
            byCat[entry.category, default: []].append(entry)
            if lookup[entry.glyph] == nil { lookup[entry.glyph] = entry }
        }

        // Search index: hand-tuned keywords plus every word of the emoji's name.
        var postings: [String: [Int32]] = [:]
        let curatedSets = full.map { Set(curatedKeywords[$0.glyph] ?? []) }
        for (i, entry) in full.enumerated() {
            let nameTokens = names[i].components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            for kw in Set(entry.keywords.map { $0.lowercased() } + nameTokens) {
                postings[kw, default: []].append(Int32(i))
            }
        }
        let sortedKeys = postings.keys.sorted()
        let sortedPostings = sortedKeys.map { postings[$0]! }

        lock.lock()
        _catalog = full
        emojisByCategory = byCat
        glyphLookup = lookup
        keywordToEmojis = map
        phraseToEmojis = phrases
        curatedKeywordSets = curatedSets
        searchKeys = sortedKeys
        searchPostings = sortedPostings
        searchNames = names
        fullCatalogLoaded = true
        lock.unlock()
    }

    public func reloadUserData() {
        var loadedUsage: [String: EmojiUsage] = [:]
        if let data = defaults.data(forKey: KeyFlowConstants.emojiUsageStorageKey),
           let decoded = try? JSONDecoder().decode([String: EmojiUsage].self, from: data) {
            loadedUsage = decoded
        } else if let legacy = defaults.stringArray(forKey: KeyFlowConstants.recentEmojisKey) {
            for (i, glyph) in legacy.enumerated() {
                loadedUsage[glyph] = EmojiUsage(score: Double(legacy.count - i), lastUsed: Date())
            }
        }
        let loadedCustom = (defaults.dictionary(forKey: KeyFlowConstants.customWordEmojisStorageKey) as? [String: String]) ?? [:]
        lock.lock()
        usage = loadedUsage
        customWordDefaults = loadedCustom
        lock.unlock()
    }

    // MARK: - Custom Word → Emoji Defaults

    /// Normalizes a trigger word for custom default storage.
    private static func normalizeTrigger(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
    }

    /// Sets the user's preferred default emoji whenever `word` is typed.
    public func setCustomDefault(_ emoji: String, forWord word: String) {
        let key = Self.normalizeTrigger(word)
        let glyph = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !glyph.isEmpty else { return }
        lock.lock()
        customWordDefaults[key] = glyph
        let snapshot = customWordDefaults
        lock.unlock()
        defaults.set(snapshot, forKey: KeyFlowConstants.customWordEmojisStorageKey)
    }

    public func removeCustomDefault(forWord word: String) {
        let key = Self.normalizeTrigger(word)
        lock.lock()
        customWordDefaults.removeValue(forKey: key)
        let snapshot = customWordDefaults
        lock.unlock()
        defaults.set(snapshot, forKey: KeyFlowConstants.customWordEmojisStorageKey)
    }

    public func customDefault(forWord word: String) -> String? {
        let key = Self.normalizeTrigger(word)
        guard !key.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let direct = customWordDefaults[key] { return direct }
        let collapsed = collapseRepeatedLetters(key)
        return customWordDefaults[collapsed]
    }

    public func allCustomDefaults() -> [(word: String, emoji: String)] {
        lock.lock(); defer { lock.unlock() }
        return customWordDefaults.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    public func clearCustomDefaults() {
        lock.lock()
        customWordDefaults.removeAll()
        lock.unlock()
        defaults.removeObject(forKey: KeyFlowConstants.customWordEmojisStorageKey)
    }

    /// Recommends matching emojis for the currently typed word or trailing phrase (e.g., "haha" -> ["😂", "🤣"]).
    public func recommendedEmojis(forWord word: String, previousWord: String? = nil, limit: Int = 2) -> [String] {
        let lower = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        guard lower.count >= 2 else { return [] }

        lock.lock()
        let kwMap = keywordToEmojis
        let phMap = phraseToEmojis
        let customMap = customWordDefaults
        let usageSnapshot = usage
        lock.unlock()

        var matches: [String] = []

        // Exact keyword match first
        if let exact = kwMap[lower] {
            matches.append(contentsOf: exact)
        }

        let collapsed = collapseRepeatedLetters(lower)
        // Handle elongated slang like "hahahaha", "loooool", "yessss", "omgggg"
        if matches.isEmpty {
            if collapsed.hasPrefix("haha") || collapsed == "hah" || collapsed == "hehe" {
                matches.append(contentsOf: ["😂", "🤣"])
            } else if collapsed == "lol" || collapsed == "lmao" || collapsed == "lmfao" {
                matches.append(contentsOf: ["😂", "💀"])
            } else if let exactCollapsed = kwMap[collapsed] {
                matches.append(contentsOf: exactCollapsed)
            }
        }

        // Rank by what this person actually sends, then by overall popularity ("love" → ❤️ before 😍).
        matches = rankByUseThenPopularity(matches, usage: usageSnapshot)

        // Two-word phrase check (e.g., "happy birthday" -> 🎂🥳, "good morning" -> ☀️☕, "ice cream" -> 🍦)
        if let prev = previousWord?.lowercased().trimmingCharacters(in: .punctuationCharacters), !prev.isEmpty {
            let phrase = "\(prev) \(lower)"
            switch phrase {
            case "happy birthday": matches.insert("🎂", at: 0)
            case "good morning": matches.insert("☀️", at: 0)
            case "good night": matches.insert("🌙", at: 0)
            case "ice cream": matches.insert("🍦", at: 0)
            case "thank you": matches.insert("🙏", at: 0)
            case "love you", "love u": matches.insert("❤️", at: 0)
            case "my way", "on way": matches.insert("🚗", at: 0)
            case "mind blown": matches.insert("🤯", at: 0)
            case "thumbs up": matches.insert("👍", at: 0)
            case "let's go", "lets go": matches.insert("🙌", at: 0)
            default:
                if let named = phMap[phrase] { matches.insert(contentsOf: named, at: 0) }
            }
            if let customPhrase = customMap[phrase] {
                matches.insert(customPhrase, at: 0)
            }
        }

        // User's press-and-hold default always takes the #1 spot.
        let customAlias: String? = (collapsed.hasPrefix("haha") || collapsed == "hah") ? "haha" : nil
        if let custom = customMap[lower] ?? customMap[collapsed] ?? customAlias.flatMap({ customMap[$0] }) {
            matches.insert(custom, at: 0)
        }

        var unique: [String] = []
        for e in matches where !unique.contains(e) {
            unique.append(e)
            if unique.count >= limit { break }
        }
        return unique
    }

    /// Candidate alternatives shown when the user presses and holds a suggested emoji to pick a new default.
    public func alternateEmojis(forWord word: String, previousWord: String? = nil, limit: Int = 12) -> [String] {
        var results = recommendedEmojis(forWord: word, previousWord: previousWord, limit: limit)
        if results.count < limit {
            for entry in search(word).prefix(limit) where !results.contains(entry.glyph) {
                results.append(entry.glyph)
                if results.count >= limit { break }
            }
        }
        if results.count < limit {
            for e in frequentlyUsed(limit: limit) where !results.contains(e) {
                results.append(e)
                if results.count >= limit { break }
            }
        }
        return results
    }

    private func rankByUseThenPopularity(_ glyphs: [String], usage: [String: EmojiUsage]) -> [String] {
        glyphs.enumerated().sorted { a, b in
            let ua = usage[a.element]?.score ?? 0, ub = usage[b.element]?.score ?? 0
            if ua != ub { return ua > ub }
            let pa = Self.popularity[a.element] ?? Int.max, pb = Self.popularity[b.element] ?? Int.max
            if pa != pb { return pa < pb }
            return a.offset < b.offset
        }.map(\.element)
    }

    public func emojis(in category: EmojiCategory) -> [EmojiEntry] {
        ensureFullCatalogLoaded()
        if category == .frequent {
            let freq = frequentlyUsed()
            lock.lock()
            let lookup = glyphLookup
            lock.unlock()
            return freq.map { lookup[$0] ?? EmojiEntry($0, .frequent, []) }
        }
        lock.lock(); defer { lock.unlock() }
        return emojisByCategory[category] ?? []
    }

    /// Emoji whose keywords or name words start with every word of `query`, best matches first:
    /// exact name ("fire" → 🔥), then exact keyword, exact name word, and prefix matches; ties go to
    /// the emoji you use most, then the most popular, then keyboard order. Fast enough per keystroke.
    public func search(_ query: String) -> [EmojiEntry] {
        ensureFullCatalogLoaded()
        lock.lock()
        let keys = searchKeys
        let postings = searchPostings
        let curatedSets = curatedKeywordSets
        let names = searchNames
        let cat = _catalog
        let usageSnapshot = usage
        lock.unlock()

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return cat }
        let tokens = q.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        // Per token: entry -> best match class (0 exact keyword, 1 exact name word, 2/3 prefix).
        var combined: [Int32: Int]?
        for token in tokens {
            var classes: [Int32: Int] = [:]
            var k = Self.lowerBound(of: token, in: keys)
            while k < keys.count, keys[k].hasPrefix(token) {
                let key = keys[k]
                let exact = key.count == token.count
                for entry in postings[k] {
                    let curated = curatedSets[Int(entry)].contains(key)
                    let cls = (exact ? 0 : 2) + (curated ? 0 : 1)
                    if cls < classes[entry] ?? .max { classes[entry] = cls }
                }
                k += 1
            }
            if let prev = combined {
                var merged: [Int32: Int] = [:]
                for (entry, cls) in classes { if let p = prev[entry] { merged[entry] = max(p, cls) } }
                combined = merged
            } else {
                combined = classes
            }
            if combined?.isEmpty == true { return [] }
        }

        let fullQuery = tokens.joined(separator: " ")
        let now = Date()
        let ranked = (combined ?? [:]).map { entry, cls -> (entry: Int, cls: Int, use: Double, pop: Int) in
            let i = Int(entry)
            let name = names[i]
            let nameExact = name == fullQuery || name == fullQuery + " face"
            let glyph = cat[i].glyph
            return (i, nameExact ? -1 : cls, usageSnapshot[glyph].map { decayed($0, at: now) } ?? 0, Self.popularity[glyph] ?? .max)
        }.sorted {
            if $0.cls != $1.cls { return $0.cls < $1.cls }
            if $0.use != $1.use { return $0.use > $1.use }
            if $0.pop != $1.pop { return $0.pop < $1.pop }
            return $0.entry < $1.entry
        }
        return ranked.map { cat[$0.entry] }
    }

    private static func lowerBound(of key: String, in keys: [String]) -> Int {
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Frequency weighted by recency (like Apple's "Frequently Used").
    public func recordUsedEmoji(_ glyph: String) {
        let now = Date()
        lock.lock()
        var u = usage[glyph] ?? EmojiUsage(score: 0, lastUsed: now)
        u.score = decayed(u, at: now) + 1
        u.lastUsed = now
        usage[glyph] = u
        if usage.count > 120 {
            let keep = usage.sorted { decayed($0.value, at: now) > decayed($1.value, at: now) }.prefix(80)
            usage = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let snapshot = usage
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: KeyFlowConstants.emojiUsageStorageKey)
        }
    }

    public func frequentlyUsed(limit: Int = 32) -> [String] {
        let now = Date()
        lock.lock()
        let snapshot = usage
        lock.unlock()
        let ranked = snapshot.sorted { decayed($0.value, at: now) > decayed($1.value, at: now) }.map(\.key)
        if ranked.isEmpty {
            return ["😂", "❤️", "😍", "🤣", "😊", "🙏", "😭", "😘", "👍", "🥰", "😁", "🔥"]
        }
        return Array(ranked.prefix(limit))
    }

    public func recentEmojis() -> [String] { frequentlyUsed() }

    private func decayed(_ u: EmojiUsage, at now: Date) -> Double {
        let days = now.timeIntervalSince(u.lastUsed) / 86400
        return u.score * pow(0.5, days / Self.usageHalfLifeDays)
    }

    private func collapseRepeatedLetters(_ text: String) -> String {
        var result = ""
        var prev: Character?
        for ch in text {
            if ch != prev {
                result.append(ch)
                prev = ch
            }
        }
        return result
    }
}
