import XCTest
@testable import KeyFlowEngine

final class KeyFlowEngineTests: XCTestCase {

    private var testDefaults: UserDefaults!
    private var settings: KeyFlowSettings!
    private var autocorrect: SpatialAutocorrectEngine!
    private var swipeEngine: SwipeTypingEngine!

    override func setUp() {
        super.setUp()
        let suiteName = "com.keyflow.tests.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
        settings = KeyFlowSettings()
        BigramStore.shared.ensureLoaded()
        autocorrect = SpatialAutocorrectEngine(defaults: testDefaults)
        swipeEngine = SwipeTypingEngine()
    }

    override func tearDown() {
        testDefaults = nil
        super.tearDown()
    }

    // MARK: - 1. Eyes-Closed Spatial + Contextual Autocorrect

    func testExplicitTrustBeatsContractionsAndPairRepairsAcrossReloads() {
        autocorrect.learnTrustedWord("dont")
        autocorrect.learnTrustedWord("teh")
        let fresh = SpatialAutocorrectEngine(defaults: testDefaults)
        XCTAssertNil(fresh.bestAutocorrection(for: "Dont", settings: settings))
        XCTAssertNil(fresh.checkRetroactiveRepair(previousWord: "in", currentWord: "teh", settings: settings))
        fresh.forgetLearnedWord("dont")
        XCTAssertNotNil(fresh.bestAutocorrection(for: "dont", settings: settings))
        fresh.recordRejectedCorrection(typed: "teh", rejectedCorrection: "the")
        fresh.forgetLearnedWord("teh")
        XCTAssertNil(fresh.checkRetroactiveRepair(previousWord: "in", currentWord: "teh", settings: settings))
    }

    func testAutocorrectionInsideOpeningPunctuation() {
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "(Teh", settings: settings), "(The")
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "“updste", settings: settings), "“update")
        XCTAssertNil(autocorrect.bestAutocorrection(for: "(@teh", settings: settings))
        autocorrect.recordRejectedCorrection(typed: "(Teh", rejectedCorrection: "(The")
        XCTAssertNil(autocorrect.bestAutocorrection(for: "(Teh", settings: settings))
        XCTAssertNil(autocorrect.bestAutocorrection(for: "thee", settings: settings))
    }

    func testTextStylesRoundTripWithoutDamagingEmojiOrSpacing() {
        let source = "Az h  café\n1️⃣ 👩🏽‍💻"
        for style in SmartFormatter.Style.allCases where style != .plain {
            let styled = style.apply(to: source)
            XCTAssertNotEqual(styled, source)
            XCTAssertEqual(style.apply(to: styled), styled)
            XCTAssertEqual(SmartFormatter.Style.plain.apply(to: styled), source)
        }
        XCTAssertEqual(SmartFormatter.Style.italic.apply(to: SmartFormatter.Style.bold.apply(to: "Az")), "𝘈𝘻")
    }

    func testEyesClosedSpatialAndTranspositionAutocorrect() {
        let cases: [(typed: String, expected: String)] = [
            ("teh", "the"),
            ("thjs", "this"),
            ("amszing", "amazing"),
            ("keybaord", "keyboard"),
            ("fomputer", "computer"),
            ("becuase", "because"),
            ("definately", "definitely"),
            ("helllo", "hello"),
            ("helo", "hello"),
            ("im", "I'm"),
            ("dont", "don't"),
            ("youre", "you're"),
            ("cant", "can't"),
            ("inthe", "in the"),
            ("thankyou", "thank you")
        ]

        for (typed, expected) in cases {
            let result = autocorrect.bestAutocorrection(for: typed, previousWords: [], settings: settings)
            XCTAssertEqual(result, expected, "Expected '\(typed)' to autocorrect to '\(expected)', got '\(String(describing: result))'")
        }
    }

    func testSpatialTouchProximityResolvesAmbiguousTap() {
        // User meant "good" but accidentally tapped near 'f' (just left of 'g') -> "food" vs "good"
        // Give exact touch point very close to 'g' center (between f and g, closer to g) + context "sounds"
        let gCenter = AppleKeyboardLayout.normalizedQWERTYCenters["g"]!
        let oCenter = AppleKeyboardLayout.normalizedQWERTYCenters["o"]!
        let dCenter = AppleKeyboardLayout.normalizedQWERTYCenters["d"]!

        let touches = [
            TouchSample(character: "f", normalizedPoint: CGPoint(x: gCenter.x - 0.015, y: gCenter.y)),
            TouchSample(character: "o", normalizedPoint: oCenter),
            TouchSample(character: "o", normalizedPoint: oCenter),
            TouchSample(character: "d", normalizedPoint: dCenter)
        ]

        let result = autocorrect.bestAutocorrection(
            for: "food",
            touchSamples: touches,
            previousWords: ["sounds"],
            settings: settings
        )
        XCTAssertEqual(result, "good", "Spatial touch near 'g' + context 'sounds' should pick 'good'")
    }

    func testRetroactiveContextualPairRepair() {
        let repair1 = autocorrect.checkRetroactiveRepair(previousWord: "want", currentWord: "too", settings: settings)
        XCTAssertEqual(repair1?.fixedPrevious, "want")
        XCTAssertEqual(repair1?.fixedCurrent, "to")

        let repair2 = autocorrect.checkRetroactiveRepair(previousWord: "Your", currentWord: "welcome", settings: settings)
        XCTAssertEqual(repair2?.fixedPrevious, "You're")
        XCTAssertEqual(repair2?.fixedCurrent, "welcome")

        let repair3 = autocorrect.checkRetroactiveRepair(previousWord: "their", currentWord: "is", settings: settings)
        XCTAssertEqual(repair3?.fixedPrevious, "there")
        XCTAssertEqual(repair3?.fixedCurrent, "is")
    }

    func testUndoRejectionMemoryPreventsRepeatedForcing() {
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "teh", settings: settings), "the")
        autocorrect.recordRejectedCorrection(typed: "teh", rejectedCorrection: "the")
        XCTAssertNotEqual(autocorrect.bestAutocorrection(for: "teh", settings: settings), "the")
    }

    func testAutocorrectToggleOffDisablesCorrections() {
        settings.autocorrectEnabled = false
        XCTAssertNil(autocorrect.bestAutocorrection(for: "teh", settings: settings))
        XCTAssertNil(autocorrect.bestAutocorrection(for: "keybaord", settings: settings))
    }

    // MARK: - 2. Swipe / Glide Typing Engine

    func testSwipeTypingDecodesNoisyFingerPaths() {
        let wordsToTest = ["hello", "guitar", "music", "keyboard", "amazing", "coffee", "awesome", "people"]
        for target in wordsToTest {
            let ideal = swipeEngine.idealPath(for: target)
            // Add realistic human finger jitter (~±0.012 normalized units)
            let noisy = ideal.enumerated().map { idx, pt in
                let jx: CGFloat = (idx % 2 == 0) ? 0.010 : -0.011
                let jy: CGFloat = (idx % 3 == 0) ? -0.009 : 0.010
                return CGPoint(x: max(0, min(1, pt.x + jx)), y: max(0, min(1, pt.y + jy)))
            }
            let decoded = swipeEngine.decodeSwipe(normalizedPoints: noisy, previousWords: [], settings: settings)
            XCTAssertTrue(
                decoded.prefix(2).contains(where: { $0.word == target }),
                "Expected swipe for '\(target)' in top 2 candidates, got: \(decoded.map(\.word))"
            )
        }
    }

    // MARK: - 3. Flick-to-Number vs Swipe Disambiguation (Zero Interference)

    func testPullDownFlickOnTopRowYieldsNumberWithoutInterferingWithSwipe() {
        let qKey = KeyDefinition(id: "k_q", kind: .character("q"), primaryLabel: "q", flickSecondary: "1", row: 0)
        settings.flickNumberDirection = .pullDown
        let keySize = CGSize(width: 33, height: 42)

        // Slightly wobbly pull down that drifts toward the key below (where a swipe would start)
        let wobble = [CGPoint(x: 20, y: 20), CGPoint(x: 26, y: 30), CGPoint(x: 31, y: 44), CGPoint(x: 34, y: 62)]
        XCTAssertEqual(
            SwipeTypingEngine.classifyGesture(rawPointsInView: wobble, startKey: qKey, keySize: keySize, rowPitch: 54, settings: settings),
            .flickNumber("1"),
            "A downward flick that wanders a little must still be a number, never a swipe"
        )

        // Early in the gesture (still small) it must not be classified as a swipe
        XCTAssertEqual(
            SwipeTypingEngine.classifyGesture(rawPointsInView: [CGPoint(x: 20, y: 20), CGPoint(x: 24, y: 32)], startKey: qKey, keySize: keySize, rowPitch: 54, settings: settings),
            .tap
        )

        // Straight pull down 32pt -> MUST be flickNumber("1")
        let pullPoints = [CGPoint(x: 20, y: 20), CGPoint(x: 22, y: 36), CGPoint(x: 23, y: 54)]
        XCTAssertEqual(
            SwipeTypingEngine.classifyGesture(rawPointsInView: pullPoints, startKey: qKey, keySize: keySize, rowPitch: 54, settings: settings),
            .flickNumber("1")
        )

        // Horizontal/diagonal glide across multiple keys (e.g., swiping "quick") -> MUST be .swipe!
        let swipePoints = [CGPoint(x: 20, y: 20), CGPoint(x: 180, y: 28), CGPoint(x: 240, y: 35), CGPoint(x: 140, y: 120)]
        XCTAssertEqual(
            SwipeTypingEngine.classifyGesture(rawPointsInView: swipePoints, startKey: qKey, keySize: keySize, rowPitch: 54, settings: settings),
            .swipe
        )
    }

    func testLiftUpFlickOnTopRowYieldsNumberAndNeverCollidesWithSwipe() {
        let pKey = KeyDefinition(id: "k_p", kind: .character("p"), primaryLabel: "p", flickSecondary: "0", row: 0)
        settings.flickNumberDirection = .liftUp
        let keySize = CGSize(width: 33, height: 42)

        // Lift up 30pt above top row -> MUST be flickNumber("0")
        let liftPoints = [CGPoint(x: 340, y: 20), CGPoint(x: 342, y: 4), CGPoint(x: 338, y: -12)]
        XCTAssertEqual(
            SwipeTypingEngine.classifyGesture(rawPointsInView: liftPoints, startKey: pKey, keySize: keySize, rowPitch: 54, settings: settings),
            .flickNumber("0")
        )

        // Pulling down when mode is liftUp -> NOT flickNumber
        let downPoints = [CGPoint(x: 340, y: 20), CGPoint(x: 340, y: 55)]
        XCTAssertNotEqual(
            SwipeTypingEngine.classifyGesture(rawPointsInView: downPoints, startKey: pKey, keySize: keySize, rowPitch: 54, settings: settings),
            .flickNumber("0")
        )
    }

    // MARK: - 4. Emoji Recommendations

    func testEmojiTopBarRecommendations() {
        let emojiEngine = EmojiEngine(defaults: testDefaults)

        let haha = emojiEngine.recommendedEmojis(forWord: "haha")
        XCTAssertEqual(haha.first, "😂", "Typing 'haha' must recommend 😂")

        let elongatedHaha = emojiEngine.recommendedEmojis(forWord: "hahahaha")
        XCTAssertTrue(elongatedHaha.contains("😂"))

        let guitar = emojiEngine.recommendedEmojis(forWord: "guitar")
        XCTAssertTrue(guitar.contains("🎸"))

        let birthday = emojiEngine.recommendedEmojis(forWord: "birthday", previousWord: "happy")
        XCTAssertEqual(birthday.first, "🎂")
    }

    // MARK: - 5. Now Playing Song Cleaner (Ultimate Guitar / Tabs & Chords)

    func testNowPlayingSongCleanerExactUserExample() {
        // Exact user prompt example!
        let result1 = NowPlayingCleaner.format(
            title: "Like I'm Gonna Lose You (feat. John Legend)",
            artist: "Meghan Trainor",
            settings: settings
        )
        XCTAssertEqual(result1, "like im gonna lose you meghan trainor")

        // Combined single string with "by"
        let result2 = NowPlayingCleaner.format(
            title: "Like I'm Gonna Lose You (feat. John Legend) by Meghan Trainor",
            artist: "",
            settings: settings
        )
        XCTAssertEqual(result2, "like im gonna lose you meghan trainor")

        // Remaster & brackets & feat outside parens
        let result3 = NowPlayingCleaner.format(
            title: "Hotel California - 2013 Remaster [Live Acoustic]",
            artist: "Eagles",
            settings: settings
        )
        XCTAssertEqual(result3, "hotel california eagles")

        // Respecting toggles (lowercase OFF, include artist OFF)
        var customSettings = KeyFlowSettings()
        customSettings.nowPlayingLowercaseOutput = false
        customSettings.nowPlayingIncludeArtist = false
        let result4 = NowPlayingCleaner.format(
            title: "Like I'm Gonna Lose You (feat. John Legend)",
            artist: "Meghan Trainor",
            settings: customSettings
        )
        XCTAssertEqual(result4, "Like Im Gonna Lose You")
    }

    // MARK: - 6. Clipboard History, Dismiss X & Smart OTP Extraction

    func testOTPExtractionPatterns() {
        XCTAssertEqual(ClipboardStore.extractOTPCode(from: "Your Apple verification code is 482910."), "482910")
        XCTAssertEqual(ClipboardStore.extractOTPCode(from: "G-918273 is your Google verification code."), "918273")
        XCTAssertEqual(ClipboardStore.extractOTPCode(from: "Use 123-456 to sign in"), "123456")
        XCTAssertEqual(ClipboardStore.extractOTPCode(from: "847291"), "847291")
        XCTAssertNil(ClipboardStore.extractOTPCode(from: "Meet me at the coffee shop at 5pm"))
    }

    func testClipboardHistoryPinAndDismiss() {
        let store = ClipboardStore(defaults: testDefaults)
        store.ingestText("First copied note", settings: settings)
        store.ingestText("Your login OTP is 654321", settings: settings)

        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.activeOTPCode, "654321")
        XCTAssertEqual(store.activeBannerText, "Your login OTP is 654321")

        // Dismiss persistent paste pill with X
        store.dismissActiveClipboardPill(clearSystemPasteboard: false)
        XCTAssertNil(store.activeBannerText)

        // Pin item and clear unpinned
        let firstID = store.items[1].id
        store.togglePin(firstID)
        store.clearUnpinnedHistory()
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.text, "First copied note")
    }

    // MARK: - 7. Hide My Email, Text Snippets & Local AI Engine

    func testHideMyEmailAliasGeneration() {
        let store = HideMyEmailStore(defaults: testDefaults)
        let entry = store.generateQuickAlias(tag: "UltimateGuitar", baseEmail: "alex@icloud.com")
        XCTAssertTrue(entry.address.hasPrefix("alex+ultimateguitar"))
        XCTAssertTrue(entry.address.hasSuffix("@icloud.com"))
        XCTAssertEqual(store.aliases.count, 1)
    }

    func testFixTyposRepairsWholeSentenceWithoutAModel() async {
        let engine = LocalAIEngine(autocorrectEngine: autocorrect)
        let repaired = engine.deepFixSentence("thjs keybaord is amszing im goign too love it", settings: settings)
        XCTAssertTrue(repaired.hasPrefix("This"), "Got: \(repaired)")
        XCTAssertTrue(repaired.contains("keyboard"), "Got: \(repaired)")
        XCTAssertTrue(repaired.contains("amazing"), "Got: \(repaired)")
        XCTAssertTrue(repaired.contains("I'm"), "Got: \(repaired)")
        XCTAssertTrue(repaired.contains("going to"), "Got: \(repaired)")

        let result = await engine.perform(action: .fixTypos, on: "teh dog", settings: settings)
        XCTAssertEqual(result?.text, "The dog")
        XCTAssertTrue(engine.availableActions(settings: settings).contains(.fixTypos))
    }

    func testPersonalTeamSyncPayloadRoundTrip() {
        var custom = KeyFlowSettings()
        custom.flickNumberDirection = .liftUp
        custom.themeMode = .oledBlack
        let track = NowPlayingTrack(title: "Like I'm Gonna Lose You (feat. John Legend)", artist: "Meghan Trainor")
        let payload = KeyFlowSyncPayload(
            settings: custom,
            aliases: [EmailAliasEntry(label: "UG", address: "test@icloud.com")],
            snippets: [TextSnippet(shortcut: "brb", expansion: "Be right back!")],
            nowPlayingTrack: track,
            learnedCorrections: [LearnedCorrection(typo: "exmaple", correction: "example", count: 2)]
        )
        let encoded = payload.encodeToPasteboardString()
        XCTAssertNotNil(encoded)
        XCTAssertTrue(encoded!.hasPrefix(KeyFlowConstants.syncPasteboardPrefix))

        let decoded = KeyFlowSyncPayload.decode(from: encoded!)
        XCTAssertEqual(decoded?.settings.flickNumberDirection, .liftUp)
        XCTAssertEqual(decoded?.settings.themeMode, .oledBlack)
        XCTAssertEqual(decoded?.aliases.first?.address, "test@icloud.com")
        XCTAssertEqual(decoded?.nowPlayingTrack?.artist, "Meghan Trainor")
        XCTAssertEqual(decoded?.learnedCorrections?.first?.typo, "exmaple")
        XCTAssertEqual(decoded?.learnedCorrections?.first?.correction, "example")
    }

    func testManualMissLearningRemembersExmapleToExampleAndIgnoresUnrelatedEdits() {
        // 1. User fixes "exmaple" -> "example" manually
        let learned = autocorrect.recordManualCorrection(from: "exmaple", to: "example", settings: settings)
        XCTAssertTrue(learned)

        // 2. Next time typing "exmaple" or "Exmaple" auto-corrects immediately with learned-miss priority!
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "exmaple", settings: settings), "example")
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "Exmaple", settings: settings), "Example")
        XCTAssertEqual(autocorrect.allLearnedCorrections().first?.typo, "exmaple")
        XCTAssertEqual(autocorrect.allLearnedCorrections().first?.count, 1)

        // 3. Fixing it a second time increments count
        autocorrect.recordManualCorrection(from: "exmaple", to: "example", settings: settings)
        XCTAssertEqual(autocorrect.allLearnedCorrections().first?.count, 2)

        // 4. Unrelated sentence rewrite ("dog" -> "refrigerator") is NOT falsely learned as a typo!
        let unrelated = autocorrect.recordManualCorrection(from: "dog", to: "refrigerator", settings: settings)
        XCTAssertFalse(unrelated)
        XCTAssertFalse(autocorrect.recordManualCorrection(from: "gt", to: "biopsy", settings: settings))
        XCTAssertFalse(autocorrect.recordManualCorrection(from: "hapy", to: "glad", settings: settings))
        XCTAssertTrue(autocorrect.recordManualCorrection(from: "hapy", to: "happy", settings: settings))
        XCTAssertNil(autocorrect.allLearnedCorrections().first(where: { $0.typo == "dog" }))

        // 5. Undoing a learned correction removes it cleanly
        autocorrect.recordRejectedCorrection(typed: "exmaple", rejectedCorrection: "example")
        XCTAssertNil(autocorrect.allLearnedCorrections().first(where: { $0.typo == "exmaple" }))

        // 6. Toggle off prevents learning
        settings.learnFromManualCorrectionsEnabled = false
        XCTAssertFalse(autocorrect.recordManualCorrection(from: "spelingg", to: "spelling", settings: settings))
    }

    // MARK: - 8. Progressive Velocity-Accelerated Backspace Scrub-Delete & Scrub-Right Restore

    func testBackspaceScrubSpeedPicksUnitAndFullSwipeBackRestoresEverything() {
        let original = "Hello there. The quick brown fox jumps"
        var buffer = original
        let engine = BackspaceScrubEngine()

        func apply(_ action: BackspaceScrubAction) {
            switch action {
            case .none: break
            case .delete(let n): buffer.removeLast(n)
            case .insert(let t): buffer += t
            }
        }

        // Initial tap already removed "s"
        buffer.removeLast()
        engine.beginSession(textBeforeCursorNow: buffer, alreadyDeletedSuffix: "s", startX: 360, canvasWidth: 390, timestamp: 0)

        // Slow drag (≈100 pt/s): letter by letter
        var x: CGFloat = 360
        var t: TimeInterval = 0
        for _ in 0..<3 {
            x -= 10; t += 0.1
            apply(engine.updateDrag(x: x, timestamp: t, settings: settings))
        }
        XCTAssertEqual(buffer, "Hello there. The quick brown fox j")
        XCTAssertEqual(engine.status.granularity, .character)

        // Medium drag (≈500 pt/s): word by word
        for _ in 0..<2 {
            x -= 27; t += 0.054
            apply(engine.updateDrag(x: x, timestamp: t, settings: settings))
        }
        XCTAssertEqual(engine.status.granularity, .word)
        XCTAssertTrue(buffer.hasSuffix(" ") || buffer.hasSuffix("brown") || buffer.hasSuffix("quick"), "Got: \(buffer)")
        XCTAssertTrue(original.hasPrefix(buffer))

        // Fast sweep into the left edge clears everything
        x = 10; t += 0.12
        apply(engine.updateDrag(x: x, timestamp: t, settings: settings))
        XCTAssertEqual(buffer, "")
        XCTAssertTrue(engine.status.clearedAll)

        // Slow halfway back restores only part, at letter granularity
        for _ in 0..<17 {
            x += 10; t += 0.1
            apply(engine.updateDrag(x: x, timestamp: t, settings: settings))
        }
        XCTAssertFalse(buffer.isEmpty)
        XCTAssertLessThan(buffer.count, original.count)
        XCTAssertTrue(original.hasPrefix(buffer), "Restored text must be the original in order. Got: \(buffer)")

        // Continuing all the way to the right edge restores everything
        x = 385; t += 0.3
        apply(engine.updateDrag(x: x, timestamp: t, settings: settings))
        XCTAssertEqual(buffer, original)
        XCTAssertEqual(engine.endSession().wordsDeletedCount, 0)
    }

    // MARK: - Adaptive hitboxes & learned touch positions

    func testAdaptiveHitboxFavorsLikelyNextLetterOnBorderTaps() {
        // A tap exactly on the border between "e" and "r": after "th" the next letter is far more likely "e".
        let e = AppleKeyboardLayout.normalizedQWERTYCenters["e"]!
        let r = AppleKeyboardLayout.normalizedQWERTYCenters["r"]!
        let border = CGPoint(x: (e.x + r.x) / 2 + 0.004, y: e.y)
        XCTAssertEqual(autocorrect.resolveAdaptiveKey(at: border, currentPrefix: "th", previousWords: [], settings: settings), "e")

        // A clear hit on "r" is never overridden.
        XCTAssertEqual(autocorrect.resolveAdaptiveKey(at: r, currentPrefix: "th", previousWords: [], settings: settings), "r")

        settings.adaptiveInvisibleHitboxesEnabled = false
        XCTAssertEqual(autocorrect.resolveAdaptiveKey(at: border, currentPrefix: "th", previousWords: [], settings: settings), "r")
    }

    func testTouchModelLearnsWhereYouActuallyTap() {
        let model = TouchModel(defaults: testDefaults)
        let a = AppleKeyboardLayout.normalizedQWERTYCenters["a"]!
        // User consistently hits "a" too far right (toward "s").
        let habitual = CGPoint(x: a.x + 0.045, y: a.y)
        for _ in 0..<60 { model.record(point: habitual, intended: "a") }
        let learned = model.expectedCenter(for: "a")!
        XCTAssertGreaterThan(learned.x, a.x + 0.03)
        // That habitual spot now resolves to "a" instead of "s".
        XCTAssertEqual(model.resolve(point: CGPoint(x: a.x + 0.052, y: a.y), letterPrior: [:], priorStrength: 0), "a")
    }

    func testAutocorrectDoesNotLearnTyposAsWordsAfterOneUse() {
        autocorrect.recordAcceptedWord("wrogn", settings: settings)
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "wrogn", settings: settings), "wrong")
        XCTAssertNil(autocorrect.bestAutocorrection(for: "hello", settings: settings), "Valid words stay untouched")
    }

    func testLexiconCompletionsAreFrequencyOrdered() {
        let words = LexiconStore.shared.completions(prefix: "th", limit: 3).map(\.word)
        XCTAssertEqual(words.first, "the")
        XCTAssertTrue(LexiconStore.shared.contains("photosynthesis") || LexiconStore.shared.contains("keyboard"))
    }

    // MARK: - 9. Keyboard Undo/Redo Stack & Case Cycling

    func testKeyboardUndoRedoStackAndCaseCycler() {
        let undoMgr = KeyboardUndoManager()
        XCTAssertFalse(undoMgr.canUndo)
        XCTAssertFalse(undoMgr.canRedo)

        // Simulate autocorrect "teh" -> "the", then scrub-delete "the"
        undoMgr.record(TextEditOperation(deletedText: "teh", insertedText: "the", label: "Autocorrect"))
        undoMgr.record(TextEditOperation(deletedText: "the", insertedText: "", label: "Delete 1 word"))

        XCTAssertTrue(undoMgr.canUndo)
        let undo1 = undoMgr.popUndo()
        XCTAssertEqual(undo1?.deleteBackwardCount, 0)
        XCTAssertEqual(undo1?.insertText, "the")
        XCTAssertTrue(undoMgr.canRedo)

        let undo2 = undoMgr.popUndo()
        XCTAssertEqual(undo2?.deleteBackwardCount, 3)
        XCTAssertEqual(undo2?.insertText, "teh")
        XCTAssertFalse(undoMgr.canUndo)

        let redo1 = undoMgr.popRedo()
        XCTAssertEqual(redo1?.deleteBackwardCount, 3)
        XCTAssertEqual(redo1?.insertText, "the")

        // Case cycler: lowercase -> Title Case -> UPPERCASE -> lowercase
        let step1 = KeyboardUndoManager.cycleCase("hello world")
        XCTAssertEqual(step1, "Hello World")
        let step2 = KeyboardUndoManager.cycleCase(step1)
        XCTAssertEqual(step2, "HELLO WORLD")
        let step3 = KeyboardUndoManager.cycleCase(step2)
        XCTAssertEqual(step3, "hello world")
    }

    func testSuggestionLatencyStaysLowForFastTyping() {
        LexiconStore.shared.ensureLoaded()
        let words = ["thjs", "keybaord", "amszing", "becuase", "tomorow", "probaly", "realy", "wierd", "goign", "definately"]
        _ = autocorrect.suggestions(for: "warmup", settings: settings)
        let start = CFAbsoluteTimeGetCurrent()
        for w in words {
            for len in 1...w.count {
                _ = autocorrect.suggestions(for: String(w.prefix(len)), previousWords: ["i", "think"], settings: settings)
            }
        }
        let calls = words.reduce(0) { $0 + $1.count }
        let avgMs = (CFAbsoluteTimeGetCurrent() - start) / Double(calls) * 1000
        print("Average suggestion latency: \(String(format: "%.2f", avgMs)) ms over \(calls) calls")
        XCTAssertLessThan(avgMs, 5)
    }

    // MARK: - Accuracy benchmarks (simulated noisy input)

    private struct LCG { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) }
        mutating func gauss() -> Double { let u = max(1e-9, next()), v = next(); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) } }

    func testSwipeAccuracyBenchmark() {
        XCTAssertGreaterThan(swipeBenchRun(), 0.9)
    }

    func swipeBenchRun() -> Double {
        var rng = LCG(s: 42)
        let words = LexiconStore.shared.topWords(limit: 1500).map(\.word).filter { $0.count >= 2 && !$0.contains("'") && Set($0).count > 1 }
        let contexts: [[String]] = [[], ["i"], ["the"], ["to"], ["you"]]
        var top1 = 0, top3 = 0, total = 0
        var misses: [String] = []
        for (n, w) in words.enumerated() {
            let ideal = swipeEngine.idealPath(for: w)
            guard ideal.count >= 2 else { continue }
            var pts: [CGPoint] = []
            // Realistic swipe: each corner is off-target by a fraction of a key, plus slight jitter along the way.
            var corners: [CGPoint] = []
            for c in ideal {
                let ox = CGFloat(rng.gauss()) * 0.028
                let oy = CGFloat(rng.gauss()) * 0.075
                corners.append(CGPoint(x: c.x + ox, y: c.y + oy))
            }
            for i in 1..<corners.count {
                let a = corners[i - 1], b = corners[i]
                for k in 0..<8 {
                    let t = CGFloat(k) / 8
                    let jx = CGFloat(rng.gauss()) * 0.006
                    let jy = CGFloat(rng.gauss()) * 0.016
                    pts.append(CGPoint(x: a.x + (b.x - a.x) * t + jx, y: a.y + (b.y - a.y) * t + jy))
                }
            }
            pts.append(corners[corners.count - 1])
            let r = swipeEngine.decodeSwipe(normalizedPoints: pts, previousWords: contexts[n % contexts.count], settings: settings).map(\.word)
            total += 1
            if r.first == w { top1 += 1 } else if misses.count < 25 { misses.append("\(w)->\(r.first ?? "nil")") }
            if r.contains(w) { top3 += 1 }
        }
        print("SWIPE BENCH top1 \(top1)/\(total) = \(100 * top1 / total)%  top3 \(100 * top3 / total)%  misses: \(misses)")
        return Double(top1) / Double(total)
    }

    func testTypingAccuracyBenchmark() {
        var rng = LCG(s: 7)
        let words = LexiconStore.shared.topWords(limit: 3000).map(\.word).filter { $0.count >= 3 && !$0.contains("'") }
        let centers = AppleKeyboardLayout.normalizedQWERTYCenters
        var correct = 0, total = 0, harmed = 0, cleanTotal = 0
        var misses: [String] = []
        for w in words {
            // Sloppy typing: taps scatter about a third of a key width around each key.
            var typed = "", samples: [TouchSample] = []
            for ch in w {
                let c = centers[ch]!
                let p = CGPoint(x: c.x + CGFloat(rng.gauss()) * 0.036, y: c.y + CGFloat(rng.gauss()) * 0.09)
                let hit = centers.min { hypot(($0.value.x - p.x) * 1, ($0.value.y - p.y) * 0.41) < hypot(($1.value.x - p.x) * 1, ($1.value.y - p.y) * 0.41) }!.key
                typed.append(hit)
                samples.append(TouchSample(character: hit, normalizedPoint: p))
            }
            let out = autocorrect.bestAutocorrection(for: typed, touchSamples: samples, settings: settings) ?? typed
            total += 1
            if out.lowercased() == w { correct += 1 } else if misses.count < 25 { misses.append("\(w):\(typed)->\(out)") }
            // Clean typing must be left alone.
            cleanTotal += 1
            if let changed = autocorrect.bestAutocorrection(for: w, settings: settings), changed.lowercased() != w { harmed += 1; if misses.count < 40 { misses.append("HARM \(w)->\(changed)") } }
        }
        print("TYPING BENCH corrected \(correct)/\(total) = \(100 * correct / total)%  clean words wrongly changed \(harmed)/\(cleanTotal)  misses: \(misses)")
        XCTAssertGreaterThan(Double(correct) / Double(total), 0.85)
        XCTAssertLessThan(Double(harmed) / Double(cleanTotal), 0.01)
    }

    func testSentenceContextAndFuzzyMissedSpace() {
        // Two near-miss letters and no space. "should've" would also need b to be v.
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "shoikdbe", settings: settings), "should be")
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "goimgto", settings: settings), "going to")
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "shouldve", settings: settings), "should've")
        // "form" alone is a real word; with the next word known it is re-read as "from".
        XCTAssertNil(autocorrect.bestAutocorrection(for: "hone", previousWords: ["going"], settings: settings).flatMap { $0 == "home" ? nil : $0 })
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "thr", previousWords: ["in"], nextWord: "morning", settings: settings), "the")
        let next = autocorrect.nextWordPredictions(previousWords: ["thank"]).map { $0.word.lowercased() }
        XCTAssertTrue(next.contains("you"), "Got \(next)")
    }

    func testInWordFixTeachesLetterHabit() {
        let before = autocorrect.spatialDamerauLevenshtein(typed: Array("thjs"), touchSamples: [], candidate: Array("this"))
        let j = AppleKeyboardLayout.normalizedQWERTYCenters["j"]!
        for _ in 0..<3 { autocorrect.recordInWordFix(typed: "j", intended: "i", point: j, settings: settings) }
        let after = autocorrect.spatialDamerauLevenshtein(typed: Array("thjs"), touchSamples: [], candidate: Array("this"))
        XCTAssertLessThan(after, before)
    }

    func testSlashCommands() {
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "total /calc 75x1.07")?.output, "80.25")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/calc (2+3)^2 - 10%")?.output, "24.9")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/convert 60mph kph")?.output, "96.56 kph")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/convert 100 c to f")?.output, "212°F")
        XCTAssertNotNil(CommandEngine.evaluate(textBeforeCursor: "see you /date"))
        XCTAssertNil(CommandEngine.evaluate(textBeforeCursor: "and/or 5"))
        XCTAssertNil(CommandEngine.evaluate(textBeforeCursor: "/calc 5+"))
    }

    func testSmartFormattingAndFieldMemory() {
        XCTAssertEqual(SmartFormatter.returnAction(textBeforeCursor: "list\n- milk"), .continueList("\n- "))
        XCTAssertEqual(SmartFormatter.returnAction(textBeforeCursor: "1. eggs"), .continueList("\n2. "))
        XCTAssertEqual(SmartFormatter.returnAction(textBeforeCursor: "- milk\n- "), .endList(2))
        XCTAssertEqual(SmartFormatter.returnAction(textBeforeCursor: "hello there"), .none)
        XCTAssertEqual(SmartFormatter.suggestion(textBeforeCursor: "call 5551234567")?.with, "(555) 123-4567")
        XCTAssertEqual(SmartFormatter.suggestion(textBeforeCursor: "meet at 123 main st")?.with, "123 Main St")
        XCTAssertNotNil(SmartFormatter.suggestion(textBeforeCursor: "see you tomorrow"))
        XCTAssertNil(SmartFormatter.suggestion(textBeforeCursor: "see you soon"))
        XCTAssertTrue(SmartFormatter.isInsideCode("run `npm instal"))
        XCTAssertFalse(SmartFormatter.isInsideCode("run `npm install` now"))

        let memory = FieldMemoryStore(defaults: testDefaults)
        XCTAssertFalse(memory.noteRejection("search"))
        XCTAssertFalse(memory.noteRejection("search"))
        XCTAssertTrue(memory.noteRejection("search"))
        XCTAssertTrue(memory.isAutocorrectOff("search"))
        XCTAssertFalse(memory.isAutocorrectOff("message"))

        let style = WritingStyleStore(defaults: testDefaults)
        for _ in 0..<3 { style.record("ok sounds good to me") ; style.record("yeah i can do that later") }
        XCTAssertTrue(style.styleNotes().contains("Usually starts sentences in lowercase"))
        style.record("email me at a@b.com please ok")
        XCTAssertEqual(style.sentenceCount, 6)
    }

    func testSnippetFillInsAndWeeklyStats() {
        let out = TextSnippetStore.resolve("Sent {date}: {clipboard}", clipboard: "hello")
        XCTAssertTrue(out.hasSuffix(": hello"))
        XCTAssertFalse(out.contains("{date}"))

        let stats = UsageStatsStore(defaults: testDefaults)
        stats.record(.word); stats.record(.word); stats.record(.corrected)
        stats.record(.word, on: Date().addingTimeInterval(-86400 * 10))
        stats.flush()
        let week = UsageStatsStore(defaults: testDefaults).lastWeek()
        XCTAssertEqual(week.words, 2)
        XCTAssertEqual(week.corrected, 1)
    }

    func testWildCorrectionsAreNeverApplied() {
        autocorrect.replaceLearnedCorrections([LearnedCorrection(typo: "rather", correction: "episode")])
        XCTAssertNil(autocorrect.bestAutocorrection(for: "rather", settings: settings))
        XCTAssertNil(autocorrect.bestAutocorrection(for: "sooo", settings: settings))
        XCTAssertNil(autocorrect.bestAutocorrection(for: "NASA", settings: settings))
        XCTAssertNil(autocorrect.bestAutocorrection(for: "x", settings: settings))
        autocorrect.addTrustedWords(["Zolaah"])
        XCTAssertNil(autocorrect.bestAutocorrection(for: "zolaah", settings: settings))
        XCTAssertFalse(autocorrect.isPlausibleFix(typo: "rather", correction: "episode"))
    }

    func testContextualSwipeBenchmark() {
        let heads = LexiconStore.shared.topWords(limit: 250).map(\.word)
        func run(_ useContext: Bool) -> Double {
            var rng = LCG(s: 99)
            var ok = 0, total = 0
            for h in heads {
                for (w, _) in BigramStore.shared.topFollowers(h).prefix(4) {
                    let ideal = swipeEngine.idealPath(for: w)
                    guard ideal.count >= 2, !w.contains("'") else { continue }
                    var corners: [CGPoint] = []
                    for c in ideal { corners.append(CGPoint(x: c.x + CGFloat(rng.gauss()) * 0.028, y: c.y + CGFloat(rng.gauss()) * 0.075)) }
                    var pts: [CGPoint] = []
                    for i in 1..<corners.count {
                        let a = corners[i - 1], b = corners[i]
                        for k in 0..<8 { let t = CGFloat(k) / 8; pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
                    }
                    pts.append(corners[corners.count - 1])
                    total += 1
                    if swipeEngine.decodeSwipe(normalizedPoints: pts, previousWords: useContext ? [h] : [], settings: settings).first?.word == w { ok += 1 }
                }
            }
            return Double(ok) / Double(max(1, total)) * 100
        }
        let none = run(false), with = run(true)
        print("CTXSWIPE none \(String(format: "%.1f", none)) with context \(String(format: "%.1f", with))")
        XCTAssertGreaterThan(with, 98)
    }

    func testTwoLetterWordsAreFixedAndRealOnesKept() {
        let fixes = [("jn", "in"), ("ib", "in"), ("ny", "my"), ("ot", "to"), ("wr", "we"), ("uo", "up"), ("ut", "it"), ("od", "of"), ("nr", "me"), ("hw", "he"), ("ws", "we")]
        var fixed = 0
        var report: [String] = []
        for (typed, want) in fixes {
            let got = autocorrect.bestAutocorrection(for: typed, settings: settings) ?? typed
            if got == want { fixed += 1 }
            report.append("\(typed)->\(got)")
        }
        print("TWO-LETTER fixed \(fixed)/\(fixes.count): \(report)")
        XCTAssertGreaterThanOrEqual(fixed, 8)
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "jn", settings: settings), "in")
        for word in ["in", "is", "it", "to", "of", "on", "my", "me", "we", "so", "do", "go", "up", "if", "or", "at", "be", "an", "as", "no", "ok", "hi"] {
            XCTAssertNil(autocorrect.bestAutocorrection(for: word, settings: settings), word)
        }
    }

    func testTypingAndDeletingUndoAWordAtATime() {
        let u = KeyboardUndoManager()
        for c in "hello " { u.recordCoalescing(TextEditOperation(insertedText: String(c), label: "Typing")) }
        for c in "world" { u.recordCoalescing(TextEditOperation(insertedText: String(c), label: "Typing")) }
        for c in "dlrow" { u.recordCoalescing(TextEditOperation(deletedText: String(c), label: "Delete")) }
        let restore = u.popUndo()
        XCTAssertEqual(restore?.insertText, "world")
        XCTAssertEqual(restore?.deleteBackwardCount, 0)
        let unType = u.popUndo()
        XCTAssertEqual(unType?.deleteBackwardCount, 5)
        let redo = u.popRedo()
        XCTAssertEqual(redo?.insertText, "world")
        XCTAssertEqual(u.popUndo()?.deleteBackwardCount, 5)
        XCTAssertEqual(u.popUndo()?.deleteBackwardCount, 6)
    }

    func testNextWordPredictionsFollowTheSentence() {
        let start = autocorrect.nextWordPredictions(previousWords: ["home."]).map(\.word)
        XCTAssertTrue(start.contains("I") || start.contains("The"), "\(start)")
        for _ in 0..<4 { autocorrect.recordAcceptedWord("honestly", previousWord: "home.", settings: settings) }
        XCTAssertEqual(autocorrect.nextWordPredictions(previousWords: ["done."]).first?.word, "Honestly")
        let going = autocorrect.nextWordPredictions(previousWords: ["i'm", "going"]).map { $0.word.lowercased() }
        XCTAssertTrue(going.contains("to"), "\(going)")
        XCTAssertTrue(autocorrect.nextWordPredictions(previousWords: ["zzqx"]).isEmpty)
        let the = autocorrect.nextWordPredictions(previousWords: ["the"]).map { $0.word.lowercased() }
        XCTAssertFalse(the.contains("the"))
    }

    func testDecisionModelStartsAtDefaultsAndLearnsFromUndos() {
        let model = CorrectionDecisionModel(defaults: testDefaults, storageKey: "t")
        let f = CorrectionDecisionModel.features(gap: 3, cost: 1.4, typedIsWord: false, typedLogProb: nil, length: 4, tapDisagreement: 0.2)
        XCTAssertTrue(model.shouldCorrect(prior: 0.8, features: f))
        XCTAssertFalse(model.shouldCorrect(prior: -0.8, features: f))
        for _ in 0..<40 { model.learn(prior: 0.25, features: f, kept: false) }
        XCTAssertFalse(model.shouldCorrect(prior: 0.25, features: f), "repeated undos should stop this kind of borderline correction")
        // A misspelling with a fairly clear fix is still corrected (learning can't hold back non-words much).
        XCTAssertTrue(model.shouldCorrect(prior: 0.8, features: f))
        // Bounded: it can tune close calls but never overrule a clear one.
        XCTAssertTrue(model.shouldCorrect(prior: 3, features: f))
        XCTAssertEqual(CorrectionDecisionModel(defaults: testDefaults, storageKey: "t").undone, 40)
    }

    func testTouchModelLearnsTiltAndSharesThumbDrift() {
        let model = TouchModel(defaults: testDefaults)
        let a = AppleKeyboardLayout.normalizedQWERTYCenters["a"]!, s = AppleKeyboardLayout.normalizedQWERTYCenters["s"]!
        var rng = LCG(s: 3)
        for _ in 0..<60 {
            let t = CGFloat(rng.gauss())
            // Left thumb lands right and low, along a diagonal.
            model.record(point: CGPoint(x: a.x + 0.02 + t * 0.02, y: a.y + 0.06 + t * 0.06), intended: "a")
            model.record(point: CGPoint(x: s.x + 0.02 + t * 0.02, y: s.y + 0.06 + t * 0.06), intended: "s")
        }
        XCTAssertGreaterThan(model.correlation(for: "a"), 0.3)
        let q = AppleKeyboardLayout.normalizedQWERTYCenters["q"]!
        let learnedQ = model.expectedCenter(for: "q")!
        XCTAssertGreaterThan(learnedQ.x, q.x + 0.003, "an unseen key on the same side borrows the thumb's drift")
        let p = AppleKeyboardLayout.normalizedQWERTYCenters["p"]!
        XCTAssertEqual(model.expectedCenter(for: "p")!.x, p.x, accuracy: 0.002)
    }

    func testLearnedFixesAreWeighedNotForced() {
        XCTAssertTrue(autocorrect.recordManualCorrection(from: "kwyboard", to: "keyboard", settings: settings))
        XCTAssertEqual(autocorrect.bestAutocorrection(for: "kwyboard", settings: settings), "keyboard")
        autocorrect.replaceLearnedCorrections([LearnedCorrection(typo: "gt", correction: "biopsy")])
        XCTAssertNotEqual(autocorrect.bestAutocorrection(for: "gt", settings: settings), "biopsy")
        XCTAssertFalse(autocorrect.suggestions(for: "gt", settings: settings).contains { $0.word == "biopsy" })
    }

    /// A typist whose taps drift right and low, more on the right-hand side: accuracy before and
    /// after the touch model has learned from ordinary typing.
    func testHitboxLearningImprovesASkewedTypist() {
        let centers = AppleKeyboardLayout.normalizedQWERTYCenters
        let words = LexiconStore.shared.topWords(limit: 4000).map(\.word).filter { $0.count >= 3 && !$0.contains("'") }
        let train = Array(words.prefix(1200)), test = Array(words.dropFirst(2000).prefix(1000))
        func type(_ w: String, _ rng: inout LCG) -> (String, [TouchSample]) {
            var typed = "", samples: [TouchSample] = []
            for ch in w {
                let c = centers[ch]!
                let skew = 0.03 + 0.03 * Double(c.x)
                let p = CGPoint(x: c.x + CGFloat(skew + rng.gauss() * 0.025), y: c.y + CGFloat(0.1 + rng.gauss() * 0.06))
                let hit = centers.min { hypot($0.value.x - p.x, ($0.value.y - p.y) * 0.41) < hypot($1.value.x - p.x, ($1.value.y - p.y) * 0.41) }!.key
                typed.append(hit)
                samples.append(TouchSample(character: hit, normalizedPoint: p))
            }
            return (typed, samples)
        }
        func accuracy() -> Double {
            var rng = LCG(s: 11), ok = 0
            for w in test {
                let (typed, samples) = type(w, &rng)
                if (autocorrect.bestAutocorrection(for: typed, touchSamples: samples, settings: settings) ?? typed).lowercased() == w { ok += 1 }
            }
            return Double(ok) / Double(test.count) * 100
        }
        let before = accuracy()
        var rng = LCG(s: 5)
        for w in train {
            let (_, samples) = type(w, &rng)
            autocorrect.recordAcceptedWord(w, touchSamples: samples, settings: settings)
        }
        let after = accuracy()
        print("HITBOX LEARNING skewed typist \(String(format: "%.1f", before))% -> \(String(format: "%.1f", after))%")
        // This typist is more precise than real thumbs; the model never trusts a key's spread below
        // ~0.034 key widths (real taps replayed showed tighter hitboxes leave typos unfixed).
        XCTAssertGreaterThan(after, before + 4)
    }

    func testBinaryBigramStoreLoadsInstantlyAndMatchesLookups() {
        let store = BigramStore()
        let start = CFAbsoluteTimeGetCurrent()
        store.ensureLoaded()
        let loadMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "BIGRAM BIN LOAD: %.2f ms", loadMs))
        XCTAssertTrue(store.isLoaded)
        XCTAssertLessThan(loadMs, 50)
        let goingTo = store.lift("going", "to")
        XCTAssertNotNil(goingTo)
        XCTAssertEqual(goingTo ?? 0, 2.65, accuracy: 0.05)
        XCTAssertNil(store.lift("zzzznotaword", "yyyyy"))
        let followers = store.topFollowers("going").map(\.word)
        XCTAssertEqual(followers.first, "to")
    }

    func testCustomEmojiWordDefaultsAndAlternates() {
        let engine = EmojiEngine(defaults: testDefaults)
        XCTAssertEqual(engine.recommendedEmojis(forWord: "haha", limit: 1).first, "😂")
        engine.setCustomDefault("😭", forWord: "haha")
        XCTAssertEqual(engine.recommendedEmojis(forWord: "haha", limit: 3).first, "😭")
        XCTAssertEqual(engine.recommendedEmojis(forWord: "hahahaha", limit: 3).first, "😭")
        XCTAssertEqual(engine.customDefault(forWord: "haha"), "😭")

        // Persists across reload.
        let reloaded = EmojiEngine(defaults: testDefaults)
        XCTAssertEqual(reloaded.customDefault(forWord: "haha"), "😭")
        XCTAssertEqual(reloaded.allCustomDefaults().first?.word, "haha")
        XCTAssertGreaterThanOrEqual(reloaded.alternateEmojis(forWord: "haha", limit: 8).count, 4)

        reloaded.removeCustomDefault(forWord: "haha")
        XCTAssertNil(reloaded.customDefault(forWord: "haha"))
        XCTAssertEqual(reloaded.recommendedEmojis(forWord: "haha", limit: 1).first, "😂")
    }

    func testExpandedSlashCommands() {
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/tip 85 20%")?.output, "$102.00 (tip $17.00)")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/tip 100 20 4")?.output, "$120.00 ($30.00/ea)")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/shrug")?.output, "¯\\_(ツ)_/¯")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/tableflip")?.output, "(╯°□°)╯︵ ┻━┻")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/check")?.output, "✓")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "hello world /len")?.output, "2 words · 11 chars")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/convert 2 gb mb")?.output, "2048 mb")
        XCTAssertEqual(CommandEngine.evaluate(textBeforeCursor: "/convert 90 min hr")?.output, "1.5 hr")
        let pw = CommandEngine.evaluate(textBeforeCursor: "/pass 16")?.output ?? ""
        XCTAssertEqual(pw.count, 16)
        let uuid = CommandEngine.evaluate(textBeforeCursor: "/uuid")?.output ?? ""
        XCTAssertEqual(uuid.count, 36)
        let ref = Date(timeIntervalSince1970: 1_760_000_000)
        let today = CommandEngine.evaluate(textBeforeCursor: "/date", now: ref)?.output
        let plus3 = CommandEngine.evaluate(textBeforeCursor: "/date +3", now: ref)?.output
        XCTAssertNotNil(today)
        XCTAssertNotNil(plus3)
        XCTAssertNotEqual(today, plus3)
    }

    func testSnippetReloadAndEdit() {
        let store1 = TextSnippetStore(defaults: testDefaults)
        store1.addSnippet(shortcut: "addr", expansion: "123 Main St")
        let store2 = TextSnippetStore(defaults: testDefaults)
        XCTAssertEqual(store2.expansion(for: "addr", settings: settings), "123 Main St")
        let id = store1.snippets.first(where: { $0.shortcut == "addr" })!.id
        store1.updateSnippet(id, shortcut: "addr", expansion: "456 Oak Ave")
        store2.reload()
        XCTAssertEqual(store2.expansion(for: "addr", settings: settings), "456 Oak Ave")

        var profile = AutoFillProfile()
        profile.givenName = "Zolaah"
        profile.familyName = "Rivers"
        profile.phone = "555-1234"
        profile.street1 = "123 Main St"
        profile.city = "Austin"
        let resolved = TextSnippetStore.resolve("Hi, {name} ({email}, {phone}) at {address}", clipboard: "", profile: profile, email: "me@example.com")
        XCTAssertEqual(resolved, "Hi, Zolaah Rivers (me@example.com, 555-1234) at 123 Main St, Austin")
    }

    func testTouchModelNeverHijacksCenterTapOnPOrN() {
        let model = TouchModel(defaults: testDefaults)
        // Simulate heavily drifted 'o' stats right next to 'p' (what v1 migration caused).
        let o = AppleKeyboardLayout.normalizedQWERTYCenters["o"]!
        let p = AppleKeyboardLayout.normalizedQWERTYCenters["p"]!
        let n = AppleKeyboardLayout.normalizedQWERTYCenters["n"]!
        for _ in 0..<250 {
            model.record(point: CGPoint(x: o.x + 0.06, y: o.y), intended: "o")
        }
        // Expected center must be clamped well inside 'o', never migrating into 'p'.
        let learnedO = model.expectedCenter(for: "o")!
        XCTAssertLessThan(learnedO.x - o.x, 0.038)
        // Tapping near the center of 'p' MUST return 'p' even when 'o' is far more likely next.
        let strongOPrior: [Character: Double] = ["o": 0.9, "p": 0.001]
        XCTAssertEqual(model.resolve(point: p, letterPrior: strongOPrior, priorStrength: 1.0, useLearnedGeometry: true, tappedKey: "p"), "p")
        XCTAssertEqual(model.resolve(point: CGPoint(x: p.x - 0.02, y: p.y), letterPrior: strongOPrior, priorStrength: 1.0, useLearnedGeometry: true, tappedKey: "p"), "p")
        XCTAssertEqual(model.resolve(point: n, letterPrior: ["m": 0.9, "n": 0.001], priorStrength: 1.0, useLearnedGeometry: true, tappedKey: "n"), "n")
    }

    func testInlineAutoMathOnEquals() {
        XCTAssertEqual(CommandEngine.evaluateInlineEquals(textBeforeCursor: "total 75*1.07=")?.output, "80.25")
        XCTAssertEqual(CommandEngine.evaluateInlineEquals(textBeforeCursor: "(120+30)/3=")?.output, "50")
        XCTAssertEqual(CommandEngine.evaluateInlineEquals(textBeforeCursor: "60mph=")?.output, "96.56 kph")
        XCTAssertEqual(CommandEngine.evaluateInlineEquals(textBeforeCursor: "72f=")?.output, "22.22°C")
        XCTAssertNil(CommandEngine.evaluateInlineEquals(textBeforeCursor: "a == "))
        XCTAssertNil(CommandEngine.evaluateInlineEquals(textBeforeCursor: "x="))
        XCTAssertNil(CommandEngine.evaluateInlineEquals(textBeforeCursor: "5="))
    }

    func testLongPressQuickSymbolsOnLetters() {
        var s = KeyFlowSettings()
        s.longPressSymbolsOnLetters = true
        XCTAssertEqual(AppleKeyboardLayout.accents(for: "f", settings: s)?.first, "(")
        XCTAssertEqual(AppleKeyboardLayout.accents(for: "m", settings: s)?.first, "?")
        XCTAssertEqual(AppleKeyboardLayout.accents(for: "b", settings: s)?.first, "!")
        s.longPressSymbolsOnLetters = false
        XCTAssertNil(AppleKeyboardLayout.accents(for: "f", settings: s))
    }

    func testOTPLongPressClearYearExclusionAndExpiry() {
        // Bare 4-digit years must not trigger false verification code chips, while explicit code text still does.
        XCTAssertNil(ClipboardStore.extractOTPCode(from: "2026"))
        XCTAssertEqual(ClipboardStore.extractOTPCode(from: "Your code is 2026"), "2026")
        XCTAssertEqual(ClipboardStore.extractOTPCode(from: "482910"), "482910")

        let store = ClipboardStore(defaults: testDefaults)
        store.ingestText("Your verification code is 739104", settings: settings)
        XCTAssertEqual(store.activeOTPCode, "739104")
        store.clearActiveOTP(clearSystemPasteboard: true)
        XCTAssertNil(store.activeOTPCode)

        // Reloading after clear does not bring the OTP back.
        let reloaded = ClipboardStore(defaults: testDefaults)
        XCTAssertNil(reloaded.activeOTPCode)
    }

    func testOfflineWritingToolsAndFixTyposPreservesLinesAndURLs() {
        let ai = LocalAIEngine(autocorrectEngine: autocorrect)
        let fixed = ai.deepFixSentence("check apple.com\n(teh) test", settings: settings)
        XCTAssertTrue(fixed.contains("apple.com"), "URL must not become apple.Com: \(fixed)")
        XCTAssertTrue(fixed.contains("\n"), "Newlines must be preserved: \(fixed)")
        XCTAssertTrue(fixed.contains("(the)") || fixed.contains("(The)"), "Leading parens preserved: \(fixed)")

        XCTAssertEqual(LocalAIEngine.toBulletList("milk, eggs, bread"), "- milk\n- eggs\n- bread")
        XCTAssertEqual(LocalAIEngine.toTitleCase("lord of the rings"), "Lord of the Rings")
        XCTAssertEqual(LocalAIEngine.cleanText("hello   world\n\n\nnext"), "hello world\n\nnext")
    }

    func testHideMyEmailAliasFallsBackToPersonalEmailAndWordLearnForget() {
        let emailStore = HideMyEmailStore(defaults: testDefaults)
        emailStore.addPersonalEmail("alex@gmail.com")
        let alias = emailStore.generateQuickAlias(tag: "shop", baseEmail: "")
        XCTAssertTrue(alias.address.hasPrefix("alex+shop") && alias.address.hasSuffix("@gmail.com"), alias.address)

        autocorrect.learnTrustedWord("KeyFlowx")
        XCTAssertTrue(autocorrect.isValidWord("keyflowx"))
        autocorrect.forgetLearnedWord("keyflowx")
        XCTAssertFalse(autocorrect.isValidWord("keyflowx"))
    }
}
