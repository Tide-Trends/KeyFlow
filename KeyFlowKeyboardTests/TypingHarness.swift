import XCTest
import UIKit
import QuartzCore
import KeyFlowEngine

// MARK: - Virtual clock

/// Deterministic time for the keyboard: `KeyboardClock` reads `now` from here and every delayed block
/// (the keyboard's and the fake host's) runs only when the test advances time past it.
final class VirtualClock {
    private(set) var now: CFTimeInterval = 10_000
    private var queue: [(time: CFTimeInterval, seq: Int, tag: String, work: DispatchWorkItem)] = []
    private var seq = 0
    /// Wall-clock milliseconds spent in each delayed block, by tag ("keyboard", "host").
    private(set) var durations: [String: [Double]] = [:]

    func install() {
        KeyboardClock.now = { [unowned self] in self.now }
        KeyboardClock.scheduler = { [unowned self] delay, work in self.schedule(after: delay, tag: "keyboard", work) }
    }

    static func uninstall() {
        KeyboardClock.now = { CACurrentMediaTime() }
        KeyboardClock.scheduler = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
    }

    func schedule(after delay: TimeInterval, tag: String, _ work: DispatchWorkItem) {
        seq += 1
        queue.append((now + max(0, delay), seq, tag, work))
    }

    func schedule(after delay: TimeInterval, tag: String, _ block: @escaping () -> Void) {
        schedule(after: delay, tag: tag, DispatchWorkItem(block: block))
    }

    func advance(to t: CFTimeInterval) {
        var runs = 0
        while let i = queue.indices.min(by: { (queue[$0].time, queue[$0].seq) < (queue[$1].time, queue[$1].seq) }),
              queue[i].time <= t {
            let item = queue.remove(at: i)
            runs += 1
            if runs > 20_000 {
                XCTFail("Virtual clock: delayed work keeps rescheduling itself")
                queue.removeAll()
                return
            }
            now = max(now, item.time)
            guard !item.work.isCancelled else { continue }
            let start = CACurrentMediaTime()
            item.work.perform()
            durations[item.tag, default: []].append((CACurrentMediaTime() - start) * 1000)
        }
        now = max(now, t)
    }

    func advance(by dt: TimeInterval) { advance(to: now + dt) }
}

// MARK: - Fake host text field

/// A text field in another app, as a keyboard sees it. The true document changes the moment the keyboard
/// calls `insertText`/`deleteBackward`, but what the proxy *reports* (`documentContextBeforeInput`,
/// `hasText`, …) is a snapshot iOS delivers later: it can trail by a few edits or some milliseconds,
/// and each delivery comes with textWillChange/textDidChange (and selection) callbacks, like iOS.
final class FakeTextDocumentProxy: NSObject, UITextDocumentProxy {
    enum Lag: CustomStringConvertible {
        case none
        /// Reports the state from N proxy calls ago until typing pauses for `catchUp`.
        case edits(Int)
        /// Each state is reported T seconds after it happened.
        case time(TimeInterval)
        /// The proxy applies our own edits at once, then the host's echo of each edit arrives T later,
        /// briefly showing older text again while we keep typing.
        case echo(TimeInterval)

        var description: String {
            switch self {
            case .none: return "0"
            case .edits(let n): return "\(n)e"
            case .time(let t): return "\(Int(t * 1000))ms"
            case .echo(let t): return "echo\(Int(t * 1000))"
            }
        }
    }

    struct Snapshot: Equatable { var before = "", after = "", selected = "" }

    var lag: Lag = .none
    var catchUp: TimeInterval = 0.25
    var callbackDelay: TimeInterval = 0.006
    var textCallbacks = true
    var selectionCallbacks = true
    /// Apps like Slack send when Return is typed: the field empties instead of getting a newline.
    var sendOnReturn = false
    /// Report only the current paragraph before the caret (many hosts stop at a newline).
    var paragraphOnly = false
    /// Report at most this many characters before the caret.
    var contextLimit: Int?
    /// textDidChange arrives before the new text is readable (the update lands just after).
    var callbacksBeforeUpdate = false
    weak var controller: UIInputViewController?
    let clock: VirtualClock

    private(set) var truth = Snapshot()
    private var states: [Snapshot] = [Snapshot()]
    private var delivered = 0
    private(set) var reported = Snapshot()

    var document: String { truth.before + truth.selected + truth.after }

    init(clock: VirtualClock) { self.clock = clock }

    // UITextDocumentProxy
    var documentContextBeforeInput: String? {
        var b = Substring(reported.before)
        if paragraphOnly, let nl = b.lastIndex(of: "\n") { b = b[b.index(after: nl)...] }
        if let limit = contextLimit { b = b.suffix(limit) }
        return b.isEmpty ? nil : String(b)
    }
    var documentContextAfterInput: String? { reported.after.isEmpty ? nil : reported.after }
    var selectedText: String? { reported.selected.isEmpty ? nil : reported.selected }
    var documentInputMode: UITextInputMode? { nil }
    var documentIdentifier = UUID()
    var hasText: Bool { !(reported.before + reported.after + reported.selected).isEmpty }

    // UITextInputTraits
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var autocorrectionType: UITextAutocorrectionType = .default
    var spellCheckingType: UITextSpellCheckingType = .default
    var enablesReturnKeyAutomatically = false
    var isSecureTextEntry = false
    var keyboardAppearance: UIKeyboardAppearance = .default
    var textContentType: UITextContentType! = nil

    func insertText(_ text: String) {
        if sendOnReturn, text == "\n" {
            mutate(selection: true) { $0 = Snapshot() }
            return
        }
        mutate(selection: true) { s in
            s.selected = ""
            s.before += text
        }
    }

    func deleteBackward() {
        mutate(selection: true) { s in
            if !s.selected.isEmpty { s.selected = "" } else if !s.before.isEmpty { s.before.removeLast() }
        }
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        mutate(selection: true) { s in
            s.before += s.selected
            s.selected = ""
            if offset < 0 {
                let n = min(-offset, s.before.count)
                s.after = String(s.before.suffix(n)) + s.after
                s.before.removeLast(n)
            } else {
                let n = min(offset, s.after.count)
                s.before += s.after.prefix(n)
                s.after.removeFirst(n)
            }
        }
    }

    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}

    // Outside events

    /// The app empties the field (Messages after Send).
    func hostClear() { mutate(selection: true) { $0 = Snapshot() } }

    /// The user taps to put the caret `offset` characters from the start.
    func userPlaceCaret(at offset: Int) {
        mutate(selection: true) { s in
            let all = s.before + s.selected + s.after
            s.before = String(all.prefix(offset))
            s.after = String(all.dropFirst(offset))
            s.selected = ""
        }
    }

    /// Starts over with a field showing `text` (already settled).
    func reset(to text: String = "") {
        truth = Snapshot(before: text)
        states = [truth]
        delivered = 0
        reported = truth
    }

    func resetSelection(before: String, selected: String, after: String = "") {
        truth = Snapshot(before: before, after: after, selected: selected)
        states = [truth]
        delivered = 0
        reported = truth
    }

    private func mutate(selection: Bool, _ change: (inout Snapshot) -> Void) {
        change(&truth)
        states.append(truth)
        let index = states.count - 1
        switch lag {
        case .none:
            clock.schedule(after: callbackDelay, tag: "host") { [weak self] in self?.deliver(index, selection: selection) }
        case .time(let t):
            clock.schedule(after: t, tag: "host") { [weak self] in self?.deliver(index, selection: selection) }
        case .echo(let t):
            reported = truth
            clock.schedule(after: t, tag: "host") { [weak self] in self?.deliver(index, selection: selection, regress: true) }
        case .edits(let n):
            if index - n > delivered {
                clock.schedule(after: callbackDelay, tag: "host") { [weak self] in self?.deliver(index - n, selection: selection) }
            }
            clock.schedule(after: catchUp, tag: "host") { [weak self] in
                guard let self, self.states.count - 1 == index else { return }
                self.deliver(index, selection: selection)
            }
        }
    }

    private func deliver(_ index: Int, selection: Bool, regress: Bool = false) {
        guard index > delivered || regress else { return }
        if textCallbacks { controller?.textWillChange(nil) }
        if selection && selectionCallbacks { controller?.selectionWillChange(nil) }
        delivered = max(delivered, index)
        if !callbacksBeforeUpdate { reported = states[index] }
        if textCallbacks { controller?.textDidChange(nil) }
        if selection && selectionCallbacks { controller?.selectionDidChange(nil) }
        if callbacksBeforeUpdate { reported = states[index] }
    }
}

final class TestKeyboardViewController: KeyboardViewController {
    var fakeProxy: FakeTextDocumentProxy!
    /// How often the keyboard asked for the app's text field.
    private(set) var fieldAccesses = 0
    override var openTextDocumentProxy: UITextDocumentProxy { fieldAccesses += 1; return fakeProxy }
    var fakeNeedsGlobe = false
    override var needsInputModeSwitchKey: Bool { fakeNeedsGlobe }
}

// MARK: - Deterministic randomness

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Finger driver

/// Types on the real key canvas through its touch entry points, with realistic fast timing: keys land
/// 60-120 ms apart and are held 60-130 ms, so about half of them overlap the next one (rollover).
final class TypingDriver {
    enum ShiftStyle { case tap, rollover }

    let vc: TestKeyboardViewController
    let proxy: FakeTextDocumentProxy
    let clock: VirtualClock
    var canvas: KeyboardCanvasView { vc.keyCanvas }
    var gap: ClosedRange<Double> = 0.06...0.12
    var hold: ClosedRange<Double> = 0.06...0.13
    var shiftStyle: ShiftStyle = .tap
    /// Wall-clock milliseconds per touch event handled by the canvas + controller.
    private(set) var handlerMs: [Double] = []
    /// The slowest touch events: (ms, "down k_a" / "up space").
    private(set) var slowest: [(ms: Double, what: String)] = []
    private var rng: SeededRandom
    private var lastDown: CFTimeInterval
    private var ups: [(time: CFTimeInterval, finger: NSObject, point: CGPoint, id: String)] = []
    private var fingers: [NSObject] = []
    /// What the user believes they've typed so far, for deciding when they rely on auto-capitals.
    private var intended = ""

    init(vc: TestKeyboardViewController, proxy: FakeTextDocumentProxy, clock: VirtualClock, seed: UInt64) {
        self.vc = vc
        self.proxy = proxy
        self.clock = clock
        rng = SeededRandom(seed: seed)
        lastDown = clock.now
    }

    func noteIntended(_ text: String) { intended = text }

    /// Types `text`. Uppercase letters at a sentence start rely on auto-capitalization, others press Shift.
    /// "⌫" is Backspace, "\n" is Return.
    func type(_ text: String) {
        for ch in text {
            switch ch {
            case "⌫":
                press("backspace")
                if !intended.isEmpty { intended.removeLast() }
            case "⇧": pressShift()
            case " ":
                press("space")
                userLayer = .letters
                intended.append(ch)
            case "\n": press("return"); intended.append(ch)
            default:
                let s = String(ch)
                if ch.isLetter {
                    if userLayer != .letters { press("to_letters"); userLayer = .letters }
                    if ch.isUppercase && !atSentenceStart { pressShift() }
                    press("k_" + s.lowercased())
                } else if ch.isNumber || ".,?!'-/:;()$&@\"".contains(ch) {
                    if userLayer == .letters { press("to_numbers"); userLayer = .numbers }
                    press("n_" + s)
                    if ch == "'" { userLayer = .letters }
                } else {
                    XCTFail("Driver can't type \(s)")
                }
                intended.append(ch)
            }
        }
    }

    /// The layer the user believes is showing (they don't look; they know space and ' go back to letters).
    private var userLayer: KeyboardLayer = .letters

    private var atSentenceStart: Bool {
        let t = intended.trimmingCharacters(in: .whitespaces)
        // A quick double space after a word ends the sentence too.
        let doubleSpace = intended.hasSuffix("  ") && intended.dropLast(2).last?.isLetter == true
        return t.isEmpty || intended.hasSuffix("\n") || doubleSpace || (intended.hasSuffix(" ") && t.last.map { ".!?".contains($0) } == true)
    }

    private func pressShift() {
        if shiftStyle == .rollover {
            // Shift goes down and the letter lands while it is still held.
            press("shift", holdOverride: 0.25)
        } else {
            press("shift")
        }
    }

    func press(_ id: String, holdOverride: Double? = nil, gapOverride: Double? = nil) {
        let down = lastDown + (gapOverride ?? Double.random(in: gap, using: &rng))
        flushUps(through: down)
        clock.advance(to: down)
        lastDown = down
        guard let frame = canvas.keyFrame(id: id, layer: userLayer) else {
            XCTFail("No key \(id) on layer \(userLayer)")
            return
        }
        // Real fingers land around, not exactly on, the key centre.
        let p = CGPoint(x: frame.midX + CGFloat(Double.random(in: -0.18...0.18, using: &rng)) * frame.width,
                        y: frame.midY + CGFloat(Double.random(in: -0.15...0.15, using: &rng)) * frame.height)
        let finger = NSObject()
        fingers.append(finger)
        measure("down \(id)") { canvas.handleTouchesBegan([.init(id: ObjectIdentifier(finger), location: p, timestamp: down)], event: nil) }
        let up = down + (holdOverride ?? Double.random(in: hold, using: &rng))
        ups.append((up, finger, p, id))
    }

    /// Lets go of all keys and waits `seconds` (timers and host callbacks run).
    func pause(_ seconds: TimeInterval) {
        flushUps(through: .infinity)
        clock.advance(to: max(clock.now, lastDown) + seconds)
        lastDown = clock.now
    }

    private func flushUps(through t: CFTimeInterval) {
        ups.sort { $0.time < $1.time }
        while let first = ups.first, first.time <= t {
            ups.removeFirst()
            clock.advance(to: first.time)
            measure("up \(first.id)") { canvas.handleTouchesEnded([.init(id: ObjectIdentifier(first.finger), location: first.point, timestamp: first.time)], event: nil) }
        }
    }

    private func measure(_ what: String, _ body: () -> Void) {
        let start = CACurrentMediaTime()
        body()
        let ms = (CACurrentMediaTime() - start) * 1000
        handlerMs.append(ms)
        if ms > 4 { slowest.append((ms, what + " after \(proxy.document.suffix(12).debugDescription)")) }
    }
}

// MARK: - Session

/// One keyboard + one host field, ready to type into.
final class TypingSession {
    let clock = VirtualClock()
    let proxy: FakeTextDocumentProxy
    let vc = TestKeyboardViewController()
    let driver: TypingDriver

    static func testSettings() -> KeyFlowSettings {
        var s = KeyFlowSettings()
        s.personalVocabularyLearningEnabled = false
        s.learnFromManualCorrectionsEnabled = false
        s.learnWritingStyleEnabled = false
        s.perFieldMemoryEnabled = false
        s.aiEnabled = false
        s.aiAutoProofreadEnabled = false
        s.shakeToUndoEnabled = false
        s.hapticStrength = .off
        s.keyClickSoundEnabled = false
        s.nowPlayingPasteEnabled = false
        s.persistentClipboardPastePillEnabled = false
        s.smartOTPAutofillPillEnabled = false
        s.contactAutoFillEnabled = false
        return s
    }

    init(lag: FakeTextDocumentProxy.Lag, seed: UInt64 = 1, size: CGSize = CGSize(width: 402, height: 300), globe: Bool = false,
         configure: (FakeTextDocumentProxy) -> Void = { _ in }) {
        LexiconStore.shared.ensureLoaded()
        BigramStore.shared.ensureLoaded()
        KeyFlowSettingsStore.shared.settings = Self.testSettings()
        clock.install()
        proxy = FakeTextDocumentProxy(clock: clock)
        proxy.lag = lag
        configure(proxy)
        vc.fakeProxy = proxy
        vc.fakeNeedsGlobe = globe
        proxy.controller = vc
        driver = TypingDriver(vc: vc, proxy: proxy, clock: clock, seed: seed)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(origin: .zero, size: size)
        vc.viewWillAppear(false)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        vc.keyCanvas.layoutIfNeeded()
        driver.pause(0.5)
    }

    deinit { VirtualClock.uninstall() }
}
