import UIKit
import KeyFlowEngine

public protocol KeyboardCanvasDelegate: AnyObject {
    func canvasDidTapCharacter(_ char: String, normalizedPoint: CGPoint?)
    func canvasDidFlickSecondary(_ char: String)
    func canvasDidCompleteSwipe(normalizedPoints: [CGPoint])
    func canvasDidTapShift(isDoubleTap: Bool)
    func canvasDidTapBackspace()
    func canvasDidRepeatBackspace(wordMode: Bool)
    func canvasDidBeginBackspaceScrub(startX: CGFloat, canvasWidth: CGFloat, timestamp: TimeInterval)
    func canvasDidMoveBackspaceScrub(x: CGFloat, timestamp: TimeInterval)
    func canvasDidEndBackspaceScrub()
    func canvasDidCancelBackspaceScrub()
    func canvasDidTapSpace()
    func canvasDidMoveTrackpadCursor(by offset: Int, byWord: Bool)
    func canvasDidBeginTrackpad()
    func canvasDidEndTrackpad()
    func canvasDidChangeTrackpadSelection(_ selecting: Bool)
    func canvasDidMoveTrackpadCursorVertically(by lines: Int)
    func canvasDidSwipeShift(right: Bool)
    func canvasDidSwipeDown()
    func canvasDidTapReturn()
    func canvasDidSwitchLayer(_ layer: KeyboardLayer)
    func canvasDidTapEmojiButton()
    func canvasDidTapGlobe()
    func canvasDidLongPressBottomLeftKey()
    /// Forwards a held emoji/globe key's touch events to the system keyboard list (`handleInputModeList`).
    func canvasHandleInputModeList(from view: UIView, with event: UIEvent)
    /// Flips or exits one-handed mode from the empty side gutter.
    func canvasDidChangeOneHandedMode(_ mode: OneHandedMode)
}

/// Multi-touch key surface.
///
/// Fast typing: every finger is tracked independently. When a new finger lands while an earlier tap is
/// still down, the earlier key is committed immediately (key rollover), so overlapping fast taps are
/// never dropped. Only the pressed key redraws on touch, keeping per-tap work tiny.
public final class KeyboardCanvasView: UIView {

    public weak var delegate: KeyboardCanvasDelegate?

    public var layerMode: KeyboardLayer = .letters { didSet { if oldValue != layerMode { lastShiftTapTime = 0; rebuildLayout() } } }
    public var shiftState: ShiftState = .off { didSet { if oldValue != shiftState { updateKeyVisuals() } } }
    public var returnKeyLabel: String = "return" { didSet { if oldValue != returnKeyLabel { rebuildLayout() } } }
    /// Set to false when `textDocumentProxy.enablesReturnKeyAutomatically == true` and the field is empty.
    public var returnKeyEnabled: Bool = true { didSet { if oldValue != returnKeyEnabled { updateKeyVisuals() } } }
    /// True on iPhones where iOS asks the keyboard for its own globe key. A tap switches keyboards, a hold lists them.
    public var showsGlobeKey = false { didSet { if oldValue != showsGlobeKey { rebuildLayout() } } }
    /// Drives field-specific layouts (.URL, .emailAddress, .webSearch, .twitter, numeric keypads).
    public var keyboardType: UIKeyboardType = .default { didSet { if oldValue != keyboardType { rebuildLayout() } } }
    public var settings: KeyFlowSettings = KeyFlowSettings() { didSet { if oldValue != settings { rebuildLayout() } } }
    public var palette: KeyboardPalette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current) { didSet { updateKeyVisuals() } }

    /// Resolves a normalized tap location (plus the physical keycap hit) to the intended letter (adaptive hitboxes).
    public var adaptiveCharacterResolver: ((CGPoint, Character) -> Character?)?
    /// The letter a tap on the top rim of the space bar was meant for, or nil when it was a space.
    public var spaceBarLetterResolver: ((CGPoint) -> Character?)?

    private var geometries: [KeyGeometry] = []
    private var keyCapViews: [String: KeyCapView] = [:]
    private var letterKeySize = CGSize(width: 33, height: 42)
    private var rowPitch: CGFloat = 54
    private var normX: (min: CGFloat, max: CGFloat) = (0, 1)
    private var normY: (row0: CGFloat, row2: CGFloat) = (0, 1)

    private enum Mode: Equatable {
        case pending
        case swipe
        case flick(String)
        case trackpad
        case accent
        case scrub
        case consumed
        case layerDrag
        case shiftDrag
        case inputModeList
    }

    private final class Track {
        let id: ObjectIdentifier
        let key: KeyGeometry?
        var points: [CGPoint]
        var mode: Mode = .pending
        var timer: DispatchWorkItem?
        var repeatTimer: DispatchWorkItem?
        var repeatCount = 0
        var trackpadLastX: CGFloat = 0
        var accents: [String] = []
        var accentIndex = 0
        var trackpadLastY: CGFloat = 0
        var trackpadTime: TimeInterval = 0
        var trackpadSpeed: CGFloat = 0
        var trackpadAccum: CGFloat = 0
        var trackpadWordMode = false
        var hoverID: String?
        var startTime: TimeInterval
        var lastPointTime: TimeInterval
        var lastVelocityX: CGFloat = 0
        var lastEvent: UIEvent?
        var maxUpwardDy: CGFloat = 0
        /// Timestamp of the latest event for this finger.
        var timestamp: TimeInterval

        init(id: ObjectIdentifier, key: KeyGeometry?, point: CGPoint, timestamp: TimeInterval) {
            self.id = id
            self.key = key
            self.points = [point]
            self.startTime = timestamp
            self.lastPointTime = timestamp
            self.timestamp = timestamp
        }

        func invalidateTimers() {
            timer?.cancel(); timer = nil
            repeatTimer?.cancel(); repeatTimer = nil
        }
    }

    private var tracks: [ObjectIdentifier: Track] = [:]
    private var lastShiftTapTime: TimeInterval = 0
    /// While the space bar is a trackpad, a tap with another finger toggles selecting.
    private var trackpadSelecting = false
    private var isTrackpadActive = false
    /// Temporarily shows uppercase labels while pressing Shift and sliding onto a letter.
    private var isShiftSliding = false
    private var popupHideWork: DispatchWorkItem?

    private let trailView = SwipeTrailView()
    private let popup = KeyPopupView()
    private let accentBar = AccentPickerView()
    private let oneHandedFlipButton = UIButton(type: .system)
    private let oneHandedExpandButton = UIButton(type: .system)
    private let softHaptic = UIImpactFeedbackGenerator(style: .soft)
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)

    var isNumericKeypad: Bool {
        AppleKeyboardLayout.isNumericKeypad(keyboardType: keyboardType, settings: settings)
    }

    private var isLandscapeLayout: Bool {
        bounds.width > 500 || (bounds.height > 0 && bounds.width / bounds.height > 2.4)
    }

    private var effectiveShiftState: ShiftState {
        isShiftSliding ? .shifted : shiftState
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        clipsToBounds = false
        backgroundColor = .clear
        addSubview(trailView)
        popup.isHidden = true
        addSubview(popup)
        accentBar.isHidden = true
        addSubview(accentBar)
        for b in [oneHandedFlipButton, oneHandedExpandButton] {
            b.isHidden = true
            b.layer.cornerRadius = 14
            b.layer.cornerCurve = .continuous
            addSubview(b)
        }
        oneHandedFlipButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let flipped: OneHandedMode = self.settings.oneHandedMode == .left ? .right : .left
            self.delegate?.canvasDidChangeOneHandedMode(flipped)
        }, for: .touchUpInside)
        oneHandedExpandButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.canvasDidChangeOneHandedMode(.off)
        }, for: .touchUpInside)
        softHaptic.prepare()
        lightHaptic.prepare()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        trailView.frame = bounds
        rebuildLayout()
    }

    public override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        rebuildLayout()
    }

    public func rebuildLayout() {
        guard bounds.width > 20, bounds.height > 40 else { return }
        geometries = AppleKeyboardLayout.computeKeyGeometries(
            in: bounds,
            layer: layerMode,
            returnLabel: returnKeyLabel,
            keyboardType: keyboardType,
            safeAreaInsets: safeAreaInsets,
            showsGlobe: showsGlobeKey,
            settings: settings
        )

        // Keys of other layers stay around hidden: switching to 123 and back mid-sentence then reuses
        // them instead of building ~30 views each time.
        let valid = Set(geometries.map { $0.key.id })
        for (id, view) in keyCapViews where !valid.contains(id) { view.isHidden = true }
        for g in geometries {
            let cap = keyCapViews[g.key.id] ?? {
                let v = KeyCapView()
                v.isUserInteractionEnabled = false
                insertSubview(v, belowSubview: trailView)
                keyCapViews[g.key.id] = v
                return v
            }()
            cap.isHidden = false
            if cap.frame != g.frame { cap.frame = g.frame }
        }

        let row0 = geometries.filter { $0.key.row == 0 }
        let row2Letters = geometries.filter { $0.key.row == 2 && !$0.key.isSpecial }
        if let f = row0.first, let l = row0.last {
            normX = (f.frame.minX - AppleKeyboardLayout.horizontalKeySpacing / 2, l.frame.maxX + AppleKeyboardLayout.horizontalKeySpacing / 2)
            letterKeySize = f.frame.size
            normY.row0 = f.frame.midY
        }
        if let z = row2Letters.first {
            normY.row2 = z.frame.midY
            rowPitch = max(30, (normY.row2 - normY.row0) / 2)
        }
        bringSubviewToFront(trailView)
        bringSubviewToFront(popup)
        bringSubviewToFront(accentBar)
        layoutOneHandedGutter()
        updateKeyVisuals()
    }

    /// Places flip-side and expand-to-full-width controls inside the empty gutter of One-Handed Mode.
    private func layoutOneHandedGutter() {
        let mode = settings.oneHandedMode
        guard mode != .off, bounds.width > 120, bounds.height > 80 else {
            oneHandedFlipButton.isHidden = true
            oneHandedExpandButton.isHidden = true
            return
        }
        let usableW = bounds.width - safeAreaInsets.left - safeAreaInsets.right
        let gutterW = usableW * 0.16
        let gutterX = mode == .left ? (bounds.width - safeAreaInsets.right - gutterW) : safeAreaInsets.left
        let btnSize = min(40, max(30, gutterW - 8))
        let cx = gutterX + gutterW / 2
        let midY = bounds.height * 0.48
        oneHandedFlipButton.frame = CGRect(x: cx - btnSize / 2, y: midY - btnSize - 8, width: btnSize, height: btnSize)
        oneHandedExpandButton.frame = CGRect(x: cx - btnSize / 2, y: midY + 8, width: btnSize, height: btnSize)
        let cfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        oneHandedFlipButton.setImage(UIImage(systemName: mode == .left ? "chevron.right" : "chevron.left", withConfiguration: cfg), for: .normal)
        oneHandedExpandButton.setImage(UIImage(systemName: "arrow.left.and.right", withConfiguration: cfg), for: .normal)
        oneHandedFlipButton.isHidden = false
        oneHandedExpandButton.isHidden = false
        bringSubviewToFront(oneHandedFlipButton)
        bringSubviewToFront(oneHandedExpandButton)
    }

    public func updateKeyVisuals() {
        let shownShift = effectiveShiftState
        for g in geometries {
            keyCapViews[g.key.id]?.configure(
                key: g.key,
                shiftState: shownShift,
                returnKeyEnabled: returnKeyEnabled,
                palette: palette,
                settings: settings
            )
        }
        let gutterTint = palette.keyText.withAlphaComponent(0.75)
        let gutterFill = palette.isDark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.06)
        for b in [oneHandedFlipButton, oneHandedExpandButton] {
            b.tintColor = gutterTint
            b.backgroundColor = gutterFill
        }
        if isTrackpadActive {
            let dim: CGFloat = trackpadSelecting ? 0.38 : 0.6
            for cap in keyCapViews.values { cap.setBlank(true, dim: dim) }
        }
        trailView.color = trailColor
    }

    // MARK: - Touches

    /// One finger's position at one moment. The touch overrides convert UITouches into these, so the
    /// same code can be driven by the fast-typing tests.
    struct TouchPoint {
        let id: ObjectIdentifier
        let location: CGPoint
        let timestamp: TimeInterval
    }

    /// Apple's rows sit a few points lower than ours can (our view ends above the system's globe row), so
    /// thumbs trained on Apple's keyboard land low. Touches are read this much higher to hit the same keys.
    static let aimOffset: CGFloat = 4

    private func points(_ touches: Set<UITouch>) -> [TouchPoint] {
        touches.map {
            var p = $0.location(in: self)
            p.y -= Self.aimOffset
            return TouchPoint(id: ObjectIdentifier($0), location: p, timestamp: $0.timestamp)
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        handleTouchesBegan(points(touches), event: event)
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        handleTouchesMoved(points(touches), event: event)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        handleTouchesEnded(points(touches), event: event)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        handleTouchesCancelled(points(touches), event: event)
    }

    func handleTouchesBegan(_ touches: [TouchPoint], event: UIEvent?) {
        // Several fingers can arrive in one batch; handle them in the order they landed.
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            if tracks.values.contains(where: { $0.mode == .trackpad }) {
                trackpadSelecting.toggle()
                gestureHaptic(.medium)
                setTrackpadAppearance(active: true)
                delegate?.canvasDidChangeTrackpadSelection(trackpadSelecting)
                continue
            }
            // Fast typists press the next letter before letting go of Shift: Shift acts as held,
            // and the new letter is typed (capitalized) instead of being ignored.
            // A letter already chosen by sliding off Shift is typed first.
            for track in tracks.values where track.mode == .shiftDrag {
                if let key = track.key { keyCapViews[key.key.id]?.setPressed(false, palette: palette) }
                isShiftSliding = false
                track.mode = .consumed
                if let id = track.hoverID, let hit = geometries.first(where: { $0.key.id == id }), case .character(let ch) = hit.key.kind {
                    keyCapViews[id]?.setPressed(false, palette: palette)
                    feedback()
                    delegate?.canvasDidTapCharacter(ch.uppercased(), normalizedPoint: nil)
                } else if shiftState == .off {
                    delegate?.canvasDidTapShift(isDoubleTap: false)
                }
                updateKeyVisuals()
            }
            if tracks.values.contains(where: { [.swipe, .scrub, .accent, .inputModeList].contains($0.mode) }) { continue }
            // Key rollover: commit earlier taps the moment a new finger lands.
            // Removed before finishing so the finished key's popup is hidden right away.
            let rolled = tracks.values.filter { $0.mode == .pending && $0.key?.key.kind != .backspace }
                .sorted { $0.startTime < $1.startTime }
            let landing = keyAt(touch.location)
            for track in rolled {
                tracks.removeValue(forKey: track.id)
                // A letter pressed while Shift is still held is a chord: it is capitalized. Finishing
                // Shift as a tap would toggle it off again when auto-capitalization already turned it on.
                if track.key?.key.kind == .shift, case .character = landing?.key.kind, layerMode == .letters {
                    track.invalidateTimers()
                    if let key = track.key { keyCapViews[key.key.id]?.setPressed(false, palette: palette) }
                    lastShiftTapTime = 0
                    feedback()
                    if shiftState == .off { delegate?.canvasDidTapShift(isDoubleTap: false) }
                    continue
                }
                finish(track, at: track.points.last ?? .zero, immediatePopupHide: true)
            }
            let pt = touch.location
            let track = Track(id: touch.id, key: keyAt(pt), point: pt, timestamp: touch.timestamp)
            track.lastEvent = event
            tracks[touch.id] = track
            keyDown(track)
        }
    }

    func handleTouchesMoved(_ touches: [TouchPoint], event: UIEvent?) {
        for touch in touches {
            guard let track = tracks[touch.id], let key = track.key else { continue }
            track.timestamp = touch.timestamp
            if let event { track.lastEvent = event }
            if track.mode == .inputModeList {
                if let event { delegate?.canvasHandleInputModeList(from: keyCapViews[key.key.id] ?? self, with: event) }
                continue
            }
            let pt = touch.location

            switch track.mode {
            case .trackpad:
                // Speed-sensitive: slow drags move a letter per 9 pt, fast drags up to four times further.
                // While selecting, fast drags jump whole words and slowing down returns to letters.
                let dt = max(0.004, touch.timestamp - track.trackpadTime)
                track.trackpadTime = touch.timestamp
                let dx = pt.x - track.trackpadLastX
                track.trackpadLastX = pt.x
                track.trackpadSpeed = track.trackpadSpeed * 0.65 + abs(dx) / CGFloat(dt) * 0.35
                let accelerate = settings.spacebarAccelerationEnabled
                let wordMode = accelerate && trackpadSelecting && track.trackpadSpeed > 600
                if wordMode != track.trackpadWordMode {
                    track.trackpadWordMode = wordMode
                    track.trackpadAccum = 0
                }
                if wordMode {
                    track.trackpadAccum += dx / 24
                } else {
                    let gain = accelerate ? min(4, 1 + max(0, track.trackpadSpeed - 180) / 260) : 1
                    track.trackpadAccum += dx * gain / 9
                }
                let steps = Int(track.trackpadAccum)
                if steps != 0 {
                    track.trackpadAccum -= CGFloat(steps)
                    delegate?.canvasDidMoveTrackpadCursor(by: steps, byWord: wordMode)
                    gestureHaptic(.light, intensity: wordMode ? 0.8 : 0.5)
                }
                let vertical = pt.y - track.trackpadLastY
                if abs(vertical) >= 26 {
                    let lines = Int(vertical / 26)
                    track.trackpadLastY += CGFloat(lines) * 26
                    delegate?.canvasDidMoveTrackpadCursorVertically(by: lines)
                }
                continue
            case .accent:
                if let idx = accentBar.index(for: convert(pt, to: accentBar)), idx != track.accentIndex {
                    track.accentIndex = idx
                    accentBar.highlight(idx)
                    gestureHaptic(.light, intensity: 0.5)
                }
                continue
            case .scrub:
                delegate?.canvasDidMoveBackspaceScrub(x: pt.x, timestamp: touch.timestamp)
                continue
            case .layerDrag:
                // Finger slid from 123 onto a key: highlight it; releasing types it and returns to letters.
                let hit = geometries.first { g in
                    if case .character = g.key.kind { return g.frame.insetBy(dx: -3, dy: -5).contains(pt) }
                    return false
                }
                if hit?.key.id != track.hoverID {
                    if let old = track.hoverID { keyCapViews[old]?.setPressed(false, palette: palette) }
                    if let hit {
                        keyCapViews[hit.key.id]?.setPressed(true, palette: palette)
                        if settings.keyPopupPreviewEnabled { showPopup(for: hit, text: label(for: hit), highlighted: false) }
                    } else {
                        hidePopupImmediately()
                    }
                    track.hoverID = hit?.key.id
                }
                continue
            case .shiftDrag:
                updateShiftDragVelocity(track, point: pt, timestamp: touch.timestamp)
                updateShiftDragHover(track, at: pt)
                continue
            case .consumed:
                continue
            default:
                break
            }

            switch key.key.kind {
            case .backspace:
                if settings.backspaceSwipeDeleteWordEnabled, !isNumericKeypad, let start = track.points.first, start.x - pt.x >= 18 {
                    track.invalidateTimers()
                    track.mode = .scrub
                    delegate?.canvasDidBeginBackspaceScrub(startX: pt.x, canvasWidth: bounds.width, timestamp: touch.timestamp)
                }
            case .shift:
                updateShiftDragVelocity(track, point: pt, timestamp: touch.timestamp)
                if let start = track.points.first {
                    let dx = pt.x - start.x
                    let dy = pt.y - start.y
                    // Swiping left from Shift: no letters to the left -> immediate Undo.
                    // Shift sits at the screen edge, so a short slide is enough.
                    if dx < -16 && abs(dy) < 30 {
                        lastShiftTapTime = 0
                        track.mode = .consumed
                        keyCapViews[key.key.id]?.setPressed(false, palette: palette)
                        delegate?.canvasDidSwipeShift(right: false)
                        continue
                    }
                    // Clearly sliding up or onto a letter (not just a wobbly tap) enters shift-slide mode.
                    let letterHit = hypot(dx, dy) > 14 ? letterKey(at: pt) : nil
                    if letterHit != nil || pt.y < key.frame.minY - 14 {
                        lastShiftTapTime = 0
                        track.mode = .shiftDrag
                        isShiftSliding = true
                        updateKeyVisuals()
                        updateShiftDragHover(track, at: pt)
                    }
                }
            case .space:
                if let start = track.points.first {
                    if settings.swipeDownToDismissEnabled, pt.y - start.y > 26, abs(pt.x - start.x) < 22 {
                        track.invalidateTimers()
                        track.mode = .consumed
                        delegate?.canvasDidSwipeDown()
                    } else if settings.spacebarTrackpadEnabled, abs(pt.x - start.x) > 16 {
                        beginTrackpad(track, at: pt)
                    }
                }
            case .character:
                if isNumericKeypad { continue }
                if let last = track.points.last, hypot(last.x - pt.x, last.y - pt.y) < 1.5 { continue }
                track.points.append(pt)
                let cls = SwipeTypingEngine.classifyGesture(
                    rawPointsInView: track.points,
                    startKey: key.key,
                    keySize: letterKeySize,
                    rowPitch: rowPitch,
                    settings: settings
                )
                switch cls {
                case .flickNumber(let n):
                    track.timer?.cancel()
                    track.mode = .flick(n)
                    if settings.keyPopupPreviewEnabled { showPopup(for: key, text: n, highlighted: true) }
                case .swipe where layerMode == .letters && key.key.row >= 0:
                    if track.mode != .swipe {
                        track.invalidateTimers()
                        track.mode = .swipe
                        hidePopupImmediately()
                        keyCapViews[key.key.id]?.setPressed(false, palette: palette)
                        if settings.swipeTrailStyle != .invisible { trailView.begin(with: track.points) }
                    } else if settings.swipeTrailStyle != .invisible {
                        trailView.add(pt)
                    }
                case .tap, .swipe:
                    if case .flick = track.mode {
                        track.mode = .pending
                        if settings.keyPopupPreviewEnabled { showPopup(for: key, text: label(for: key), highlighted: false) }
                    }
                }
            default:
                break
            }
        }
    }

    func handleTouchesEnded(_ touches: [TouchPoint], event: UIEvent?) {
        for touch in touches {
            guard let track = tracks.removeValue(forKey: touch.id) else { continue }
            track.timestamp = touch.timestamp
            if track.mode == .inputModeList {
                forwardInputModeListEnd(track, event: event)
                continue
            }
            finish(track, at: touch.location, immediatePopupHide: false)
        }
    }

    func handleTouchesCancelled(_ touches: [TouchPoint], event: UIEvent?) {
        for touch in touches {
            guard let track = tracks.removeValue(forKey: touch.id) else { continue }
            if track.mode == .inputModeList {
                forwardInputModeListEnd(track, event: event)
                continue
            }
            track.invalidateTimers()
            if track.mode == .scrub { delegate?.canvasDidCancelBackspaceScrub() }
            if track.mode == .trackpad { endTrackpad() }
            if track.mode == .shiftDrag {
                if let old = track.hoverID { keyCapViews[old]?.setPressed(false, palette: palette) }
                isShiftSliding = false
                updateKeyVisuals()
            }
            if let key = track.key { keyCapViews[key.key.id]?.setPressed(false, palette: palette) }
            trailView.clear()
        }
        lastShiftTapTime = 0
        if tracks.isEmpty { hideOverlays(immediate: true) }
    }

    // MARK: - Key lifecycle

    private func forwardInputModeListEnd(_ track: Track, event: UIEvent?) {
        track.invalidateTimers()
        guard let g = track.key else { return }
        keyCapViews[g.key.id]?.setPressed(false, palette: palette)
        if let event { delegate?.canvasHandleInputModeList(from: keyCapViews[g.key.id] ?? self, with: event) }
    }

    private func keyDown(_ track: Track) {
        guard let g = track.key else { return }

        // Disabled return key ignores touches completely.
        if g.key.kind == .returnKey && !returnKeyEnabled {
            track.mode = .consumed
            return
        }

        // Any intervening key cancels the double-tap Caps Lock window (Shift -> A -> Shift -> B).
        if g.key.kind != .shift {
            lastShiftTapTime = 0
        }

        keyCapViews[g.key.id]?.setPressed(true, palette: palette)

        switch g.key.kind {
        case .character(let ch):
            if settings.keyPopupPreviewEnabled { showPopup(for: g, text: label(for: g), highlighted: false) }
            let resolvedAccents = AppleKeyboardLayout.accents(for: ch, keyboardType: keyboardType, settings: settings)
            if g.key.id == "bottom_left" && (!settings.longPressAccentsEnabled || resolvedAccents == nil) {
                track.timer = KeyboardClock.after(0.42) { [weak self, weak track] in
                    guard let self, let track, track.mode == .pending else { return }
                    track.mode = .consumed
                    self.hidePopupImmediately()
                    self.delegate?.canvasDidLongPressBottomLeftKey()
                }
            } else if settings.longPressAccentsEnabled, let accents = resolvedAccents, accents.count > 1 {
                track.timer = KeyboardClock.after(0.4) { [weak self, weak track] in
                    guard let self, let track, track.mode == .pending else { return }
                    self.showAccents(for: g, accents: accents, track: track)
                }
            }
        case .space:
            if settings.spacebarTrackpadEnabled {
                track.timer = KeyboardClock.after(0.32) { [weak self, weak track] in
                    guard let self, let track, track.mode == .pending else { return }
                    self.beginTrackpad(track, at: track.points.last ?? .zero)
                }
            }
        case .backspace:
            feedback()
            delegate?.canvasDidTapBackspace()
            track.timer = KeyboardClock.after(0.42) { [weak self, weak track] in
                guard let self, let track, track.mode == .pending else { return }
                self.repeatBackspace(track)
            }
        case .layerSwitch(let next, _):
            feedback()
            track.mode = g.key.isKeypadKey ? .consumed : .layerDrag
            delegate?.canvasDidSwitchLayer(next)
        case .globe:
            track.timer = KeyboardClock.after(0.42) { [weak self, weak track] in
                guard let self, let track, track.mode == .pending, let event = track.lastEvent else { return }
                track.mode = .inputModeList
                self.gestureHaptic(.light)
                self.delegate?.canvasHandleInputModeList(from: self.keyCapViews[g.key.id] ?? self, with: event)
            }
        default:
            break
        }
    }

    /// Held Backspace: one deletion every 0.09 s, whole words after about 1.6 s.
    private func repeatBackspace(_ track: Track) {
        track.repeatTimer = KeyboardClock.after(0.09) { [weak self, weak track] in
            guard let self, let track, track.mode == .pending else { return }
            track.repeatCount += 1
            let wordMode = !self.isNumericKeypad && track.repeatCount > 18
            if !wordMode || track.repeatCount % 2 == 0 {
                self.delegate?.canvasDidRepeatBackspace(wordMode: wordMode)
            }
            self.repeatBackspace(track)
        }
    }

    private func finish(_ track: Track, at point: CGPoint, immediatePopupHide: Bool) {
        track.invalidateTimers()
        var dwellPopup = false
        defer {
            if let key = track.key { keyCapViews[key.key.id]?.setPressed(false, palette: palette) }
            if tracks.isEmpty {
                hideOverlays(immediate: immediatePopupHide || !dwellPopup)
            }
        }
        guard let g = track.key else { return }

        switch track.mode {
        case .trackpad:
            endTrackpad()
            return
        case .consumed, .inputModeList:
            return
        case .layerDrag:
            if let id = track.hoverID, let hit = geometries.first(where: { $0.key.id == id }), case .character(let ch) = hit.key.kind {
                keyCapViews[id]?.setPressed(false, palette: palette)
                feedback()
                dwellPopup = true
                delegate?.canvasDidTapCharacter(ch, normalizedPoint: nil)
                delegate?.canvasDidSwitchLayer(.letters)
            }
            return
        case .shiftDrag:
            let hoverID = track.hoverID
            if let old = hoverID { keyCapViews[old]?.setPressed(false, palette: palette) }
            isShiftSliding = false
            let start = track.points.first ?? point
            let dx = point.x - start.x
            let dy = point.y - start.y
            let duration = max(0, track.timestamp - track.startTime)
            let isFastHorizontalRightSwipe =
                track.maxUpwardDy > -22 &&
                dx > 45 &&
                abs(dy) < 24 &&
                abs(dy) < dx * 0.35 &&
                duration < 0.24 &&
                (track.lastVelocityX > 280 || hoverID == nil)

            if isFastHorizontalRightSwipe {
                updateKeyVisuals()
                delegate?.canvasDidSwipeShift(right: true)
            } else if let id = hoverID,
                      let hit = geometries.first(where: { $0.key.id == id }),
                      case .character(let ch) = hit.key.kind {
                feedback()
                dwellPopup = true
                updateKeyVisuals()
                delegate?.canvasDidTapCharacter(ch.uppercased(), normalizedPoint: nil)
            } else if dx > 32 && abs(dy) < 28 && track.maxUpwardDy > -22 {
                updateKeyVisuals()
                delegate?.canvasDidSwipeShift(right: true)
            } else {
                updateKeyVisuals()
            }
            return
        case .scrub:
            delegate?.canvasDidEndBackspaceScrub()
            return
        case .accent:
            let chosen = track.accents[min(track.accentIndex, track.accents.count - 1)]
            feedback()
            delegate?.canvasDidTapCharacter(chosen, normalizedPoint: nil)
            return
        case .flick(let n):
            feedback()
            dwellPopup = true
            delegate?.canvasDidFlickSecondary(n)
            return
        case .swipe:
            trailView.fadeOut()
            delegate?.canvasDidCompleteSwipe(normalizedPoints: track.points.map(normalize))
            return
        case .pending:
            break
        }

        switch g.key.kind {
        case .character(let raw):
            feedback()
            dwellPopup = !g.key.isKeypadKey
            var ch = raw
            // Use touch-down point for taps so thumb roll-off on edge keys (like p -> o) never skews the tap.
            let tapPoint = track.points.first ?? point
            // Outside the key's own column (beside A or L) the tap counts as one on the key's edge:
            // measured from where it really was, it would look closer to a key of another row.
            let norm = normalize(CGPoint(x: min(max(tapPoint.x, g.frame.minX - 4), g.frame.maxX + 4), y: tapPoint.y))
            let isLetter = raw.count == 1 && raw.first!.isLetter
            if !isNumericKeypad && layerMode == .letters && isLetter, let rawChar = raw.lowercased().first,
               let resolved = adaptiveCharacterResolver?(norm, rawChar) {
                ch = String(resolved)
            }
            if layerMode == .letters && isLetter && shiftState != .off { ch = ch.uppercased() }
            delegate?.canvasDidTapCharacter(ch, normalizedPoint: (!isNumericKeypad && isLetter) ? norm : nil)
        case .shift:
            if let start = track.points.first, abs(point.x - start.x) > 20, abs(point.y - start.y) < 30 {
                lastShiftTapTime = 0
                delegate?.canvasDidSwipeShift(right: point.x > start.x)
                return
            }
            feedback()
            let now = KeyboardClock.now()
            let isDouble = settings.capsLockDoubleTapShiftEnabled && now - lastShiftTapTime < 0.32
            lastShiftTapTime = isDouble ? 0 : now
            delegate?.canvasDidTapShift(isDoubleTap: isDouble)
        case .backspace:
            break
        case .space:
            feedback()
            if layerMode == .letters, let start = track.points.first, start.y < g.frame.minY + 3 {
                let norm = normalize(start)
                if let letter = spaceBarLetterResolver?(norm) {
                    delegate?.canvasDidTapCharacter(shiftState != .off ? letter.uppercased() : String(letter), normalizedPoint: norm)
                    return
                }
            }
            delegate?.canvasDidTapSpace()
        case .returnKey:
            guard returnKeyEnabled else { return }
            feedback()
            delegate?.canvasDidTapReturn()
        case .layerSwitch(let next, _):
            delegate?.canvasDidSwitchLayer(next)
        case .emoji:
            feedback()
            delegate?.canvasDidTapEmojiButton()
        case .globe:
            feedback()
            delegate?.canvasDidTapGlobe()
        }
    }

    private func updateShiftDragVelocity(_ track: Track, point: CGPoint, timestamp: TimeInterval) {
        if let prev = track.points.last {
            let dt = max(0.004, timestamp - track.lastPointTime)
            let vx = (point.x - prev.x) / CGFloat(dt)
            track.lastVelocityX = track.lastVelocityX * 0.5 + vx * 0.5
        }
        if let start = track.points.first {
            track.maxUpwardDy = min(track.maxUpwardDy, point.y - start.y)
        }
        track.points.append(point)
        track.lastPointTime = timestamp
    }

    private func updateShiftDragHover(_ track: Track, at pt: CGPoint) {
        let hit = letterKey(at: pt)
        if hit?.key.id != track.hoverID {
            if let old = track.hoverID { keyCapViews[old]?.setPressed(false, palette: palette) }
            if let hit, case .character(let ch) = hit.key.kind {
                keyCapViews[hit.key.id]?.setPressed(true, palette: palette)
                if settings.keyPopupPreviewEnabled {
                    showPopup(for: hit, text: ch.uppercased(), highlighted: false)
                }
            } else {
                hidePopupImmediately()
            }
            track.hoverID = hit?.key.id
        }
    }

    private func letterKey(at pt: CGPoint) -> KeyGeometry? {
        geometries.first { g in
            if case .character(let ch) = g.key.kind, ch.count == 1, ch.first?.isLetter == true {
                return g.frame.insetBy(dx: -3, dy: -5).contains(pt)
            }
            return false
        }
    }

    private func beginTrackpad(_ track: Track, at pt: CGPoint) {
        track.timer?.cancel()
        track.mode = .trackpad
        track.trackpadLastX = pt.x
        track.trackpadLastY = pt.y
        track.trackpadTime = track.timestamp
        trackpadSelecting = false
        isTrackpadActive = true
        gestureHaptic(.medium)
        setTrackpadAppearance(active: true)
        delegate?.canvasDidBeginTrackpad()
    }

    private func endTrackpad() {
        trackpadSelecting = false
        isTrackpadActive = false
        setTrackpadAppearance(active: false)
        delegate?.canvasDidEndTrackpad()
    }

    /// Like Apple's keyboard: the legends fade out and the keys dim while the space bar is a trackpad,
    /// and dim a little further while selecting.
    private func setTrackpadAppearance(active: Bool) {
        let dim: CGFloat = !active ? 1 : (trackpadSelecting ? 0.38 : 0.6)
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            for cap in self.keyCapViews.values { cap.setBlank(active, dim: dim) }
        }
    }

    // MARK: - Helpers

    /// The frame of the key with this id on the current layer (used by the typing tests).
    func keyFrame(id: String, layer: KeyboardLayer? = nil) -> CGRect? {
        let keys = layer.map {
            AppleKeyboardLayout.computeKeyGeometries(in: bounds, layer: $0, returnLabel: returnKeyLabel, keyboardType: keyboardType,
                                                     safeAreaInsets: safeAreaInsets, showsGlobe: showsGlobeKey, settings: settings)
        } ?? geometries
        return keys.first { $0.key.id == id }?.frame
    }

    private func keyAt(_ point: CGPoint) -> KeyGeometry? {
        let vPad = (isLandscapeLayout ? AppleKeyboardLayout.landscapeVerticalRowSpacing : AppleKeyboardLayout.verticalRowSpacing) / 2
        if let hit = geometries.first(where: { $0.frame.insetBy(dx: -AppleKeyboardLayout.horizontalKeySpacing / 2, dy: -vPad).contains(point) }) {
            return hit
        }
        // The keypad's empty cell (bottom-left on a number pad) must not type the nearest digit.
        if isNumericKeypad { return nil }
        // Otherwise the nearest key of the row under the finger: the empty strip beside A belongs to A all
        // the way down, not to Q or Shift. In a gap between a letter and Shift or Delete the letter gets
        // a little more, since an unwanted Delete or Shift costs more than an unwanted letter.
        func distance(_ g: KeyGeometry) -> (row: CGFloat, side: CGFloat) {
            let dx = max(0, g.frame.minX - point.x, point.x - g.frame.maxX), dy = max(0, g.frame.minY - point.y, point.y - g.frame.maxY)
            return (dy.rounded(), dx + (g.key.kind == .shift || g.key.kind == .backspace ? 4 : 0))
        }
        return geometries.min { distance($0) < distance($1) }
    }

    /// Maps view coordinates into the normalized letter area shared by the touch model and swipe decoder.
    private func normalize(_ p: CGPoint) -> CGPoint {
        let nx = (p.x - normX.min) / max(1, normX.max - normX.min)
        let ny = 0.16 + (p.y - normY.row0) / max(1, normY.row2 - normY.row0) * 0.68
        return CGPoint(x: max(-0.05, min(1.05, nx)), y: max(-0.2, min(1.2, ny)))
    }

    private func label(for g: KeyGeometry) -> String {
        guard case .character(let ch) = g.key.kind else { return g.key.primaryLabel }
        if layerMode == .letters && ch.count == 1 && ch.first!.isLetter && (effectiveShiftState != .off || !settings.showLowercaseKeyLabelsWhenUnshifted) {
            return ch.uppercased()
        }
        return ch
    }

    private func feedback() {
        // Apple's keyboard ticks very gently; full-strength impacts on every key feel heavy at speed.
        switch settings.hapticStrength {
        case .off: break
        case .light:
            softHaptic.impactOccurred(intensity: 0.45)
            softHaptic.prepare()
        case .medium:
            lightHaptic.impactOccurred(intensity: 0.7)
            lightHaptic.prepare()
        }
        if settings.keyClickSoundEnabled { UIDevice.current.playInputClick() }
    }

    private func gestureHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat = 1.0) {
        guard settings.hapticStrength != .off else { return }
        let scale: CGFloat = settings.hapticStrength == .light ? 0.75 : 1.0
        switch style {
        case .light: lightHaptic.impactOccurred(intensity: intensity * scale)
        default: mediumHaptic.impactOccurred(intensity: intensity * scale)
        }
    }

    private var trailColor: UIColor {
        switch settings.swipeTrailStyle {
        case .appleBlue: return palette.accentBlue
        case .graphite: return palette.keyText.withAlphaComponent(0.6)
        case .neonViolet: return .systemIndigo
        case .invisible: return .clear
        }
    }

    /// Highest Y (in `self`'s coordinates) that the keyboard extension window can draw without clipping.
    /// Includes the suggestion bar above the canvas when visible, and stops at `bounds.minY` when hidden.
    private var drawableMinY: CGFloat {
        var cursor = superview
        while let v = cursor {
            if v is UIInputView {
                return convert(CGPoint(x: 0, y: v.bounds.minY), from: v).y
            }
            cursor = v.superview
        }
        return settings.showTopMenuBar ? -AppleKeyboardLayout.topBarHeight : bounds.minY
    }

    private func showPopup(for g: KeyGeometry, text: String, highlighted: Bool) {
        guard !g.key.isSpecial, g.key.kind != .space, !g.key.isKeypadKey else { return }
        popupHideWork?.cancel()
        popupHideWork = nil

        let idealHeadH: CGFloat = isLandscapeLayout ? 44 : 52
        let idealNeckH: CGFloat = isLandscapeLayout ? 8 : 10
        let minHeadH: CGFloat = isLandscapeLayout ? 36 : 42
        let minNeckH: CGFloat = 2
        let extraW: CGFloat = text.count > 1 ? 14 : 20
        let headW = max(g.frame.width + extraW, isLandscapeLayout ? 46 : 52)

        // Inward flare on edge keys: flush on the outer edge, flaring inward.
        let idealMinX = g.frame.midX - headW / 2
        let minAllowed = bounds.minX + safeAreaInsets.left + 2
        let maxAllowed = bounds.maxX - safeAreaInsets.right - 2
        let popupMinX: CGFloat
        if idealMinX < minAllowed {
            popupMinX = g.frame.minX
        } else if idealMinX + headW > maxAllowed {
            popupMinX = g.frame.maxX - headW
        } else {
            popupMinX = idealMinX
        }

        let minTopY = drawableMinY + 2
        let availableAbove = g.frame.minY - minTopY

        let popupTop: CGFloat
        let headH: CGFloat
        let totalH: CGFloat
        let stemRect: CGRect

        if availableAbove >= idealHeadH + idealNeckH {
            headH = idealHeadH
            let neckH = idealNeckH
            popupTop = g.frame.minY - headH - neckH
            totalH = headH + neckH + g.frame.height
            stemRect = CGRect(x: g.frame.minX - popupMinX, y: headH + neckH, width: g.frame.width, height: g.frame.height)
        } else if availableAbove >= minHeadH + minNeckH {
            // Shorten the neck (and slightly trim head height if needed) so the balloon stays inside the extension window.
            let neckH = max(minNeckH, min(idealNeckH, availableAbove - idealHeadH))
            headH = min(idealHeadH, availableAbove - neckH)
            popupTop = g.frame.minY - headH - neckH
            totalH = headH + neckH + g.frame.height
            stemRect = CGRect(x: g.frame.minX - popupMinX, y: headH + neckH, width: g.frame.width, height: g.frame.height)
        } else {
            // Not enough room above the key (e.g. top row when the suggestion bar is hidden):
            // clamp to the drawable top edge and overlap the pressed key instead of clipping.
            let maxH = max(minHeadH, bounds.maxY - minTopY - 2)
            totalH = min(maxH, max(minHeadH, g.frame.maxY - minTopY))
            popupTop = minTopY
            headH = min(idealHeadH, totalH)
            stemRect = CGRect(
                x: g.frame.minX - popupMinX,
                y: g.frame.minY - popupTop,
                width: g.frame.width,
                height: g.frame.height
            )
        }

        let popupFrame = CGRect(x: popupMinX, y: popupTop, width: headW, height: totalH)
        popup.frame = popupFrame
        popup.configure(
            text: text,
            palette: palette,
            highlighted: highlighted,
            keyCornerRadius: CGFloat(settings.keyCornerRadius),
            headHeight: headH,
            stemRect: stemRect
        )
        popup.isHidden = false
    }

    private func showAccents(for g: KeyGeometry, accents: [String], track: Track) {
        hidePopupImmediately()
        let shouldUpper = effectiveShiftState != .off
        let cased = accents.map { opt -> String in
            if shouldUpper && opt.count == 1 && opt.first?.isLetter == true {
                return opt.uppercased()
            }
            return opt
        }
        track.mode = .accent

        let hasMultiChar = cased.contains { $0.count > 1 }
        let hPad: CGFloat = 6
        let minAllowed = bounds.minX + safeAreaInsets.left + 4
        let maxAllowed = bounds.maxX - safeAreaInsets.right - 4
        let maxBarW = max(120, maxAllowed - minAllowed)
        let preferredCellW: CGFloat = hasMultiChar ? 52 : 36
        let cellW = min(preferredCellW, (maxBarW - hPad * 2) / CGFloat(cased.count))
        let barW = CGFloat(cased.count) * cellW + hPad * 2
        let barH: CGFloat = isLandscapeLayout ? 40 : 46
        let idealNeckH: CGFloat = isLandscapeLayout ? 6 : 8

        // Anchor default accent directly above the pressed key and expand inward at screen edges.
        let rightStart = g.frame.midX - hPad - cellW / 2
        let leftEnd = g.frame.midX + hPad + cellW / 2
        let leftStart = leftEnd - barW

        let visualOptions: [String]
        let defaultIdx: Int
        let barMinX: CGFloat

        if rightStart >= minAllowed && rightStart + barW <= maxAllowed {
            // Expands right from pressed key.
            visualOptions = cased
            defaultIdx = 0
            barMinX = rightStart
        } else if leftStart >= minAllowed && leftEnd <= maxAllowed {
            // Expands left (inward) from pressed key.
            visualOptions = Array(cased.reversed())
            defaultIdx = cased.count - 1
            barMinX = leftStart
        } else {
            // Wide accent bar on a mid-row key: clamp to screen and place default directly above pressed key.
            let expandRight = g.frame.midX <= bounds.midX
            let clampedMinX = max(minAllowed, min(maxAllowed - barW, expandRight ? rightStart : leftStart))
            barMinX = clampedMinX
            let anchor = max(0, min(cased.count - 1, Int((g.frame.midX - barMinX - hPad) / max(1, cellW))))
            let rest = Array(cased.dropFirst())
            var ordered = Array(repeating: "", count: cased.count)
            ordered[anchor] = cased[0]
            var restIdx = 0
            if expandRight {
                for i in (anchor + 1)..<cased.count where restIdx < rest.count { ordered[i] = rest[restIdx]; restIdx += 1 }
                for i in stride(from: anchor - 1, through: 0, by: -1) where restIdx < rest.count { ordered[i] = rest[restIdx]; restIdx += 1 }
            } else {
                for i in stride(from: anchor - 1, through: 0, by: -1) where restIdx < rest.count { ordered[i] = rest[restIdx]; restIdx += 1 }
                for i in (anchor + 1)..<cased.count where restIdx < rest.count { ordered[i] = rest[restIdx]; restIdx += 1 }
            }
            visualOptions = ordered
            defaultIdx = anchor
        }

        track.accents = visualOptions
        track.accentIndex = defaultIdx

        let minTopY = drawableMinY + 2
        let availableAbove = g.frame.minY - minTopY

        let barRect: CGRect
        let stemRect: CGRect?

        if availableAbove >= barH + 2 {
            let neckH = min(idealNeckH, availableAbove - barH)
            let frameMinX = min(barMinX, g.frame.minX)
            let frameMaxX = max(barMinX + barW, g.frame.maxX)
            let totalH = barH + neckH + g.frame.height
            accentBar.frame = CGRect(x: frameMinX, y: g.frame.minY - barH - neckH, width: frameMaxX - frameMinX, height: totalH)
            barRect = CGRect(x: barMinX - frameMinX, y: 0, width: barW, height: barH)
            stemRect = CGRect(x: g.frame.minX - frameMinX, y: barH + neckH, width: g.frame.width, height: g.frame.height)
        } else {
            // Top row with no room above (e.g. suggestion bar hidden): clamp inside the drawable area
            // and float cleanly over the pressed key instead of clipping off the top edge.
            let maxTopY = max(minTopY, bounds.maxY - barH - 2)
            let barTop = min(maxTopY, minTopY)
            accentBar.frame = CGRect(x: barMinX, y: barTop, width: barW, height: barH)
            barRect = CGRect(x: 0, y: 0, width: barW, height: barH)
            stemRect = nil
        }

        accentBar.configure(
            options: visualOptions,
            selectedIndex: defaultIdx,
            palette: palette,
            keyCornerRadius: CGFloat(settings.keyCornerRadius),
            barRect: barRect,
            stemRect: stemRect
        )
        accentBar.isHidden = false
        gestureHaptic(.medium)
    }

    private func hidePopupImmediately() {
        popupHideWork?.cancel()
        popupHideWork = nil
        popup.isHidden = true
    }

    private func hideOverlays(immediate: Bool) {
        accentBar.isHidden = true
        if immediate {
            hidePopupImmediately()
            return
        }
        popupHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.popup.isHidden = true
        }
        popupHideWork = work
        KeyboardClock.after(0.05, execute: work)
    }
}

// MARK: - Key cap

private final class KeyCapView: UIView {
    private let label = UILabel()
    private let sublabel = UILabel()
    private let icon = UIImageView()
    private let hint = UILabel()
    private var labelCenterY: NSLayoutConstraint!
    private var isSpecial = false
    private var pressed = false
    private var isBackspace = false
    private var isBorderlessKeypad = false
    private var isActiveShift = false
    private var forcedColor: UIColor?
    private var forcedPressedColor: UIColor?
    /// Apple's key legends sit between Regular and Medium (measured stem 2.2 pt at 15.3 pt cap height).
    static let legendWeight = UIFont.Weight(0.1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.translatesAutoresizingMaskIntoConstraints = false
        sublabel.textAlignment = .center
        sublabel.font = .systemFont(ofSize: 9.5, weight: .bold)
        sublabel.translatesAutoresizingMaskIntoConstraints = false
        sublabel.isHidden = true
        icon.contentMode = .center
        icon.translatesAutoresizingMaskIntoConstraints = false
        hint.font = .systemFont(ofSize: 10, weight: .medium)
        hint.translatesAutoresizingMaskIntoConstraints = false
        [label, sublabel, icon, hint].forEach(addSubview)
        labelCenterY = label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            labelCenterY,
            sublabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            sublabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            sublabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: -2),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            hint.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    private func sym(_ name: String, _ size: CGFloat) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))
    }

    func configure(
        key: KeyDefinition,
        shiftState: ShiftState,
        returnKeyEnabled: Bool,
        palette: KeyboardPalette,
        settings: KeyFlowSettings
    ) {
        isSpecial = key.isSpecial
        isBackspace = key.kind == .backspace
        isBorderlessKeypad = key.isBorderlessKeypadKey
        isActiveShift = false
        forcedColor = nil
        forcedPressedColor = nil

        layer.cornerRadius = CGFloat(settings.keyCornerRadius)
        layer.shadowOpacity = (settings.keyShadowEnabled && !isBorderlessKeypad) ? 1 : 0
        layer.shadowColor = palette.keyShadow.cgColor
        label.textColor = palette.keyText
        sublabel.textColor = palette.keyText
        icon.tintColor = palette.keyText
        label.isHidden = false
        sublabel.isHidden = true
        icon.isHidden = true
        hint.isHidden = true
        labelCenterY.constant = 0.5

        switch key.kind {
        case .character(let ch):
            if key.isKeypadKey {
                label.text = ch
                label.font = .systemFont(ofSize: key.isBorderlessKeypadKey ? 26 : 25, weight: .regular)
                if let sub = key.sublabel, !sub.isEmpty {
                    sublabel.attributedText = NSAttributedString(
                        string: sub,
                        attributes: [
                            .font: UIFont.systemFont(ofSize: 9.5, weight: .bold),
                            .kern: 1.4,
                            .foregroundColor: palette.keyText
                        ]
                    )
                    sublabel.isHidden = false
                    labelCenterY.constant = -6.0
                }
            } else {
                let upper = shiftState != .off || !settings.showLowercaseKeyLabelsWhenUnshifted
                label.text = ch.count == 1 && ch.first!.isLetter && upper ? ch.uppercased() : ch
                label.font = .systemFont(ofSize: ch.count > 1 ? 16 : 21.5, weight: ch.count > 1 ? .regular : Self.legendWeight)
                if settings.showFlickNumberHintsOnKeys, let f = key.flickSecondary {
                    hint.text = f
                    hint.textColor = palette.secondaryHintText
                    hint.isHidden = false
                }
            }
        case .space:
            label.text = settings.showSpaceLabel ? key.primaryLabel : ""
            label.font = .systemFont(ofSize: 16, weight: .regular)
        case .returnKey:
            let lower = key.primaryLabel.lowercased()
            label.text = lower
            label.font = .systemFont(ofSize: 16, weight: .regular)
            if lower == "return" {
                label.isHidden = true
                icon.isHidden = false
                icon.image = sym("return.left", 18.5)
            }
            if !returnKeyEnabled {
                let disabledText = palette.keyText.withAlphaComponent(0.35)
                label.textColor = disabledText
                icon.tintColor = disabledText
            } else if AppleKeyboardLayout.isActionReturnKey(lower) {
                forcedColor = palette.accentBlue
                forcedPressedColor = palette.accentBlueHighlight
                label.textColor = .white
                icon.tintColor = .white
            }
        case .layerSwitch(_, let text):
            label.text = text
            label.font = .systemFont(ofSize: key.isKeypadKey ? 17 : 18, weight: Self.legendWeight)
        case .shift:
            label.isHidden = true
            icon.isHidden = false
            let name: String
            switch shiftState {
            case .off: name = "shift"
            case .shifted: name = "shift.fill"
            case .capsLock: name = "capslock.fill"
            }
            icon.image = sym(name, 18.5)
            if shiftState != .off {
                isActiveShift = true
                forcedColor = palette.activeShiftBackground
                forcedPressedColor = palette.activeShiftBackground.withAlphaComponent(0.82)
                icon.tintColor = palette.activeShiftText
            }
        case .backspace:
            label.isHidden = true
            icon.isHidden = false
            icon.image = sym(pressed ? "delete.left.fill" : "delete.left", 19)
        case .emoji, .globe:
            label.isHidden = true
            icon.isHidden = false
            icon.image = sym(key.kind == .globe ? "globe" : "face.smiling.inverse", 19.5)
        }
        applyColor(palette: palette)
    }

    func setBlank(_ blank: Bool, dim: CGFloat) {
        for v in [label, sublabel, icon, hint] as [UIView] { v.alpha = blank ? 0 : 1 }
        alpha = dim
    }

    func setPressed(_ value: Bool, palette: KeyboardPalette) {
        guard pressed != value else { return }
        pressed = value
        if isBackspace {
            icon.image = sym(pressed ? "delete.left.fill" : "delete.left", 19)
        }
        applyColor(palette: palette)
    }

    private func applyColor(palette: KeyboardPalette) {
        if isBorderlessKeypad {
            backgroundColor = pressed ? palette.specialKeyHighlight.withAlphaComponent(0.35) : .clear
            return
        }
        if pressed {
            if let forcedPressed = forcedPressedColor {
                backgroundColor = forcedPressed
            } else {
                backgroundColor = isSpecial ? palette.specialKeyHighlight : palette.regularKeyHighlight
            }
        } else if let forced = forcedColor {
            backgroundColor = forced
        } else {
            backgroundColor = isSpecial ? palette.specialKeyBackground : palette.regularKeyBackground
        }
    }
}

// MARK: - Popups

/// Merged Apple-style balloon popup joined seamlessly to the pressed keycap,
/// with inward flare on edge keys and continuous rounded corners.
private final class KeyPopupView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let label = UILabel()
    private var headHeight: CGFloat = 52
    private var stemRect: CGRect = .zero
    private var keyCornerRadius: CGFloat = 8

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerCurve = .continuous
        shapeLayer.shadowColor = UIColor.black.cgColor
        shapeLayer.shadowOpacity = 0.24
        shapeLayer.shadowRadius = 6
        shapeLayer.shadowOffset = CGSize(width: 0, height: 2)
        layer.addSublayer(shapeLayer)

        label.font = .systemFont(ofSize: 33, weight: .regular)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        text: String,
        palette: KeyboardPalette,
        highlighted: Bool,
        keyCornerRadius: CGFloat,
        headHeight: CGFloat,
        stemRect: CGRect
    ) {
        self.headHeight = headHeight
        self.stemRect = stemRect
        self.keyCornerRadius = keyCornerRadius

        shapeLayer.fillColor = (highlighted ? palette.accentBlue : palette.popupBackground).cgColor
        shapeLayer.shadowOpacity = palette.isDark ? 0.36 : 0.22
        let isCard = stemRect.minY < headHeight + 2 && stemRect.maxY - headHeight <= keyCornerRadius + 6
        label.text = text
        label.font = .systemFont(ofSize: text.count > 1 ? 22 : (headHeight < 44 ? 28 : 33), weight: .regular)
        label.textColor = highlighted ? .white : palette.keyText
        label.frame = CGRect(x: 4, y: 0, width: bounds.width - 8, height: isCard ? bounds.height : headHeight + 2)

        let path = Self.balloonPath(
            bounds: bounds,
            headRect: CGRect(x: 0, y: 0, width: bounds.width, height: headHeight),
            stemRect: stemRect,
            headRadius: min(12, keyCornerRadius + 4),
            stemRadius: keyCornerRadius
        )
        shapeLayer.frame = bounds
        shapeLayer.path = path.cgPath
        shapeLayer.shadowPath = path.cgPath
    }

    /// Single continuous outline joining the wider top balloon smoothly into the pressed key stem.
    static func balloonPath(
        bounds: CGRect,
        headRect: CGRect,
        stemRect: CGRect,
        headRadius: CGFloat,
        stemRadius: CGFloat
    ) -> UIBezierPath {
        let hMinX = headRect.minX
        let hMaxX = headRect.maxX
        let hMinY = headRect.minY
        let hMaxY = headRect.maxY

        let sMinX = stemRect.minX
        let sMaxX = stemRect.maxX
        let sMinY = stemRect.minY
        let sMaxY = stemRect.maxY

        let hr = min(headRadius, min(headRect.width, headRect.height) * 0.45)
        let sr = min(stemRadius, min(max(1, stemRect.width), max(1, stemRect.height)) * 0.45)

        // When clamped onto the top row so the balloon overlaps the keycap, draw a clean rounded card
        // instead of letting the neck curve fold upward onto itself.
        if sMinY < hMaxY + 2 && sMaxY - hMaxY <= sr + 6 {
            return UIBezierPath(roundedRect: bounds, cornerRadius: hr)
        }

        let p = UIBezierPath()
        let joinY = max(hMaxY + 1, min(sMaxY - sr, sMinY < hMaxY + 2 ? hMaxY + 6 : sMinY + 2))
        let neckMidY = (hMaxY + joinY) * 0.5

        // Top-left corner of head -> top edge -> top-right corner
        p.move(to: CGPoint(x: hMinX + hr, y: hMinY))
        p.addLine(to: CGPoint(x: hMaxX - hr, y: hMinY))
        p.addQuadCurve(to: CGPoint(x: hMaxX, y: hMinY + hr), controlPoint: CGPoint(x: hMaxX, y: hMinY))

        // Right side of head down into right neck -> right side of stem
        if hMaxX - sMaxX > 0.5 {
            let shoulderR = min(hr * 0.85, (hMaxX - sMaxX) * 0.8, headRect.height * 0.4)
            p.addLine(to: CGPoint(x: hMaxX, y: hMaxY - shoulderR))
            p.addCurve(
                to: CGPoint(x: sMaxX, y: joinY),
                controlPoint1: CGPoint(x: hMaxX, y: neckMidY + 1),
                controlPoint2: CGPoint(x: sMaxX, y: neckMidY - 1)
            )
        } else {
            p.addLine(to: CGPoint(x: sMaxX, y: joinY))
        }

        // Right side of stem -> bottom-right corner -> bottom edge -> bottom-left corner
        p.addLine(to: CGPoint(x: sMaxX, y: sMaxY - sr))
        p.addQuadCurve(to: CGPoint(x: sMaxX - sr, y: sMaxY), controlPoint: CGPoint(x: sMaxX, y: sMaxY))
        p.addLine(to: CGPoint(x: sMinX + sr, y: sMaxY))
        p.addQuadCurve(to: CGPoint(x: sMinX, y: sMaxY - sr), controlPoint: CGPoint(x: sMinX, y: sMaxY))

        // Left side of stem up through left neck -> left side of head
        if sMinX - hMinX > 0.5 {
            let shoulderR = min(hr * 0.85, (sMinX - hMinX) * 0.8, headRect.height * 0.4)
            p.addLine(to: CGPoint(x: sMinX, y: joinY))
            p.addCurve(
                to: CGPoint(x: hMinX, y: hMaxY - shoulderR),
                controlPoint1: CGPoint(x: sMinX, y: neckMidY - 1),
                controlPoint2: CGPoint(x: hMinX, y: neckMidY + 1)
            )
        } else {
            p.addLine(to: CGPoint(x: hMinX, y: hMaxY))
        }

        p.addLine(to: CGPoint(x: hMinX, y: hMinY + hr))
        p.addQuadCurve(to: CGPoint(x: hMinX + hr, y: hMinY), controlPoint: CGPoint(x: hMinX, y: hMinY))
        p.close()
        return p
    }
}

/// Anchored accent/alternate picker joined directly to the pressed key stem.
private final class AccentPickerView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let stack = UIStackView()
    private var labels: [UILabel] = []
    private var barRect: CGRect = .zero
    private var palette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerCurve = .continuous
        shapeLayer.shadowColor = UIColor.black.cgColor
        shapeLayer.shadowOpacity = 0.25
        shapeLayer.shadowRadius = 6
        shapeLayer.shadowOffset = CGSize(width: 0, height: 3)
        layer.addSublayer(shapeLayer)

        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2
        addSubview(stack)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        options: [String],
        selectedIndex: Int,
        palette: KeyboardPalette,
        keyCornerRadius: CGFloat,
        barRect: CGRect,
        stemRect: CGRect?
    ) {
        self.palette = palette
        self.barRect = barRect

        shapeLayer.fillColor = palette.popupBackground.cgColor
        shapeLayer.shadowOpacity = palette.isDark ? 0.38 : 0.24
        shapeLayer.frame = bounds

        let barRadius = min(11, keyCornerRadius + 3)
        let path: UIBezierPath
        if let stemRect, stemRect.minY >= barRect.maxY + 1 {
            path = Self.anchoredPickerPath(
                barRect: barRect,
                stemRect: stemRect,
                barRadius: barRadius,
                stemRadius: keyCornerRadius
            )
        } else {
            path = UIBezierPath(roundedRect: barRect, cornerRadius: min(barRadius, min(barRect.width, barRect.height) * 0.45))
        }
        shapeLayer.path = path.cgPath
        shapeLayer.shadowPath = path.cgPath

        stack.frame = barRect.insetBy(dx: 6, dy: 4)
        let hasMultiChar = options.contains { $0.count > 1 }

        labels.forEach { $0.removeFromSuperview() }
        labels = options.map { opt in
            let l = UILabel()
            l.text = opt
            l.font = .systemFont(ofSize: hasMultiChar ? 15.5 : 22, weight: .regular)
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.7
            l.textAlignment = .center
            l.layer.cornerRadius = 6
            l.layer.cornerCurve = .continuous
            l.clipsToBounds = true
            stack.addArrangedSubview(l)
            return l
        }
        highlight(selectedIndex)
    }

    func highlight(_ index: Int) {
        for (i, l) in labels.enumerated() {
            l.backgroundColor = i == index ? palette.accentBlue : .clear
            l.textColor = i == index ? .white : palette.keyText
        }
    }

    func index(for pt: CGPoint) -> Int? {
        guard !labels.isEmpty else { return nil }
        let innerMinX = barRect.minX + 6
        let innerW = max(1, barRect.width - 12)
        let rel = max(0, min(innerW - 0.01, pt.x - innerMinX))
        return max(0, min(labels.count - 1, Int(rel / innerW * CGFloat(labels.count))))
    }

    private static func anchoredPickerPath(
        barRect: CGRect,
        stemRect: CGRect,
        barRadius: CGFloat,
        stemRadius: CGFloat
    ) -> UIBezierPath {
        let p = UIBezierPath()
        let bMinX = barRect.minX
        let bMaxX = barRect.maxX
        let bMinY = barRect.minY
        let bMaxY = barRect.maxY

        let sMinX = max(bMinX, stemRect.minX)
        let sMaxX = min(bMaxX, stemRect.maxX)
        let sMinY = stemRect.minY
        let sMaxY = stemRect.maxY

        let br = min(barRadius, min(barRect.width, barRect.height) * 0.45)
        let sr = min(stemRadius, min(max(1, sMaxX - sMinX), stemRect.height) * 0.45)
        let flare: CGFloat = 6

        // Top-left -> top-right of accent bar
        p.move(to: CGPoint(x: bMinX + br, y: bMinY))
        p.addLine(to: CGPoint(x: bMaxX - br, y: bMinY))
        p.addQuadCurve(to: CGPoint(x: bMaxX, y: bMinY + br), controlPoint: CGPoint(x: bMaxX, y: bMinY))

        // Right edge of bar -> bottom-right of bar -> neck -> right edge of stem
        if bMaxX - sMaxX > br + 1 {
            p.addLine(to: CGPoint(x: bMaxX, y: bMaxY - br))
            p.addQuadCurve(to: CGPoint(x: bMaxX - br, y: bMaxY), controlPoint: CGPoint(x: bMaxX, y: bMaxY))
            let joinX = min(bMaxX - br, sMaxX + flare)
            p.addLine(to: CGPoint(x: joinX, y: bMaxY))
            p.addQuadCurve(to: CGPoint(x: sMaxX, y: sMinY + 2), controlPoint: CGPoint(x: sMaxX, y: bMaxY))
        } else if bMaxX - sMaxX > 0.5 {
            p.addLine(to: CGPoint(x: bMaxX, y: bMaxY - 2))
            p.addQuadCurve(to: CGPoint(x: sMaxX, y: sMinY + 2), controlPoint: CGPoint(x: bMaxX, y: bMaxY + 2))
        } else {
            p.addLine(to: CGPoint(x: sMaxX, y: sMinY))
        }

        // Right edge of stem -> bottom of stem -> left edge of stem
        p.addLine(to: CGPoint(x: sMaxX, y: sMaxY - sr))
        p.addQuadCurve(to: CGPoint(x: sMaxX - sr, y: sMaxY), controlPoint: CGPoint(x: sMaxX, y: sMaxY))
        p.addLine(to: CGPoint(x: sMinX + sr, y: sMaxY))
        p.addQuadCurve(to: CGPoint(x: sMinX, y: sMaxY - sr), controlPoint: CGPoint(x: sMinX, y: sMaxY))

        // Left edge of stem -> neck -> bottom-left of bar -> left edge of bar
        if sMinX - bMinX > br + 1 {
            p.addLine(to: CGPoint(x: sMinX, y: sMinY + 2))
            let joinX = max(bMinX + br, sMinX - flare)
            p.addQuadCurve(to: CGPoint(x: joinX, y: bMaxY), controlPoint: CGPoint(x: sMinX, y: bMaxY))
            p.addLine(to: CGPoint(x: bMinX + br, y: bMaxY))
            p.addQuadCurve(to: CGPoint(x: bMinX, y: bMaxY - br), controlPoint: CGPoint(x: bMinX, y: bMaxY))
        } else if sMinX - bMinX > 0.5 {
            p.addLine(to: CGPoint(x: sMinX, y: sMinY + 2))
            p.addQuadCurve(to: CGPoint(x: bMinX, y: bMaxY - 2), controlPoint: CGPoint(x: bMinX, y: bMaxY + 2))
        } else {
            p.addLine(to: CGPoint(x: bMinX, y: bMaxY))
        }

        p.addLine(to: CGPoint(x: bMinX, y: bMinY + br))
        p.addQuadCurve(to: CGPoint(x: bMinX + br, y: bMinY), controlPoint: CGPoint(x: bMinX, y: bMinY))
        p.close()
        return p
    }
}
