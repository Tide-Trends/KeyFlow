import Foundation

/// Curated, memory-efficient English lexicon, contractions, and contextual n-gram model
/// designed to run with sub-millisecond latency inside iOS's 48MB keyboard extension RAM cap.
public enum LexiconData {

    /// Ordered from highest frequency to lower frequency so rank maps directly to log-prior.
    public static let frequencyOrderedWords: [String] = {
        let raw = """
        the be to of and a in that have i it for not on with he as you do at
        this but his by from they we say her she or an will my one all would there their what
        so up out if about who get which go me when make can like time no just him know take
        people into year your good some could them see other than then now look only come its over think
        also back after use two how our work first well way even new want because any these give day
        most us are is was were been being had has did does doing done going went gone got getting
        very really much more many such here where why still too should must might may shall need feel
        right left down off back around through before between under again further once always never often sometimes
        great little big small large long short high low old young new next last same different own few
        sure yeah yes yep nope nah okay ok hey hi hello bye thanks thank please sorry welcome awesome
        cool nice sweet amazing love hate like want need wish hope know think believe remember forget understand
        mean try start stop keep let help talk speak tell ask answer call text message send read write
        watch listen hear play music song guitar chords tabs piano sing dance run walk drive fly travel eat
        drink cook sleep wake live die buy sell pay cost spend save open close turn move stay wait
        meet find lose bring carry hold put set pull push cut copy paste clear undo redo save share
        check pick choose decide plan build create design code test fix debug ship launch update install download
        home house room door window bed desk chair table car phone iphone ipad mac laptop screen keyboard app
        email mail code text link photo video image file folder note list task work job school class study
        friend friends family mom dad brother sister wife husband kids baby dog cat pet food water coffee tea
        breakfast lunch dinner pizza burger sushi salad chicken pasta bread cheese fruit apple banana cake chocolate ice cream
        morning afternoon evening night today tomorrow yesterday tonight week weekend month year minute second hour clock calendar
        monday tuesday wednesday thursday friday saturday sunday january february march april june july august september october november december
        weather sun rain snow wind cloud hot cold warm cool spring summer fall autumn winter beach mountain park
        city town street road bridge store shop market restaurant cafe bar hotel airport train bus subway flight ticket
        money dollar price bank card cash pay bill tax budget account password login username security privacy setting settings
        world country state america united states english language book story movie film show game sport football basketball baseball
        soccer tennis golf gym workout fitness health doctor hospital medicine pain sick tired happy sad angry excited nervous
        scared proud funny hilarious crazy weird stupid smart clever genius brilliant beautiful pretty cute handsome ugly clean dirty
        fast quick slow easy hard difficult simple complex strong weak heavy light bright dark loud quiet soft smooth
        red blue green yellow orange purple pink black white gray brown gold silver
        zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty
        thirty forty fifty sixty seventy eighty ninety hundred thousand million billion
        first second third fourth fifth sixth seventh eighth ninth tenth
        person man woman boy girl child children guy dude bro girlie folks everyone everybody someone somebody anyone anybody nobody
        everything something anything nothing somewhere anywhere nowhere everywhere somehow anyhow anyway anyways
        actually basically literally honestly seriously probably definitely certainly obviously clearly especially usually normally generally totally completely absolutely
        exactly almost nearly barely hardly quite pretty rather fairly super ultra mega extra kinda sorta gonna wanna gotta
        hafta dunno lemme gimme watcha whatcha yall lol lmao lmfao haha hahaha hehe omg wtf tbh imo smh btw fyi idk irl brb
        asap np ty tysm thx pls plz u r ur bc bcz cuz thru tho altho
        able above accept according across act action activity actually add address administration admit adult affect after again against age
        agency agent ago agree agreement ahead air allow almost alone along already also although always american among amount analysis
        animal another answer appear apply approach area argue arm around arrive art article artist assume attack attention attorney audience
        author authority available avoid away baby back bad bag ball bank bar base beat beautiful because become bed before begin
        behavior behind believe benefit best better between beyond big bill billion bit black blood blue board body book born both
        box boy break bring brother budget build building business buy call camera campaign cancer candidate capital car card care career
        carry case catch cause cell center central century certain certainly chair challenge chance change character charge check child choice choose
        church citizen city civil claim class clear clearly close coach cold collection college color come commercial common community company compare
        computer concern condition conference congress consider consumer contain continue control cost could country couple course court cover create crime cultural
        culture cup current customer cut dark data daughter day dead deal death debate decade decide decision deep defense degree democrat
        democratic describe design despite detail determine develop development die difference different difficult dinner direction director discover discuss discussion disease do
        doctor dog door down draw dream drive drop drug during each early east easy eat economic economy edge education effect
        effort eight either election else employee end energy enjoy enough enter entire environment environmental especially establish even evening event ever
        every everybody everyone everything evidence exactly example executive exist expect experience expert explain eye face fact factor fail fall family
        far fast father fear federal feel feeling few field fight figure fill film final finally financial find fine finger finish
        fire firm first fish five floor fly focus follow food foot for force foreign forget form former forward four free
        friend from front full fund future game garden gas general generation get girl give glass go goal good government great
        green ground group grow growth guess gun guy hair half hand hang happen happy hard have head health hear heart
        heat heavy help her here herself high him himself his history hit hold home hope hospital hot hotel hour house
        how however huge human hundred husband idea identify image imagine impact important improve include including increase indeed indicate individual industry
        information inside instead institution interest interesting international interview into investment involve issue item itself job join just keep key kid
        kill kind kitchen know knowledge land language large last late later laugh law lawyer lay lead leader learn least leave
        left leg legal less let letter level lie life light like likely line list listen little live local long look
        lose loss lot love low machine magazine main maintain major majority make man manage management manager many market marriage material
        matter may maybe mean measure media medical meet meeting member memory mention message method middle might military million mind minute
        miss mission model modern moment money month more morning most mother mouth move movement movie much music must myself name
        nation national natural nature near nearly necessary need network never new news newspaper next nice night none nor north note
        nothing notice now number occur off offer office officer official often oil okay old once onto open operation opportunity option
        order organization other others our out outside over own owner page pain painting paper parent part participant particular particularly partner
        party pass past patient pattern pay peace people per perform performance perhaps period person personal phone physical pick picture piece
        place plan plant play player point police policy political politics poor popular population position positive possible power practice prepare present
        president pressure pretty prevent price private probably problem process produce product production professional professor program project property protect prove provide
        public pull purpose push put quality question quickly quite race radio raise range rate rather reach read ready real reality
        realize really reason receive recent recently recognize record red reduce reflect region relate relationship religious remain remember remove report represent
        republican require research resource respond response responsibility rest result return reveal rich right rise risk road rock role room rule
        run safe same save say scene school science scientist score sea season seat second section security see seek seem sell
        send senior sense series serious serve service set seven several shake share she shoot short shot should shoulder show side
        sign significant similar simple simply since sing single sister sit site situation six size skill skin small smile social society
        soldier some somebody someone something sometimes son song soon sort sound source south southern space speak special specific speech spend
        sport spring staff stage stand standard star start state statement station stay step still stock stop store story strategy street
        strong structure student study stuff style subject success successful such suddenly suffer suggest summer support sure surface system table take
        talk task tax teach teacher team technology television tell ten tend term test than thank that their them themselves then
        theory there these they thing think third this those though thought thousand threat three through throughout throw thus time today
        together tonight too top total tough toward town trade traditional training travel treat treatment tree trial trip trouble true truth
        try turn two type under understand unit until upon use usually value various very victim view violence visit voice vote
        wait walk wall want war watch water way weapon wear week weight well west western what whatever when where whether
        which while white who whole whom whose why wide wife will win wind window wish with within without woman wonder
        word work worker world worry would write writer wrong yard yeah year yes yet young your yourself
        autocorrect keyboard swipe glide typing accuracy context prediction emoji clipboard history paste copy cut selection
        autofill password verification alias privacy toggle custom settings theme light dark haptic feedback gesture flick number
        ultimate guitar acoustic electric chords capo tuning lyrics chorus verse bridge melody rhythm tempo beat album playlist artist
        spotify apple music youtube podcast streaming bluetooth headphones speaker volume shuffle repeat
        artificial intelligence neural model local engine swift swiftui uikit xcode iphone ios ipados macos watchos
        fantastic incredible phenomenal flawless seamless instant smooth responsive effortless accurate intelligent powerful
        typing typed typer spelling spellcheck grammar rewrite casual professional concise friendly summary translate
        yesterday tomorrow tonight weekend holiday birthday anniversary vacation schedule reminder alarm timer notification
        programming software engineer developer frontend backend database server cloud api token request response
        coffee espresso latte matcha smoothie sandwich burrito taco steak salmon avocado mango strawberry blueberry
        basketball football baseball hockey volleyball swimming cycling running hiking camping skiing surfing
        congratulations appreciate apologize definitely separate receive believe achieve tomorrow calendar restaurant environment
        necessary accommodation recommend restaurant definitely occurrence maintenance pronunciation privilege rhythm vacuum
        weird friend piece quiet quite their there they're your you're its it's than then affect effect accept except
        loose lose choose chose weather whether principal principle stationary stationery compliment complement
        """
        return raw
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }()

    /// Word -> log10-like priority score (higher = more frequent, range ~1.0 ... 10.0)
    public static let wordFrequencies: [String: Double] = {
        var dict: [String: Double] = [:]
        dict.reserveCapacity(frequencyOrderedWords.count + 200)
        let total = Double(max(1, frequencyOrderedWords.count))
        for (idx, word) in frequencyOrderedWords.enumerated() {
            if dict[word] == nil {
                // Smooth Zipf-inspired score: top words ~10.0, rank 100 ~7.5, rank 1000 ~4.8
                let rank = Double(idx + 1)
                let score = 10.0 - 2.3 * log10(rank)
                dict[word] = max(1.0, score)
            }
        }
        return dict
    }()

    /// Automatic smart contractions (also preserves capitalization at call site).
    /// Only spellings that aren't words on their own belong here: "ill", "were", "well", "its" and
    /// friends are real words, so their contractions are offered by `contractionAlternatives(for:)`
    /// instead of being forced. "cant", "wont" and "id" stay because the plain words are rare in typing.
    public static let contractions: [String: String] = [
        "im": "I'm",
        "shouldve": "should've",
        "couldve": "could've",
        "wouldve": "would've",
        "mustve": "must've",
        "mightve": "might've",
        "shoulda": "should've",
        "itll": "it'll",
        "thatll": "that'll",
        "whod": "who'd",
        "ive": "I've",
        "id": "I'd",
        "dont": "don't",
        "doesnt": "doesn't",
        "didnt": "didn't",
        "cant": "can't",
        "wont": "won't",
        "wouldnt": "wouldn't",
        "couldnt": "couldn't",
        "shouldnt": "shouldn't",
        "isnt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "werent": "weren't",
        "hasnt": "hasn't",
        "havent": "haven't",
        "hadnt": "hadn't",
        "youre": "you're",
        "youve": "you've",
        "youll": "you'll",
        "youd": "you'd",
        "theyre": "they're",
        "theyve": "they've",
        "theyll": "they'll",
        "theyd": "they'd",
        "weve": "we've",
        "hes": "he's",
        "shes": "she's",
        "thats": "that's",
        "theres": "there's",
        "heres": "here's",
        "whats": "what's",
        "whos": "who's",
        "wheres": "where's",
        "whens": "when's",
        "hows": "how's",
        "aint": "ain't",
        "yall": "y'all",
        "oclock": "o'clock",
        "maam": "ma'am",
        "i": "I"
    ]

    /// Real words that are one apostrophe away from a contraction. Both readings are valid English
    /// ("I feel ill" / "I'll go", "on your right" / "you're right"), so these are suggestions only.
    public static let realWordContractions: [String: [String]] = [
        "ill": ["I'll"],
        "lets": ["let's"],
        "were": ["we're"],
        "well": ["we'll"],
        "wed": ["we'd"],
        "hell": ["he'll"],
        "hed": ["he'd"],
        "shell": ["she'll"],
        "shed": ["she'd"],
        "its": ["it's"],
        "your": ["you're"],
        "whose": ["who's"],
        "i'll": ["ill"],
        "let's": ["lets"],
        "we're": ["were"],
        "we'll": ["well"],
        "we'd": ["wed"],
        "he'll": ["hell"],
        "she'll": ["shell"],
        "it's": ["its"],
        "you're": ["your"],
        "who's": ["whose"]
    ]

    /// The other spelling(s) of a word that differs from a real word only by an apostrophe, cased to
    /// match what was typed ("Its" -> ["It's"], "ill" -> ["I'll"]). Empty when there's no such pair.
    public static func contractionAlternatives(for word: String) -> [String] {
        let normalized = word.replacingOccurrences(of: "’", with: "'")
        guard let alts = realWordContractions[normalized.lowercased()] else { return [] }
        let isAllCaps = normalized.count > 1 && normalized == normalized.uppercased() && normalized != normalized.lowercased()
        let isCapitalized = normalized.first?.isUppercase == true
        return alts.map { alt in
            if isAllCaps { return alt.uppercased() }
            if isCapitalized, let first = alt.first { return first.uppercased() + alt.dropFirst() }
            return alt
        }
    }

    /// Direct common high-confidence typo overrides (instant O(1) rescue)
    public static let directTypoOverrides: [String: String] = [
        "teh": "the",
        "updste": "update",
        "hte": "the",
        "thw": "the",
        "thr": "the",
        "adn": "and",
        "nad": "and",
        "anf": "and",
        "taht": "that",
        "tath": "that",
        "waht": "what",
        "whta": "what",
        "wiht": "with",
        "wtih": "with",
        "thsi": "this",
        "htis": "this",
        "tihs": "this",
        "jsut": "just",
        "juts": "just",
        "becuase": "because",
        "becasue": "because",
        "beacuse": "because",
        "becouse": "because",
        "definately": "definitely",
        "definatly": "definitely",
        "defintely": "definitely",
        "definitly": "definitely",
        "seperate": "separate",
        "recieve": "receive",
        "beleive": "believe",
        "acheive": "achieve",
        "tommorow": "tomorrow",
        "tomorow": "tomorrow",
        "tmrw": "tomorrow",
        "untill": "until",
        "occured": "occurred",
        "wierd": "weird",
        "freind": "friend",
        "frends": "friends",
        "thier": "their",
        "peopel": "people",
        "poeple": "people",
        "peple": "people",
        "realy": "really",
        "relly": "really",
        "raelly": "really",
        "probaly": "probably",
        "probaby": "probably",
        "prolly": "probably",
        "acutally": "actually",
        "actully": "actually",
        "actualy": "actually",
        "basicly": "basically",
        "literaly": "literally",
        "honestlyy": "honestly",
        "seriosly": "seriously",
        "amzing": "amazing",
        "amazng": "amazing",
        "amszing": "amazing",
        "awesme": "awesome",
        "awseome": "awesome",
        "helo": "hello",
        "helllo": "hello",
        "hellp": "hello",
        "thnaks": "thanks",
        "thanx": "thanks",
        "thansk": "thanks",
        "plase": "please",
        "pleae": "please",
        "plese": "please",
        "sory": "sorry",
        "srry": "sorry",
        "godo": "good",
        "goood": "good",
        "gret": "great",
        "graet": "great",
        "kwno": "know",
        "knwo": "know",
        "konw": "know",
        "thnk": "think",
        "thnik": "think",
        "thijnk": "think",
        "abotu": "about",
        "abuot": "about",
        "baout": "about",
        "woudl": "would",
        "wuold": "would",
        "coudl": "could",
        "cuold": "could",
        "shoudl": "should",
        "shuold": "should",
        "yuo": "you",
        "yoru": "your",
        "yuor": "your",
        "form": "from",
        "fom": "from",
        "frim": "from",
        "hav": "have",
        "hvae": "have",
        "ahve": "have",
        "tiem": "time",
        "tme": "time",
        "wrok": "work",
        "wokr": "work",
        "mkae": "make",
        "maek": "make",
        "liek": "like",
        "lkie": "like",
        "lke": "like",
        "lvoe": "love",
        "loev": "love",
        "wnat": "want",
        "watn": "want",
        "nedd": "need",
        "nede": "need",
        "fomputer": "computer",
        "compuer": "computer",
        "keybaord": "keyboard",
        "keybord": "keyboard",
        "keyboad": "keyboard",
        "iphoen": "iPhone",
        "ihpone": "iPhone",
        "iphne": "iPhone",
        "mesage": "message",
        "messge": "message",
        "emial": "email",
        "eamil": "email",
        "passwrod": "password",
        "pasword": "password",
        "autocrrect": "autocorrect",
        "autocorect": "autocorrect",
        "gituar": "guitar",
        "guiter": "guitar",
        "musci": "music",
        "muisc": "music",
        "chrod": "chord",
        "chrods": "chords",
        "resturant": "restaurant",
        "restaraunt": "restaurant",
        "enviroment": "environment",
        "goverment": "government",
        "calender": "calendar",
        "neccessary": "necessary",
        "necesary": "necessary",
        "recomend": "recommend",
        "reccomend": "recommend",
        "buisness": "business",
        "busines": "business",
        "excersize": "exercise",
        "priviledge": "privilege",
        "rythm": "rhythm",
        "vaccum": "vacuum",
        "alot": "a lot",
        "inthe": "in the",
        "ofthe": "of the",
        "tothe": "to the",
        "onthe": "on the",
        "atthe": "at the",
        "forthe": "for the",
        "andthe": "and the",
        "thankyou": "thank you",
        "ofcourse": "of course",
        "infront": "in front",
        "aswell": "as well",
        "eachother": "each other",
        "nevermind": "never mind",
        "highschool": "high school",
        "rightnow": "right now",
        "goodmorning": "good morning",
        "goodnight": "good night",
        "howare": "how are",
        "whatsup": "what's up",
        "iam": "I am",
        "youare": "you are",
        "weare": "we are",
        "theyare": "they are"
    ]

    /// High-signal English bigram probabilities: previousWord -> [(nextWord, boost)]
    public static let bigrams: [String: [(String, Double)]] = [
        "i": [("am", 3.2), ("think", 2.9), ("want", 2.9), ("need", 2.8), ("have", 2.8), ("know", 2.8), ("love", 2.7), ("can", 2.7), ("will", 2.6), ("was", 2.6), ("don't", 2.7), ("just", 2.5), ("really", 2.5), ("like", 2.5), ("feel", 2.4), ("hope", 2.4), ("got", 2.3)],
        "i'm": [("going", 3.1), ("not", 2.9), ("so", 2.8), ("just", 2.7), ("really", 2.7), ("sorry", 2.6), ("on", 2.5), ("in", 2.5), ("good", 2.4), ("trying", 2.4), ("here", 2.3), ("ready", 2.3), ("thinking", 2.2)],
        "you": [("are", 3.1), ("can", 2.8), ("know", 2.8), ("want", 2.8), ("have", 2.7), ("think", 2.6), ("need", 2.6), ("don't", 2.6), ("should", 2.5), ("got", 2.4), ("going", 2.3), ("like", 2.3), ("doing", 2.3)],
        "you're": [("welcome", 3.0), ("right", 2.8), ("so", 2.7), ("the", 2.6), ("not", 2.6), ("going", 2.5), ("amazing", 2.4), ("good", 2.4)],
        "we": [("are", 3.1), ("can", 2.8), ("have", 2.7), ("need", 2.7), ("should", 2.6), ("will", 2.6), ("were", 2.5), ("went", 2.4), ("got", 2.3)],
        "they": [("are", 3.1), ("have", 2.7), ("were", 2.7), ("can", 2.6), ("will", 2.5), ("don't", 2.5), ("want", 2.4), ("said", 2.4)],
        "he": [("is", 3.1), ("was", 3.0), ("said", 2.7), ("has", 2.6), ("can", 2.5), ("will", 2.5), ("didn't", 2.4)],
        "she": [("is", 3.1), ("was", 3.0), ("said", 2.7), ("has", 2.6), ("can", 2.5), ("will", 2.5), ("didn't", 2.4)],
        "it": [("is", 3.2), ("was", 3.0), ("will", 2.6), ("would", 2.6), ("works", 2.5), ("looks", 2.5), ("feels", 2.5), ("makes", 2.5), ("seems", 2.4), ("needs", 2.4), ("should", 2.4)],
        "this": [("is", 3.3), ("was", 2.8), ("one", 2.7), ("app", 2.6), ("keyboard", 2.5), ("week", 2.4), ("morning", 2.4), ("time", 2.4), ("way", 2.4)],
        "that": [("is", 3.1), ("was", 2.9), ("would", 2.7), ("makes", 2.6), ("sounds", 2.6), ("looks", 2.5), ("way", 2.4), ("one", 2.4)],
        "that's": [("so", 2.9), ("awesome", 2.8), ("great", 2.8), ("true", 2.7), ("why", 2.7), ("what", 2.6), ("not", 2.6), ("really", 2.5), ("crazy", 2.4), ("amazing", 2.4)],
        "in": [("the", 3.5), ("a", 2.9), ("my", 2.7), ("this", 2.6), ("front", 2.4), ("case", 2.4), ("fact", 2.3), ("time", 2.3), ("general", 2.2)],
        "on": [("the", 3.4), ("my", 2.9), ("a", 2.7), ("time", 2.6), ("it", 2.5), ("your", 2.5), ("top", 2.4), ("this", 2.4)],
        "to": [("the", 3.2), ("be", 3.1), ("do", 2.9), ("go", 2.9), ("get", 2.9), ("make", 2.8), ("see", 2.8), ("have", 2.7), ("know", 2.7), ("me", 2.6), ("you", 2.6), ("work", 2.5), ("play", 2.4), ("use", 2.4), ("help", 2.4), ("find", 2.4)],
        "for": [("the", 3.3), ("me", 2.8), ("you", 2.8), ("a", 2.8), ("sure", 2.7), ("example", 2.6), ("now", 2.5), ("this", 2.5), ("my", 2.4)],
        "of": [("the", 3.5), ("course", 2.9), ("my", 2.7), ("this", 2.6), ("a", 2.6), ("them", 2.5), ("us", 2.4), ("all", 2.4), ("time", 2.3)],
        "with": [("the", 3.2), ("you", 2.9), ("me", 2.8), ("my", 2.7), ("a", 2.7), ("this", 2.6), ("no", 2.4), ("that", 2.4)],
        "at": [("the", 3.3), ("home", 2.8), ("work", 2.8), ("least", 2.7), ("all", 2.6), ("this", 2.5), ("night", 2.4)],
        "going": [("to", 3.6), ("on", 2.6), ("out", 2.5), ("home", 2.5), ("back", 2.4)],
        "want": [("to", 3.6), ("you", 2.6), ("some", 2.4), ("a", 2.4), ("this", 2.4), ("that", 2.4)],
        "need": [("to", 3.6), ("a", 2.7), ("some", 2.5), ("help", 2.5), ("you", 2.4), ("this", 2.4)],
        "have": [("to", 3.3), ("a", 3.1), ("you", 2.7), ("been", 2.7), ("any", 2.5), ("some", 2.5), ("the", 2.5), ("no", 2.4)],
        "don't": [("know", 3.2), ("think", 3.0), ("want", 2.9), ("have", 2.8), ("worry", 2.8), ("care", 2.6), ("like", 2.6), ("forget", 2.6), ("even", 2.5), ("mind", 2.5)],
        "can": [("you", 3.2), ("i", 3.0), ("we", 2.8), ("be", 2.7), ("do", 2.6), ("get", 2.6), ("make", 2.5), ("help", 2.5), ("see", 2.4)],
        "can't": [("wait", 3.1), ("believe", 2.9), ("even", 2.7), ("find", 2.6), ("do", 2.6), ("stop", 2.5), ("help", 2.5), ("remember", 2.4)],
        "how": [("are", 3.3), ("much", 2.9), ("many", 2.8), ("long", 2.8), ("do", 2.8), ("about", 2.7), ("is", 2.7), ("was", 2.6), ("to", 2.6), ("did", 2.5)],
        "what": [("are", 3.1), ("is", 3.1), ("do", 3.0), ("a", 2.8), ("about", 2.8), ("time", 2.7), ("did", 2.6), ("happened", 2.5), ("else", 2.4)],
        "where": [("are", 3.2), ("is", 3.1), ("do", 2.8), ("did", 2.7), ("we", 2.5), ("you", 2.5)],
        "when": [("are", 2.9), ("is", 2.9), ("you", 2.9), ("i", 2.8), ("we", 2.7), ("it", 2.7), ("did", 2.6)],
        "are": [("you", 3.4), ("we", 2.9), ("they", 2.7), ("the", 2.6), ("so", 2.6), ("not", 2.5), ("going", 2.5), ("doing", 2.4)],
        "is": [("a", 3.1), ("the", 3.1), ("so", 2.9), ("really", 2.8), ("not", 2.8), ("it", 2.7), ("this", 2.7), ("that", 2.7), ("going", 2.6), ("amazing", 2.5), ("great", 2.5), ("good", 2.5)],
        "was": [("a", 3.0), ("the", 2.9), ("so", 2.8), ("just", 2.8), ("not", 2.7), ("really", 2.7), ("going", 2.6), ("thinking", 2.5)],
        "thank": [("you", 3.8), ("god", 2.5)],
        "thanks": [("so", 3.0), ("for", 3.0), ("a", 2.8), ("again", 2.6)],
        "good": [("morning", 3.2), ("night", 3.1), ("luck", 2.9), ("job", 2.8), ("idea", 2.8), ("point", 2.7), ("time", 2.6), ("news", 2.5), ("to", 2.5)],
        "sounds": [("good", 3.4), ("great", 3.2), ("like", 3.1), ("amazing", 2.8), ("awesome", 2.7)],
        "looks": [("good", 3.2), ("great", 3.1), ("like", 3.2), ("amazing", 2.8), ("awesome", 2.7)],
        "let": [("me", 3.5), ("us", 2.9), ("it", 2.6), ("them", 2.5), ("him", 2.4), ("her", 2.4)],
        "let's": [("go", 3.2), ("do", 3.0), ("see", 2.9), ("get", 2.8), ("make", 2.7), ("try", 2.6), ("meet", 2.5)],
        "see": [("you", 3.5), ("if", 2.8), ("what", 2.7), ("how", 2.6), ("the", 2.6), ("it", 2.5)],
        "my": [("phone", 2.7), ("iphone", 2.7), ("way", 2.7), ("friend", 2.6), ("house", 2.5), ("car", 2.5), ("life", 2.5), ("mind", 2.5), ("bad", 2.5), ("favorite", 2.5)],
        "your": [("phone", 2.6), ("time", 2.6), ("eyes", 2.6), ("life", 2.5), ("day", 2.5), ("name", 2.5), ("email", 2.5)],
        "close": [("my", 2.8), ("your", 2.8), ("to", 2.8), ("the", 2.7)],
        "so": [("good", 2.9), ("much", 3.0), ("many", 2.8), ("happy", 2.7), ("excited", 2.7), ("sorry", 2.7), ("funny", 2.6), ("cool", 2.6), ("great", 2.6), ("far", 2.5)],
        "really": [("good", 2.9), ("great", 2.8), ("nice", 2.7), ("cool", 2.7), ("want", 2.7), ("need", 2.7), ("like", 2.7), ("appreciate", 2.6), ("happy", 2.5)],
        "make": [("sure", 3.2), ("it", 2.9), ("a", 2.9), ("sense", 2.8), ("me", 2.6), ("the", 2.6)],
        "a": [("lot", 3.1), ("good", 2.8), ("great", 2.8), ("little", 2.8), ("few", 2.8), ("new", 2.7), ("big", 2.6), ("bit", 2.6), ("really", 2.5)],
        "no": [("problem", 3.2), ("way", 3.1), ("worries", 3.0), ("one", 2.8), ("idea", 2.7), ("more", 2.6)],
        "right": [("now", 3.4), ("here", 2.9), ("there", 2.8), ("away", 2.7), ("back", 2.6)],
        "just": [("wanted", 2.9), ("got", 2.9), ("a", 2.8), ("let", 2.7), ("like", 2.7), ("in", 2.6), ("now", 2.6), ("made", 2.5)],
        "not": [("sure", 3.0), ("even", 2.8), ("really", 2.8), ("a", 2.7), ("at", 2.6), ("going", 2.6), ("funny", 2.5)],
        "very": [("good", 2.9), ("much", 2.9), ("nice", 2.8), ("cool", 2.7), ("happy", 2.6), ("well", 2.6)],
        "please": [("let", 2.8), ("send", 2.7), ("check", 2.6), ("help", 2.6), ("make", 2.5)],
        "happy": [("birthday", 3.4), ("to", 2.8), ("new", 2.6), ("for", 2.6)],
        "on my": [("way", 3.8)],
        "want to": [("go", 3.2), ("see", 2.9), ("make", 2.9), ("do", 2.9), ("get", 2.8), ("be", 2.8), ("know", 2.7), ("play", 2.6)],
        "going to": [("be", 3.3), ("go", 2.9), ("do", 2.9), ("get", 2.8), ("have", 2.8), ("make", 2.7), ("see", 2.6)],
        "how are": [("you", 3.8), ("things", 2.8), ("we", 2.6)],
        "thank you": [("so", 3.4), ("for", 3.1), ("very", 2.8)],
        "this is": [("so", 3.1), ("amazing", 3.0), ("awesome", 2.9), ("great", 2.9), ("a", 2.9), ("the", 2.9), ("really", 2.8), ("insane", 2.6), ("wild", 2.5)],
        "i can": [("close", 2.7), ("do", 2.9), ("see", 2.8), ("help", 2.8), ("get", 2.7), ("make", 2.7)],
        "close my": [("eyes", 3.8)],
        "close your": [("eyes", 3.8)],
        "let me": [("know", 3.9), ("see", 3.2), ("check", 3.1), ("think", 2.9), ("get", 2.8), ("go", 2.7), ("ask", 2.6), ("help", 2.5)],
        "see you": [("later", 3.6), ("soon", 3.4), ("tomorrow", 3.3), ("there", 3.1), ("then", 2.9), ("tonight", 2.9), ("guys", 2.6)],
        "are you": [("doing", 3.5), ("going", 3.3), ("okay", 3.2), ("sure", 3.1), ("free", 3.0), ("coming", 3.0), ("still", 2.9), ("up", 2.8), ("home", 2.7), ("ok", 2.7), ("busy", 2.6), ("there", 2.6)],
        "can you": [("send", 3.3), ("help", 3.2), ("please", 3.1), ("call", 3.0), ("get", 3.0), ("pick", 2.9), ("tell", 2.8), ("check", 2.8), ("do", 2.7), ("text", 2.7), ("bring", 2.6), ("come", 2.6)],
        "do you": [("want", 3.6), ("know", 3.4), ("have", 3.2), ("think", 3.1), ("need", 2.9), ("like", 2.8), ("mean", 2.7)],
        "i love": [("you", 3.8), ("it", 3.3), ("that", 3.1), ("this", 2.9), ("the", 2.4)],
        "i don't": [("know", 3.8), ("think", 3.4), ("want", 3.2), ("have", 3.0), ("care", 2.9), ("like", 2.7), ("need", 2.6)],
        "i want": [("to", 3.8), ("you", 2.9), ("it", 2.6)],
        "i need": [("to", 3.8), ("you", 2.8), ("a", 2.7), ("help", 2.6)],
        "i think": [("so", 3.4), ("it's", 3.2), ("i", 3.1), ("that", 3.0), ("you", 2.9), ("we", 2.8)],
        "i have": [("to", 3.6), ("a", 3.2), ("been", 3.0), ("no", 2.8), ("the", 2.6)],
        "i was": [("just", 3.3), ("going", 3.2), ("thinking", 3.1), ("like", 2.8), ("so", 2.7)],
        "i will": [("be", 3.6), ("let", 3.0), ("send", 2.9), ("call", 2.8), ("do", 2.7)],
        "i'll": [("be", 3.5), ("let", 3.1), ("see", 3.0), ("send", 2.9), ("call", 2.9), ("text", 2.8), ("check", 2.7), ("do", 2.6)],
        "i'll be": [("there", 3.8), ("home", 3.3), ("back", 3.2), ("ready", 3.0), ("late", 2.9), ("fine", 2.8)],
        "i'm going": [("to", 3.9), ("home", 3.0), ("out", 2.7)],
        "i'm so": [("sorry", 3.6), ("happy", 3.2), ("tired", 3.1), ("excited", 3.0), ("proud", 2.8)],
        "on the": [("way", 3.4), ("other", 3.0), ("phone", 2.9), ("road", 2.6)],
        "in the": [("morning", 3.3), ("car", 2.9), ("same", 2.8), ("middle", 2.7), ("future", 2.6)],
        "at the": [("same", 3.2), ("end", 3.1), ("moment", 3.0), ("store", 2.9), ("gym", 2.6)],
        "what are": [("you", 3.9), ("we", 3.2), ("they", 2.9)],
        "what do": [("you", 3.9), ("we", 3.0), ("i", 2.8)],
        "what is": [("it", 3.3), ("the", 3.2), ("that", 3.0), ("this", 2.9), ("your", 2.8)],
        "where are": [("you", 3.9), ("we", 3.1), ("they", 2.9)],
        "how was": [("your", 3.5), ("it", 3.3), ("the", 3.0), ("work", 2.9)],
        "how is": [("it", 3.3), ("your", 3.2), ("everything", 3.0), ("the", 2.8)],
        "how about": [("you", 3.4), ("we", 3.0), ("tomorrow", 2.8)],
        "thanks for": [("the", 3.4), ("letting", 3.2), ("your", 3.0), ("everything", 2.9), ("coming", 2.8)],
        "talk to": [("you", 3.9), ("him", 2.8), ("her", 2.8)],
        "to you": [("later", 3.2), ("soon", 3.0), ("tomorrow", 2.8)],
        "be there": [("in", 3.4), ("soon", 3.3), ("at", 3.0)],
        "have a": [("good", 3.7), ("great", 3.5), ("nice", 3.0), ("question", 2.8)],
        "a good": [("day", 3.4), ("time", 3.3), ("night", 3.1), ("one", 3.0), ("idea", 2.9)],
        "good morning": [("everyone", 2.6)],
        "sounds good": [("to", 2.9)],
        "let's go": [("to", 3.0), ("get", 2.9)],
        "need to": [("be", 3.0), ("get", 3.2), ("go", 3.0), ("talk", 2.9), ("do", 2.9), ("know", 2.8), ("make", 2.7)],
        "have to": [("go", 3.3), ("be", 3.1), ("do", 3.0), ("get", 2.9), ("work", 2.8)],
        "got to": [("go", 3.3), ("get", 2.9), ("be", 2.8)],
        "how much": [("is", 3.3), ("do", 3.0), ("does", 2.9)],
        "what time": [("is", 3.4), ("do", 3.2), ("are", 3.0), ("does", 2.8)],
        "you want": [("to", 3.8), ("me", 3.2)],
        "if you": [("want", 3.4), ("need", 3.2), ("can", 3.0), ("have", 2.9), ("are", 2.8)],
        "let you": [("know", 3.9)],
        "me know": [("if", 3.6), ("when", 3.4), ("what", 3.2)],
        "you know": [("what", 3.2), ("i", 2.8), ("that", 2.7)],
        "miss you": [("so", 3.0), ("too", 3.0)],
        "love you": [("too", 3.6), ("so", 3.0)],
        "it was": [("so", 3.4), ("a", 3.2), ("good", 3.0), ("great", 2.9), ("nice", 2.8), ("fun", 2.8)],
        "it's not": [("a", 2.9), ("that", 2.9), ("my", 2.7)],
        "i just": [("got", 3.3), ("wanted", 3.1), ("saw", 2.9), ("need", 2.8)],
        "just got": [("home", 3.5), ("back", 3.3), ("here", 3.0), ("off", 2.9)],
        "i can't": [("wait", 3.6), ("believe", 3.3), ("do", 2.8), ("find", 2.7)],
        "can't wait": [("to", 3.8)],
        "on your": [("way", 3.4)],
        "are we": [("still", 3.1), ("going", 3.0), ("doing", 2.9)]
    ]

    /// Retroactive contextual homophone & grammar repairs: (prev, curr) -> (fixedPrev, fixedCurr)
    public static let contextualPairRepairs: [String: (String, String)] = [
        "want too": ("want", "to"),
        "going too": ("going", "to"),
        "need too": ("need", "to"),
        "have too": ("have", "to"),
        "trying too": ("trying", "to"),
        "able too": ("able", "to"),
        "like too": ("like", "to"),
        "love too": ("love", "to"),
        "their is": ("there", "is"),
        "their are": ("there", "are"),
        "their was": ("there", "was"),
        "their were": ("there", "were"),
        "your welcome": ("you're", "welcome"),
        "your the": ("you're", "the"),
        "you're house": ("your", "house"),
        "you're phone": ("your", "phone"),
        "you're car": ("your", "car"),
        "you're name": ("your", "name"),
        "you're email": ("your", "email"),
        "there house": ("their", "house"),
        "there car": ("their", "car"),
        "there phone": ("their", "phone"),
        "they're house": ("their", "house"),
        "its a": ("it's", "a"),
        "its the": ("it's", "the"),
        "its so": ("it's", "so"),
        "its not": ("it's", "not"),
        "its really": ("it's", "really"),
        "its going": ("it's", "going"),
        "a apple": ("an", "apple"),
        "a iphone": ("an", "iPhone"),
        "a email": ("an", "email"),
        "a hour": ("an", "hour"),
        "a awesome": ("an", "awesome"),
        "a amazing": ("an", "amazing"),
        "in teh": ("in", "the"),
        "on teh": ("on", "the"),
        "to teh": ("to", "the"),
        "of teh": ("of", "the"),
        "for teh": ("for", "the"),
        "and teh": ("and", "the"),
        "would of": ("would", "have"),
        "could of": ("could", "have"),
        "should of": ("should", "have"),
        // "ill"/"lets" are real words alone, but not before these.
        "ill be": ("I'll", "be"),
        "ill do": ("I'll", "do"),
        "ill try": ("I'll", "try"),
        "ill call": ("I'll", "call"),
        "ill send": ("I'll", "send"),
        "ill text": ("I'll", "text"),
        "ill check": ("I'll", "check"),
        "ill let": ("I'll", "let"),
        "ill have": ("I'll", "have"),
        "lets go": ("let's", "go"),
        "lets see": ("let's", "see"),
        "lets do": ("let's", "do"),
        "lets get": ("let's", "get"),
        "lets try": ("let's", "try")
    ]

    /// Pairs where both readings are valid English ("on your right" / "you're right"): offer the
    /// repair as a suggestion, never apply it on its own.
    public static let contextualPairSuggestions: [String: (String, String)] = [
        "your right": ("you're", "right"),
        "your wrong": ("you're", "wrong"),
        "were going": ("we're", "going"),
        "well be": ("we'll", "be")
    ]
}
