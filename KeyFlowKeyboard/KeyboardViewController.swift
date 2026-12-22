import UIKit
import MediaPlayer
import CoreMotion
import KeyFlowEngine

/// Input view that enables standard keyboard click sounds.
private final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }

    /// The key surface. Touches that land just above it, on an empty part of the bar,
    /// belong to the top row (as on Apple's keyboard) instead of doing nothing.
    weak var keySurface: UIView?
    static let keyReachAbove: CGFloat = 10

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard let surface = keySurface, !surface.isHidden, surface.window != nil else { return hit }
        if let hit, hit is UIControl || hit === surface || hit.isDescendant(of: surface) { return hit }
        let local = convert(point, to: surface)
        if local.y < 0, local.y >= -Self.keyReachAbove, local.x >= 0, local.x <= surface.bounds.width {
            return surface
        }
        return hit
    }
}

public class KeyboardViewController: UIInputViewController,
                                           KeyboardCanvasDelegate,
                                           SmartTopBarDelegate,
                                           EmojiPickerDelegate {

    private enum Surface { case keys, emoji, clipboard, email, reader, numPad }

    private let settingsStore = KeyFlowSettingsStore.shared
    private let autocorrect = SpatialAutocorrectEngine()
    private let swipeEngine = SwipeTypingEngine()
    private let scrubEngine = BackspaceScrubEngine()
    private let undoStack = KeyboardUndoManager()
    private let emojiEngine = EmojiEngine.shared
    private let clipboardStore = ClipboardStore.shared
    private let nowPlaying = NowPlayingCleaner.shared
    private let emailStore = HideMyEmailStore.shared
    private let autofillStore = AutoFillProfileStore.shared
    private let snippetStore = TextSnippetStore.shared
    private let writingTools = LocalAIEngine.shared
    private let motion = CMMotionManager()

    private let topBar = SmartTopBarView()
    private let surfaceContainer = UIView()
    private let canvas = KeyboardCanvasView()
    private var _emojiPicker: EmojiPickerView?
    private var _clipboardDrawer: ClipboardHistoryDrawerView?
    private var _emailDrawer: EmailDrawerView?
    private var _clipboardReader: ClipboardReaderView?
    private var _numPadDrawer: NumPadDrawerView?
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private static let dateStampFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()

    /// Non-nil when the user pressed-and-held a suggested emoji to pick a new default for that word.
    private var emojiAssignTargetWord: String?
    /// Non-nil while live inline emoji search is active (typing filters emoji in the top bar).
    private var emojiSearchQuery: String?
    /// A Now Playing query the user dismissed by press-and-hold (stays hidden until the track changes).
    private var dismissedNowPlayingText: String?
    /// The song was pressed and held: its choices show until something is typed.
    private var songMenu: (track: NowPlayingTrack, text: String, generation: Int, doc: UUID?)?

    private var emojiPicker: EmojiPickerView {
        if let existing = _emojiPicker { return existing }
        let v = EmojiPickerView()
        v.delegate = self
        attachSurface(v)
        v.applyPalette(palette)
        _emojiPicker = v
        return v
    }

    private var clipboardDrawer: ClipboardHistoryDrawerView {
        if let existing = _clipboardDrawer { return existing }
        let v = ClipboardHistoryDrawerView()
        v.onClose = { [weak self] in self?.show(.keys) }
        v.onSelect = { [weak self] text in
            guard let self else { return }
            self.insert(ClipboardStore.pastePayload(text, settings: self.settings), undoLabel: "Paste", verbatim: true)
            self.show(.keys)
        }
        v.onSelectSnippet = { [weak self] text in
            guard let self else { return }
            self.insert(text, undoLabel: "Snippet", verbatim: true)
            self.show(.keys)
        }
        v.onLongPressClip = { [weak self] text in
            guard let self else { return }
            self.clipboardReader.show(text: text, palette: self.palette)
            self.show(.reader)
        }
        attachSurface(v)
        v.applyPalette(palette)
        _clipboardDrawer = v
        return v
    }

    private var emailDrawer: EmailDrawerView {
        if let existing = _emailDrawer { return existing }
        let v = EmailDrawerView()
        v.onClose = { [weak self] in self?.show(.keys) }
        v.onSelect = { [weak self] address in
            self?.insert(address, undoLabel: "Email", verbatim: true)
            self?.show(.keys)
        }
        attachSurface(v)
        v.baseEmail = settings.defaultAliasBaseEmail
        v.applyPalette(palette)
        _emailDrawer = v
        return v
    }

    private var clipboardReader: ClipboardReaderView {
        if let existing = _clipboardReader { return existing }
        let v = ClipboardReaderView()
        v.onClose = { [weak self] in self?.show(.keys) }
        v.onPaste = { [weak self] text in
            guard let self else { return }
            self.insert(ClipboardStore.pastePayload(text, settings: self.settings), undoLabel: "Paste", verbatim: true)
            self.show(.keys)
        }
        attachSurface(v)
        _clipboardReader = v
        return v
    }

    private var numPadDrawer: NumPadDrawerView {
        if let existing = _numPadDrawer { return existing }
        let v = NumPadDrawerView()
        v.onCharacter = { [weak self] ch in self?.canvasDidTapCharacter(ch, normalizedPoint: nil) }
        v.onBackspace = { [weak self] in self?.canvasDidTapBackspace() }
        v.onSpace = { [weak self] in self?.canvasDidTapSpace() }
        v.onClose = { [weak self] in self?.show(.keys) }
        attachSurface(v)
        v.apply(palette: palette, settings: settings)
        _numPadDrawer = v
        return v
    }

    private func attachSurface(_ sub: UIView) {
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.isHidden = true
        surfaceContainer.addSubview(sub)
        NSLayoutConstraint.activate([
            sub.leadingAnchor.constraint(equalTo: surfaceContainer.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: surfaceContainer.trailingAnchor),
            sub.topAnchor.constraint(equalTo: surfaceContainer.topAnchor),
            sub.bottomAnchor.constraint(equalTo: surfaceContainer.bottomAnchor)
        ])
    }

    /// The key surface, for the typing tests.
    var keyCanvas: KeyboardCanvasView { canvas }

    private var heightConstraint: NSLayoutConstraint?
    private var topBarHeightConstraint: NSLayoutConstraint?
    private var surface: Surface = .keys

    private var currentWordTouches: [TouchSample] = []
    private var lastSpaceTapTime: TimeInterval = 0
    private var lastAutoCorrection: (original: String, corrected: String)?
    private var lastSwipedInsertion = ""
    private var manualEditOriginal: String?
    /// The word right before the caret when the caret was moved there (it wasn't typed just now).
    private var wordAtCaretOnArrival: String?
    /// A finished word you deleted completely: the word you type in its place is your fix for it.
    private var retypeOriginal: String?
    private var manualEditLatest: String?
    private var lastBackspaceDeletedChar = ""
    private var scrubStatus: (text: String, symbol: String)?
    private var lastScrubDeletion: String?
    private var toolsOpen = false
    private var formatTarget: String?

    private var formattingSelection: String {
        virtualSelection == 0 ? hostSelection : virtualSelectedText
    }
    private var rewriteOpen = false
    private var periodFromDoubleSpace = false
    /// Set after a triple-space question mark: the next letter gets a space in front of it.
    private var autoSpaceNext = false
    /// The last word committed with space, kept so it can be re-read once the next word is known.
    private var lastCommit: (typed: String, samples: [TouchSample], final: String, previous: [String])? {
        didSet { if lastCommit == nil { lastPiece = nil } }
    }
    /// The last thing finished with a space, even when it was split into several words: what was typed,
    /// what it was turned into and the word before it.
    private var lastPiece: (typed: String, shown: String, previous: String?)?
    /// The end of text the keyboard put in whole (a pasted song, the clipboard, a code): it is never
    /// autocorrected, re-read or proofread, since nobody typed it.
    private var insertedTail: String?
    /// The space bar is a trackpad that started with text selected in the app.
    private var trackpadFromSelection = false
    /// A letter just deleted mid-word; if a different letter replaces it, the keyboard learns from it.
    private var pendingFix: TouchSample?
    private var writingToolBusy = false
    private var lastShakeTime: TimeInterval = 0

    /// The keyboard's own copy of the text before the cursor. iOS updates
    /// `documentContextBeforeInput` asynchronously, so during fast typing it lags behind and
    /// edits based on it delete or replace the wrong characters.
    private var localBefore: String?
    private var lastEditTime: CFTimeInterval = 0

    /// Bumped on every edit the keyboard makes and every outside change it notices (caret moved,
    /// app changed the text, another field). Late results (AI rewrite, proofread, a pending
    /// auto-insert revert) only apply while it is unchanged.
    private var editGeneration = 0
    /// Versions of the text before the caret that the keyboard itself just produced. iOS's copy trails
    /// fast typing and can still show any of them (including a word before it was autocorrected);
    /// that is lag, not the app changing the text.
    private var ownStates: [(text: String, time: CFTimeInterval)] = []
    /// The field the keyboard last saw. A different identifier means a different text field.
    private var knownDocumentID: UUID?
    /// The text field's identity. iOS declares it never empty, but before the keyboard is connected to a
    /// field (often the first time it opens) it is, and reading it the plain way then crashes the keyboard.
    private var documentID: UUID? {
        let proxy = textDocumentProxy
        let getter = NSSelectorFromString("documentIdentifier")
        guard proxy.responds(to: getter), let id = proxy.perform(getter)?.takeUnretainedValue() as? NSUUID else { return nil }
        return id as UUID
    }
    /// The text just after the caret. Typing and deleting at the caret never change it, so when it
    /// differs the user moved the caret (or the app changed the text). nil until the caret settles
    /// after one of our own cursor moves.
    private var expectedAfter: String?
    private var caretMovedAt: CFTimeInterval = 0
    /// After a big edit (scrub, long paste) iOS's copy can trail by more than a few keystrokes for a moment.
    private var bulkEditUntil: CFTimeInterval = 0
    /// What the document looked like right after the last undoable step (or undo/redo). Undo and redo
    /// only run while the caret is still in exactly that place.
    private var undoAnchor: (doc: UUID?, before: String, after: String?)?
    /// A word typed over a selection (one undo step that brings the selection back).
    private var replacementOpen = false
    /// Set while a keystroke replaces a selection: no corrections or prose transforms on that keystroke.
    private var replacingSelection = false
    /// The character the touch-down Backspace removed just before a scrub started.
    private var scrubTapChar: String?
    /// Something the keyboard inserted on its own (". " from double space, "—" from "--") that the
    /// next Backspace turns back into what was typed.
    private var autoRevert: (generation: Int, expect: String, restore: String)?
    /// Whether the last automatic change was a snippet or text replacement (not a spelling fix).
    private var lastCorrectionWasExpansion = false
    /// What was typed right after the last automatic change (" ", ",", "." …): Backspace straight
    /// after it brings back what was typed, like Apple's keyboard. Empty when the space was held back.
    private var lastCorrectionDelimiter = ""
    /// Counts resets after outside changes, so a keystroke that ran into one isn't recorded for undo.
    private var outsideResets = 0
    /// Where the last trackpad move left the caret (field, text around it) and the text the trackpad
    /// selection covered then. The selection is only acted on while all of that still holds.
    private var virtualCaret: (doc: UUID?, before: String, after: String, selected: String)?
    /// iOS Text Replacement shortcuts (lowercased) and what they expand to.
    private var textReplacements: [String: String] = [:]
    /// A rewrite that finished after the text changed: offered for copying instead of applied.
    private var pendingRewriteOffer: (text: String, until: CFTimeInterval)?
    /// A short confirmation shown in the top bar ("Copied").
    private var flash: (text: String, symbol: String?, until: CFTimeInterval)?

    private var refreshWork: DispatchWorkItem?
    private var lastKeyTime: CFTimeInterval = 0

    private let fieldMemory = FieldMemoryStore.shared
    private var fieldAutocorrectOff = false
    private var learningPaused = false
    /// Other words the last slide could have been; shown in the bar until you type something else.
    private var swipeAlternatives: [String] = []
    /// After you undo a correction, autocorrect stays cautious for the next few words.
    private var cautionWords = 0
    private var wordWasEdited = false
    /// Space-bar selection. Keyboards can't highlight text in the app, so the keyboard keeps its own
    /// selection: how far the cursor has moved since selecting began (positive = text after the cursor).
    private var trackpadSelecting = false
    /// The space typed after an autocorrect, so "teh" + space + "." gives "the.". Either held back
    /// until the next letter, or (`shown`) already on screen and taken back if punctuation follows.
    private var pendingSpaceAfter: (word: String, shown: Bool)?
    private var hasPendingSpace: Bool {
        guard let p = pendingSpaceAfter, !p.shown else { return false }
        return beforeText.hasSuffix(p.word)
    }
    private var hasShownSpace: Bool {
        guard let p = pendingSpaceAfter, p.shown else { return false }
        return beforeText.hasSuffix(p.word + " ")
    }
    /// The last automatic correction, waiting to learn whether you kept it.
    private var pendingOutcome: (typed: String, corrected: String, samples: [TouchSample])?
    private var virtualSelection = 0
    private let backdrop = UIView()
    private var softRevert = false

    /// Slow, careful typing (most of a second per key) means the word is probably intended.
    private var isTypingDeliberately: Bool {
        guard currentWordTouches.count >= 3, let a = currentWordTouches.first, let b = currentWordTouches.last else { return false }
        return (b.timestamp - a.timestamp) / Double(currentWordTouches.count - 1) > 0.8
    }

    private func isSafeProofread(original: String, fixed: String) -> Bool {
        let a = original.split(separator: " "), b = fixed.split(separator: " ")
        guard a.count == b.count else { return false }
        var changed = 0
        for (x, y) in zip(a, b) {
            let p = x.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let q = y.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if p == q || p.replacingOccurrences(of: "'", with: "") == q.replacingOccurrences(of: "'", with: "") { continue }
            changed += 1
            if !autocorrect.isPlausibleFix(typo: p, correction: q) { return false }
        }
        return changed <= 3
    }
    private let stats = UsageStatsStore.shared
    private var pendingFormat: (replace: String, with: String)?

    /// Settings as they apply to the current text field.
    private var settings: KeyFlowSettings {
        var s = settingsStore.settings
        if learningPaused {
            s.personalVocabularyLearningEnabled = false
            s.learnFromManualCorrectionsEnabled = false
            s.learnWritingStyleEnabled = false
        }
        // Right after an undo, be careful. A letter fixed by hand or a pause mid-word only takes it down
        // one step: the rest of the word can still be a typo.
        if cautionWords > 0 {
            s.autocorrectAggressiveness = .conservative
        } else if wordWasEdited || isTypingDeliberately {
            s.autocorrectAggressiveness = s.autocorrectAggressiveness == .turboEyesClosed ? .balanced : .conservative
        }
        if s.respectFieldAutocorrectOff {
            let kt = textDocumentProxy.keyboardType
            if textDocumentProxy.autocorrectionType == .no || kt == .URL || kt == .emailAddress || kt == .numberPad || kt == .phonePad || kt == .decimalPad {
                s.autocorrectEnabled = false
                s.smartContractionsEnabled = false
            }
        }
        if fieldAutocorrectOff {
            s.autocorrectEnabled = false
            s.smartContractionsEnabled = false
        }
        return s
    }

    /// Identifies the kind of field (not its contents): keyboard type, content type and return key.
    private var fieldKey: String {
        "\(textDocumentProxy.keyboardType?.rawValue ?? 0)-\(textDocumentProxy.textContentType?.rawValue ?? "any")-\(textDocumentProxy.returnKeyType?.rawValue ?? 0)"
    }

    private func updateFieldState() {
        fieldAutocorrectOff = settingsStore.settings.perFieldMemoryEnabled && fieldMemory.isAutocorrectOff(fieldKey)
    }

    private func noteFieldRejection() {
        guard settingsStore.settings.perFieldMemoryEnabled else { return }
        if fieldMemory.noteRejection(fieldKey) { fieldAutocorrectOff = true }
    }

    @objc private func handleSwipeDown() {
        if settings.swipeDownToDismissEnabled { dismissKeyboard() }
    }

    public func canvasDidSwipeDown() {
        dismissKeyboard()
    }

    public func topBarDidTapLeftButton() {
        switch settings.topLeftButton {
        case .clipboard:
            // With text selected, the button copies it (to the keyboard's clipboard and iOS's).
            let selected = hostSelection
            if !selected.isEmpty, surface == .keys {
                clipboardStore.copyToPasteboard(selected, settings: settings)
                flashStatus("Copied", symbol: "doc.on.doc")
                refreshTopBarNow()
            } else {
                show(surface == .clipboard ? .keys : .clipboard)
            }
        case .numPad:
            show(surface == .numPad ? .keys : .numPad)
        case .hideKeyboard: dismissKeyboard()
        case .pauseLearning:
            learningPaused.toggle()
            flashStatus(learningPaused ? "Learning Paused" : "Learning On", symbol: learningPaused ? "pause.circle" : "play.circle")
        case .oneHanded:
            let order: [OneHandedMode] = [.off, .right, .left]
            let i = order.firstIndex(of: settingsStore.settings.oneHandedMode) ?? 0
            settingsStore.settings.oneHandedMode = order[(i + 1) % order.count]
            applyTheme()
        case .none: break
        }
    }

    /// Holding the clipboard button: copies the selected text if there is any, otherwise pastes
    /// what's on the clipboard, and with nothing copied yet copies everything in the field.
    public func topBarDidLongPressLeftButton() {
        guard settings.topLeftButton == .clipboard else { return }
        clipboardHoldAction()
    }

    private func clipboardDidLoad() {
        refreshTopBarNow()
        if surface == .clipboard { clipboardDrawer.reload() }
    }

    private func clipboardHoldAction() {
        if noticeOutsideChange() { resetAfterOutsideChange() }
        let selected = hostSelection
        if !selected.isEmpty {
            clipboardStore.copyToPasteboard(selected, settings: settings)
            flashStatus("Copied", symbol: "doc.on.doc")
            refreshTopBarNow()
            return
        }
        clipboardStore.refreshFromSystemPasteboard(settings: settings)
        if let text = clipboardStore.activeBannerText ?? clipboardStore.items.first?.text ?? UIPasteboard.general.string,
           !text.isEmpty {
            if surface != .keys { show(.keys) }
            insert(ClipboardStore.pastePayload(text, settings: settings), undoLabel: "Paste", verbatim: true)
            flashStatus("Pasted", symbol: "doc.on.clipboard")
            return
        }
        let all = (textDocumentProxy.documentContextBeforeInput ?? "") + (textDocumentProxy.documentContextAfterInput ?? "")
        guard !all.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, textDocumentProxy.isSecureTextEntry != true else {
            flashStatus("Clipboard Empty", symbol: "doc.on.clipboard")
            return
        }
        clipboardStore.copyToPasteboard(all, settings: settings)
        flashStatus("Copied All", symbol: "doc.on.doc")
        refreshTopBarNow()
    }

    /// Hands slide-to-type the words you use (and contact names) it doesn't know yet. Templates are
    /// built off the main thread; `force` rebuilds even if nothing new was learned here.
    private var swipeVocabularyVersion = -1
    private func refreshSwipeVocabulary(force: Bool = false) {
        guard settings.swipeTypingEnabled, force || autocorrect.vocabularyVersion != swipeVocabularyVersion else { return }
        swipeVocabularyVersion = autocorrect.vocabularyVersion
        let words = autocorrect.swipeVocabulary()
        let engine = swipeEngine
        DispatchQueue.global(qos: .utility).async { engine.setExtraWords(words) }
    }

    private func recordStyleSample() {
        guard settings.learnWritingStyleEnabled, textDocumentProxy.isSecureTextEntry != true else { return }
        let before = beforeText
        let body = before.last.map { ".!?".contains($0) } == true ? before.dropLast() : Substring(before)
        let start = body.lastIndex(where: { ".!?\n".contains($0) }).map { before.index(after: $0) } ?? before.startIndex
        WritingStyleStore.shared.record(String(before[start...]))
    }
    private var palette: KeyboardPalette { KeyboardPalette.palette(settings: settings, traitCollection: traitCollection) }

    // MARK: - Lifecycle

    static let minimumTouchableAlpha: CGFloat = 0.02

    /// Set while the keyboard is off screen. The app's text field may be gone by then.
    private var isClosed = false
    /// The keyboard was put in a window since it last opened (never true in the tests).
    private var wasInWindow = false
    private var isOffScreen: Bool { (isClosed || wasInWindow) && viewIfLoaded?.window == nil }

    /// The app's text field, as iOS hands it out.
    var openTextDocumentProxy: UITextDocumentProxy { super.textDocumentProxy }

    /// Work that finishes after the keyboard closed (a delayed re-check, a rewrite, a song change) must not
    /// reach the old text field: iOS has freed parts of it, and reading it then crashed the keyboard.
    public override var textDocumentProxy: UITextDocumentProxy {
        isOffScreen ? ClosedTextDocumentProxy.shared : openTextDocumentProxy
    }

    /// iOS never frees a custom keyboard's root view (true even for an empty keyboard) and makes a new
    /// keyboard in the same process at most openings. Left attached, our ~250 views and their drawings stayed
    /// with it, about 2 MB every time, until iOS killed KeyFlow at its memory limit and showed Apple's keyboard.
    deinit {
        guard let left = viewIfLoaded?.subviews, !left.isEmpty else { return }
        if Thread.isMainThread {
            left.forEach { $0.removeFromSuperview() }
        } else {
            DispatchQueue.main.async { left.forEach { $0.removeFromSuperview() } }
        }
    }

    /// Panels that aren't showing are rebuilt when next opened.
    private func releaseHiddenPanels() {
        func drop<V: UIView>(_ panel: inout V?, unless s: Surface) {
            guard surface != s else { return }
            panel?.removeFromSuperview()
            panel = nil
        }
        drop(&_emojiPicker, unless: .emoji)
        drop(&_clipboardDrawer, unless: .clipboard)
        drop(&_emailDrawer, unless: .email)
        drop(&_clipboardReader, unless: .reader)
        drop(&_numPadDrawer, unless: .numPad)
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        releaseHiddenPanels()
    }

    public override func loadView() {
        let input = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        input.allowsSelfSizing = true
        inputView = input
        view = input
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        // Where taps land on each key was learned against the earlier, higher key rows.
        let layoutVersionKey = "touchModelLayoutVersion"
        if KeyFlowConstants.sharedDefaults.integer(forKey: layoutVersionKey) < 2 {
            autocorrect.touchModel.reset()
            KeyFlowConstants.sharedDefaults.set(2, forKey: layoutVersionKey)
        }
        // Testing undo turned autocorrect off in whole kinds of fields and taught the decision model to
        // hold back: start both fresh once (they now forgive undos that kept corrections outweigh).
        let trustVersionKey = "autocorrectTrustVersion"
        if KeyFlowConstants.sharedDefaults.integer(forKey: trustVersionKey) < 1 {
            fieldMemory.reset()
            autocorrect.decisionModel.reset()
            KeyFlowConstants.sharedDefaults.set(1, forKey: trustVersionKey)
        }
        // Keys typed while the word lists are still loading go in plain instead of waiting for them.
        LexiconStore.shared.waitsForLoad = false
        LexiconStore.shared.preloadAsync()
        SpatialAutocorrectEngine.warmUpSpellChecker()
        BigramStore.shared.preloadAsync()
        emojiEngine.preloadAsync()
        // Contact names and your iOS text replacements are never "corrected".
        requestSupplementaryLexicon { [weak self] lexicon in
            let words = lexicon.entries.flatMap { $0.documentText.split(separator: " ").map(String.init) }
            // Entries whose shortcut differs from the text are Text Replacements ("omw" -> "On my way!").
            var replacements: [String: String] = [:]
            for e in lexicon.entries {
                let key = e.userInput.lowercased()
                // Case-only entries ("ios" -> "iOS", "nyc" -> "NYC") count too, so compare exactly.
                guard !key.isEmpty, !key.contains(where: \.isWhitespace), e.userInput != e.documentText else { continue }
                replacements[key] = e.documentText
            }
            // Entries that type exactly what they show are names from your contacts.
            let names = lexicon.entries.filter { $0.userInput == $0.documentText }
                .flatMap { $0.documentText.split(separator: " ").map(String.init) }
            DispatchQueue.main.async {
                self?.autocorrect.addTrustedWords(words)
                self?.autocorrect.setContactNames(names)
                self?.textReplacements = replacements
                self?.refreshSwipeVocabulary(force: true)
            }
        }
        swipeEngine.personalContext = { [weak self] prev, word in self?.autocorrect.personalPairBoost(previous: prev, word: word) ?? 0 }
        swipeEngine.personalBoost = { [weak self] word in self?.autocorrect.personalBoost(word) ?? 0 }
        swipeEngine.preloadAsync()
        buildHierarchy()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            // Closed keyboards pick the new look up when they next open.
            if !self.isOffScreen { self.applyTheme() }
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isClosed = false
        wasInWindow = false
        localBefore = nil
        if knownDocumentID != documentID { resetAfterOutsideChange() }
        knownDocumentID = documentID
        settingsStore.reload()
        fieldMemory.reload()
        updateFieldState()
        autocorrect.reloadUserData()
        refreshSwipeVocabulary(force: true)
        autofillStore.reload()
        emailStore.reload()
        snippetStore.reload()
        emojiEngine.reloadUserData()
        clipboardStore.refreshFromSystemPasteboard(settings: settings) { [weak self] in self?.clipboardDidLoad() }
        updateHeight()
        applyTheme()
        resetLayerForField()
        updateReturnKeyAndAutoCap()
        startShakeMonitoring()
        startObservingMusic()
        refreshTopBarNow()
    }

    // MARK: - Now Playing

    private var nowPlayingRecheckAt: TimeInterval = 0
    private var observingMusic = false

    /// Apple Music's playback state can be stale: look again shortly (the position moving means playing).
    private func recheckNowPlayingSoon() {
        let now = KeyboardClock.now()
        guard now - nowPlayingRecheckAt > 3 else { return }
        nowPlayingRecheckAt = now
        KeyboardClock.after(0.7) { [weak self] in self?.scheduleTopBarRefresh() }
    }

    /// A new song (or pressing play) updates the bar while the keyboard is open.
    private func startObservingMusic() {
        guard settings.nowPlayingPasteEnabled, !observingMusic else { return }
        observingMusic = true
        let player = MPMusicPlayerController.systemMusicPlayer
        player.beginGeneratingPlaybackNotifications()
        for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange, .MPMusicPlayerControllerPlaybackStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(musicPlayerChanged), name: name, object: player)
        }
    }

    private func stopObservingMusic() {
        guard observingMusic else { return }
        observingMusic = false
        let player = MPMusicPlayerController.systemMusicPlayer
        NotificationCenter.default.removeObserver(self, name: .MPMusicPlayerControllerNowPlayingItemDidChange, object: player)
        NotificationCenter.default.removeObserver(self, name: .MPMusicPlayerControllerPlaybackStateDidChange, object: player)
        player.endGeneratingPlaybackNotifications()
    }

    @objc private func musicPlayerChanged() {
        DispatchQueue.main.async { [weak self] in self?.scheduleTopBarRefresh() }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        wasInWindow = view.window != nil
        disableSystemGestureDelays()
        handOffForAutoFillIfNeeded()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        motion.stopAccelerometerUpdates()
        stopObservingMusic()
        autocorrect.flush()
        stats.flush()
        refreshWork?.cancel()
        autoCapRecheckWork?.cancel()
        isClosed = true
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isClosed { releaseHiddenPanels() }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !isOffScreen else { return }
        updateHeight()
    }

    public override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        guard !isOffScreen else { return }
        updateFieldState()
        noteOutsideInsertion()
        if !scrubEngine.isActive, noticeOutsideChange() { resetAfterOutsideChange() }
        if !handleHostClearedText() { resyncIfIdle() }
        if localBefore == nil { updateReturnKeyAndAutoCap() }
        scheduleTopBarRefresh()
        scheduleAutoCapRecheck()
    }

    /// The text before the caret the last time the app reported a change.
    private var lastLiveBefore: String?

    /// Text the app put in (iOS Paste, dictation, AutoFill, a song shared into the field) is never
    /// "corrected" when you carry on typing after it.
    private func noteOutsideInsertion() {
        let live = textDocumentProxy.documentContextBeforeInput ?? ""
        defer { lastLiveBefore = live }
        guard let reference = localBefore ?? lastLiveBefore else { return }
        let anchor = String(reference.suffix(40))
        let added: Substring
        if anchor.isEmpty {
            added = Substring(live)
        } else if let r = live.range(of: anchor, options: .backwards) {
            added = live[r.upperBound...]
        } else {
            return
        }
        // Several characters at once: not a keystroke the app reported late.
        guard added.count >= 8, added.contains(where: \.isLetter) else { return }
        autocorrect.noteDocumentWords(in: String(added))
    }

    /// Apps like Messages empty the field when you tap Send. Our cached copy of the text (and any
    /// pending space or half-typed word) is then stale: drop it so the next letter is capitalized
    /// and no stray leading space is inserted.
    @discardableResult
    private func handleHostClearedText() -> Bool {
        let proxyBefore = textDocumentProxy.documentContextBeforeInput ?? ""
        let proxyAfter = textDocumentProxy.documentContextAfterInput ?? ""
        guard proxyBefore.isEmpty, proxyAfter.isEmpty, !textDocumentProxy.hasText,
              let cached = localBefore, !cached.isEmpty else { return false }
        // Typing fast into an empty field: iOS still reports it empty for a moment. That's lag, not
        // Send (nobody taps Send within 0.3 s of a key); the delayed re-check catches a real clear.
        guard KeyboardClock.now() - lastEditTime > 0.3 || !isRecentOwnState("") else { return false }
        // Everything tied to the old text goes: undo history, the Restore pill, pending reverts.
        resetAfterOutsideChange()
        return true
    }

    /// textDidChange can arrive before the proxy's context has caught up with the host's edit, so
    /// look again once it has settled. Skipped if the user typed or touched Shift in the meantime.
    private var autoCapRecheckWork: DispatchWorkItem?
    private func scheduleAutoCapRecheck() {
        autoCapRecheckWork?.cancel()
        let scheduledEdit = lastEditTime
        let expectedShift = canvas.shiftState
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOffScreen, self.lastEditTime == scheduledEdit, self.canvas.shiftState == expectedShift,
                  KeyboardClock.now() - self.lastEditTime > 0.3 else { return }
            let cleared = self.handleHostClearedText()
            // Keep our copy if iOS is merely showing an older version of it.
            if !cleared, !self.isRecentOwnState(self.textDocumentProxy.documentContextBeforeInput ?? "") { self.localBefore = nil }
            self.updateReturnKeyAndAutoCap()
            if cleared { self.refreshTopBarNow() }
        }
        autoCapRecheckWork = work
        // Mid-burst it waits for a pause; after one (Send tapped) it runs before the next letter lands.
        KeyboardClock.after(max(0.06, 0.32 - (KeyboardClock.now() - lastEditTime)), execute: work)
    }

    public override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        guard !isOffScreen else { return }
        // The user tapped elsewhere or selected text: what the keyboard remembers about the old spot
        // (cached text, held-back space, undo history, the word being typed) no longer applies.
        if !scrubEngine.isActive, noticeOutsideChange() { resetAfterOutsideChange() }
        resyncIfIdle()
        // Tapping away after fixing a word in place ("exmaple" -> "example") teaches autocorrect.
        if let original = manualEditOriginal, let latest = manualEditLatest, wordAroundCursor() != latest {
            autocorrect.recordManualCorrection(from: original, to: latest, settings: settings)
            // Coming back later and typing a space after it mustn't "fix" it again.
            if latest.lowercased() != original.lowercased() { autocorrect.noteDocumentWords(in: latest) }
            manualEditOriginal = nil
            manualEditLatest = nil
        }
        // Also when the text itself looks the same as before: a tap after a pause is only a caret move.
        if !scrubEngine.isActive, currentWordTouches.isEmpty, manualEditOriginal == nil,
           KeyboardClock.now() - lastEditTime > 0.3 { noteWordAtCaret() }
        // Moving the caret isn't new text.
        lastLiveBefore = textDocumentProxy.documentContextBeforeInput ?? ""
        scheduleTopBarRefresh()
    }

    // MARK: - Setup

    private func buildHierarchy() {
        // iOS 26 draws the keyboard with rounded top corners (about 30 pt). An opaque square
        // background poked out past them, so the background is drawn with the same corners.
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.isUserInteractionEnabled = false
        backdrop.layer.cornerCurve = .continuous
        backdrop.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        if #available(iOS 26.0, *) { backdrop.layer.cornerRadius = 30 }
        view.addSubview(backdrop)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let root = UIStackView(arrangedSubviews: [topBar, surfaceContainer])
        root.axis = .vertical
        root.translatesAutoresizingMaskIntoConstraints = false
        for v in [view!, root, surfaceContainer] { v.isMultipleTouchEnabled = true }
        view.addSubview(root)
        let barHeight = topBar.heightAnchor.constraint(equalToConstant: AppleKeyboardLayout.topBarHeight)
        barHeight.isActive = true
        topBarHeightConstraint = barHeight

        canvas.translatesAutoresizingMaskIntoConstraints = false
        surfaceContainer.addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: surfaceContainer.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: surfaceContainer.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: surfaceContainer.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: surfaceContainer.bottomAnchor)
        ])
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.topAnchor.constraint(equalTo: view.topAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let h = view.heightAnchor.constraint(equalToConstant: 260)
        h.priority = UILayoutPriority(999)
        h.isActive = true
        heightConstraint = h

        canvas.delegate = self
        (view as? KeyboardInputView)?.keySurface = canvas
        topBar.delegate = self
        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeDown))
        swipeDown.direction = .down
        topBar.addGestureRecognizer(swipeDown)
        canvas.adaptiveCharacterResolver = { [weak self] point, tapped in
            guard let self else { return nil }
            // Right after pressing Backspace to fix a letter, always trust the exact key tapped.
            if self.pendingFix != nil { return tapped }
            let (word, previous) = self.typingContext()
            return self.autocorrect.resolveAdaptiveKey(at: point, currentPrefix: word, previousWords: previous, settings: self.settings, tappedKey: tapped)
        }
        canvas.spaceBarLetterResolver = { [weak self] point in self?.letterMeantBySpaceBar(at: point) }
        show(.keys)
    }

    /// iOS delays touches near the screen edges for its own edge gestures, which drops or lags fast taps
    /// on keys like Q, A, P and L. Turning off those delays makes edge keys as responsive as the rest.
    private func disableSystemGestureDelays() {
        var current: UIView? = view
        while let v = current {
            v.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
            // A finger landing while another is still down must reach the keys too (fast two-thumb typing).
            v.isMultipleTouchEnabled = true
            current = v.superview
        }
        view.window?.gestureRecognizers?.forEach {
            $0.delaysTouchesBegan = false
            $0.delaysTouchesEnded = false
        }
    }

    private func updateHeight() {
        let screen = (view.window?.windowScene?.screen ?? UIScreen.main).bounds
        // The screen can still report the old orientation while the phone turns; the keyboard's own width can't.
        let shortSide = min(screen.width, screen.height)
        let isLandscape = view.bounds.width > 0 ? view.bounds.width > shortSide + 40 : screen.width > screen.height
        heightConstraint?.constant = AppleKeyboardLayout.totalKeyboardHeight(
            isLandscape: isLandscape, screen: screen.size, showsGlobe: canvas.showsGlobeKey, settings: settings)
        topBar.isHidden = !settings.showTopMenuBar
        topBarHeightConstraint?.constant = settings.showTopMenuBar ? AppleKeyboardLayout.topBarHeight : 0
    }

    private func applyTheme() {
        let p = palette
        view.backgroundColor = .clear
        // iOS does not deliver touches that land on fully transparent pixels of a keyboard. With the
        // system backdrop showing through (a clear background), taps between keys and above the top
        // row were silently dropped, which made fast typing lose letters. A barely visible tint keeps
        // every point of the keyboard touchable.
        backdrop.backgroundColor = p.background.cgColor.alpha < Self.minimumTouchableAlpha
            ? UIColor(white: 0.5, alpha: Self.minimumTouchableAlpha)
            : p.background
        canvas.settings = settings
        canvas.palette = p
        _emojiPicker?.applyPalette(p)
        _clipboardDrawer?.applyPalette(p)
        _numPadDrawer?.apply(palette: p, settings: settings)
        if let ed = _emailDrawer {
            ed.baseEmail = settings.defaultAliasBaseEmail
            ed.applyPalette(p)
        }
        refreshTopBarNow()
    }

    private func show(_ s: Surface) {
        surface = s
        canvas.isHidden = s != .keys
        if s == .emoji {
            emojiPicker.isHidden = false
            emojiPicker.reloadData()
        } else {
            _emojiPicker?.isHidden = true
        }
        if s == .clipboard {
            clipboardDrawer.isHidden = false
            clipboardStore.refreshFromSystemPasteboard(settings: settings) { [weak self] in self?.clipboardDidLoad() }
            clipboardDrawer.reload()
        } else {
            _clipboardDrawer?.isHidden = true
        }
        if s == .reader {
            clipboardReader.isHidden = false
        } else {
            _clipboardReader?.isHidden = true
        }
        if s == .email {
            emailDrawer.isHidden = false
            emailDrawer.reload()
        } else {
            _emailDrawer?.isHidden = true
        }
        if s == .numPad {
            numPadDrawer.apply(palette: palette, settings: settings)
            numPadDrawer.isHidden = false
        } else {
            _numPadDrawer?.isHidden = true
        }
    }

    // MARK: - Shake to undo

    private func startShakeMonitoring() {
        motion.stopAccelerometerUpdates()
        guard settings.shakeToUndoEnabled, motion.isAccelerometerAvailable else { return }
        motion.accelerometerUpdateInterval = 0.08
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let a = data?.acceleration else { return }
            let g = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
            let now = KeyboardClock.now()
            if g > 2.5 && now - self.lastShakeTime > 0.9 {
                self.lastShakeTime = now
                self.performUndo()
            }
        }
    }

    // MARK: - Context helpers

    private func typingContext() -> (word: String, previous: [String]) {
        let before = beforeText
        guard !before.isEmpty else { return ("", []) }
        let parts = before.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        // A slid word has no space after it yet, but it is finished: it is context for the next word.
        if before.last?.isWhitespace == true || before.last?.isNewline == true || hasPendingSpace
            || (!lastSwipedInsertion.isEmpty && before.hasSuffix(lastSwipedInsertion)) {
            return ("", Array(parts.suffix(4)))
        }
        return (parts.last ?? "", Array(parts.dropLast().suffix(4)))
    }

    private func wordAroundCursor() -> String {
        let before = beforeText
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        let trimmed = before.hasSuffix(" ") ? String(before.dropLast()) : before
        let left = String(trimmed.reversed().prefix(while: { $0.isLetter || $0 == "'" }).reversed())
        let right = before.hasSuffix(" ") ? "" : String(after.prefix(while: { $0.isLetter || $0 == "'" }))
        return left + right
    }

    private func updateReturnKeyAndAutoCap() {
        canvas.returnKeyLabel = AppleKeyboardLayout.returnKeyLabel(for: textDocumentProxy.returnKeyType ?? .default)
        canvas.keyboardType = textDocumentProxy.keyboardType ?? .default
        if canvas.showsGlobeKey != needsInputModeSwitchKey {
            canvas.showsGlobeKey = needsInputModeSwitchKey
            updateHeight()
        }
        updateReturnKeyEnabled()
        guard canvas.shiftState != .capsLock else { return }
        let capType = textDocumentProxy.autocapitalizationType ?? .sentences
        guard settings.autoCapitalizationEnabled, capType != UITextAutocapitalizationType.none else {
            if canvas.shiftState == .shifted { canvas.shiftState = .off }
            return
        }
        let before = beforeText
        let shouldCap: Bool
        switch capType {
        case .allCharacters:
            // Codes and IDs: every letter is a capital, like Apple's keyboard.
            shouldCap = true
        case .words:
            // Names and titles: the first letter of every word.
            // A slid word gets its space with the next word, which therefore starts a new word too.
            shouldCap = before.isEmpty || before.last?.isWhitespace == true || before.last?.isNewline == true
                || hasPendingSpace || isRightAfterSwipe || before.last.map { "(\"“-/".contains($0) } == true
        default:
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            shouldCap = trimmed.isEmpty || before.hasSuffix("\n") || (before.hasSuffix(" ") && trimmed.last.map { ".!?".contains($0) } == true)
        }
        canvas.shiftState = (shouldCap || autoSpaceNext) ? .shifted : .off
    }

    /// Search-style fields grey out Return while empty. Uses our own copy of the text too, since
    /// `hasText` lags during typing.
    private func updateReturnKeyEnabled() {
        let p = textDocumentProxy
        canvas.returnKeyEnabled = p.enablesReturnKeyAutomatically != true || p.hasText || !beforeText.isEmpty
            || !(p.documentContextAfterInput ?? "").isEmpty
    }

    /// Fields that capitalize per word or every letter need Shift re-checked after each keystroke.
    private var capitalizesWithinSentences: Bool {
        let t = textDocumentProxy.autocapitalizationType ?? .sentences
        return t == .words || t == .allCharacters
    }

    /// Prose niceties ("--" to "—", a space after a comma) are wrong in URLs, addresses, usernames,
    /// passwords, codes and fields where the app turned autocorrect or spell checking off.
    private var allowsProseTransforms: Bool {
        let p = textDocumentProxy
        if p.isSecureTextEntry == true { return false }
        if let kt = p.keyboardType, [.URL, .emailAddress, .webSearch, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad].contains(kt) { return false }
        if let ct = p.textContentType, [.URL, .emailAddress, .username, .password, .newPassword, .oneTimeCode].contains(ct) { return false }
        if p.autocorrectionType == .no || p.spellCheckingType == .no { return false }
        return true
    }

    /// The iOS Text Replacement for a typed shortcut, matching the capital of its first letter.
    private func textReplacement(for word: String) -> String? {
        guard settings.expandTextReplacements, allowsProseTransforms,
              let expansion = textReplacements[word.lowercased()], expansion != word else { return nil }
        // A case-only entry ("ios" -> "iOS") is the exact spelling, however the shortcut was typed.
        if expansion.lowercased() == word.lowercased() { return expansion }
        if word.first?.isUppercase == true, let f = expansion.first, f.isLowercase {
            return f.uppercased() + expansion.dropFirst()
        }
        return expansion
    }

    private var isRightAfterSwipe: Bool {
        !lastSwipedInsertion.isEmpty && beforeText.hasSuffix(lastSwipedInsertion)
    }

    /// Any typing or bar toggle ends a status flash at once, so suggestions are never held back.
    private func clearFlash() {
        guard flash != nil else { return }
        flash = nil
        scheduleTopBarRefresh()
    }

    private func flashStatus(_ text: String, symbol: String? = nil) {
        let until = KeyboardClock.now() + 0.7
        flash = (text, symbol, until)
        refreshTopBarNow()
        KeyboardClock.after(0.72) { [weak self] in
            guard let self, let f = self.flash, f.until == until else { return }
            self.flash = nil
            self.refreshTopBarNow()
        }
    }

    // MARK: - Caret and document tracking

    /// The app's selection, ignoring one we just replaced that iOS still reports for a moment
    /// (otherwise the next fast keystroke would delete again and eat the previous letter).
    private var hostSelection: String {
        let sel = textDocumentProxy.selectedText ?? ""
        if let c = consumedSelection, c.text == sel, KeyboardClock.now() - c.time < 1.0 { return "" }
        return sel
    }
    private var consumedSelection: (text: String, time: CFTimeInterval)?
    private func afterKey(_ text: String) -> String { String(text.prefix(24)) }
    private var liveAfterKey: String { afterKey(textDocumentProxy.documentContextAfterInput ?? "") }

    /// Remembers what follows the caret the first time we edit at a new spot.
    private func captureExpectedAfterIfSettled() {
        guard expectedAfter == nil, KeyboardClock.now() - caretMovedAt > 0.5 else { return }
        expectedAfter = liveAfterKey
    }

    private func noteOwnCaretMove() {
        expectedAfter = nil
        caretMovedAt = KeyboardClock.now()
    }

    /// Whether iOS's copy of the text before the caret fits ours. During a typing burst it can trail
    /// by some keystrokes; anything else means the caret moved or the app changed the text.
    private func liveBeforeMatchesLocal(_ live: String) -> Bool {
        guard let local = localBefore, local != live else { return true }
        // Some apps (web views) only report part of the text; a matching tail is enough.
        if !live.isEmpty, local.hasSuffix(live) || live.hasSuffix(local) { return true }
        // iOS is showing one of our own recent versions (it trails fast typing and corrections).
        if isRecentOwnState(live) { return true }
        let lag = 40
        // iOS catches up within a few hundred ms of our last edit; text that still differs after a
        // pause was changed by the app (Messages emptying the field on Send).
        guard KeyboardClock.now() - lastEditTime < 0.6 else {
            return live.count >= 16 && live.hasSuffix(String(local.suffix(16)))
        }
        if live.isEmpty { return local.count <= lag }
        // iOS's copy trails ours: it equals our text from a few keystrokes ago.
        let l = Array(local.suffix(96)), v = Array(live.suffix(96))
        let window = 16
        for i in 0...min(lag, v.count - 1) {
            let pv = v[..<(v.count - i)]
            let n = min(window, pv.count)
            // A tail shorter than the window only counts when it is all the app reported.
            guard n == window || (pv.count == n && live.count <= 96) else { continue }
            let vs = pv.suffix(n)
            for j in 0...min(lag, l.count) {
                let pl = l[..<(l.count - j)]
                if pl.count >= n, pl.suffix(n).elementsEqual(vs) { return true }
            }
        }
        return false
    }

    /// True when the caret moved, text was selected, the field changed, or the app edited the text
    /// since the keyboard last looked.
    private func noticeOutsideChange() -> Bool {
        let doc = documentID
        defer { knownDocumentID = doc }
        if let known = knownDocumentID, known != doc {
            resetLayerForField()
            autocorrect.clearDocumentWords()
            return true
        }
        if !hostSelection.isEmpty { return true }
        if let expected = expectedAfter, KeyboardClock.now() - caretMovedAt > 0.5, liveAfterKey != expected { return true }
        if KeyboardClock.now() < bulkEditUntil { return false }
        return !liveBeforeMatchesLocal(textDocumentProxy.documentContextBeforeInput ?? "")
    }

    /// A new field starts on its own layer: 123 for numbers-and-punctuation fields, letters otherwise
    /// (so the 123, #+= or phone pad's +*# layer from the last field doesn't carry over).
    private func resetLayerForField() {
        let kt = textDocumentProxy.keyboardType ?? .default
        canvas.layerMode = settings.fieldSpecificLayouts && kt == .numbersAndPunctuation ? .numbers : .letters
        // Verification-code, PIN and phone fields open on the number pad; the next ordinary field
        // goes back to the letters.
        if settings.numPadInNumberFields, isDigitsField {
            if surface == .keys || surface == .numPad { show(.numPad); numPadOpenedForField = true }
        } else if numPadOpenedForField {
            numPadOpenedForField = false
            if surface == .numPad { show(.keys) }
        }
    }

    private var numPadOpenedForField = false

    /// Fields that take digits only: one-time codes, PINs, phone numbers, amounts.
    private var isDigitsField: Bool {
        if textDocumentProxy.textContentType == .oneTimeCode { return true }
        guard let kt = textDocumentProxy.keyboardType else { return false }
        return [.numberPad, .asciiCapableNumberPad, .decimalPad, .phonePad].contains(kt)
    }

    private enum AutoFillFieldKind { case code, login }

    /// Fields where iOS AutoFill (only shown by Apple's keyboard) has something to offer.
    private var autoFillFieldKind: AutoFillFieldKind? {
        let ct = textDocumentProxy.textContentType
        if ct == .oneTimeCode { return .code }
        if ct == .username || ct == .password || ct == .newPassword { return .login }
        return nil
    }

    private static let autoFillHandoffKey = "keyflow.autofillhandoff.v1"

    /// In a code field with no code to offer (or a login field, if chosen), hands over to the next
    /// keyboard once so Apple's AutoFill can fill it. Not again for the same field or within a
    /// minute, so tapping the globe to come back keeps KeyFlow.
    private func handOffForAutoFillIfNeeded() {
        guard let kind = autoFillFieldKind else { return }
        switch (settings.appleAutoFillSwitch, kind) {
        case (.never, _), (.codeFields, .login): return
        default: break
        }
        if kind == .code, settings.smartOTPAutofillPillEnabled, clipboardStore.activeOTPCode != nil { return }
        guard textDocumentProxy.documentContextBeforeInput?.isEmpty ?? true else { return }
        let defaults = UserDefaults.standard
        let doc = documentID?.uuidString ?? "none"
        let now = Date().timeIntervalSince1970
        if let last = defaults.dictionary(forKey: Self.autoFillHandoffKey),
           let at = last["at"] as? Double, now - at < 60 || (last["doc"] as? String == doc && now - at < 900) { return }
        defaults.set(["doc": doc, "at": now], forKey: Self.autoFillHandoffKey)
        KeyboardClock.after(0.05) { [weak self] in
            guard let self, !self.isOffScreen else { return }
            self.advanceToNextInputMode()
        }
    }

    /// Forgets everything tied to the old caret position.
    private func resetAfterOutsideChange() {
        editGeneration += 1
        outsideResets += 1
        // A trackpad selection belongs to the old caret spot too.
        virtualSelection = 0
        virtualCaret = nil
        trackpadSelecting = false
        localBefore = nil
        ownStates.removeAll()
        bulkEditUntil = 0
        expectedAfter = nil
        caretMovedAt = 0
        invalidateUndo()
        currentWordTouches.removeAll()
        pendingSpaceAfter = nil
        autoSpaceNext = false
        periodFromDoubleSpace = false
        lastSwipedInsertion = ""
        swipeAlternatives = []
        lastCommit = nil
        insertedTail = nil
        lastAutoCorrection = nil
        lastCorrectionWasExpansion = false
        autoRevert = nil
        replacementOpen = false
        pendingFix = nil
        lastBackspaceDeletedChar = ""
        lastScrubDeletion = nil
        emojiSearchQuery = nil
        if emojiAssignTargetWord != nil {
            emojiAssignTargetWord = nil
            _emojiPicker?.exitAssignMode()
        }
        // The word the caret landed on was already written: a space typed right after it leaves it be.
        noteWordAtCaret()
        retypeOriginal = nil
    }

    /// Remembers the word the caret just landed on, so a space typed after it leaves it be.
    private func noteWordAtCaret() {
        let live = textDocumentProxy.documentContextBeforeInput ?? ""
        guard let last = live.last, !last.isWhitespace else { wordAtCaretOnArrival = nil; return }
        wordAtCaretOnArrival = live.split(whereSeparator: \.isWhitespace).last.map(String.init)
    }

    private enum LiveCheck {
        /// iOS's own copy of the text agrees with ours and ends with the text.
        case confirmed
        /// iOS hasn't caught up with the last keystrokes yet (or reports too little text) to tell.
        case unconfirmed
        /// Both copies agree, and the text isn't there.
        case absent
        /// iOS's copy doesn't fit ours at all: the app changed the text or the caret moved.
        case diverged
    }

    /// Checks iOS's live text before the caret (not just the keyboard's own copy) for `expected` at
    /// its end. Destructive edits (replacing a word, deleting several characters, undo) need
    /// `.confirmed`: our copy alone can't tell a lagging proxy from an app that changed the text.
    private func liveTrailingCheck(_ expected: String) -> LiveCheck {
        let live = textDocumentProxy.documentContextBeforeInput ?? ""
        let local = beforeText
        func agrees(_ ours: Substring) -> Bool {
            if ours == live[...] { return true }
            // Apps may report only the end of the text, and our copy is trimmed in long documents.
            return !live.isEmpty && !ours.isEmpty && (ours.hasSuffix(live) || live.hasSuffix(ours))
        }
        if agrees(local[...]) {
            if live.hasSuffix(expected) { return .confirmed }
            return live.count < expected.count && local.hasSuffix(expected) ? .unconfirmed : .absent
        }
        // iOS's copy trails ours by a few keystrokes: it can't vouch for the newest text yet.
        var ours = local[...]
        for _ in 0..<min(48, local.count) {
            ours = ours.dropLast()
            if agrees(ours) { return local.hasSuffix(expected) ? .unconfirmed : .absent }
        }
        // An older version we produced ourselves (e.g. the word before its autocorrect): just lag.
        // It only vouches for replacing about a word: never a long span that could reach into older text.
        if isRecentOwnState(live) { return local.hasSuffix(expected) && expected.count <= 24 ? .unconfirmed : .absent }
        // Right after a long paste or scrub iOS can trail by more than that.
        return KeyboardClock.now() < bulkEditUntil ? .unconfirmed : .diverged
    }

    /// Before deleting typed text to swap in a correction: the text in front of the caret must really
    /// end with `expected`, by iOS's live copy. If the caret moved, the app changed the text, or iOS
    /// hasn't caught up enough to confirm it, nothing is replaced (callers insert only what was typed).
    private func canReplaceTrailing(_ expected: String) -> Bool {
        guard !expected.isEmpty else { return true }
        if noticeOutsideChange() {
            resetAfterOutsideChange()
            return false
        }
        guard beforeText.hasSuffix(expected) else { return false }
        switch liveTrailingCheck(expected) {
        case .confirmed: return true
        case .unconfirmed:
            // iOS's copy is an older version of ours (same text, minus our newest keystrokes). During
            // a typing burst that gap is exactly what we just typed, so the correction is safe; refusing
            // here would silently skip autocorrect for fast typists. Outside a burst, stay cautious.
            return KeyboardClock.now() - lastEditTime < 0.6
        case .absent: return false
        case .diverged:
            resetAfterOutsideChange()
            return false
        }
    }

    // MARK: - Undo bookkeeping

    private func invalidateUndo() {
        undoStack.clear()
        undoAnchor = nil
        replacementOpen = false
    }

    private func noteUndoAnchor() {
        captureExpectedAfterIfSettled()
        undoAnchor = (documentID, String(beforeText.suffix(24)), expectedAfter)
    }

    private func recordUndo(_ op: TextEditOperation) {
        undoStack.record(op)
        replacementOpen = false
        noteUndoAnchor()
    }

    /// Undo and redo are only safe while the caret is exactly where the last step left it and the
    /// text the step removes (`trailing`) is really in front of it, by iOS's live copy of the text.
    private func undoCheck(removing trailing: String) -> LiveCheck {
        guard let a = undoAnchor, a.doc == documentID, hostSelection.isEmpty else { return .diverged }
        if let after = a.after, KeyboardClock.now() - caretMovedAt > 0.5, liveAfterKey != after { return .diverged }
        let before = beforeText
        if a.before.count < 24 ? before != a.before : !before.hasSuffix(a.before) { return .diverged }
        guard before.hasSuffix(trailing) else { return .absent }
        // Our copy fits the anchor; iOS's copy must agree with it (both the anchor and the text to remove).
        return liveTrailingCheck(trailing.count > a.before.count ? trailing : a.before)
    }

    /// Runs an undo or redo once iOS confirms the text, retrying briefly while it is still catching
    /// up with fast typing. Anything that contradicts the history clears it.
    private func runUndoStep(removing trailing: () -> String?, attempt: Int, retry: @escaping () -> Void, apply: () -> Void) {
        guard let text = trailing() else {
            invalidateUndo()
            refreshTopBarNow()
            return
        }
        switch undoCheck(removing: text) {
        case .confirmed:
            apply()
        case .unconfirmed where attempt < 5:
            let generation = editGeneration
            KeyboardClock.after(0.1) { [weak self] in
                guard let self, !self.isOffScreen, self.editGeneration == generation else { return }
                retry()
            }
        default:
            invalidateUndo()
            refreshTopBarNow()
        }
    }

    private var isEmailField: Bool {
        let ct = textDocumentProxy.textContentType
        return ct == .emailAddress || ct == .username || textDocumentProxy.keyboardType == .emailAddress
    }

    // MARK: - Editing primitives

    private var beforeText: String {
        // Trust the local copy only during a typing burst; after a pause iOS's copy has caught up
        // (and the app may have changed the text, e.g. cleared it after sending).
        if let l = localBefore, KeyboardClock.now() - lastEditTime < 0.45 { return l }
        let v = textDocumentProxy.documentContextBeforeInput ?? ""
        // After a short pause iOS can still be catching up; an older version of our own text isn't news.
        if let l = localBefore, l != v, KeyboardClock.now() - lastEditTime < 2, isRecentOwnState(v) { return l }
        // Text that contradicts ours is the app's change: keep our copy so the next keystroke notices
        // it and resets what belonged to the old text, instead of quietly adopting it here.
        if let l = localBefore, l != v, !liveBeforeMatchesLocal(v) { return v }
        localBefore = v
        return v
    }

    private func noteOwnState(_ text: String) {
        let now = KeyboardClock.now()
        if let last = ownStates.last, last.text == text { ownStates[ownStates.count - 1].time = now; return }
        ownStates.append((String(text.suffix(200)), now))
        if ownStates.count > 80 { ownStates.removeFirst(ownStates.count - 80) }
    }

    /// Whether iOS's (possibly lagging) copy matches the end of a text the keyboard had within the last
    /// second. An older one (the empty field before this message) means the app changed the text.
    private func isRecentOwnState(_ live: String) -> Bool {
        let now = KeyboardClock.now()
        let tail = live.suffix(40)
        for state in ownStates.reversed() {
            guard now - state.time < 1.0 else { break }
            if live.isEmpty ? state.text.isEmpty : state.text.hasSuffix(tail) { return true }
        }
        return false
    }

    private func proxyInsert(_ text: String) {
        let base = beforeText
        captureExpectedAfterIfSettled()
        noteOwnState(base)
        textDocumentProxy.insertText(text)
        if text.count > 30 { bulkEditUntil = KeyboardClock.now() + 1.2 }
        var updated = base + text
        if updated.count > 600 { updated = String(updated.suffix(400)) }
        noteOwnState(updated)
        localBefore = updated
        lastEditTime = KeyboardClock.now()
        editGeneration += 1
    }

    private func proxyDelete(_ count: Int) {
        guard count > 0 else { return }
        var base = beforeText
        captureExpectedAfterIfSettled()
        // With text selected, the first Backspace removes the selection, not the character before it.
        let removesSelection = !hostSelection.isEmpty
        noteOwnState(base)
        for _ in 0..<count { textDocumentProxy.deleteBackward() }
        if count > 30 || scrubEngine.isActive { bulkEditUntil = KeyboardClock.now() + 1.2 }
        base.removeLast(min(removesSelection ? count - 1 : count, base.count))
        noteOwnState(base)
        localBefore = base
        lastEditTime = KeyboardClock.now()
        editGeneration += 1
    }

    private func proxyMoveCursor(by offset: Int) {
        var base = beforeText
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        if offset < 0 {
            base.removeLast(min(-offset, base.count))
        } else {
            base += String((textDocumentProxy.documentContextAfterInput ?? "").prefix(offset))
        }
        localBefore = base
        lastEditTime = KeyboardClock.now()
        editGeneration += 1
        noteOwnCaretMove()
    }

    /// Re-reads the host's text once it has settled (cursor moved by the user, app changed text).
    private func resyncIfIdle() {
        if KeyboardClock.now() - lastEditTime > 0.6 { localBefore = nil }
    }

    /// Runs a keystroke and records what it changed, so typing and deleting can be undone and redone
    /// (Shift swipe left/right, the undo button, shake) a word at a time.
    /// Up to two corrections for a selected single word (double-tapped), read with the words around it.
    private func selectionCorrections(for selected: String) -> [String] {
        guard LexiconStore.shared.isLoaded, selected.count <= 30,
              selected.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) else { return [] }
        func words(_ s: String) -> [String] {
            s.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }).map(String.init)
        }
        let previous = Array(words(textDocumentProxy.documentContextBeforeInput ?? "").suffix(3))
        let next = words(textDocumentProxy.documentContextAfterInput ?? "").first
        let lower = selected.lowercased()
        let capitalized = selected.first?.isUppercase == true
        var seen = Set([lower])
        var out: [String] = []
        for c in autocorrect.suggestions(for: lower, previousWords: previous, nextWord: next, settings: settings) {
            let key = c.word.lowercased()
            guard abs(c.word.count - selected.count) <= 2, !c.word.contains(" ") || selected.count > 3,
                  seen.insert(key).inserted else { continue }
            out.append(capitalized ? c.word.prefix(1).uppercased() + c.word.dropFirst() : c.word)
            if out.count == 2 { break }
        }
        return out
    }

    private func tracked(_ label: String, _ body: () -> Void) {
        let selected = hostSelection
        // The caret moved (or the app changed the text) since the last keystroke: start fresh there.
        if !scrubEngine.isActive, noticeOutsideChange() { resetAfterOutsideChange() }
        if !selected.isEmpty {
            // Only keystrokes replace or delete a selection; other steps (reverting a correction) wait.
            if label == "Typing" || label == "Delete" { trackedOverSelection(selected, label: label, body) }
            return
        }
        let old = beforeText
        let resets = outsideResets
        body()
        // The keystroke found the text changed under it (and cleared the history): old and new
        // describe different texts, so there is nothing to record.
        guard outsideResets == resets else { return }
        let new = beforeText
        let common = zip(old, new).prefix { $0 == $1 }.count
        let deleted = String(old.dropFirst(common)), inserted = String(new.dropFirst(common))
        // The local copy is trimmed in long documents; a huge diff means it can't be trusted.
        guard deleted.count < 200, inserted.count < 200 else {
            invalidateUndo()
            return
        }
        guard !deleted.isEmpty || !inserted.isEmpty else { return }
        // Letters typed right after replacing a selection belong to that one step.
        if replacementOpen, deleted.isEmpty, !inserted.contains(where: { $0.isWhitespace }),
           let last = undoStack.lastOperation, last.label == "Replace" {
            undoStack.replaceLast(with: TextEditOperation(deletedText: last.deletedText, insertedText: last.insertedText + inserted, label: "Replace"))
            noteUndoAnchor()
            return
        }
        replacementOpen = false
        undoStack.recordCoalescing(TextEditOperation(deletedText: deleted, insertedText: inserted, label: label))
        noteUndoAnchor()
    }

    /// A keystroke with text selected in the app. Backspace removes the selection; anything else
    /// replaces it. Either way it is one undo step that puts the selected text back.
    private func trackedOverSelection(_ selected: String, label: String, _ body: () -> Void) {
        if label == "Typing" { noteSelectedWordForLearning(selected) }
        let old = beforeText
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        consumedSelection = (selected, KeyboardClock.now())
        // Deleting a selection outright lets the app's smart delete take the space next to it too, and
        // iOS's copy of the text then keeps showing that space until the next edit, so the keyboard
        // misjudges spacing ("hello world foo" -> "hellothere foo"). Typing a space over the selection
        // and deleting it removes exactly the selected text and keeps both copies in step.
        noteOwnState(old)
        textDocumentProxy.insertText(" ")
        textDocumentProxy.deleteBackward()
        localBefore = old
        noteOwnState(old)
        lastEditTime = KeyboardClock.now()
        editGeneration += 1
        lastBackspaceDeletedChar = ""
        if label == "Delete" {
            var removed = selected
            // The space before a deleted word goes too when nothing but a space, punctuation or the end
            // of the text follows, and comes back as soon as the next word starts ("hello | foo").
            if old.last == " ", let prior = old.dropLast().last, !prior.isWhitespace,
               after.first.map({ $0.isWhitespace || ".,!?;:)]}\"'’”".contains($0) }) ?? true {
                textDocumentProxy.deleteBackward()
                let trimmed = String(old.dropLast())
                localBefore = trimmed
                noteOwnState(trimmed)
                removed = " " + selected
                pendingSpaceAfter = (String(trimmed.reversed().prefix { !$0.isWhitespace }.reversed()), false)
            }
            lastAutoCorrection = nil
            lastSwipedInsertion = ""
            recordUndo(TextEditOperation(deletedText: removed, insertedText: "", label: "Delete"))
            updateReturnKeyAndAutoCap()
            scheduleTopBarRefresh()
            return
        }
        replacingSelection = true
        let resets = outsideResets
        body()
        replacingSelection = false
        guard outsideResets == resets else { return }
        let new = beforeText
        let common = zip(old, new).prefix { $0 == $1 }.count
        let deleted = String(old.dropFirst(common)), inserted = String(new.dropFirst(common))
        guard deleted.count < 200, inserted.count < 200 else {
            invalidateUndo()
            return
        }
        recordUndo(TextEditOperation(deletedText: deleted + selected, insertedText: inserted, label: "Replace"))
        replacementOpen = !inserted.contains(where: { $0.isWhitespace })
    }

    /// Replacing a selected word by typing over it teaches autocorrect what you meant.
    private func noteSelectedWordForLearning(_ selected: String) {
        let s = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard manualEditOriginal == nil, s.count >= 2, !s.contains(" "), s.allSatisfy({ $0.isLetter || $0 == "'" }) else { return }
        manualEditOriginal = s
    }

    private func deleteBackward(_ count: Int) {
        proxyDelete(count)
    }

    private func insert(_ text: String, undoLabel: String, replacing replaced: String = "", verbatim: Bool = false) {
        if hasPendingSpace, replaced.isEmpty, let f = text.first, !f.isWhitespace, !".,!?;:'\")".contains(f) { proxyInsert(" ") }
        pendingSpaceAfter = nil
        proxyInsert(text)
        if verbatim {
            // Pasted or inserted text stays exactly as it came: the next space doesn't "fix" its last
            // word, and its words count as real words from now on.
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            insertedTail = trimmed.isEmpty ? nil : String(trimmed.suffix(48))
            autocorrect.noteDocumentWords(in: text)
            currentWordTouches.removeAll()
            lastCommit = nil
            lastAutoCorrection = nil
            pendingOutcome = nil
        }
        recordUndo(TextEditOperation(deletedText: replaced, insertedText: text, label: undoLabel))
        scheduleTopBarRefresh()
    }

    private func replaceTrailing(_ count: Int, with text: String) {
        deleteBackward(count)
        proxyInsert(text)
    }

    // MARK: - KeyboardCanvasDelegate

    /// After a slid word, a manually typed letter or number starts a new word: add the space first.
    private func spaceAfterSwipeIfNeeded(before char: String) {
        guard !lastSwipedInsertion.isEmpty, let c = char.first, c.isLetter || c.isNumber,
              beforeText.hasSuffix(lastSwipedInsertion) else { return }
        proxyInsert(" ")
        updateReturnKeyAndAutoCap()
    }

    private static let wrapPairs: [String: String] = [
        "(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "`": "`"
    ]

    public func canvasDidTapCharacter(_ char: String, normalizedPoint: CGPoint?) {
        if var q = emojiSearchQuery {
            q.append(char.lowercased())
            emojiSearchQuery = String(q.prefix(32))
            if canvas.shiftState == .shifted { canvas.shiftState = .off }
            refreshTopBarNow()
            return
        }
        clearFlash()
        // Smart selection wrapping: tapping (, ", ', [, { or ` with text selected wraps it cleanly.
        if settings.smartSelectionWrappingEnabled, let close = Self.wrapPairs[char] {
            if virtualSelection != 0, virtualSelectionIsCurrent() {
                let text = deleteVirtualSelection()
                if !text.isEmpty {
                    let wrapped = char + text + close
                    insert(wrapped, undoLabel: "Wrap", replacing: text, verbatim: true)
                    if canvas.layerMode != .letters, !isNumericField { canvas.layerMode = .letters }
                    return
                }
            } else {
                let selected = hostSelection
                if !selected.isEmpty {
                    consumedSelection = (selected, KeyboardClock.now())
                    let old = beforeText
                    textDocumentProxy.deleteBackward()
                    localBefore = old
                    noteOwnState(old)
                    let wrapped = char + selected + close
                    insert(wrapped, undoLabel: "Wrap", replacing: selected, verbatim: true)
                    if canvas.layerMode != .letters, !isNumericField { canvas.layerMode = .letters }
                    return
                }
            }
        }
        endVirtualSelection()
        let resets = outsideResets
        let shiftWasOff = canvas.shiftState == .off
        tracked("Typing") {
            var char = char
            // This keystroke found the field changed (emptied after Send without telling us): the
            // letter takes the capitalization the new spot calls for.
            if outsideResets != resets, shiftWasOff, char.count == 1, char.first?.isLowercase == true {
                updateReturnKeyAndAutoCap()
                if canvas.shiftState != .off { char = char.uppercased() }
            }
            if isSpaceBarMiss(char, at: normalizedPoint) {
                tapSpace()
            } else {
                tapCharacter(char, normalizedPoint: normalizedPoint)
            }
        }
    }

    /// A tap on the very bottom gap below Z–M right after a finished word, for a letter that word
    /// cannot continue with ("the" + rim tap below "b"): it was the space bar, just high.
    /// Row 2 centers at y = 0.84 and its bottom keycap edge is ~0.972, so only y >= 0.985 counts.
    private func isSpaceBarMiss(_ char: String, at point: CGPoint?) -> Bool {
        guard settings.autocorrectEnabled, canvas.layerMode == .letters, let p = point, p.y >= 0.985,
              char.count == 1, let c = char.first, c.isLowercase, "zxcvbnm".contains(c),
              !hasPendingSpace, !replacingSelection, pendingFix == nil, LexiconStore.shared.isLoaded else { return false }
        let word = typingContext().word
        guard word.count >= 2, word.allSatisfy(\.isLetter), autocorrect.isStrongWord(word) else { return false }
        let next = LexiconStore.shared.nextLetterDistribution(prefix: word.lowercased())
        return (next[c] ?? 0) < 0.001
    }

    /// The other way around: a tap on the top rim of the space bar, in a word that can't end there
    /// but very likely goes on with the letter right above ("goi" + rim tap below "n").
    private func letterMeantBySpaceBar(at point: CGPoint) -> Character? {
        guard settings.autocorrectEnabled, settings.adaptiveInvisibleHitboxesEnabled, canvas.layerMode == .letters,
              emojiSearchQuery == nil, !hasPendingSpace, !replacingSelection, pendingFix == nil, lastSwipedInsertion.isEmpty,
              LexiconStore.shared.isLoaded else { return nil }
        let word = typingContext().word
        guard word.count >= 2, snippetStore.expansion(for: word, settings: settings) == nil,
              textReplacement(for: word) == nil, LexiconData.contractions[word.lowercased()] == nil else { return nil }
        let above = "zxcvbnm".min { a, b in
            func off(_ c: Character) -> CGFloat { abs((AppleKeyboardLayout.normalizedQWERTYCenters[c]?.x ?? 9) - point.x) }
            return off(a) < off(b)
        }
        guard let c = above, let x = AppleKeyboardLayout.normalizedQWERTYCenters[c]?.x, abs(x - point.x) < 0.055 else { return nil }
        return autocorrect.isUnfinished(word, before: c) ? c : nil
    }

    private func tapCharacter(_ char: String, normalizedPoint: CGPoint?) {
        lastKeyTime = KeyboardClock.now()
        // A held-back space: punctuation attaches to the corrected word, anything else starts a new word.
        let attaches = char.count == 1 && ".,!?;:'’\")".contains(char)
        let deferredSpace = hasPendingSpace
        let shownSpace = hasShownSpace
        pendingSpaceAfter = nil
        if deferredSpace && !attaches { proxyInsert(" ") }
        if shownSpace && char.count == 1 && ".,!?;:".contains(char) { deleteBackward(1) }
        spaceAfterSwipeIfNeeded(before: char)
        let autoSpacePending = autoSpaceNext
        autoSpaceNext = false
        periodFromDoubleSpace = false
        let afterSwipe = !lastSwipedInsertion.isEmpty && beforeText.hasSuffix(lastSwipedInsertion)
        lastAutoCorrection = nil
        lastScrubDeletion = nil
        lastSwipedInsertion = ""
        pendingRewriteOffer = nil

        let prose = settings.smartPunctuationEnabled && allowsProseTransforms && !replacingSelection
        var out = char
        var madeDash = false
        if prose && char == "-", beforeText.hasSuffix("-"), beforeText.dropLast().last != "-" {
            proxyDelete(1)
            out = "—"
            madeDash = true
        }
        // A letter typed straight after a comma starts a new word: add the space.
        if out.count == 1, out.first?.isLetter == true,
           autoSpacePending || (prose && beforeText.hasSuffix(",") && beforeText.dropLast().last?.isLetter == true) {
            proxyInsert(" ")
        }

        if ".,!?;:".contains(out) && out.count == 1 {
            // Commit the pending autocorrect, then attach punctuation directly to the word.
            if afterSwipe || deferredSpace || replacingSelection || commitCurrentWord(trailing: out) == false {
                proxyInsert(out)
            }
        } else {
            proxyInsert(out)
        }
        // Backspace right after the automatic dash brings back the two hyphens.
        if madeDash { autoRevert = (editGeneration, "—", "--") }

        if let r = retypeOriginal {
            retypeOriginal = nil
            // The first letter typed where a deleted word was: the new word replaces it.
            if out.count == 1, out.first?.isLetter == true, manualEditOriginal == nil,
               typingContext().word.count == 1 { manualEditOriginal = r }
        }
        if manualEditOriginal != nil {
            let w = wordAroundCursor()
            if !w.isEmpty { manualEditLatest = w }
        }
        if let pt = normalizedPoint, let c = out.lowercased().first, c.isLetter {
            if let fix = pendingFix {
                autocorrect.recordInWordFix(typed: fix.character, intended: c, point: fix.normalizedPoint, settings: settings)
            }
            pendingFix = nil
            currentWordTouches.append(TouchSample(character: c, normalizedPoint: pt))
        } else if !out.allSatisfy(\.isLetter) {
            currentWordTouches.removeAll()
        }
        if canvas.shiftState == .shifted { canvas.shiftState = .off }
        if capitalizesWithinSentences { updateReturnKeyAndAutoCap() }
        // Like Apple's keyboard: after an apostrophe on the 123 layout, go back to letters (a comma
        // stays, for "1,000"; number fields never switch).
        if canvas.layerMode != .letters, out == "'", !isNumericField { canvas.layerMode = .letters }
        if ".!?".contains(out) {
            updateReturnKeyAndAutoCap()
            recordStyleSample()
            proofreadLastSentenceIfPossible()
        }
        scheduleTopBarRefresh()
    }

    public func canvasDidFlickSecondary(_ char: String) {
        // An apostrophe flicked from M is part of the word being typed ("don't"), like a tapped one.
        if char == "'" {
            canvasDidTapCharacter(char, normalizedPoint: nil)
            return
        }
        clearFlash()
        endVirtualSelection()
        tracked("Typing") { flickSecondary(char) }
    }

    private func flickSecondary(_ char: String) {
        lastKeyTime = KeyboardClock.now()
        if hasPendingSpace { proxyInsert(" ") }
        pendingSpaceAfter = nil
        spaceAfterSwipeIfNeeded(before: char)
        lastAutoCorrection = nil
        lastSwipedInsertion = ""
        currentWordTouches.removeAll()
        autoSpaceNext = false
        periodFromDoubleSpace = false
        proxyInsert(char)
        if canvas.shiftState == .shifted { canvas.shiftState = .off }
        // Fields that capitalize every word or letter turn Shift back on by their own rules.
        if capitalizesWithinSentences { updateReturnKeyAndAutoCap() }
        scheduleTopBarRefresh()
    }

    public func canvasDidCompleteSwipe(normalizedPoints: [CGPoint]) {
        clearFlash()
        let selected = hostSelection
        if noticeOutsideChange() { resetAfterOutsideChange() }
        // A word slid right after another slid word counts that one as finished (see typingContext).
        let (_, previous) = typingContext()
        pendingSpaceAfter = nil
        lastAutoCorrection = nil
        pendingRewriteOffer = nil
        let decoded = swipeEngine.decodeSwipe(normalizedPoints: normalizedPoints, previousWords: previous, settings: settings)
        guard let top = decoded.first else { return }
        // The word and its alternatives follow the field's capitals, like a typed word would.
        swipeAlternatives = decoded.dropFirst().map { casedSwipeWord($0.word) }
        let word = casedSwipeWord(top.word)
        if canvas.shiftState == .shifted { canvas.shiftState = .off }
        var text = word
        if settings.swipeAutoSpaceEnabled, let last = beforeText.last,
           !last.isWhitespace, !"([\"'".contains(last) {
            text = " " + word
        }
        lastSwipedInsertion = text
        stats.record(.word)
        stats.record(.swiped)
        insert(text, undoLabel: "Swipe", replacing: selected)
        currentWordTouches.removeAll()
        autocorrect.recordAcceptedWord(word, previousWord: previous.last, settings: settings)
        if capitalizesWithinSentences { updateReturnKeyAndAutoCap() }
    }

    /// Capitals for a slid word. Caps Lock, or Shift in a field that capitalizes every letter (codes,
    /// IDs), makes the whole word capitals; otherwise Shift (a new sentence, or each word in name and
    /// title fields) capitalizes its first letter.
    private func casedSwipeWord(_ decoded: String) -> String {
        let word = decoded == "i" ? "I" : decoded
        switch canvas.shiftState {
        case .capsLock:
            return word.uppercased()
        case .shifted:
            if textDocumentProxy.autocapitalizationType == .allCharacters { return word.uppercased() }
            guard let f = word.first else { return word }
            return String(f).uppercased() + word.dropFirst()
        default:
            return word
        }
    }

    public func canvasDidTapShift(isDoubleTap: Bool) {
        if isDoubleTap {
            canvas.shiftState = .capsLock
        } else {
            canvas.shiftState = canvas.shiftState == .off ? .shifted : .off
        }
    }

    public func canvasDidTapBackspace() {
        if var q = emojiSearchQuery {
            if q.isEmpty {
                exitEmojiSearch(returnToPicker: true)
            } else {
                q.removeLast()
                emojiSearchQuery = q
                refreshTopBarNow()
            }
            return
        }
        clearFlash()
        if virtualSelection != 0 {
            // A selection that no longer applies (field changed, caret moved) is dropped, and this
            // Backspace deletes nothing: the user meant the selection, not the text at a new caret.
            if virtualSelectionIsCurrent() { topBarDidTrigger(.selectionDelete) }
            return
        }
        tracked("Delete") { tapBackspace() }
    }

    private func tapBackspace() {
        lastKeyTime = KeyboardClock.now()
        // The space promised after a triple-space "?" is gone with whatever this deletes.
        autoSpaceNext = false
        lastBackspaceDeletedChar = ""
        pendingRewriteOffer = nil
        // Backspace right after ". " from a double space gives back the plain space ("word "), and
        // right after the automatic dash gives back "--".
        if let r = autoRevert, r.generation == editGeneration, !hasPendingSpace, beforeText.hasSuffix(r.expect),
           liveTrailingCheck(r.expect) == .confirmed {
            autoRevert = nil
            proxyDelete(r.expect.count)
            proxyInsert(r.restore)
            periodFromDoubleSpace = false
            currentWordTouches.removeAll()
            updateReturnKeyAndAutoCap()
            scheduleTopBarRefresh()
            return
        }
        autoRevert = nil
        // Backspace right after an autocorrect or a text replacement puts back what you typed, whatever
        // ended the word (space, comma, period…). If the text can't be confirmed it is a plain Backspace.
        // A snippet or Text Replacement always comes back this way, whatever the one-tap-undo setting.
        // A space (or punctuation) typed after the correction is deleted first, like any character; the
        // next Backspace, with the caret right after the corrected word, puts back what you typed.
        if let undo = lastAutoCorrection, settings.oneTapUndoAutocorrectEnabled || lastCorrectionWasExpansion {
            if beforeText.hasSuffix(undo.corrected) {
                softRevert = true
                let reverted = revertLastAutocorrection()
                softRevert = false
                if reverted { return }
            }
        }
        lastScrubDeletion = nil
        pendingSpaceAfter = nil
        if settings.swipeDeleteWholeWordOnBackspace && !lastSwipedInsertion.isEmpty,
           beforeText.hasSuffix(lastSwipedInsertion), liveTrailingCheck(lastSwipedInsertion) == .confirmed {
            deleteBackward(lastSwipedInsertion.count)
            lastSwipedInsertion = ""
            lastBackspaceDeletedChar = ""
            updateReturnKeyAndAutoCap()
            currentWordTouches.removeAll()
            scheduleTopBarRefresh()
            return
        }
        lastSwipedInsertion = ""
        lastCommit = nil
        // Only a finished word being fixed counts as a "miss" (not a word still being typed).
        if manualEditOriginal == nil && currentWordTouches.isEmpty {
            let w = wordAroundCursor()
            if w.count >= 2 { manualEditOriginal = w }
        }
        lastBackspaceDeletedChar = beforeText.last.map(String.init) ?? ""
        proxyDelete(1)
        if manualEditOriginal != nil {
            let w = wordAroundCursor()
            if !w.isEmpty, !(beforeText.last?.isWhitespace ?? true) {
                manualEditLatest = w
            } else {
                // The whole word is gone. Deleting a word isn't a correction (and backspacing on into
                // the word before starts a new edit there); typing a word in its place is.
                retypeOriginal = manualEditOriginal
                manualEditOriginal = nil
                manualEditLatest = nil
            }
        }
        pendingFix = currentWordTouches.popLast()
        if pendingFix != nil { wordWasEdited = true }
        updateReturnKeyAndAutoCap()
        scheduleTopBarRefresh()
    }

    public func canvasDidRepeatBackspace(wordMode: Bool) {
        clearFlash()
        tracked("Delete") { repeatBackspace(wordMode: wordMode) }
    }

    private func repeatBackspace(wordMode: Bool) {
        autoSpaceNext = false
        if wordMode {
            let before = beforeText
            var count = 0
            var chars = Array(before)
            while let last = chars.last, last.isWhitespace { chars.removeLast(); count += 1 }
            while let last = chars.last, !last.isWhitespace { chars.removeLast(); count += 1 }
            // Several characters at once: only when iOS confirms they are the ones in front of the caret.
            if count > 1, liveTrailingCheck(String(before.suffix(count))) == .confirmed {
                deleteBackward(count)
            } else {
                proxyDelete(1)
            }
        } else {
            proxyDelete(1)
        }
        currentWordTouches.removeAll()
        updateReturnKeyAndAutoCap()
        scheduleTopBarRefresh()
    }

    public func canvasDidBeginBackspaceScrub(startX: CGFloat, canvasWidth: CGFloat, timestamp: TimeInterval) {
        lastSwipedInsertion = ""
        currentWordTouches.removeAll()
        // The touch-down Backspace already removed (and recorded) one character; the scrub takes it
        // over so the whole gesture is a single undo step.
        scrubTapChar = lastBackspaceDeletedChar.isEmpty ? nil : lastBackspaceDeletedChar
        scrubEngine.beginSession(
            textBeforeCursorNow: beforeText,
            alreadyDeletedSuffix: lastBackspaceDeletedChar,
            startX: startX,
            canvasWidth: canvasWidth,
            timestamp: timestamp
        )
        lastBackspaceDeletedChar = ""
        updateScrubStatus()
    }

    public func canvasDidMoveBackspaceScrub(x: CGFloat, timestamp: TimeInterval) {
        switch scrubEngine.updateDrag(x: x, timestamp: timestamp, settings: settings) {
        case .none: return
        case .delete(let n): deleteBackward(n)
        case .insert(let text): proxyInsert(text)
        }
        if settings.hapticStrength != .off { selectionHaptic.selectionChanged() }
        updateScrubStatus()
    }

    public func canvasDidEndBackspaceScrub() {
        let result = scrubEngine.endSession()
        scrubStatus = nil
        manualEditOriginal = result.singleDeletedWord.flatMap { $0.count >= 2 ? $0 : nil }
        manualEditLatest = nil
        recordScrubUndo(deleted: result.deletedFullText)
        if !result.deletedFullText.isEmpty { lastScrubDeletion = result.deletedFullText }
        updateReturnKeyAndAutoCap()
        refreshTopBarNow()
    }

    public func canvasDidCancelBackspaceScrub() {
        // Whatever the drag already removed stays removed, so it still gets its undo step.
        let result = scrubEngine.endSession()
        scrubStatus = nil
        recordScrubUndo(deleted: result.deletedFullText)
        updateReturnKeyAndAutoCap()
        refreshTopBarNow()
    }

    /// One undo step for the whole Backspace gesture: the touch-down deletion is folded into the scrub's.
    private func recordScrubUndo(deleted: String) {
        if let c = scrubTapChar, let last = undoStack.lastOperation, last.label == "Delete",
           last.insertedText.isEmpty, last.deletedText.hasPrefix(c) {
            let rest = String(last.deletedText.dropFirst(c.count))
            undoStack.replaceLast(with: rest.isEmpty ? nil : TextEditOperation(deletedText: rest, label: "Delete"))
        }
        scrubTapChar = nil
        if deleted.isEmpty {
            noteUndoAnchor()
        } else {
            recordUndo(TextEditOperation(deletedText: deleted, insertedText: "", label: "Delete"))
        }
    }

    private func updateScrubStatus() {
        let s = scrubEngine.status
        if s.isRestoring {
            scrubStatus = (s.deletedWords == 0 ? "Restored" : "Restoring", "arrow.uturn.forward")
        } else if s.clearedAll {
            scrubStatus = ("Cleared", "trash")
        } else {
            let unit: String
            switch s.granularity {
            case .character: unit = s.deletedCharacters == 1 ? "letter" : "letters"
            case .word, .sentence: unit = s.deletedWords == 1 ? "word" : "words"
            }
            let n = s.granularity == .character ? s.deletedCharacters : max(1, s.deletedWords)
            scrubStatus = ("\(n) \(unit)", "delete.left")
        }
        refreshTopBarNow()
    }

    public func canvasDidTapSpace() {
        if var q = emojiSearchQuery {
            if !q.isEmpty && !q.hasSuffix(" ") {
                q.append(" ")
                emojiSearchQuery = String(q.prefix(32))
                refreshTopBarNow()
            }
            return
        }
        clearFlash()
        endVirtualSelection()
        tracked("Typing") { tapSpace() }
        // Like Apple's keyboard: space on the 123 or #+= layer goes back to letters (not in number fields).
        if canvas.layerMode != .letters, !isNumericField { canvas.layerMode = .letters }
    }

    private var isNumericField: Bool {
        guard let kt = textDocumentProxy.keyboardType else { return false }
        return [.numbersAndPunctuation, .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad].contains(kt)
    }

    private func tapSpace() {
        lastKeyTime = KeyboardClock.now()
        let now = KeyboardClock.now()
        let quick = settings.doubleSpacePeriodEnabled && allowsProseTransforms && now - lastSpaceTapTime < 0.4 && !replacingSelection
        lastSpaceTapTime = now
        pendingRewriteOffer = nil
        let afterSwipe = !lastSwipedInsertion.isEmpty && beforeText.hasSuffix(lastSwipedInsertion)
        lastSwipedInsertion = ""
        lastScrubDeletion = nil
        autoSpaceNext = false

        // Space pressed after a correction whose space was held back: add it now
        // (or, as a quick double space, the period).
        if hasPendingSpace {
            pendingSpaceAfter = nil
            if quick, let prev = beforeText.last, prev.isLetter || prev.isNumber {
                proxyInsert(". ")
                periodFromDoubleSpace = true
                autoRevert = (editGeneration, ". ", " ")
            } else {
                proxyInsert(" ")
            }
            currentWordTouches.removeAll()
            updateReturnKeyAndAutoCap()
            scheduleTopBarRefresh()
            return
        }

        if quick {
            let before = beforeText
            // Third quick space: the period becomes a question mark ("Wow   " -> "Wow?").
            if periodFromDoubleSpace, before.hasSuffix(". "), liveTrailingCheck(". ") == .confirmed {
                proxyDelete(2)
                proxyInsert("?")
                periodFromDoubleSpace = false
                autoSpaceNext = true
                updateReturnKeyAndAutoCap()
                scheduleTopBarRefresh()
                return
            }
            if before.hasSuffix(" "), let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
                proxyDelete(1)
                proxyInsert(". ")
                periodFromDoubleSpace = true
                autoRevert = (editGeneration, ". ", " ")
                currentWordTouches.removeAll()
                updateReturnKeyAndAutoCap()
                scheduleTopBarRefresh()
                return
            }
        }
        periodFromDoubleSpace = false
        // A slid word was already decoded as a whole word; don't autocorrect it again.
        if afterSwipe || replacingSelection || !commitCurrentWord(trailing: " ") {
            proxyInsert(" ")
        }
        currentWordTouches.removeAll()
        updateReturnKeyAndAutoCap()
        scheduleTopBarRefresh()
    }

    public func canvasDidMoveTrackpadCursor(by steps: Int, byWord: Bool) {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        var offset = 0
        if byWord {
            var b = Array(before), a = Array(after)
            for _ in 0..<abs(steps) {
                if steps < 0 {
                    while let c = b.last, c.isWhitespace { b.removeLast(); offset -= 1 }
                    while let c = b.last, !c.isWhitespace { b.removeLast(); offset -= 1 }
                } else {
                    while let c = a.first, c.isWhitespace { a.removeFirst(); offset += 1 }
                    while let c = a.first, !c.isWhitespace { a.removeFirst(); offset += 1 }
                }
            }
        } else {
            offset = max(-before.count, min(after.count, steps))
        }
        // Text was selected (tapping a word selects it in many apps): iOS reports the text around a
        // selection late or not at all, so move by what the finger did and let iOS keep it in bounds.
        if trackpadFromSelection || (offset == 0 && before.isEmpty && after.isEmpty && textDocumentProxy.hasText) {
            if offset == 0 { offset = byWord ? steps * 5 : steps }
            textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
            pendingSpaceAfter = nil
            localBefore = nil
            virtualCaret = nil
            lastEditTime = KeyboardClock.now()
            editGeneration += 1
            noteOwnCaretMove()
            consumedSelection = (textDocumentProxy.selectedText ?? "", KeyboardClock.now())
            lastSwipedInsertion = ""
            lastAutoCorrection = nil
            lastCommit = nil
            currentWordTouches.removeAll()
            invalidateUndo()
            refreshTopBarNow()
            return
        }
        guard offset != 0 else { return }
        moveCursorForTrackpad(by: offset)
    }

    private func moveCursorForTrackpad(by offset: Int) {
        pendingSpaceAfter = nil
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        // Where the caret is now, worked out from the text it moved across (iOS's copy catches up
        // a moment later). Keeping our copy exact means our own moves never look like outside changes.
        var newBefore: String, newAfter: String
        if offset < 0 {
            let n = min(-offset, before.count)
            newBefore = String(before.dropLast(n))
            newAfter = String(before.suffix(n)) + after
        } else {
            let n = min(offset, after.count)
            newBefore = before + after.prefix(n)
            newAfter = String(after.dropFirst(n))
        }
        if newBefore.count > 600 { newBefore = String(newBefore.suffix(400)) }
        localBefore = newBefore
        lastEditTime = KeyboardClock.now()
        if trackpadSelecting { virtualSelection -= offset }
        let v = virtualSelection
        let selected = v > 0 ? String(newAfter.prefix(v)) : v < 0 ? String(newBefore.suffix(-v)) : ""
        virtualCaret = (documentID, String(newBefore.suffix(24)), String(newAfter.prefix(24)), selected)
        editGeneration += 1
        noteOwnCaretMove()
        lastSwipedInsertion = ""
        lastAutoCorrection = nil
        lastCommit = nil
        currentWordTouches.removeAll()
        invalidateUndo()
        refreshTopBarNow()
    }

    public func canvasDidBeginTrackpad() {
        trackpadSelecting = false
        virtualSelection = 0
        // Holding space with a word selected moves the caret like it does on Apple's keyboard. The
        // selection belongs to the old spot: forget it, so the moves aren't read as outside changes.
        let selected = textDocumentProxy.selectedText ?? ""
        trackpadFromSelection = !selected.isEmpty
        if trackpadFromSelection {
            resetAfterOutsideChange()
            consumedSelection = (selected, KeyboardClock.now())
        }
        refreshTopBarNow()
    }

    public func canvasDidEndTrackpad() {
        trackpadSelecting = false
        if trackpadFromSelection {
            trackpadFromSelection = false
            localBefore = nil
            consumedSelection = nil
        }
        refreshTopBarNow()
    }

    public func canvasDidChangeTrackpadSelection(_ selecting: Bool) {
        trackpadSelecting = selecting
        if selecting { virtualSelection = 0 }
        refreshTopBarNow()
    }

    private func endVirtualSelection() {
        guard virtualSelection != 0 else { return }
        virtualSelection = 0
        refreshTopBarNow()
    }

    /// The trackpad selection is only acted on while the caret is still where the trackpad left it,
    /// in the same field, with the same text selected. Otherwise it is dropped and nothing is touched.
    private func virtualSelectionIsCurrent() -> Bool {
        guard virtualSelection != 0 else { return false }
        if !scrubEngine.isActive, noticeOutsideChange() { resetAfterOutsideChange() }
        let liveBefore = textDocumentProxy.documentContextBeforeInput ?? ""
        let liveAfter = textDocumentProxy.documentContextAfterInput ?? ""
        let text = virtualSelectedText
        guard virtualSelection != 0, let c = virtualCaret, c.doc == documentID,
              hostSelection.isEmpty,
              String(liveBefore.suffix(24)) == c.before, String(liveAfter.prefix(24)) == c.after,
              text.count == abs(virtualSelection), text == c.selected else {
            virtualSelection = 0
            virtualCaret = nil
            trackpadSelecting = false
            refreshTopBarNow()
            return false
        }
        return true
    }

    /// The text between where selecting began and the cursor.
    private var virtualSelectedText: String {
        if virtualSelection > 0 { return String((textDocumentProxy.documentContextAfterInput ?? "").prefix(virtualSelection)) }
        if virtualSelection < 0 { return String((textDocumentProxy.documentContextBeforeInput ?? "").suffix(-virtualSelection)) }
        return ""
    }

    /// Removes the selected text and returns it.
    private func deleteVirtualSelection() -> String {
        guard virtualSelectionIsCurrent() else { return "" }
        let text = virtualSelectedText
        if virtualSelection > 0 {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: text.count)
            noteOwnCaretMove()
        }
        localBefore = nil
        for _ in 0..<text.count { textDocumentProxy.deleteBackward() }
        lastEditTime = KeyboardClock.now()
        bulkEditUntil = lastEditTime + 1.2
        editGeneration += 1
        virtualSelection = 0
        return text
    }

    public func canvasDidTapReturn() {
        if emojiSearchQuery != nil {
            exitEmojiSearch(returnToPicker: false)
            return
        }
        clearFlash()
        endVirtualSelection()
        tracked("Typing") { tapReturn() }
    }

    private func tapReturn() {
        defer { pendingSpaceAfter = nil }
        // Fix the last word if needed, then send return as its own keystroke so apps treat it as Return/Send.
        if !replacingSelection { commitCurrentWord(trailing: "") }
        recordStyleSample()
        var handled = false
        if settings.smartFormattingEnabled, (textDocumentProxy.returnKeyType ?? .default) == .default {
            switch SmartFormatter.returnAction(textBeforeCursor: beforeText) {
            case .continueList(let marker):
                proxyInsert(marker)
                handled = true
            case .endList(let count):
                if canReplaceTrailing(String(beforeText.suffix(count))) {
                    proxyDelete(count)
                    handled = true
                }
            case .none:
                break
            }
        }
        if !handled { proxyInsert("\n") }
        currentWordTouches.removeAll()
        lastSwipedInsertion = ""
        lastCommit = nil
        updateReturnKeyAndAutoCap()
        scheduleTopBarRefresh()
    }

    public func canvasDidMoveTrackpadCursorVertically(by lines: Int) {
        // iOS only lets keyboards move the cursor by characters, so a line is estimated:
        // exact across real line breaks, about one wrapped line (38 characters) otherwise.
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        let width = max(12, Int(settings.cursorLineCharacters))
        var offset = 0
        if lines < 0 {
            let column = before.reversed().prefix(while: { $0 != "\n" }).count
            if column < before.count, column < width {
                let previousLine = before.dropLast(column + 1).reversed().prefix(while: { $0 != "\n" }).count
                offset = -(column + 1 + max(0, previousLine - column))
            } else {
                offset = -min(width, before.count)
            }
        } else {
            let toEnd = after.prefix(while: { $0 != "\n" }).count
            if toEnd < after.count, toEnd < width {
                let column = before.reversed().prefix(while: { $0 != "\n" }).count
                let nextLine = after.dropFirst(toEnd + 1).prefix(while: { $0 != "\n" }).count
                offset = toEnd + 1 + min(column, nextLine)
            } else {
                offset = min(width, after.count)
            }
        }
        guard offset != 0 else { return }
        moveCursorForTrackpad(by: offset)
    }

    public func canvasDidSwipeShift(right: Bool) {
        if right { topBarDidTapRedo() } else { performUndo() }
    }

    public func canvasDidSwitchLayer(_ layer: KeyboardLayer) {
        canvas.layerMode = layer
    }

    public func canvasDidTapEmojiButton() {
        if emojiSearchQuery != nil {
            exitEmojiSearch(returnToPicker: true)
            return
        }
        if surface == .emoji {
            emojiAssignTargetWord = nil
            _emojiPicker?.exitAssignMode()
            show(.keys)
        } else {
            show(.emoji)
        }
    }

    public func canvasDidTapGlobe() {
        advanceToNextInputMode()
    }

    public func canvasDidLongPressBottomLeftKey() {
        show(.emoji)
    }

    /// Holding the globe key shows the system list of keyboards, like Apple's globe.
    public func canvasHandleInputModeList(from view: UIView, with event: UIEvent) {
        handleInputModeList(from: view, with: event)
    }

    public func canvasDidChangeOneHandedMode(_ mode: OneHandedMode) {
        settingsStore.settings.oneHandedMode = mode
        applyTheme()
    }

    // MARK: - Autocorrect commit

    /// Applies autocorrect/snippets to the word before the cursor and inserts `trailing`.
    /// Returns false when there was no word to commit (caller inserts `trailing` itself).
    @discardableResult
    private func commitCurrentWord(trailing: String) -> Bool {
        let (word, previous) = typingContext()
        // Typing on after a correction means it was right, unless this word shows its space was misplaced.
        var kept = lastAutoCorrection == nil || lastAutoCorrection?.corrected == pendingOutcome?.corrected ? pendingOutcome : nil
        defer {
            if let o = kept {
                autocorrect.recordCorrectionOutcome(typed: o.typed, correction: o.corrected, kept: true, settings: settings)
                fieldMemory.noteAcceptance(fieldKey)
            }
        }
        pendingOutcome = nil
        guard !word.isEmpty else {
            finalizeManualEdit(finalWord: nil)
            return false
        }
        // The caret is inside a word (the user tapped into it): splitting it is all the key should do.
        if let next = textDocumentProxy.documentContextAfterInput?.first, next.isLetter || next.isNumber || next == "'" {
            finalizeManualEdit(finalWord: nil)
            return false
        }
        lastCorrectionWasExpansion = false
        // The word is the end of something pasted or inserted (a song title): leave it exactly as it is.
        let before = beforeText
        if let tail = insertedTail, before.hasSuffix(tail), tail.hasSuffix(word) {
            lastCommit = nil
            finalizeManualEdit(finalWord: nil)
            return false
        }
        // Pasted text right before this word isn't re-read or repaired either.
        let afterInserted: Bool = {
            guard let tail = insertedTail else { return false }
            let rest = before.dropLast(word.count)
            return rest.trimmingCharacters(in: .whitespaces).hasSuffix(tail)
        }()
        autocorrect.noteFieldNames(in: String(before.dropLast(word.count).suffix(400)))
        // Inside `code`, leave the text exactly as typed.
        if settings.smartFormattingEnabled, SmartFormatter.isInsideCode(beforeText) {
            if !trailing.isEmpty { proxyInsert(trailing) }
            return true
        }

        // Your snippets, then your iOS Text Replacements. Backspace (or the quoted original in the bar)
        // puts the shortcut back, like an autocorrection.
        if let expanded = snippetStore.expansion(for: word, settings: settings) ?? textReplacement(for: word) {
            guard canReplaceTrailing(word) else {
                if !trailing.isEmpty { proxyInsert(trailing) }
                return true
            }
            replaceTrailing(word.count, with: expanded + trailing)
            lastAutoCorrection = (word, expanded)
            lastCorrectionDelimiter = trailing
            lastCorrectionWasExpansion = true
            lastCommit = nil
            manualEditOriginal = nil
            manualEditLatest = nil
            return true
        }

        var final = word
        // Until the lexicon has loaded every word would look unknown. The first word of a session can
        // finish before the background load does: wait for it here (once) rather than leave a typo.
        if !LexiconStore.shared.isLoaded { LexiconStore.shared.ensureLoaded() }
        // You went back and fixed this word yourself. Editing it in place (some letters were already
        // there) or fixing it into a real word means it's what you want: it isn't corrected again,
        // and it stays protected in this field so re-reads and later words leave it alone too.
        let untouched = wordAtCaretOnArrival == word && currentWordTouches.isEmpty && manualEditOriginal == nil
        wordAtCaretOnArrival = nil
        let handFixed = untouched || isHandFixedWord(word)
        if handFixed {
            if !untouched { autocorrect.noteDocumentWords(in: word) }
        } else if LexiconStore.shared.isLoaded, let corrected = autocorrect.bestAutocorrection(for: word, touchSamples: currentWordTouches, previousWords: previous, settings: settings) {
            if let original = manualEditOriginal, corrected.lowercased() == original.lowercased() {
                // Retyped from scratch, but autocorrect would put back the very word you removed.
                autocorrect.noteDocumentWords(in: word)
            } else {
                final = corrected
                lastAutoCorrection = (word, corrected)
                pendingOutcome = (word, corrected, currentWordTouches)
            }
        }

        var replacedPrevious = ""
        var fixedPrevious: String?
        var prevWord = previous.last

        // The space bar was hit a letter early or late, inside a word or instead of a letter
        // ("th ebest", "ont he", "tomor row", "goi g"): read the last two pieces again as one.
        var rejoined = false
        if !afterInserted, !handFixed, let lp = lastPiece, beforeText.hasSuffix("\(lp.shown) \(word)"),
           let repair = autocorrect.repairedPair(lp.typed, word, shown: lp.shown, corrected: final, previous: lp.previous, settings: settings) {
            rejoined = true
            kept = nil
            replacedPrevious = lp.shown + " "
            fixedPrevious = repair.first
            final = repair.second
            prevWord = repair.first ?? lp.previous
            pendingOutcome = nil
            autocorrect.forgetPiece(lp.shown)
            lastAutoCorrection = ("\(lp.shown) \(word)", (repair.first.map { $0 + " " } ?? "") + repair.second)
        }
        // Re-read the previous word now that the word after it is known ("sentence context").
        // A word changed only because of the words before it goes back to what you typed when the
        // word after it doesn't agree ("I no" -> "I know", then "longer" -> "I no longer").
        if !rejoined, !afterInserted, !handFixed, settings.retroactiveWordFixEnabled, settings.contextSentenceAutocorrectEnabled, let lc = lastCommit,
           beforeText.hasSuffix("\(lc.final) \(word)"),
           let better = autocorrect.bestAutocorrection(for: lc.typed, touchSamples: lc.samples, previousWords: lc.previous, nextWord: final, settings: settings)
               ?? (autocorrect.isContextFix(typed: lc.typed, fixed: lc.final) ? lc.typed : nil),
           better != lc.final, !better.contains(" ") {
            replacedPrevious = lc.final + " "
            fixedPrevious = better
            prevWord = better
            lastAutoCorrection = ("\(lc.final) \(word)", "\(better) \(final)")
        }

        lastPiece = nil

        if !rejoined, !handFixed, !afterInserted || fixedPrevious != nil, let prev = prevWord,
           let repair = autocorrect.checkRetroactiveRepair(previousWord: prev, currentWord: final, settings: settings),
           fixedPrevious != nil || beforeText.hasSuffix("\(prev) \(word)") {
            if fixedPrevious == nil { replacedPrevious = prev + " " }
            fixedPrevious = repair.fixedPrevious
            final = repair.fixedCurrent
            lastAutoCorrection = ("\(replacedPrevious)\(word)", "\(repair.fixedPrevious) \(repair.fixedCurrent)")
        }

        if fixedPrevious == nil && final == word {
            // Nothing to fix: leave the word alone and just add what was typed after it.
            if !trailing.isEmpty { proxyInsert(trailing) }
        } else if !canReplaceTrailing(replacedPrevious + word) {
            // The text in front of the caret isn't what was typed (the caret moved): change nothing.
            lastAutoCorrection = nil
            pendingOutcome = nil
            lastCommit = nil
            if !trailing.isEmpty { proxyInsert(trailing) }
            return true
        } else {
            let holdSpace = trailing == " " && settings.holdSpaceAfterCorrection
            let newText = (fixedPrevious.map { $0 + " " } ?? "") + final + (holdSpace ? "" : trailing)
            replaceTrailing(replacedPrevious.count + word.count, with: newText)
            if trailing == " " { pendingSpaceAfter = (final, !holdSpace) }
            lastCorrectionDelimiter = holdSpace ? "" : trailing
        }
        autocorrect.recordAcceptedWord(final, touchSamples: learningPaused || rejoined ? [] : currentWordTouches, previousWord: prevWord, settings: settings)
        cautionWords = max(0, cautionWords - 1)
        wordWasEdited = false
        stats.record(.word)
        if final != word || fixedPrevious != nil { stats.record(.corrected) }
        lastCommit = trailing == " " && !final.contains(" ") && !handFixed && !rejoined
            ? (word, currentWordTouches, final, Array((previous.dropLast() + [prevWord].compactMap { $0 }).suffix(4)))
            : nil
        if trailing == " ", !handFixed, !rejoined { lastPiece = (word, final, prevWord) }
        finalizeManualEdit(finalWord: final)
        return true
    }

    /// The word at the caret was a finished word you went back into and changed by hand.
    private func isHandFixedWord(_ word: String) -> Bool {
        guard let original = manualEditOriginal, !word.isEmpty else { return false }
        let w = word.lowercased()
        // Some of its letters were already there (you edited it rather than retyping all of it).
        if currentWordTouches.count < word.count { return true }
        if original.lowercased().commonPrefix(with: w).count >= 2 { return true }
        // Retyped into a real word that isn't what was there before.
        return autocorrect.isValidWord(word) && original.lowercased() != w
    }

    private func finalizeManualEdit(finalWord: String?) {
        defer { manualEditOriginal = nil; manualEditLatest = nil }
        guard let original = manualEditOriginal else { return }
        let replacement = (finalWord ?? manualEditLatest ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replacement.isEmpty else { return }
        autocorrect.recordManualCorrection(from: original, to: replacement, settings: settings)
        if replacement.lowercased() != original.lowercased() { autocorrect.noteDocumentWords(in: replacement) }
    }

    // MARK: - Suggestion bar

    private func scheduleTopBarRefresh() {
        guard !isOffScreen else { return }
        updateReturnKeyEnabled()
        refreshSwipeVocabulary()
        refreshWork?.cancel()
        // Mid-burst (keys under ~0.15 s apart) the bar waits for a pause, so ranking suggestions
        // never competes with your next tap on the main thread.
        let typingFast = KeyboardClock.now() - lastKeyTime < 0.25
        let work = DispatchWorkItem { [weak self] in self?.refreshTopBarNow() }
        refreshWork = work
        KeyboardClock.after((typingFast ? 0.15 : 0.0), execute: work)
    }

    func refreshTopBarNow() {
        refreshWork?.cancel()
        refreshWork = nil
        guard !isOffScreen, settings.showTopMenuBar else { return }
        topBar.render(state: buildTopBarState(), palette: palette)
    }

    func buildTopBarState() -> SmartTopBarState {
        var state = SmartTopBarState()
        state.toolsOpen = toolsOpen
        state.rewriteOpen = rewriteOpen
        state.showRewrite = settings.aiEnabled
        state.canUndo = settings.showUndoRedoInTopBar && undoStack.canUndo
        switch settings.topLeftButton {
        case .clipboard: state.leftButtonSymbol = "doc.on.clipboard"
        case .numPad: state.leftButtonSymbol = "number.square"
        case .hideKeyboard: state.leftButtonSymbol = "keyboard.chevron.compact.down"
        case .pauseLearning: state.leftButtonSymbol = learningPaused ? "play.circle.fill" : "pause.circle"
        case .oneHanded: state.leftButtonSymbol = "hand.raised"
        case .none: state.leftButtonSymbol = nil
        }
        state.canRedo = settings.showUndoRedoInTopBar && undoStack.canRedo

        if let query = emojiSearchQuery {
            state.emojiSearchQuery = query
            state.emojiSearchPlaceholder = emojiAssignTargetWord.map { "Default: \($0)" } ?? "Search emoji"
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                state.emojiSearchResults = emojiEngine.frequentlyUsed(limit: 16)
            } else {
                state.emojiSearchResults = emojiEngine.search(trimmed).prefix(20).map(\.glyph)
            }
            return state
        }

        if let status = scrubStatus {
            state.statusText = status.text
            state.statusSymbol = status.symbol
            return state
        }
        if let f = flash, KeyboardClock.now() < f.until {
            state.statusText = f.text
            state.statusSymbol = f.symbol
            return state
        }
        if writingToolBusy {
            state.statusText = "Rewriting"
            state.isLoading = true
            return state
        }
        if let offer = pendingRewriteOffer, KeyboardClock.now() < offer.until {
            state.items = [.word(AutocorrectCandidate(word: "Copy Rewrite", score: 0, reason: "rewrite-copy"), primary: true, quoted: false),
                           .word(AutocorrectCandidate(word: "Dismiss", score: 0, reason: "rewrite-dismiss"), primary: false, quoted: false)]
            return state
        }

        if let offer = replyOffer {
            if offer.generation == editGeneration, offer.doc == documentID {
                state.items = offer.replies.map {
                    .action(title: $0, systemImage: nil, action: .insertText($0), accent: false)
                } + [.action(title: "", systemImage: "xmark", action: .dismissReplies, accent: false)]
                return state
            }
            replyOffer = nil
        }

        // Holding the song: just its title, just the artist, or not now.
        if let menu = songMenu {
            if menu.generation == editGeneration, menu.doc == documentID {
                var only = settings
                only.nowPlayingIncludeArtist = false
                only.nowPlayingStripByWord = false
                let title = NowPlayingCleaner.format(title: menu.track.title, settings: only)
                let artist = NowPlayingCleaner.format(title: menu.track.artist, settings: only)
                if !title.isEmpty { state.items.append(.action(title: "Title", systemImage: "music.note", action: .insertText(title), accent: false)) }
                if !artist.isEmpty { state.items.append(.action(title: "Artist", systemImage: "music.mic", action: .insertText(artist), accent: false)) }
                state.items += [.action(title: "Hide", systemImage: "eye.slash", action: .hideSong(menu.text), accent: false),
                                .action(title: "", systemImage: "xmark", action: .dismissSongMenu, accent: false)]
                return state
            }
            songMenu = nil
        }

        if rewriteOpen {
            state.items = writingTools.availableActions(settings: settings).map {
                .action(title: $0.rawValue, systemImage: $0.systemIcon, action: .writingTool($0), accent: false)
            }
            return state
        }

        if let target = formatTarget {
            if target == formattingSelection, !toolsOpen {
                state.items = [.action(title: "Back", systemImage: "chevron.left", action: .toggleFormat, accent: false)]
                state.items += SmartFormatter.Style.allCases.map {
                    .action(title: $0.rawValue, systemImage: nil, action: .format($0), accent: false)
                }
                return state
            }
            formatTarget = nil
        }
        let allowInline = settings.slashCommandsEnabled && !toolsOpen && virtualSelection == 0 && hostSelection.isEmpty
        if allowInline, let command = CommandEngine.evaluate(textBeforeCursor: beforeText) {
            state.items = [.action(title: command.output, systemImage: "equal.circle", action: .runCommand(command.commandText, command.output), accent: true)]
            return state
        }
        if allowInline, let math = CommandEngine.evaluateInlineEquals(textBeforeCursor: beforeText) {
            state.items = [
                .action(title: "= \(math.output)", systemImage: "equal.circle", action: .appendMath(math.output), accent: true),
                .action(title: "Replace: \(math.output)", systemImage: nil, action: .runCommand(math.commandText, math.output), accent: false)
            ]
            return state
        }

        if allowInline, let partial = CommandEngine.partialCommand(textBeforeCursor: beforeText) {
            let matches = CommandEngine.menu(for: partial)
            if !matches.isEmpty {
                state.items = matches.map {
                    .action(title: matches.count > 3 ? $0.name : $0.example, systemImage: $0.symbol, action: .completeCommand(partial, $0.completion), accent: false)
                }
                return state
            }
        }

        if toolsOpen {
            var items: [TopBarItem] = []
            // The bar's left button already opens the clipboard when it is set to.
            if settings.clipboardHistoryEnabled && settings.topLeftButton != .clipboard {
                items.append(.action(title: "Clipboard", systemImage: "doc.on.clipboard", action: .openClipboard, accent: false))
            }
            if settings.topLeftButton != .numPad {
                items.append(.action(title: "NumPad", systemImage: "number.square", action: .openNumPad, accent: false))
            }
            if isEmailField && settings.hideMyEmailEnabled {
                items.append(.action(title: "Email", systemImage: "envelope", action: .openEmails, accent: false))
            }
            items.append(.action(title: "", systemImage: "chevron.left", action: .cursorLeft, accent: false))
            items.append(.action(title: "", systemImage: "chevron.right", action: .cursorRight, accent: false))
            items.append(.action(title: "Date", systemImage: "calendar", action: .dateStamp, accent: false))
            items.append(.action(title: "Count", systemImage: "textformat.123", action: .wordCount, accent: false))
            if settings.bottomLeftKey != .emoji {
                items.insert(.action(title: "Emoji", systemImage: "face.smiling", action: .openEmoji, accent: false), at: 0)
            }
            // The keyboard has its own globe key, except on number pads.
            if needsInputModeSwitchKey, canvas.isNumericKeypad {
                items.insert(.nextKeyboard, at: 0)
            }
            if settingsStore.settings.perFieldMemoryEnabled, settingsStore.settings.autocorrectEnabled {
                items.append(.action(title: fieldAutocorrectOff ? "Autocorrect On Here" : "Autocorrect Off Here",
                                     systemImage: "textformat.abc.dottedunderline", action: .toggleFieldAutocorrect, accent: fieldAutocorrectOff))
            }
            state.items = items
            return state
        }

        if virtualSelection != 0 || trackpadSelecting {
            let text = virtualSelectedText
            let n = text.count
            let preview = n == 0 ? "Selecting" : "\(n) selected"
            state.items = [.action(title: preview, systemImage: "selection.pin.in.out", action: .selectionCopy, accent: true)]
            if n > 0 {
                state.items += [
                    .action(title: "Aa", systemImage: nil, action: .toggleFormat, accent: false),
                    .action(title: "Cut", systemImage: "scissors", action: .selectionCut, accent: false),
                    .action(title: "Copy", systemImage: "doc.on.doc", action: .selectionCopy, accent: false),
                    .action(title: "Delete", systemImage: "delete.left", action: .selectionDelete, accent: false),
                    .action(title: "Case", systemImage: nil, action: .selectionCase, accent: false)
                ]
            }
            return state
        }

        let selected = hostSelection
        if !selected.isEmpty {
            var items: [TopBarItem] = selectionCorrections(for: selected).enumerated().map { i, word in
                .action(title: word, systemImage: nil, action: .replaceSelection(typed: selected, with: word), accent: i == 0)
            }
            guard settings.selectionCutCopyPasteBarEnabled else {
                state.items = items
                return state
            }
            items += [
                .action(title: "Aa", systemImage: nil, action: .toggleFormat, accent: false),
                .action(title: "Cut", systemImage: "scissors", action: .cut, accent: false),
                .action(title: "Copy", systemImage: "doc.on.doc", action: .copy, accent: false)
            ]
            if let clip = clipboardStore.activeBannerText {
                items.append(.action(title: "Paste", systemImage: "doc.on.clipboard", action: .paste(clip), accent: false))
            }
            if settings.showCaseCycleOnSelection {
                items.append(.action(title: "Case", systemImage: nil, action: .caseCycle, accent: false))
            }
            items.append(.action(title: "( )", systemImage: nil, action: .wrapSelection(open: "(", close: ")"), accent: false))
            items.append(.action(title: "\u{201C} \u{201D}", systemImage: nil, action: .wrapSelection(open: "\"", close: "\""), accent: false))
            if selected.contains("?") || selected.contains("\n") || selected.contains("  ") {
                items.append(.action(title: "Clean", systemImage: "sparkles", action: .cleanSelection, accent: false))
            }
            state.items = items
            return state
        }

        let (word, previous) = typingContext()

        var trailingSong: TopBarItem?
        if word.isEmpty {
            var contextual: [TopBarItem] = []
            if lastScrubDeletion != nil {
                contextual.append(.action(title: "Restore", systemImage: "arrow.uturn.backward", action: .restoreScrub, accent: true))
            }
            if settings.smartOTPAutofillPillEnabled, let otp = clipboardStore.activeOTPCode {
                contextual.append(.action(title: otp, systemImage: "key", action: .pasteOTP(otp), accent: true))
            }
            // Codes from Messages and Mail and saved passwords only show in Apple's keyboard: one tap away.
            if let kind = autoFillFieldKind, beforeText.isEmpty {
                contextual.append(.action(title: kind == .code ? "Codes" : "Passwords",
                                          systemImage: kind == .code ? "ellipsis.rectangle" : "person.badge.key",
                                          action: .nextKeyboard, accent: clipboardStore.activeOTPCode == nil))
            }
            if settings.contactAutoFillEnabled {
                for s in autofillStore.suggestions(for: textDocumentProxy.textContentType, keyboardType: textDocumentProxy.keyboardType) {
                    contextual.append(.action(title: s.value, systemImage: s.systemImage, action: .insertText(s.value), accent: false))
                }
            }
            if isEmailField && settings.hideMyEmailEnabled {
                for email in emailStore.personalEmails.prefix(2) {
                    contextual.append(.action(title: email, systemImage: "person.crop.circle", action: .insertText(email), accent: false))
                }
                contextual.append(.action(title: "Hide My Email", systemImage: "envelope.badge.shield.half.filled", action: .openEmails, accent: false))
            }
            if let track = nowPlaying.pillTrack(returnKeyType: textDocumentProxy.returnKeyType ?? .default, settings: settings) {
                let text = NowPlayingCleaner.format(title: track.title, artist: track.artist, settings: settings)
                if text != dismissedNowPlayingText {
                    // Mid-sentence the song must not push out the next-word predictions: it shrinks to a note.
                    if beforeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let shown = NowPlayingCleaner.display(title: track.title, artist: track.artist, settings: settings)
                        contextual.append(.song(title: shown.title, artist: shown.artist, text: text))
                    } else {
                        trailingSong = .action(title: "", systemImage: "music.note", action: .nowPlaying(text), accent: false)
                    }
                }
            } else if nowPlaying.unsureAboutPlayback {
                recheckNowPlayingSoon()
            }
            // The clipboard stays in the bar whenever the field is empty; scroll sideways to read long text.
            if settings.persistentClipboardPastePillEnabled, let clip = clipboardStore.activeBannerText,
               beforeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let chip = ClipboardItem(text: clip).chip
                contextual.append(.clipboard(title: chip.title, detail: chip.detail, full: clip))
                // A copied message, in a field that sends or takes text (not a search): offer to answer it.
                let returnKey = textDocumentProxy.returnKeyType ?? .default
                if returnKey == .default || returnKey == .send, !isEmailField, let message = messageToAnswer,
                   message.contains(where: \.isWhitespace), !message.lowercased().hasPrefix("http"), smartReplyAvailable {
                    contextual.append(.action(title: "", systemImage: "arrowshape.turn.up.left", action: .smartReply, accent: false))
                }
            }
            if !contextual.isEmpty {
                state.items = contextual
                return state
            }
        }

        guard settings.showWordSuggestionsInTopBar else { return state }

        if !lastSwipedInsertion.isEmpty, !swipeAlternatives.isEmpty, beforeText.hasSuffix(lastSwipedInsertion) {
            let current = lastSwipedInsertion.trimmingCharacters(in: .whitespaces)
            state.items = [.word(AutocorrectCandidate(word: current, score: 0, reason: "swipe-keep"), primary: true, quoted: false)]
                + swipeAlternatives.prefix(2).map { .word(AutocorrectCandidate(word: $0, score: 0, reason: "swipe-alt"), primary: false, quoted: false) }
            return state
        }

        if settings.suggestionBarMode != .words {
            state.items = minimalBarItems(word: word, previous: previous)
            return state
        }

        var slots: [TopBarItem] = []
        if let undo = lastAutoCorrection, word.isEmpty, settings.oneTapUndoAutocorrectEnabled {
            slots.append(.word(AutocorrectCandidate(word: undo.original, score: 0, reason: "undo-autocorrect"), primary: false, quoted: true))
        }
        let candidates: [AutocorrectCandidate]
        if let expanded = snippetStore.expansion(for: word, settings: settings) ?? textReplacement(for: word) {
            candidates = [AutocorrectCandidate(word: expanded, score: 999, isAutoCommit: true, reason: "snippet"),
                          AutocorrectCandidate(word: word, score: 0, reason: "literal")]
        } else {
            candidates = autocorrect.suggestions(for: word, touchSamples: currentWordTouches, previousWords: previous, settings: settings)
        }

        if word.isEmpty {
            // Next-word predictions: most likely in the middle, like QuickType.
            let p = Array(candidates.prefix(3))
            let ordered = p.count == 3 ? [p[1], p[0], p[2]] : p
            if settings.phrasePredictionsEnabled, let phrase = autocorrect.phrasePrediction(previousWords: previous) {
                slots.append(.word(AutocorrectCandidate(word: phrase, score: 0, reason: "phrase"), primary: false, quoted: false))
                slots += p.prefix(2).filter { !phrase.hasPrefix($0.word) }.map { .word($0, primary: false, quoted: false) }
            } else {
                slots += ordered.map { .word($0, primary: false, quoted: false) }
            }
        } else {
            let literal = candidates.first { $0.word == word } ?? AutocorrectCandidate(word: word, score: 0, reason: "literal")
            var others = candidates.filter { $0.word != word }
            let pending = candidates.first?.isAutoCommit == true && candidates.first?.word != word
            // Real words that are often meant as contractions ("your" → "you're", "ill" → "I'll") are
            // offered right next to what was typed, never applied automatically.
            if !pending, settings.smartContractionsEnabled, allowsProseTransforms {
                for alt in LexiconData.contractionAlternatives(for: word).reversed() where !others.contains(where: { $0.word == alt }) {
                    others.insert(AutocorrectCandidate(word: alt, score: 0, reason: "contraction"), at: 0)
                }
            }
            slots.append(.word(literal, primary: false, quoted: true))
            if let best = others.first { slots.append(.word(best, primary: pending, quoted: false)) }
            if others.count > 1 { slots.append(.word(others[1], primary: false, quoted: false)) }
        }
        // "your right" -> "you're right": offered once the second word is there, never applied on its own.
        if let pair = contextualPairOffer(word: word, previous: previous) {
            let item = TopBarItem.word(AutocorrectCandidate(word: pair.display, score: 0, reason: "pair"), primary: false, quoted: false)
            if word.isEmpty {
                let at = slots.firstIndex { if case .word(let c, _, _) = $0 { return c.reason != "undo-autocorrect" }; return true } ?? slots.count
                slots.insert(item, at: at)
            } else {
                // Next to what was typed, after the correction space will make (if any).
                let pendingFix = slots.count > 1 && { if case .word(_, true, _) = slots[1] { return true }; return false }()
                slots.insert(item, at: min(slots.count, pendingFix ? 2 : 1))
            }
        }

        pendingFormat = nil
        if settings.smartFormattingEnabled, let f = SmartFormatter.suggestion(textBeforeCursor: beforeText) {
            pendingFormat = f
            // A conversion shows just the part it adds, "(16.1 km)": the whole text doesn't fit a slot.
            let added = f.with.hasSuffix(")") ? f.with.range(of: " (").map { String(f.with[$0.lowerBound...].dropFirst()) } : nil
            let item = TopBarItem.word(AutocorrectCandidate(word: added ?? f.with, score: 0, reason: "format"), primary: false, quoted: false)
            if slots.count >= 3 { slots[2] = item } else { slots.append(item) }
        }
        slots = Array(slots.prefix(3))

        // Emoji join the word suggestions; they never take a word's place (the bar packs a run of
        // emoji into one slot, up to four slots).
        if settings.emojiPredictionsInTopBar {
            let target = word.isEmpty ? (previous.last ?? "") : word
            let prev = word.isEmpty ? previous.dropLast().last : previous.last
            let emojis = emojiEngine.recommendedEmojis(forWord: target, previousWord: prev, limit: settings.multipleEmojiSuggestions ? 3 : 1)
            // A strong match for the word being typed (several fitting emoji, e.g. "lmao") shows up to
            // three, but only when there is no correction pending and no strong completion or
            // contraction on offer; otherwise just the best one.
            let strongWord = slots.dropFirst().contains { item in
                guard case .word(let c, let primary, _) = item else { return false }
                return primary || ["contraction", "pair", "completion", "snippet", "format"].contains(c.reason)
            }
            let showAll = !word.isEmpty && word.count >= 3 && !strongWord && emojis.count >= 2
            slots += (showAll ? emojis : Array(emojis.prefix(1))).map { TopBarItem.emoji($0) }
        }
        if let trailingSong { slots.append(trailingSong) }
        state.items = slots
        return state
    }

    private static let questionStarters: Set<String> = ["who", "what", "what's", "whats", "when", "where", "why", "how", "is", "are",
        "do", "does", "did", "can", "could", "would", "will", "should", "shall", "am", "was", "were", "have", "has", "which", "wanna", "u", "r"]

    /// A two-word slip that is usually meant as a contraction ("your right" -> "you're right"), once the
    /// second word is typed (or just finished). `span` is the text in front of the caret it replaces.
    private func contextualPairOffer(word: String, previous: [String]) -> (span: String, display: String, replacement: String)? {
        guard settings.smartContractionsEnabled, allowsProseTransforms, !replacingSelection else { return nil }
        let before = beforeText
        let first: String, second: String, trail: String
        if !word.isEmpty {
            guard let p = previous.last else { return nil }
            (first, second, trail) = (p, word, "")
        } else {
            guard previous.count >= 2 else { return nil }
            (first, second) = (previous[previous.count - 2], previous[previous.count - 1])
            // Just finished with a space, or slid / corrected with its space still to come.
            trail = before.hasSuffix(" ") && !before.hasSuffix("  ") ? " " : ""
            guard !trail.isEmpty || hasPendingSpace || isRightAfterSwipe else { return nil }
        }
        guard let fix = LexiconData.contextualPairSuggestions["\(first.lowercased()) \(second.lowercased())"] else { return nil }
        let span = "\(first) \(second)\(trail)"
        guard before.hasSuffix(span) else { return nil }
        let rest = before.dropLast(span.count)
        guard rest.isEmpty || rest.last?.isWhitespace == true else { return nil }
        var a = fix.0
        if first.first?.isUppercase == true, let f = a.first { a = f.uppercased() + a.dropFirst() }
        let b = second.lowercased() == fix.1 ? second : fix.1
        return (span, "\(a) \(b)", "\(a) \(b) ")
    }

    /// The bar without word suggestions: only the fix space is about to make (and the undo after it),
    /// plus, in Quick Keys, punctuation ordered for the sentence and your most-used emoji.
    private func minimalBarItems(word: String, previous: [String]) -> [TopBarItem] {
        var items: [TopBarItem] = []
        if word.isEmpty {
            if let undo = lastAutoCorrection, settings.oneTapUndoAutocorrectEnabled {
                items.append(.word(AutocorrectCandidate(word: undo.original, score: 0, reason: "undo-autocorrect"), primary: false, quoted: true))
            }
        } else if let expanded = snippetStore.expansion(for: word, settings: settings) ?? textReplacement(for: word) {
            // Space will expand the snippet or Text Replacement: show it like the full bar does.
            items.append(.word(AutocorrectCandidate(word: word, score: 0, reason: "literal"), primary: false, quoted: true))
            items.append(.word(AutocorrectCandidate(word: expanded, score: 999, isAutoCommit: true, reason: "snippet"), primary: true, quoted: false))
        } else if let first = autocorrect.suggestions(for: word, touchSamples: currentWordTouches, previousWords: previous, settings: settings).first,
                  first.isAutoCommit, first.word != word {
            // What space will do, next to what you typed (tap that to keep it).
            items.append(.word(AutocorrectCandidate(word: word, score: 0, reason: "literal"), primary: false, quoted: true))
            items.append(.word(first, primary: true, quoted: false))
        }
        guard settings.suggestionBarMode == .quickKeys, items.isEmpty || word.isEmpty else { return items }

        let before = beforeText
        let start = before.lastIndex(where: { ".!?\n".contains($0) }).map { before.index(after: $0) } ?? before.startIndex
        let sentence = before[start...].trimmingCharacters(in: .whitespaces)
        if !sentence.isEmpty || !word.isEmpty {
            let first = sentence.split(separator: " ").first.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
            let keys = Self.questionStarters.contains(first) ? ["?", ",", ".", "!", "'"] : [",", ".", "?", "!", "'"]
            items += keys.map { .action(title: $0, systemImage: nil, action: .typeCharacter($0), accent: false) }
        }
        if word.isEmpty {
            items += emojiEngine.frequentlyUsed(limit: sentence.isEmpty ? 6 : 3).map { .emoji($0) }
        }
        return items
    }

    // MARK: - SmartTopBarDelegate

    public func topBarDidSelectWord(_ candidate: AutocorrectCandidate) {
        switch candidate.reason {
        case "rewrite-copy":
            if let text = pendingRewriteOffer?.text {
                clipboardStore.copyToPasteboard(text, settings: settings)
                pendingRewriteOffer = nil
                flashStatus("Copied", symbol: "doc.on.doc")
            }
            return
        case "rewrite-dismiss":
            pendingRewriteOffer = nil
            refreshTopBarNow()
            return
        default:
            break
        }
        // The suggestions were for where the caret was; if it has moved, the tap does nothing.
        if noticeOutsideChange() {
            resetAfterOutsideChange()
            refreshTopBarNow()
            return
        }
        if candidate.reason == "undo-autocorrect" {
            tracked("Revert") { revertLastAutocorrection() }
            return
        }
        if candidate.reason == "swipe-keep" { return }
        if candidate.reason == "swipe-alt" {
            guard canReplaceTrailing(lastSwipedInsertion) else { return }
            let lead = lastSwipedInsertion.hasPrefix(" ") ? " " : ""
            var word = candidate.word
            if lastSwipedInsertion.dropFirst(lead.count).first?.isUppercase == true, let f = word.first { word = String(f).uppercased() + word.dropFirst() }
            let (_, previous) = typingContext()
            let old = lastSwipedInsertion, new = lead + word
            replaceTrailing(old.count, with: new)
            lastSwipedInsertion = new
            swipeAlternatives = []
            // The slid word's undo step now inserts the chosen word (still one step), and the undo
            // anchor moves to the text as it is now.
            if let last = undoStack.lastOperation, last.label == "Swipe", last.insertedText == old {
                undoStack.replaceLast(with: TextEditOperation(deletedText: last.deletedText, insertedText: new, label: "Swipe"))
            } else {
                undoStack.record(TextEditOperation(deletedText: old, insertedText: new, label: "Swipe"))
            }
            replacementOpen = false
            noteUndoAnchor()
            // Choosing an alternative teaches slide-to-type to prefer it here next time.
            for _ in 0..<2 { autocorrect.recordAcceptedWord(word, previousWord: previous.dropLast().last, settings: settings) }
            scheduleTopBarRefresh()
            return
        }
        if candidate.reason == "pair" {
            let (word, previous) = typingContext()
            guard let pair = contextualPairOffer(word: word, previous: previous), pair.display == candidate.word,
                  canReplaceTrailing(pair.span) else {
                refreshTopBarNow()
                return
            }
            replaceTrailing(pair.span.count, with: pair.replacement)
            recordUndo(TextEditOperation(deletedText: pair.span, insertedText: pair.replacement, label: "Word"))
            pendingSpaceAfter = nil
            pendingOutcome = nil
            currentWordTouches.removeAll()
            lastAutoCorrection = nil
            lastSwipedInsertion = ""
            lastCommit = nil
            manualEditOriginal = nil
            manualEditLatest = nil
            updateReturnKeyAndAutoCap()
            scheduleTopBarRefresh()
            return
        }
        if candidate.reason == "format" {
            guard let f = pendingFormat, canReplaceTrailing(f.replace) else { return }
            replaceTrailing(f.replace.count, with: f.with)
            recordUndo(TextEditOperation(deletedText: f.replace, insertedText: f.with, label: "Format"))
            currentWordTouches.removeAll()
            scheduleTopBarRefresh()
            return
        }
        let (word, previous) = typingContext()
        if word.isEmpty {
            // Right after a slid word the prediction still needs its space in front.
            insert((isRightAfterSwipe ? " " : "") + candidate.word + " ", undoLabel: "Word")
        } else {
            guard canReplaceTrailing(word) else {
                refreshTopBarNow()
                return
            }
            // Choosing the literal word over a pending correction means "stop correcting this".
            if candidate.reason == "literal", let first = autocorrect.suggestions(for: word, previousWords: previous, settings: settings).first,
               first.isAutoCommit, first.word.lowercased() != word.lowercased() {
                autocorrect.recordRejectedCorrection(typed: word, rejectedCorrection: first.word)
                autocorrect.recordCorrectionOutcome(typed: word, correction: first.word, kept: false, touchSamples: currentWordTouches, settings: settings)
                noteFieldRejection()
            } else if candidate.word.lowercased() != word.lowercased(), !["completion", "snippet", "contraction"].contains(candidate.reason) {
                autocorrect.recordManualCorrection(from: word, to: candidate.word, settings: settings)
                // Picking the fix it didn't apply on its own means it should have.
                autocorrect.recordCorrectionOutcome(typed: word, correction: candidate.word, kept: true, settings: settings)
            }
            replaceTrailing(word.count, with: candidate.word + " ")
            recordUndo(TextEditOperation(deletedText: word, insertedText: candidate.word + " ", label: "Word"))
            // Your taps, aligned to the word you picked, train the hitboxes.
            autocorrect.recordAcceptedWord(candidate.word, touchSamples: learningPaused ? [] : currentWordTouches, previousWord: previous.last, settings: settings)
        }
        currentWordTouches.removeAll()
        lastAutoCorrection = nil
        lastSwipedInsertion = ""
        manualEditOriginal = nil
        updateReturnKeyAndAutoCap()
        scheduleTopBarRefresh()
    }

    public func topBarDidSelectEmoji(_ emoji: String) {
        let wasSearching = emojiSearchQuery != nil
        emojiSearchQuery = nil
        if let assignWord = emojiAssignTargetWord {
            completeEmojiDefaultAssignment(emoji, forWord: assignWord)
            return
        }
        if noticeOutsideChange() {
            resetAfterOutsideChange()
            refreshTopBarNow()
            return
        }
        emojiEngine.recordUsedEmoji(emoji)
        let before = beforeText
        let (word, _) = typingContext()
        // From inline search, just insert the emoji without replacing whatever word was already typed.
        if !wasSearching, !word.isEmpty {
            guard canReplaceTrailing(word) else { return }
            replaceTrailing(word.count, with: emoji + " ")
            recordUndo(TextEditOperation(deletedText: word, insertedText: emoji + " ", label: "Emoji"))
        } else {
            insert((before.isEmpty || before.last?.isWhitespace == true ? "" : " ") + emoji + " ", undoLabel: "Emoji")
        }
        currentWordTouches.removeAll()
        manualEditOriginal = nil
        manualEditLatest = nil
        lastAutoCorrection = nil
        lastCommit = nil
        lastSwipedInsertion = ""
        updateReturnKeyAndAutoCap()
        refreshTopBarNow()
    }

    public func topBarDidLongPressWord(_ candidate: AutocorrectCandidate, quoted: Bool) {
        let ignored = ["undo-autocorrect", "swipe-keep", "swipe-alt", "format", "rewrite-copy", "rewrite-dismiss", "snippet"]
        guard !ignored.contains(candidate.reason), !candidate.word.isEmpty else { return }
        if quoted {
            autocorrect.learnTrustedWord(candidate.word)
            refreshSwipeVocabulary()
            flashStatus("Learned \u{201C}\(candidate.word)\u{201D}", symbol: "checkmark.circle")
        } else {
            let (word, _) = typingContext()
            autocorrect.forgetLearnedWord(candidate.word, forTyped: word.isEmpty ? nil : word)
            refreshSwipeVocabulary()
            flashStatus("Removed \u{201C}\(candidate.word)\u{201D}", symbol: "minus.circle")
        }
    }

    public func topBarDidLongPressAction(_ action: TopBarAction) {
        switch action {
        case .pasteOTP:
            clipboardStore.clearActiveOTP(clearSystemPasteboard: true)
            flashStatus("Code Cleared", symbol: "key.slash")
        case .restoreScrub:
            lastScrubDeletion = nil
            flashStatus("Dismissed", symbol: "xmark")
        case .nowPlaying(let text):
            guard let track = nowPlaying.currentTrack() else { return }
            songMenu = (track, text, editGeneration, documentID)
            refreshTopBarNow()
        case .openClipboard:
            toolsOpen = false
            clipboardHoldAction()
        default:
            break
        }
    }

    public func topBarDidLongPressEmoji(_ emoji: String) {
        // Ignore long-press inside live emoji search results unless assigning.
        guard emojiSearchQuery == nil else { return }
        let (word, previous) = typingContext()
        let rawTarget = word.isEmpty ? (previous.last ?? "") : word
        let target = rawTarget.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        guard target.count >= 2 else { return }
        let prev = word.isEmpty ? previous.dropLast().last : previous.last
        emojiAssignTargetWord = target
        toolsOpen = false
        rewriteOpen = false
        show(.emoji)
        emojiPicker.enterAssignMode(
            forWord: target,
            currentEmoji: emoji,
            alternatives: emojiEngine.alternateEmojis(forWord: target, previousWord: prev, limit: 12),
            hasCustomDefault: emojiEngine.customDefault(forWord: target) != nil
        )
        refreshTopBarNow()
    }

    public func topBarDidCancelEmojiSearch() {
        exitEmojiSearch(returnToPicker: true)
    }

    public func topBarDidClearEmojiSearch() {
        emojiSearchQuery = ""
        refreshTopBarNow()
    }

    private func exitEmojiSearch(returnToPicker: Bool) {
        emojiSearchQuery = nil
        if returnToPicker {
            show(.emoji)
        } else {
            if emojiAssignTargetWord != nil {
                emojiAssignTargetWord = nil
                _emojiPicker?.exitAssignMode()
            }
            show(.keys)
        }
        refreshTopBarNow()
    }

    private func completeEmojiDefaultAssignment(_ emoji: String, forWord target: String) {
        emojiAssignTargetWord = nil
        emojiSearchQuery = nil
        _emojiPicker?.exitAssignMode()
        emojiEngine.setCustomDefault(emoji, forWord: target)
        emojiEngine.recordUsedEmoji(emoji)
        show(.keys)
        let before = beforeText
        let (word, _) = typingContext()
        if !word.isEmpty, word.lowercased().trimmingCharacters(in: .punctuationCharacters) == target, canReplaceTrailing(word) {
            replaceTrailing(word.count, with: emoji + " ")
            recordUndo(TextEditOperation(deletedText: word, insertedText: emoji + " ", label: "Emoji"))
        } else {
            insert((before.isEmpty || before.last?.isWhitespace == true ? "" : " ") + emoji + " ", undoLabel: "Emoji")
        }
        currentWordTouches.removeAll()
        lastAutoCorrection = nil
        lastCommit = nil
        lastSwipedInsertion = ""
        updateReturnKeyAndAutoCap()
        flashStatus("\(target) → \(emoji)", symbol: "checkmark.circle")
    }

    public func topBarDidTrigger(_ action: TopBarAction) {
        switch action {
        case .toggleFormat:
            let selected = formattingSelection
            formatTarget = formatTarget == nil && !selected.isEmpty ? selected : nil
            refreshTopBarNow()
        case .format(let style):
            let target = formatTarget
            formatTarget = nil
            defer { refreshTopBarNow() }
            guard let target, target == formattingSelection else { return }
            let styled = style.apply(to: target)
            guard styled != target else { return }
            if virtualSelection != 0 {
                guard deleteVirtualSelection() == target else { return }
            } else {
                consumedSelection = (target, KeyboardClock.now())
            }
            insert(styled, undoLabel: style.rawValue, replacing: target, verbatim: true)
        case .cut:
            guard let s = textDocumentProxy.selectedText, !s.isEmpty else { return }
            clipboardStore.copyToPasteboard(s, settings: settings)
            let before = beforeText
            textDocumentProxy.deleteBackward()
            localBefore = before
            lastEditTime = KeyboardClock.now()
            editGeneration += 1
            recordUndo(TextEditOperation(deletedText: s, insertedText: "", label: "Cut"))
            flashStatus("Cut", symbol: "scissors")
        case .copy:
            guard let s = textDocumentProxy.selectedText, !s.isEmpty else { return }
            clipboardStore.copyToPasteboard(s, settings: settings)
            flashStatus("Copied", symbol: "doc.on.doc")
        case .replaceSelection(let typed, let word):
            guard textDocumentProxy.selectedText == typed else { return }
            insert(word, undoLabel: "Correct", replacing: typed)
            autocorrect.recordManualCorrection(from: typed, to: word, settings: settings)
        case .paste(let text):
            insert(ClipboardStore.pastePayload(text, settings: settings), undoLabel: "Paste", replacing: textDocumentProxy.selectedText ?? "", verbatim: true)
        case .caseCycle:
            guard let s = textDocumentProxy.selectedText, !s.isEmpty else { return }
            insert(KeyboardUndoManager.cycleCase(s), undoLabel: "Case", replacing: s)
        case .restoreScrub:
            guard let text = lastScrubDeletion else { return }
            proxyInsert(text)
            lastScrubDeletion = nil
            recordUndo(TextEditOperation(deletedText: "", insertedText: text, label: "Restore"))
        case .pasteOTP(let code):
            insert(code, undoLabel: "Code", verbatim: true)
            if settings.autoClearOTPAfterPaste { clipboardStore.clearActiveOTP() }
        case .hideSong(let text):
            songMenu = nil
            dismissedNowPlayingText = text
            flashStatus("Hidden", symbol: "music.note")
        case .dismissSongMenu:
            songMenu = nil
            refreshTopBarNow()
        case .nowPlaying(let text), .insertText(let text):
            insert(text, undoLabel: "Insert", verbatim: true)
        case .openEmails:
            toolsOpen = false
            show(.email)
        case .openClipboard:
            toolsOpen = false
            show(.clipboard)
        case .cursorLeft:
            proxyMoveCursor(by: -1)
            invalidateUndo()
        case .cursorRight:
            proxyMoveCursor(by: 1)
            invalidateUndo()
        case .dateStamp:
            insert(Self.dateStampFormatter.string(from: Date()), undoLabel: "Date", verbatim: true)
        case .writingTool(let tool):
            runWritingTool(tool)
        case .runCommand(let command, let output):
            guard canReplaceTrailing(command) else { return }
            replaceTrailing(command.count, with: output)
            recordUndo(TextEditOperation(deletedText: command, insertedText: output, label: "Command"))
        case .completeCommand(let typed, let full):
            guard canReplaceTrailing(typed) else { return }
            replaceTrailing(typed.count, with: full)
            recordUndo(TextEditOperation(deletedText: typed, insertedText: full, label: "Command"))
            currentWordTouches.removeAll()
            refreshTopBarNow()
        case .smartReply:
            runSmartReply()
        case .dismissReplies:
            replyOffer = nil
            refreshTopBarNow()
        case .openEmoji:
            toolsOpen = false
            show(.emoji)
        case .expandClipboard(let text):
            clipboardReader.show(text: text, palette: palette)
            show(.reader)
        case .toggleFieldAutocorrect:
            fieldMemory.setAutocorrectOff(!fieldAutocorrectOff, for: fieldKey)
            updateFieldState()
            toolsOpen = false
            flashStatus(fieldAutocorrectOff ? "Autocorrect Off Here" : "Autocorrect On Here", symbol: "textformat.abc.dottedunderline")
        case .undoAutocorrect:
            tracked("Revert") { revertLastAutocorrection() }
        case .selectionCopy:
            guard virtualSelectionIsCurrent() else { return }
            let text = virtualSelectedText
            guard !text.isEmpty else { return }
            clipboardStore.copyToPasteboard(text, settings: settings)
            virtualSelection = 0
            flashStatus("Copied", symbol: "doc.on.doc")
        case .selectionCut, .selectionDelete:
            let text = deleteVirtualSelection()
            guard !text.isEmpty else { return }
            recordUndo(TextEditOperation(deletedText: text, insertedText: "", label: "Delete"))
            if case .selectionCut = action {
                clipboardStore.copyToPasteboard(text, settings: settings)
                flashStatus("Cut", symbol: "scissors")
            }
            updateReturnKeyAndAutoCap()
        case .selectionCase:
            let text = deleteVirtualSelection()
            guard !text.isEmpty else { return }
            insert(KeyboardUndoManager.cycleCase(text), undoLabel: "Case", replacing: text)
        case .typeCharacter(let c):
            canvasDidTapCharacter(c, normalizedPoint: nil)
        case .nextKeyboard:
            toolsOpen = false
            advanceToNextInputMode()
            return
        case .openNumPad:
            toolsOpen = false
            show(surface == .numPad ? .keys : .numPad)
        case .appendMath(let result):
            insert(result, undoLabel: "Calculate", verbatim: true)
        case .wrapSelection(let open, let close):
            if let s = textDocumentProxy.selectedText, !s.isEmpty {
                consumedSelection = (s, KeyboardClock.now())
                let old = beforeText
                textDocumentProxy.deleteBackward()
                localBefore = old
                noteOwnState(old)
                insert(open + s + close, undoLabel: "Wrap", replacing: s, verbatim: true)
            }
        case .cleanSelection:
            if let s = textDocumentProxy.selectedText, !s.isEmpty {
                let stripped = LinkTrackerStripper.strip(in: s)
                let cleaned = stripped.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
                if cleaned != s {
                    consumedSelection = (s, KeyboardClock.now())
                    let old = beforeText
                    textDocumentProxy.deleteBackward()
                    localBefore = old
                    noteOwnState(old)
                    insert(cleaned, undoLabel: "Clean", replacing: s, verbatim: true)
                    flashStatus("Cleaned", symbol: "sparkles")
                }
            }
        case .wordCount:
            toolsOpen = false
            let full = (beforeText + (textDocumentProxy.documentContextAfterInput ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            let words = full.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            flashStatus("\(words) \(words == 1 ? "word" : "words") · \(full.count) chars", symbol: "textformat.123")
        }
        scheduleTopBarRefresh()
    }

    public func topBarDidTapUndo() { performUndo() }

    public func topBarDidTapRedo() { performRedo() }

    private func performRedo(attempt: Int = 0) {
        // Redo only where the undo left the caret, and only if the text it removes is still there.
        runUndoStep(removing: { undoStack.nextRedoOperation?.deletedText }, attempt: attempt,
                    retry: { [weak self] in self?.performRedo(attempt: attempt + 1) }) {
            guard let step = undoStack.popRedo() else { return }
            applyUndoStep(step)
        }
    }

    public func topBarDidDismissClipboard() {
        let cleared = clipboardStore.dismissActiveClipboardPill(settings: settings)
        flashStatus(cleared ? "Clipboard Cleared" : "Dismissed", symbol: cleared ? "trash" : "xmark")
    }

    public func topBarDidToggleTools() {
        formatTarget = nil
        flash = nil
        songMenu = nil
        toolsOpen.toggle()
        rewriteOpen = false
        refreshTopBarNow()
    }

    public func topBarDidToggleRewrite() {
        formatTarget = nil
        flash = nil
        songMenu = nil
        rewriteOpen.toggle()
        toolsOpen = false
        refreshTopBarNow()
    }

    private func performUndo(attempt: Int = 0) {
        // History belongs to one spot in one field. If the caret moved, the field changed, or the app
        // edited the text (a sent message), it no longer applies and undo does nothing.
        runUndoStep(removing: { undoStack.lastOperation?.insertedText }, attempt: attempt,
                    retry: { [weak self] in self?.performUndo(attempt: attempt + 1) }) {
            guard let step = undoStack.popUndo() else { return }
            applyUndoStep(step)
            if settings.hapticStrength != .off { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        }
    }

    private func applyUndoStep(_ step: UndoRedoStep) {
        deleteBackward(step.deleteBackwardCount)
        if !step.insertText.isEmpty { proxyInsert(step.insertText) }
        noteUndoAnchor()
        replacementOpen = false
        pendingSpaceAfter = nil
        lastSwipedInsertion = ""
        lastAutoCorrection = nil
        lastScrubDeletion = nil
        lastCommit = nil
        autoRevert = nil
        currentWordTouches.removeAll()
        updateReturnKeyAndAutoCap()
        refreshTopBarNow()
    }

    /// When a sentence ends, Apple Intelligence (if available) re-reads it and fixes what autocorrect missed.
    /// At the end of a sentence, Apple Intelligence (on device) reads it whole: first it picks between
    /// the close-call words KeyFlow's candidates left open, then (when turned on) proofreads it. Both are
    /// applied together as one undoable step, and only if nothing was typed in the meantime.
    private func proofreadLastSentenceIfPossible() {
        let current = settings
        let choosing = current.aiContextAutocorrectEnabled && current.autocorrectEnabled
        guard current.aiEnabled, current.aiAutoProofreadEnabled || choosing, writingTools.isAppleIntelligenceAvailable else { return }
        let before = beforeText
        let body = before.dropLast()
        let start = body.lastIndex(where: { ".!?\n".contains($0) }).map { before.index(after: $0) } ?? before.startIndex
        let sentence = before[start...].trimmingCharacters(in: .whitespaces)
        // A pasted song or link isn't rewritten.
        if let tail = insertedTail, sentence.contains(tail) || tail.contains(sentence) { return }
        let wordCount = sentence.split(separator: " ").count
        guard wordCount >= 3, sentence.count <= 220 else { return }
        let choices = choosing ? autocorrect.ambiguousWords(in: sentence, settings: current) : []
        guard current.aiAutoProofreadEnabled || !choices.isEmpty else { return }
        let generation = editGeneration
        let doc = documentID
        Task { [weak self] in
            guard let self else { return }
            var text = sentence
            if !choices.isEmpty, let picks = await self.writingTools.chooseWords(sentence: sentence, choices: choices, settings: current), !picks.isEmpty {
                text = SpatialAutocorrectEngine.applyingChoices(picks, to: sentence)
            }
            var proofread: String?
            if current.aiAutoProofreadEnabled, let result = await self.writingTools.perform(action: .fixGrammar, on: text, settings: current) {
                proofread = result.text
            }
            await MainActor.run {
                var fixed = text
                if let p = proofread, p != text, self.isSafeProofread(original: text, fixed: p) { fixed = p }
                // Only if nothing happened since the sentence ended (no typing, same field, same spot).
                guard fixed != sentence, generation == self.editGeneration, doc == self.documentID,
                      self.canReplaceTrailing(sentence) else { return }
                self.replaceTrailing(sentence.count, with: fixed)
                self.recordUndo(TextEditOperation(deletedText: sentence, insertedText: fixed, label: "Proofread"))
                self.lastAutoCorrection = (sentence, fixed)
                self.lastCorrectionDelimiter = ""
                self.lastCorrectionWasExpansion = false
                self.refreshTopBarNow()
            }
        }
    }

    /// Puts back what was typed before the last automatic change. Returns false (changing nothing)
    /// when the text in front of the caret can't be confirmed to still be the corrected text.
    @discardableResult
    private func revertLastAutocorrection() -> Bool {
        guard let undo = lastAutoCorrection else { return false }
        // What ended the word comes first, so "On my way!," finds its comma.
        let suffixes = [lastCorrectionDelimiter].filter { !$0.isEmpty } + [" ", "\n", ".", ",", "!", "?", ";", ":", ""]
        guard let suffix = suffixes.first(where: { beforeText.hasSuffix(undo.corrected + $0) }),
              canReplaceTrailing(undo.corrected + suffix) else {
            lastAutoCorrection = nil
            refreshTopBarNow()
            return false
        }
        let wasExpansion = lastCorrectionWasExpansion
        lastCorrectionWasExpansion = false
        if let o = pendingOutcome, o.corrected == undo.corrected {
            autocorrect.recordCorrectionOutcome(typed: o.typed, correction: o.corrected, kept: false, touchSamples: o.samples, settings: settings)
        }
        pendingOutcome = nil
        pendingSpaceAfter = nil
        replaceTrailing(undo.corrected.count + suffix.count, with: undo.original + suffix)
        lastCommit = nil
        // Turning a shortcut back isn't a spelling disagreement: nothing to learn from it.
        guard !wasExpansion else {
            lastAutoCorrection = nil
            refreshTopBarNow()
            return true
        }
        stats.record(.undone)
        cautionWords = 3
        if undo.original.contains(" ") {
            if !softRevert, !learningPaused { autocorrect.recordRejectedPair(typed: undo.original, repaired: undo.corrected) }
        } else if !softRevert {
            autocorrect.recordRejectedCorrection(typed: undo.original, rejectedCorrection: undo.corrected)
            noteFieldRejection()
        }
        lastAutoCorrection = nil
        refreshTopBarNow()
        return true
    }

    private func runWritingTool(_ tool: AIWritingAction) {
        if noticeOutsideChange() { resetAfterOutsideChange() }
        let selected = hostSelection
        let before = beforeText
        let target = selected.isEmpty ? before : selected
        guard !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        toolsOpen = false
        rewriteOpen = false
        writingToolBusy = true
        refreshTopBarNow()
        let current = settings
        // What the text looked like when the request started. The result replaces it only if the
        // text, caret and field are all still exactly the same.
        let generation = editGeneration
        let doc = documentID
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        Task { [weak self] in
            guard let self else { return }
            let result = await self.writingTools.perform(action: tool, on: target, settings: current)
            await MainActor.run {
                self.writingToolBusy = false
                defer { self.refreshTopBarNow() }
                guard let result, result.text != target else { return }
                let proxy = self.textDocumentProxy
                let unchanged = generation == self.editGeneration
                    && doc == self.documentID
                    && (proxy.selectedText ?? "") == selected
                    && (proxy.documentContextBeforeInput ?? "") == before
                    && (proxy.documentContextAfterInput ?? "") == after
                guard unchanged else {
                    self.offerRewrite(result.text)
                    return
                }
                self.localBefore = before
                if selected.isEmpty { self.deleteBackward(before.count) }
                self.insert(result.text, undoLabel: tool.rawValue, replacing: target)
            }
        }
    }

    /// Replies offered for the message you copied; gone as soon as you type or change field.
    private var replyOffer: (replies: [String], generation: Int, doc: UUID?)?

    /// The copied message Smart Reply answers (never a verification code).
    private var messageToAnswer: String? {
        guard let text = clipboardStore.activeBannerText?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.count >= 2, text.count <= 2000, ClipboardStore.extractOTPCode(from: text) == nil else { return nil }
        return text
    }

    /// Asked for once, off the main thread, so opening the keyboard never waits for it.
    private var aiAvailable: Bool?

    private var smartReplyAvailable: Bool {
        guard settings.aiEnabled else { return false }
        if let aiAvailable { return aiAvailable }
        aiAvailable = false
        let tools = writingTools
        Task.detached(priority: .utility) { [weak self] in
            guard tools.isAppleIntelligenceAvailable else { return }
            await MainActor.run { [weak self] in
                self?.aiAvailable = true
                self?.scheduleTopBarRefresh()
            }
        }
        return false
    }

    private func runSmartReply() {
        guard let message = messageToAnswer else { return }
        if noticeOutsideChange() { resetAfterOutsideChange() }
        toolsOpen = false
        rewriteOpen = false
        writingToolBusy = true
        refreshTopBarNow()
        let current = settings
        let generation = editGeneration
        let doc = documentID
        Task { [weak self] in
            guard let self else { return }
            let replies = await self.writingTools.replies(to: message, settings: current)
            await MainActor.run {
                self.writingToolBusy = false
                if replies.isEmpty {
                    self.flashStatus("No Reply Ideas", symbol: "exclamationmark.bubble")
                } else if generation == self.editGeneration, doc == self.documentID {
                    self.replyOffer = (replies, generation, doc)
                }
                self.refreshTopBarNow()
            }
        }
    }

    /// The text changed while the rewrite was running: don't touch it, offer the result to copy instead.
    private func offerRewrite(_ text: String) {
        pendingRewriteOffer = (text, KeyboardClock.now() + 8)
        refreshTopBarNow()
        KeyboardClock.after(8.05) { [weak self] in
            guard let self, let offer = self.pendingRewriteOffer, KeyboardClock.now() >= offer.until else { return }
            self.pendingRewriteOffer = nil
            self.refreshTopBarNow()
        }
    }

    // MARK: - EmojiPickerDelegate

    public func emojiPickerDidSelectEmoji(_ emoji: String) {
        if let target = emojiAssignTargetWord {
            completeEmojiDefaultAssignment(emoji, forWord: target)
            return
        }
        insert(emoji, undoLabel: "Emoji")
    }

    public func emojiPickerDidTapReturnToABC() {
        emojiAssignTargetWord = nil
        emojiSearchQuery = nil
        _emojiPicker?.exitAssignMode()
        show(.keys)
        refreshTopBarNow()
    }

    public func emojiPickerDidTapBackspace() {
        tracked("Delete") { proxyDelete(1) }
    }

    public func emojiPickerDidRequestSearch() {
        emojiSearchQuery = ""
        toolsOpen = false
        rewriteOpen = false
        show(.keys)
        canvas.layerMode = .letters
        canvas.shiftState = .off
        refreshTopBarNow()
    }

    public func emojiPickerDidCancelAssign() {
        emojiAssignTargetWord = nil
        emojiSearchQuery = nil
        _emojiPicker?.exitAssignMode()
        show(.keys)
        refreshTopBarNow()
    }

    public func emojiPickerDidResetAssign(forWord word: String) {
        emojiEngine.removeCustomDefault(forWord: word)
        emojiAssignTargetWord = nil
        emojiSearchQuery = nil
        _emojiPicker?.exitAssignMode()
        show(.keys)
        flashStatus("Reset \u{201C}\(word)\u{201D}", symbol: "arrow.uturn.backward")
    }
}
