import UIKit
import KeyFlowEngine

public enum TopBarAction: Equatable {
    case cut
    case copy
    case paste(String)
    /// Replaces the selected word (double-tapped) with a correction.
    case replaceSelection(typed: String, with: String)
    case caseCycle
    case toggleFormat
    case format(SmartFormatter.Style)
    case restoreScrub
    case pasteOTP(String)
    case nowPlaying(String)
    case hideSong(String)
    case dismissSongMenu
    case insertText(String)
    case openEmails
    case openClipboard
    case cursorLeft
    case cursorRight
    case dateStamp
    case writingTool(AIWritingAction)
    case undoAutocorrect
    case runCommand(String, String)
    /// Finishes a slash command picked from the menu (what was typed, what replaces it).
    case completeCommand(String, String)
    case smartReply
    case dismissReplies
    case expandClipboard(String)
    case toggleFieldAutocorrect
    case openEmoji
    case selectionCut
    case selectionCopy
    case selectionDelete
    case selectionCase
    case typeCharacter(String)
    case nextKeyboard
    case openNumPad
    case appendMath(String)
    case wrapSelection(open: String, close: String)
    case cleanSelection
    case wordCount
}

public enum TopBarItem: Equatable {
    /// A word suggestion. `primary` is drawn emphasized (the autocorrect that space will apply).
    case word(AutocorrectCandidate, primary: Bool, quoted: Bool)
    case emoji(String)
    case action(title: String, systemImage: String?, action: TopBarAction, accent: Bool)
    /// The copied text: a link's site and page, or text that wraps onto a second line.
    case clipboard(title: String, detail: String?, full: String)
    /// The song playing, with its artist under it. `text` is what a tap inserts.
    case song(title: String, artist: String?, text: String)
    /// Tool-pill item rendered with the SF Symbol `"globe"` and title `"Next Keyboard"`,
    /// invoking `delegate?.topBarDidTrigger(.nextKeyboard)`.
    case nextKeyboard
}

public struct SmartTopBarState: Equatable {
    public var items: [TopBarItem] = []
    public var statusText: String?
    public var statusSymbol: String?
    public var canUndo = false
    public var canRedo = false
    public var toolsOpen = false
    public var rewriteOpen = false
    public var showRewrite = false
    public var leftButtonSymbol: String?
    public var isLoading = false
    /// Non-nil while live inline emoji search is active: shows a compact search pill + live matching emojis.
    public var emojiSearchQuery: String? = nil
    public var emojiSearchPlaceholder: String = "Search emoji"
    public var emojiSearchResults: [String] = []

    public init() {}
}

public protocol SmartTopBarDelegate: AnyObject {
    func topBarDidSelectWord(_ candidate: AutocorrectCandidate)
    func topBarDidLongPressWord(_ candidate: AutocorrectCandidate, quoted: Bool)
    func topBarDidSelectEmoji(_ emoji: String)
    func topBarDidLongPressEmoji(_ emoji: String)
    func topBarDidTrigger(_ action: TopBarAction)
    func topBarDidLongPressAction(_ action: TopBarAction)
    func topBarDidTapUndo()
    func topBarDidTapRedo()
    func topBarDidDismissClipboard()
    func topBarDidToggleTools()
    func topBarDidToggleRewrite()
    func topBarDidTapLeftButton()
    func topBarDidLongPressLeftButton()
    func topBarDidCancelEmojiSearch()
    func topBarDidClearEmojiSearch()
}

/// Suggestion bar modeled on QuickType: calm plain-text slots separated by hairline dividers,
/// quiet secondary-tinted chrome, and at most one subtle capsule for the emphasized item.
public final class SmartTopBarView: UIView, UIScrollViewDelegate {

    public weak var delegate: SmartTopBarDelegate?

    private enum Metrics {
        static let outerMargin: CGFloat = 8
        static let chromeGap: CGFloat = 6
        static let chromeButtonWidth: CGFloat = 32
        static let chromeButtonHeight = AppleKeyboardLayout.topBarHeight
        static let capsuleHeight: CGFloat = 23
        static let menuDividerHeight: CGFloat = 14
        static let scrollFadeWidth: CGFloat = 16
        static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        static let crossfadeDuration: CFTimeInterval = 0.12
        static let fastTypingWindow: CFTimeInterval = 0.35
    }

    private struct Theme {
        let primaryText: UIColor
        let literalText: UIColor
        let chromeTint: UIColor
        let activeChromeTint: UIColor
        let itemIconTint: UIColor
        let hairline: UIColor
        let capsuleFill: UIColor
        let accentText: UIColor
        let statusText: UIColor

        init(palette: KeyboardPalette) {
            primaryText = palette.keyText
            literalText = palette.keyText.withAlphaComponent(palette.isDark ? 0.86 : 0.82)
            chromeTint = palette.keyText.withAlphaComponent(palette.isDark ? 0.50 : 0.46)
            activeChromeTint = palette.keyText.withAlphaComponent(palette.isDark ? 0.86 : 0.80)
            itemIconTint = palette.keyText.withAlphaComponent(palette.isDark ? 0.60 : 0.54)
            hairline = palette.topBarSeparator
            capsuleFill = palette.isDark
                ? UIColor(white: 1.0, alpha: 0.12)
                : UIColor(white: 1.0, alpha: 0.65)
            accentText = palette.accentBlue
            statusText = palette.keyText.withAlphaComponent(palette.isDark ? 0.82 : 0.78)
        }
    }

    private enum ContentKind: Equatable {
        case empty
        case slots
        case scrolling(modeTag: Int)
        case status
        case emojiSearch
    }

    private enum BarSlot {
        case single(TopBarItem)
        case emojiGroup([String])
    }

    // MARK: - Persistent views

    private let leftStack = UIStackView()
    private let leftButtons: [ChromeIconButton] = [ChromeIconButton(), ChromeIconButton()]
    private let searchPill = UIControl()
    private let searchIcon = UIImageView()
    private let searchLabel = UILabel()
    private let searchClearButton = UIButton(type: .system)
    private var searchPillWidth: NSLayoutConstraint?
    private let slotArea = UIView()
    private let toolsButton = ChromeIconButton()
    private let rewriteButton = ChromeIconButton()

    private let slotsStack = UIStackView()
    private let slotViews: [DividedSlotView] = (0..<4).map { _ in DividedSlotView() }

    private let scrollContainer = UIView()
    private let scrollView = BarScrollView()
    private let scrollStack = UIStackView()
    private let scrollFadeMask = CAGradientLayer()

    private let statusStack = UIStackView()
    private let statusSpinner = UIActivityIndicatorView(style: .medium)
    private let statusIconView = UIImageView()
    private let statusLabel = UILabel()

    private var rewriteWidth: NSLayoutConstraint?
    private var slotLeading: NSLayoutConstraint?
    private var slotTrailing: NSLayoutConstraint?
    private var dynamicMaxWidthConstraints: [(constraint: NSLayoutConstraint, reserve: CGFloat)] = []

    private var palette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current)
    private var theme = Theme(palette: KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current))
    private var lastState: SmartTopBarState?
    private var lastContentKind: ContentKind = .empty
    private var lastRenderTime: CFTimeInterval = 0
    private var lastSlotAreaWidth: CGFloat = 0
    private var expandableClipboard: String?

    // MARK: - Init

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupHierarchy() {
        leftStack.axis = .horizontal
        leftStack.alignment = .center
        leftStack.spacing = 0
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        for button in leftButtons {
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: Metrics.chromeButtonWidth),
                button.heightAnchor.constraint(equalToConstant: Metrics.chromeButtonHeight)
            ])
            leftStack.addArrangedSubview(button)
        }

        // Search pill (visible only during live inline emoji search)
        searchPill.translatesAutoresizingMaskIntoConstraints = false
        searchPill.layer.cornerRadius = 13
        searchPill.layer.cornerCurve = .continuous
        searchPill.isHidden = true
        searchIcon.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        searchIcon.contentMode = .scaleAspectFit
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        searchLabel.lineBreakMode = .byTruncatingHead
        searchLabel.translatesAutoresizingMaskIntoConstraints = false
        searchClearButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        searchClearButton.translatesAutoresizingMaskIntoConstraints = false
        searchClearButton.addAction(UIAction { [weak self] _ in self?.delegate?.topBarDidClearEmojiSearch() }, for: .touchUpInside)
        searchClearButton.isHidden = true
        searchPill.addSubview(searchIcon)
        searchPill.addSubview(searchLabel)
        searchPill.addSubview(searchClearButton)
        let spW = searchPill.widthAnchor.constraint(equalToConstant: 124)
        searchPillWidth = spW
        NSLayoutConstraint.activate([
            spW,
            searchPill.heightAnchor.constraint(equalToConstant: 26),
            searchIcon.leadingAnchor.constraint(equalTo: searchPill.leadingAnchor, constant: 8),
            searchIcon.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 14),
            searchLabel.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 4),
            searchLabel.trailingAnchor.constraint(equalTo: searchClearButton.leadingAnchor, constant: -2),
            searchLabel.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            searchClearButton.trailingAnchor.constraint(equalTo: searchPill.trailingAnchor, constant: -4),
            searchClearButton.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            searchClearButton.widthAnchor.constraint(equalToConstant: 22),
            searchClearButton.heightAnchor.constraint(equalToConstant: 26)
        ])

        slotArea.translatesAutoresizingMaskIntoConstraints = false
        slotArea.clipsToBounds = true

        toolsButton.translatesAutoresizingMaskIntoConstraints = false
        toolsButton.accessibilityLabel = "Tools"
        toolsButton.onTap = { [weak self] in self?.delegate?.topBarDidToggleTools() }

        rewriteButton.translatesAutoresizingMaskIntoConstraints = false
        rewriteButton.clipsToBounds = true
        rewriteButton.accessibilityLabel = "Writing Tools"
        rewriteButton.onTap = { [weak self] in self?.delegate?.topBarDidToggleRewrite() }

        [leftStack, searchPill, slotArea, rewriteButton, toolsButton].forEach(addSubview)

        let rw = rewriteButton.widthAnchor.constraint(equalToConstant: 0)
        rw.isActive = true
        rewriteWidth = rw

        let lead = slotArea.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.outerMargin)
        let trail = slotArea.trailingAnchor.constraint(
            equalTo: safeAreaLayoutGuide.trailingAnchor,
            constant: -(Metrics.outerMargin + Metrics.chromeButtonWidth + Metrics.chromeGap)
        )
        lead.isActive = true
        trail.isActive = true
        slotLeading = lead
        slotTrailing = trail

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.outerMargin),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            leftStack.heightAnchor.constraint(equalToConstant: Metrics.chromeButtonHeight),

            searchPill.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.outerMargin),
            searchPill.centerYAnchor.constraint(equalTo: centerYAnchor),

            toolsButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.outerMargin),
            toolsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            toolsButton.widthAnchor.constraint(equalToConstant: Metrics.chromeButtonWidth),
            toolsButton.heightAnchor.constraint(equalToConstant: Metrics.chromeButtonHeight),

            rewriteButton.trailingAnchor.constraint(equalTo: toolsButton.leadingAnchor),
            rewriteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            rewriteButton.heightAnchor.constraint(equalToConstant: Metrics.chromeButtonHeight),

            slotArea.topAnchor.constraint(equalTo: topAnchor),
            slotArea.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        // 1. Reusable divided-slot stack (word + emoji QuickType layout)
        slotsStack.axis = .horizontal
        slotsStack.distribution = .fillEqually
        slotsStack.alignment = .fill
        slotsStack.translatesAutoresizingMaskIntoConstraints = false
        slotsStack.isHidden = true
        for sv in slotViews {
            sv.isHidden = true
            slotsStack.addArrangedSubview(sv)
        }
        slotArea.addSubview(slotsStack)
        pin(slotsStack, to: slotArea)

        // 2. Reusable scrolling row (menus, contextual items, clipboard, selection bar)
        scrollContainer.translatesAutoresizingMaskIntoConstraints = false
        scrollContainer.isHidden = true
        slotArea.addSubview(scrollContainer)
        pin(scrollContainer, to: slotArea)

        scrollFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        scrollFadeMask.endPoint = CGPoint(x: 1, y: 0.5)

        scrollView.showsHorizontalScrollIndicator = false
        // iOS 26 blurs content inside a scroll view's insets; centered items live in the inset.
        if #available(iOS 26.0, *) {
            for effect in [scrollView.topEdgeEffect, scrollView.leftEdgeEffect, scrollView.bottomEdgeEffect, scrollView.rightEdgeEffect] {
                effect.isHidden = true
            }
        }
        scrollView.alwaysBounceHorizontal = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollContainer.addSubview(scrollView)
        pin(scrollView, to: scrollContainer)

        scrollStack.axis = .horizontal
        scrollStack.alignment = .center
        scrollStack.spacing = 0
        scrollStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollStack)
        NSLayoutConstraint.activate([
            scrollStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            scrollStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            scrollStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            scrollStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            scrollStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        // 3. Reusable status stack (spinner or symbol + status text)
        statusStack.axis = .horizontal
        statusStack.spacing = 6
        statusStack.alignment = .center
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusStack.isHidden = true

        statusSpinner.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        statusSpinner.hidesWhenStopped = true
        statusIconView.contentMode = .scaleAspectFit
        statusLabel.font = .systemFont(ofSize: 14.5, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusStack.addArrangedSubview(statusSpinner)
        statusStack.addArrangedSubview(statusIconView)
        statusStack.addArrangedSubview(statusLabel)
        slotArea.addSubview(statusStack)
        let opticalCenter = statusStack.centerXAnchor.constraint(equalTo: centerXAnchor)
        opticalCenter.priority = .defaultHigh
        NSLayoutConstraint.activate([
            opticalCenter,
            statusStack.centerYAnchor.constraint(equalTo: slotArea.centerYAnchor),
            statusStack.leadingAnchor.constraint(greaterThanOrEqualTo: slotArea.leadingAnchor, constant: 8),
            statusStack.trailingAnchor.constraint(lessThanOrEqualTo: slotArea.trailingAnchor, constant: -8)
        ])
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let width = slotArea.bounds.width
        if abs(width - lastSlotAreaWidth) > 0.5 {
            lastSlotAreaWidth = width
            updateDynamicMaxWidths()
            if !scrollContainer.isHidden {
                scrollView.setNeedsLayout()
                scrollView.layoutIfNeeded()
            }
        }
        if !scrollContainer.isHidden {
            updateScrollCenteringAndFade()
        }
    }

    // MARK: - Render

    public func render(state: SmartTopBarState, palette: KeyboardPalette) {
        guard state != lastState || palette != self.palette else { return }
        let now = CACurrentMediaTime()
        let previousState = lastState
        let previousKind = lastContentKind
        let isFastTyping = previousState != nil && (now - lastRenderTime) < Metrics.fastTypingWindow

        lastState = state
        lastRenderTime = now
        self.palette = palette
        self.theme = Theme(palette: palette)
        backgroundColor = .clear
        expandableClipboard = nil

        // Live inline emoji search mode
        if let query = state.emojiSearchQuery {
            leftStack.isHidden = true
            searchPill.isHidden = false
            searchPill.backgroundColor = theme.capsuleFill
            searchIcon.tintColor = theme.chromeTint
            let empty = query.isEmpty
            searchLabel.text = empty ? state.emojiSearchPlaceholder : query
            searchLabel.textColor = empty ? theme.chromeTint : theme.primaryText
            searchClearButton.isHidden = empty
            searchClearButton.tintColor = theme.chromeTint
            let pillW: CGFloat = min(142, max(108, bounds.width * 0.34))
            searchPillWidth?.constant = pillW

            rewriteButton.isHidden = true
            rewriteWidth?.constant = 0
            toolsButton.configure(
                symbolName: "xmark",
                active: true,
                tint: theme.activeChromeTint,
                activeFill: theme.capsuleFill,
                accessibilityLabel: "Close Emoji Search",
                onTap: { [weak self] in self?.delegate?.topBarDidCancelEmojiSearch() }
            )
            slotLeading?.constant = Metrics.outerMargin + pillW + 6
            slotTrailing?.constant = -(Metrics.outerMargin + Metrics.chromeButtonWidth + Metrics.chromeGap)

            statusSpinner.stopAnimating()
            statusStack.isHidden = true
            slotsStack.isHidden = true
            scrollContainer.isHidden = false
            let resultsChanged = previousState?.emojiSearchResults != state.emojiSearchResults || previousKind != .emojiSearch
            lastContentKind = .emojiSearch
            if state.emojiSearchResults.isEmpty {
                scrollContainer.isHidden = true
                statusStack.isHidden = false
                renderStatus(text: "No emoji found", symbolName: nil, loading: false)
            } else {
                renderScrollingItems(state.emojiSearchResults.map { .emoji($0) }, isMenu: false, resetScroll: resultsChanged)
            }
            return
        }

        leftStack.isHidden = false
        searchPill.isHidden = true

        // Chrome buttons
        var leftSpecs: [(symbol: String, label: String, action: () -> Void, hold: (() -> Void)?)] = []
        if let symbolName = state.leftButtonSymbol {
            leftSpecs.append((symbolName, "Shortcut", { [weak self] in self?.delegate?.topBarDidTapLeftButton() },
                              { [weak self] in self?.delegate?.topBarDidLongPressLeftButton() }))
        }
        if state.canUndo {
            leftSpecs.append(("arrow.uturn.backward", "Undo", { [weak self] in self?.delegate?.topBarDidTapUndo() }, nil))
        }
        if state.canRedo {
            leftSpecs.append(("arrow.uturn.forward", "Redo", { [weak self] in self?.delegate?.topBarDidTapRedo() }, nil))
        }
        let leftCount = min(leftButtons.count, leftSpecs.count)
        for i in 0..<leftButtons.count {
            let button = leftButtons[i]
            if i < leftCount {
                let spec = leftSpecs[i]
                button.isHidden = false
                button.configure(
                    symbolName: spec.symbol,
                    active: false,
                    tint: theme.chromeTint,
                    activeFill: theme.capsuleFill,
                    accessibilityLabel: spec.label,
                    onTap: spec.action,
                    onLongPress: spec.hold
                )
            } else {
                button.isHidden = true
                button.onTap = nil
                button.onLongPress = nil
            }
        }

        toolsButton.configure(
            symbolName: state.toolsOpen ? "xmark" : "square.grid.2x2",
            active: state.toolsOpen,
            tint: state.toolsOpen ? theme.activeChromeTint : theme.chromeTint,
            activeFill: theme.capsuleFill,
            accessibilityLabel: state.toolsOpen ? "Close Tools" : "Tools",
            onTap: { [weak self] in self?.delegate?.topBarDidToggleTools() }
        )

        rewriteButton.isHidden = !state.showRewrite
        rewriteWidth?.constant = state.showRewrite ? Metrics.chromeButtonWidth : 0
        rewriteButton.configure(
            symbolName: state.rewriteOpen ? "xmark" : "pencil.and.outline",
            active: state.rewriteOpen,
            tint: state.rewriteOpen ? theme.activeChromeTint : theme.chromeTint,
            activeFill: theme.capsuleFill,
            accessibilityLabel: state.rewriteOpen ? "Close Writing Tools" : "Writing Tools",
            onTap: { [weak self] in self?.delegate?.topBarDidToggleRewrite() }
        )

        // Collapse unused chrome slots on the 8pt grid so content uses the full available width.
        let leftInset: CGFloat = leftCount == 0
            ? Metrics.outerMargin
            : Metrics.outerMargin + CGFloat(leftCount) * Metrics.chromeButtonWidth + Metrics.chromeGap
        let rightButtonsCount: CGFloat = state.showRewrite ? 2 : 1
        let rightInset: CGFloat = Metrics.outerMargin + rightButtonsCount * Metrics.chromeButtonWidth + Metrics.chromeGap
        slotLeading?.constant = leftInset
        slotTrailing?.constant = -rightInset

        // Determine target content mode
        let targetSlots = state.statusText == nil ? makeLogicalSlots(from: state.items) : nil
        let newKind: ContentKind
        if state.statusText != nil {
            newKind = .status
        } else if let slots = targetSlots {
            newKind = slots.isEmpty ? .empty : .slots
        } else {
            let tag = state.toolsOpen ? 1 : (state.rewriteOpen ? 2 : 0)
            newKind = .scrolling(modeTag: tag)
        }
        lastContentKind = newKind

        // Subtle crossfade only on mode transitions when not typing rapidly.
        let shouldCrossfade = previousState != nil
            && !isFastTyping
            && previousKind != newKind
            && UIView.areAnimationsEnabled
            && !UIAccessibility.isReduceMotionEnabled

        slotArea.layer.removeAnimation(forKey: "contentCrossfade")
        if shouldCrossfade {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = Metrics.crossfadeDuration
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            slotArea.layer.add(transition, forKey: "contentCrossfade")
        }

        if let text = state.statusText {
            slotsStack.isHidden = true
            scrollContainer.isHidden = true
            statusStack.isHidden = false
            renderStatus(text: text, symbolName: state.statusSymbol, loading: state.isLoading)
            return
        }

        statusSpinner.stopAnimating()
        statusStack.isHidden = true

        if let slots = targetSlots {
            scrollContainer.isHidden = true
            if slots.isEmpty {
                slotsStack.isHidden = true
            } else {
                slotsStack.isHidden = false
                renderSlots(slots)
            }
        } else {
            slotsStack.isHidden = true
            scrollContainer.isHidden = false
            let itemsChanged = previousState?.items != state.items || previousKind != newKind
            renderScrollingItems(state.items, isMenu: state.toolsOpen || state.rewriteOpen, resetScroll: itemsChanged)
        }
    }

    // MARK: - Layouts

    /// Packs word + emoji suggestions into up to 4 evenly divided slots so multi-emoji suggestions
    /// (e.g. literal + 3 emoji, or literal + word + 2–3 emoji) stay in the divided-slot layout
    /// instead of jumping into the scrolling bar.
    private func makeLogicalSlots(from items: [TopBarItem]) -> [BarSlot]? {
        guard !items.isEmpty else { return [] }
        let allWordOrEmoji = items.allSatisfy {
            if case .word = $0 { return true }
            if case .emoji = $0 { return true }
            return false
        }
        guard allWordOrEmoji else { return nil }
        if items.count <= 3 {
            return items.map { .single($0) }
        }

        let hasWord = items.contains {
            if case .word = $0 { return true }
            return false
        }
        if !hasWord {
            return items.count == 4 ? items.map { .single($0) } : nil
        }

        var slots: [BarSlot] = []
        var pendingEmoji: [String] = []

        func flushEmoji() {
            guard !pendingEmoji.isEmpty else { return }
            if pendingEmoji.count == 1 {
                slots.append(.single(.emoji(pendingEmoji[0])))
            } else {
                var idx = 0
                while idx < pendingEmoji.count {
                    let end = min(idx + 3, pendingEmoji.count)
                    let chunk = Array(pendingEmoji[idx..<end])
                    slots.append(chunk.count == 1 ? .single(.emoji(chunk[0])) : .emojiGroup(chunk))
                    idx = end
                }
            }
            pendingEmoji.removeAll()
        }

        for item in items {
            if case .emoji(let e) = item {
                pendingEmoji.append(e)
            } else {
                flushEmoji()
                slots.append(.single(item))
            }
        }
        flushEmoji()

        return slots.count <= 4 ? slots : nil
    }

    private func renderSlots(_ slots: [BarSlot]) {
        let compact = slots.count >= 4
        let hairlineWidth = 1.0 / max(1.0, window?.screen.scale ?? UIScreen.main.scale)

        // At most one slot draws the subtle emphasis capsule.
        var primaryIndex: Int?
        for (i, slot) in slots.enumerated() {
            if case .single(.word(_, true, _)) = slot {
                primaryIndex = i
                break
            }
        }

        for i in 0..<slotViews.count {
            let sv = slotViews[i]
            guard i < slots.count else {
                sv.isHidden = true
                continue
            }
            sv.isHidden = false
            // Hide hairlines directly touching the emphasized capsule so it floats cleanly.
            let showLeadingDivider = i > 0 && primaryIndex != i && primaryIndex != (i - 1)
            sv.configureDivider(visible: showLeadingDivider, color: theme.hairline, width: hairlineWidth)

            switch slots[i] {
            case .single(.word(let cand, let primary, let quoted)):
                let emphasized = primary && primaryIndex == i
                let title = quoted ? "\u{201C}\(cand.word)\u{201D}" : cand.word
                let fontSize: CGFloat = compact ? 16.5 : 17.5
                sv.configureWord(
                    title: title,
                    font: .systemFont(ofSize: fontSize, weight: emphasized ? .medium : .regular),
                    textColor: quoted ? theme.literalText : theme.primaryText,
                    capsuleColor: emphasized ? theme.capsuleFill : nil,
                    onTap: { [weak self] in self?.delegate?.topBarDidSelectWord(cand) },
                    onLongPress: { [weak self] in self?.delegate?.topBarDidLongPressWord(cand, quoted: quoted) }
                )
            case .single(.emoji(let e)):
                sv.configureEmoji(
                    [e],
                    fontSize: compact ? 22 : 24,
                    onTap: { [weak self] emoji in self?.delegate?.topBarDidSelectEmoji(emoji) },
                    onLongPress: { [weak self] emoji in self?.delegate?.topBarDidLongPressEmoji(emoji) }
                )
            case .emojiGroup(let emojis):
                let fontSize: CGFloat = (slots.count >= 3 && emojis.count >= 3) ? 19 : 21
                sv.configureEmoji(
                    emojis,
                    fontSize: fontSize,
                    onTap: { [weak self] emoji in self?.delegate?.topBarDidSelectEmoji(emoji) },
                    onLongPress: { [weak self] emoji in self?.delegate?.topBarDidLongPressEmoji(emoji) }
                )
            default:
                break
            }
        }
    }

    private func renderScrollingItems(_ items: [TopBarItem], isMenu: Bool, resetScroll: Bool) {
        scrollStack.arrangedSubviews.forEach {
            scrollStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        dynamicMaxWidthConstraints.removeAll()
        chips.removeAll()

        for item in items {
            if case .clipboard(_, _, let full) = item { expandableClipboard = full }
        }

        // At most one subtle capsule in the entire row: first accented action, or clipboard if alone/first emphasized.
        var emphasizedIndex: Int?
        for (idx, item) in items.enumerated() {
            if case .action(_, _, _, let accent) = item, accent {
                emphasizedIndex = idx
                break
            }
        }
        if emphasizedIndex == nil {
            for (idx, item) in items.enumerated() {
                if case .clipboard = item {
                    emphasizedIndex = idx
                    break
                }
            }
        }

        let hairlineWidth = 1.0 / max(1.0, window?.screen.scale ?? UIScreen.main.scale)
        let singleItem = items.count == 1

        for (idx, item) in items.enumerated() {
            if idx > 0 {
                let prev = items[idx - 1]
                let touchesCapsule = emphasizedIndex == idx || emphasizedIndex == (idx - 1)
                let bothCompactPunct = isCompactPunctuation(prev) && isCompactPunctuation(item)
                let bothEmoji = isEmoji(prev) && isEmoji(item)
                let bothIconOnly = isIconOnlyAction(prev) && isIconOnlyAction(item)

                if touchesCapsule {
                    scrollStack.addArrangedSubview(makeSpacer(width: 6))
                } else if bothCompactPunct || bothEmoji || bothIconOnly {
                    scrollStack.addArrangedSubview(makeSpacer(width: 2))
                } else {
                    scrollStack.addArrangedSubview(makeRowDivider(width: hairlineWidth))
                }
            }

            let isEmphasized = emphasizedIndex == idx
            let view = makeScrollingItemView(for: item, emphasized: isEmphasized, singleItem: singleItem, isMenu: isMenu)
            scrollStack.addArrangedSubview(view)
        }

        setNeedsLayout()
        layoutIfNeeded()
        updateDynamicMaxWidths()
        scrollView.setNeedsLayout()
        scrollView.layoutIfNeeded()
        if resetScroll {
            scrollView.contentInset = .zero
            scrollView.setContentOffset(.zero, animated: false)
        }
        updateScrollCenteringAndFade()
    }

    /// Chips in the scrolling row whose text wraps or shortens to the room there is.
    private var chips: [BarChip] = []

    /// One or two chips share the bar so that both are readable without scrolling; more than that scroll.
    private func fitChips(in available: CGFloat) {
        guard !chips.isEmpty else { return }
        let others = scrollStack.arrangedSubviews.filter { !($0 is BarChip) }
            .reduce(CGFloat(0)) { $0 + $1.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width }
        let room = available - others - 8
        guard chips.count <= 2, room / CGFloat(chips.count) >= 120 else {
            chips.forEach { $0.fit(width: min(230, available - 12)) }
            return
        }
        // A chip that needs less than its half leaves the rest to the other one.
        var left = room, waiting = chips.sorted { $0.naturalWidth < $1.naturalWidth }
        while !waiting.isEmpty {
            let chip = waiting.removeFirst()
            left -= chip.fit(width: left / CGFloat(waiting.count + 1))
        }
    }

    private func updateDynamicMaxWidths() {
        let available = slotArea.bounds.width
        guard available > 40 else { return }
        fitChips(in: available)
        for entry in dynamicMaxWidthConstraints {
            entry.constraint.constant = max(88, available - entry.reserve)
        }
    }

    private func updateScrollCenteringAndFade() {
        scrollView.layoutIfNeeded()
        let boundsWidth = scrollView.bounds.width
        guard boundsWidth > 0 else { return }

        let contentWidth = scrollStack.bounds.width
        if contentWidth <= boundsWidth - 1 {
            let side = floor((boundsWidth - contentWidth) / 2)
            let desired = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
            if scrollView.contentInset != desired {
                scrollView.contentInset = desired
                if !scrollView.isDragging && !scrollView.isDecelerating {
                    scrollView.contentOffset = CGPoint(x: -side, y: 0)
                }
            }
        } else {
            let desired = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            if scrollView.contentInset != desired {
                scrollView.contentInset = desired
                if !scrollView.isDragging && !scrollView.isDecelerating {
                    scrollView.contentOffset = CGPoint(x: -desired.left, y: 0)
                }
            }
        }
        updateScrollEdgeFade()
    }

    private func updateScrollEdgeFade() {
        let boundsWidth = scrollView.bounds.width
        guard boundsWidth > 0 else {
            scrollContainer.layer.mask = nil
            return
        }
        let minX = -scrollView.adjustedContentInset.left
        let maxX = max(minX, scrollView.contentSize.width - boundsWidth + scrollView.adjustedContentInset.right)
        let fadeLeft = scrollView.contentOffset.x > minX + 1.5
        let fadeRight = scrollView.contentOffset.x < maxX - 1.5

        guard fadeLeft || fadeRight else {
            scrollContainer.layer.mask = nil
            return
        }

        let fadeFrac = min(0.18, Metrics.scrollFadeWidth / boundsWidth)
        let clear = UIColor.clear.cgColor
        let opaque = UIColor.black.cgColor
        scrollFadeMask.frame = scrollContainer.bounds
        scrollFadeMask.colors = [
            fadeLeft ? clear : opaque,
            opaque,
            opaque,
            fadeRight ? clear : opaque
        ]
        scrollFadeMask.locations = [
            0,
            NSNumber(value: Double(fadeLeft ? fadeFrac : 0)),
            NSNumber(value: Double(fadeRight ? 1 - fadeFrac : 1)),
            1
        ]
        if scrollContainer.layer.mask !== scrollFadeMask {
            scrollContainer.layer.mask = scrollFadeMask
        }
    }

    /// Pulling the clipboard chip past the end of the bar (against the bounce) opens the full text.
    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollEdgeFade()
        guard let full = expandableClipboard, scrollView.isDragging else { return }
        let minX = -scrollView.adjustedContentInset.left
        let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + scrollView.adjustedContentInset.right)
        let over = max(minX - scrollView.contentOffset.x, scrollView.contentOffset.x - maxX)
        if over > 44 {
            expandableClipboard = nil
            if KeyFlowSettingsStore.shared.settings.hapticStrength != .off {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            delegate?.topBarDidTrigger(.expandClipboard(full))
        }
    }

    private func renderStatus(text: String, symbolName: String?, loading: Bool) {
        statusSpinner.color = theme.chromeTint
        if loading {
            statusSpinner.isHidden = false
            statusSpinner.startAnimating()
            statusIconView.isHidden = true
        } else {
            statusSpinner.stopAnimating()
            if let name = symbolName {
                statusIconView.image = symbol(name)
                statusIconView.tintColor = theme.chromeTint
                statusIconView.isHidden = false
            } else {
                statusIconView.isHidden = true
            }
        }
        statusLabel.text = text
        statusLabel.textColor = theme.statusText
    }

    // MARK: - Scrolling item views

    private func makeScrollingItemView(for item: TopBarItem, emphasized: Bool, singleItem: Bool, isMenu: Bool) -> UIView {
        switch item {
        case .word(let cand, let primary, let quoted):
            let title = quoted ? "\u{201C}\(cand.word)\u{201D}" : cand.word
            let button = BarItemButton()
            button.configure(
                title: title,
                symbolImage: nil,
                font: .systemFont(ofSize: 15, weight: primary ? .medium : .regular),
                titleColor: quoted ? theme.literalText : theme.primaryText,
                iconColor: theme.itemIconTint,
                capsuleColor: (primary && emphasized) ? theme.capsuleFill : nil,
                horizontalPadding: 10,
                onTap: { [weak self] in self?.delegate?.topBarDidSelectWord(cand) }
            )
            return button

        case .emoji(let e):
            let button = BarItemButton()
            button.configure(
                title: e,
                symbolImage: nil,
                font: .systemFont(ofSize: 22),
                titleColor: theme.primaryText,
                iconColor: theme.itemIconTint,
                capsuleColor: nil,
                horizontalPadding: 6,
                minWidth: 32,
                onTap: { [weak self] in self?.delegate?.topBarDidSelectEmoji(e) },
                onLongPress: { [weak self] in self?.delegate?.topBarDidLongPressEmoji(e) }
            )
            return button

        case .nextKeyboard:
            return makeActionItem(
                title: "Next Keyboard",
                imageName: "globe",
                accent: false,
                emphasized: emphasized,
                singleItem: singleItem,
                isMenu: true
            ) { [weak self] in
                self?.delegate?.topBarDidTrigger(.nextKeyboard)
            }

        case .action(let title, let imageName, let action, let accent):
            // A whole sentence to insert (a suggested reply) wraps instead of losing its middle.
            if case .insertText(let text) = action, imageName == nil, text.count > 24, text.contains(" ") {
                let chip = BarChip(title: title, detail: nil, icon: nil, theme: chipTheme(capsule: emphasized),
                                   onTap: { [weak self] in self?.delegate?.topBarDidTrigger(action) })
                chips.append(chip)
                return chip
            }
            let holdHandler: (() -> Void)?
            switch action {
            case .pasteOTP, .restoreScrub, .nowPlaying, .openClipboard:
                holdHandler = { [weak self] in self?.delegate?.topBarDidLongPressAction(action) }
            default:
                holdHandler = nil
            }
            return makeActionItem(
                title: title,
                imageName: imageName,
                accent: accent,
                emphasized: emphasized,
                singleItem: singleItem,
                isMenu: isMenu,
                onTap: { [weak self] in
                    self?.delegate?.topBarDidTrigger(action)
                },
                onLongPress: holdHandler
            )

        case .song(let title, let artist, let text):
            let chip = BarChip(
                title: title, detail: artist, icon: symbol("music.note"), theme: chipTheme(capsule: emphasized),
                onTap: { [weak self] in self?.delegate?.topBarDidTrigger(.nowPlaying(text)) },
                onLongPress: { [weak self] in self?.delegate?.topBarDidLongPressAction(.nowPlaying(text)) }
            )
            chips.append(chip)
            return chip

        case .clipboard(let title, let detail, let full):
            let chip = BarChip(
                title: title, detail: detail, icon: symbol("doc.on.clipboard"), theme: chipTheme(capsule: emphasized),
                onTap: { [weak self] in self?.delegate?.topBarDidTrigger(.paste(full)) },
                onLongPress: { [weak self] in self?.delegate?.topBarDidTrigger(.expandClipboard(full)) },
                onClose: { [weak self] in self?.delegate?.topBarDidDismissClipboard() }
            )
            chips.append(chip)
            return chip
        }
    }

    private func makeActionItem(
        title: String,
        imageName: String?,
        accent: Bool,
        emphasized: Bool,
        singleItem: Bool,
        isMenu: Bool,
        onTap: @escaping () -> Void,
        onLongPress: (() -> Void)? = nil
    ) -> UIView {
        let button = BarItemButton()
        let compactPunct = imageName == nil && title.count == 1
        let iconOnly = title.isEmpty && imageName != nil

        let font: UIFont
        if compactPunct {
            font = .systemFont(ofSize: 18, weight: .regular)
        } else {
            font = .systemFont(ofSize: 15.5, weight: (accent || emphasized) ? .medium : .regular)
        }

        let titleColor = accent ? theme.accentText : theme.primaryText
        // A labelled action's icon matches its text; a half-strength icon beside it reads as disabled.
        let iconColor = accent ? theme.accentText : (iconOnly ? theme.chromeTint : titleColor)
        let capsuleColor: UIColor? = emphasized ? theme.capsuleFill : nil
        let hPad: CGFloat = iconOnly ? 6 : (compactPunct ? 4 : (capsuleColor != nil ? 11 : 9))
        let minWidth: CGFloat = (iconOnly || compactPunct) ? 30 : 0

        button.configure(
            title: title,
            symbolImage: imageName.flatMap(symbol),
            font: font,
            titleColor: titleColor,
            iconColor: iconColor,
            capsuleColor: capsuleColor,
            horizontalPadding: hPad,
            minWidth: minWidth,
            onTap: onTap,
            onLongPress: onLongPress
        )

        if !isMenu && !compactPunct && !iconOnly {
            let maxW = button.widthAnchor.constraint(lessThanOrEqualToConstant: singleItem ? 320 : 210)
            maxW.isActive = true
            if singleItem {
                dynamicMaxWidthConstraints.append((maxW, 12))
            }
        }
        return button
    }

    private func chipTheme(capsule: Bool) -> BarChip.Theme {
        BarChip.Theme(text: theme.primaryText, detail: theme.chromeTint.withAlphaComponent(palette.isDark ? 0.72 : 0.66), icon: theme.itemIconTint,
                      close: theme.chromeTint.withAlphaComponent(palette.isDark ? 0.42 : 0.34), capsule: capsule ? theme.capsuleFill : nil)
    }

    // MARK: - Helpers

    private func isCompactPunctuation(_ item: TopBarItem) -> Bool {
        if case .action(let title, let img, _, _) = item {
            return img == nil && title.count == 1
        }
        return false
    }

    private func isIconOnlyAction(_ item: TopBarItem) -> Bool {
        if case .action(let title, let img, _, _) = item {
            return title.isEmpty && img != nil
        }
        return false
    }

    private func isEmoji(_ item: TopBarItem) -> Bool {
        if case .emoji = item { return true }
        return false
    }

    private func makeRowDivider(width: CGFloat) -> UIView {
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        let line = UIView()
        line.backgroundColor = theme.hairline
        line.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 4),
            holder.heightAnchor.constraint(equalToConstant: Metrics.capsuleHeight),
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: width),
            line.heightAnchor.constraint(equalToConstant: Metrics.menuDividerHeight)
        ])
        return holder
    }

    private func makeSpacer(width: CGFloat) -> UIView {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: width).isActive = true
        v.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return v
    }

    private func symbol(_ name: String) -> UIImage? {
        UIImage(systemName: name, withConfiguration: Metrics.symbolConfig)
    }

    private func pin(_ v: UIView, to p: UIView) {
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: p.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: p.trailingAnchor),
            v.topAnchor.constraint(equalTo: p.topAnchor),
            v.bottomAnchor.constraint(equalTo: p.bottomAnchor)
        ])
    }
}

// MARK: - Reusable Subviews

/// Quiet SF-Symbol chrome button aligned to the shared bar baseline.
private final class ChromeIconButton: UIControl {

    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)

    var onTap: (() -> Void)?
    /// Press and hold (the tap is then not sent).
    var onLongPress: (() -> Void)? { didSet { holdRecognizer.isEnabled = onLongPress != nil } }
    private lazy var holdRecognizer: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        g.minimumPressDuration = 0.38
        g.allowableMovement = 24
        g.isEnabled = false
        return g
    }()

    private let activeBackdrop = UIView()
    private let iconView = UIImageView()
    private var currentSymbolName: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button

        activeBackdrop.isUserInteractionEnabled = false
        activeBackdrop.layer.cornerRadius = 11.5
        activeBackdrop.layer.cornerCurve = .continuous
        activeBackdrop.translatesAutoresizingMaskIntoConstraints = false

        iconView.isUserInteractionEnabled = false
        iconView.contentMode = .center
        iconView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(activeBackdrop)
        addSubview(iconView)
        NSLayoutConstraint.activate([
            activeBackdrop.centerXAnchor.constraint(equalTo: centerXAnchor),
            activeBackdrop.centerYAnchor.constraint(equalTo: centerYAnchor),
            activeBackdrop.widthAnchor.constraint(equalToConstant: 23),
            activeBackdrop.heightAnchor.constraint(equalToConstant: 23),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        addGestureRecognizer(holdRecognizer)
    }

    private var didLongPress = false

    @objc private func handleTouchDown() { didLongPress = false }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let onLongPress else { return }
        didLongPress = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        symbolName: String,
        active: Bool,
        tint: UIColor,
        activeFill: UIColor,
        accessibilityLabel: String,
        onTap: @escaping () -> Void,
        onLongPress: (() -> Void)? = nil
    ) {
        if currentSymbolName != symbolName {
            currentSymbolName = symbolName
            iconView.image = UIImage(systemName: symbolName, withConfiguration: Self.symbolConfig)
        }
        iconView.tintColor = tint
        activeBackdrop.backgroundColor = active ? activeFill : .clear
        self.accessibilityLabel = accessibilityLabel
        self.onTap = onTap
        self.onLongPress = onLongPress
    }

    override var isHighlighted: Bool {
        didSet {
            let targetAlpha: CGFloat = isHighlighted ? 0.38 : 1.0
            if isHighlighted {
                iconView.alpha = targetAlpha
            } else {
                UIView.animate(withDuration: 0.1) { self.iconView.alpha = targetAlpha }
            }
        }
    }

    @objc private func handleTap() {
        guard !didLongPress else { didLongPress = false; return }
        onTap?()
    }
}

/// Reusable divided slot in QuickType mode (word or 1–3 emoji) with leading hairline and optional capsule.
private final class DividedSlotView: UIView {

    private let divider = UIView()
    private var dividerWidth: NSLayoutConstraint?

    private let wordControl = HighlightableControl()
    private let capsuleView = UIView()
    private let wordLabel = UILabel()
    private var wordLeading: NSLayoutConstraint?
    private var wordTrailing: NSLayoutConstraint?

    private let emojiStack = UIStackView()
    private let emojiButtons: [HighlightableEmojiButton] = (0..<3).map { _ in HighlightableEmojiButton() }

    override init(frame: CGRect) {
        super.init(frame: frame)

        divider.isUserInteractionEnabled = false
        divider.translatesAutoresizingMaskIntoConstraints = false

        wordControl.translatesAutoresizingMaskIntoConstraints = false

        capsuleView.isUserInteractionEnabled = false
        capsuleView.layer.cornerRadius = 11.5
        capsuleView.layer.cornerCurve = .continuous
        capsuleView.translatesAutoresizingMaskIntoConstraints = false
        capsuleView.isHidden = true

        wordLabel.textAlignment = .center
        wordLabel.lineBreakMode = .byTruncatingMiddle
        wordLabel.adjustsFontSizeToFitWidth = true
        wordLabel.minimumScaleFactor = 0.82
        wordLabel.translatesAutoresizingMaskIntoConstraints = false

        wordControl.addSubview(capsuleView)
        wordControl.addSubview(wordLabel)

        emojiStack.axis = .horizontal
        emojiStack.distribution = .fillEqually
        emojiStack.alignment = .fill
        emojiStack.spacing = 0
        emojiStack.translatesAutoresizingMaskIntoConstraints = false
        emojiStack.isHidden = true
        for eb in emojiButtons {
            eb.isHidden = true
            emojiStack.addArrangedSubview(eb)
        }

        addSubview(wordControl)
        addSubview(emojiStack)
        addSubview(divider)

        let dw = divider.widthAnchor.constraint(equalToConstant: 0.5)
        dw.isActive = true
        dividerWidth = dw

        let wLead = wordLabel.leadingAnchor.constraint(equalTo: wordControl.leadingAnchor, constant: 4)
        let wTrail = wordLabel.trailingAnchor.constraint(equalTo: wordControl.trailingAnchor, constant: -4)
        wordLeading = wLead
        wordTrailing = wTrail

        NSLayoutConstraint.activate([
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.heightAnchor.constraint(equalToConstant: 14),

            wordControl.leadingAnchor.constraint(equalTo: leadingAnchor),
            wordControl.trailingAnchor.constraint(equalTo: trailingAnchor),
            wordControl.topAnchor.constraint(equalTo: topAnchor),
            wordControl.bottomAnchor.constraint(equalTo: bottomAnchor),

            capsuleView.leadingAnchor.constraint(equalTo: wordControl.leadingAnchor, constant: 3),
            capsuleView.trailingAnchor.constraint(equalTo: wordControl.trailingAnchor, constant: -3),
            capsuleView.centerYAnchor.constraint(equalTo: wordControl.centerYAnchor),
            capsuleView.heightAnchor.constraint(equalToConstant: 23),

            wLead,
            wTrail,
            wordLabel.centerYAnchor.constraint(equalTo: wordControl.centerYAnchor),

            emojiStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            emojiStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            emojiStack.topAnchor.constraint(equalTo: topAnchor),
            emojiStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configureDivider(visible: Bool, color: UIColor, width: CGFloat) {
        divider.isHidden = !visible
        divider.backgroundColor = color
        dividerWidth?.constant = width
    }

    func configureWord(title: String, font: UIFont, textColor: UIColor, capsuleColor: UIColor?, onTap: @escaping () -> Void, onLongPress: (() -> Void)? = nil) {
        emojiStack.isHidden = true
        wordControl.isHidden = false
        wordLabel.text = title
        wordLabel.font = font
        wordLabel.textColor = textColor
        if let capsuleColor {
            capsuleView.isHidden = false
            capsuleView.backgroundColor = capsuleColor
            wordLeading?.constant = 8
            wordTrailing?.constant = -8
        } else {
            capsuleView.isHidden = true
            wordLeading?.constant = 4
            wordTrailing?.constant = -4
        }
        wordControl.accessibilityLabel = title
        wordControl.onTap = onTap
        wordControl.onLongPress = onLongPress
    }

    func configureEmoji(_ emojis: [String], fontSize: CGFloat, onTap: @escaping (String) -> Void, onLongPress: ((String) -> Void)? = nil) {
        wordControl.isHidden = true
        emojiStack.isHidden = false
        let count = min(emojiButtons.count, emojis.count)
        for i in 0..<emojiButtons.count {
            let eb = emojiButtons[i]
            if i < count {
                let emoji = emojis[i]
                eb.isHidden = false
                eb.configure(
                    emoji: emoji,
                    fontSize: fontSize,
                    onTap: { onTap(emoji) },
                    onLongPress: onLongPress.map { cb in { cb(emoji) } }
                )
            } else {
                eb.isHidden = true
                eb.onTap = nil
                eb.onLongPress = nil
            }
        }
    }
}

private final class HighlightableControl: UIControl {
    var onTap: (() -> Void)?
    var onLongPress: (() -> Void)? { didSet { holdRecognizer.isEnabled = onLongPress != nil } }
    private var didLongPress = false
    private lazy var holdRecognizer: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        g.minimumPressDuration = 0.38
        g.allowableMovement = 24
        g.isEnabled = false
        return g
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        addGestureRecognizer(holdRecognizer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleTouchDown() { didLongPress = false }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let onLongPress else { return }
        didLongPress = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress()
    }

    override var isHighlighted: Bool {
        didSet {
            let target: CGFloat = isHighlighted ? 0.42 : 1.0
            if isHighlighted {
                alpha = target
            } else {
                UIView.animate(withDuration: 0.1) { self.alpha = target }
            }
        }
    }

    @objc private func handleTap() {
        guard !didLongPress else { didLongPress = false; return }
        onTap?()
    }
}

private final class HighlightableEmojiButton: UIControl {
    var onTap: (() -> Void)?
    var onLongPress: (() -> Void)? { didSet { holdRecognizer.isEnabled = onLongPress != nil } }
    private var didLongPress = false
    private lazy var holdRecognizer: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        g.minimumPressDuration = 0.42
        g.isEnabled = false
        return g
    }()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        addGestureRecognizer(holdRecognizer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(emoji: String, fontSize: CGFloat, onTap: @escaping () -> Void, onLongPress: (() -> Void)? = nil) {
        label.text = emoji
        label.font = .systemFont(ofSize: fontSize)
        accessibilityLabel = emoji
        self.onTap = onTap
        self.onLongPress = onLongPress
    }

    @objc private func handleTouchDown() { didLongPress = false }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let onLongPress else { return }
        didLongPress = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress()
    }

    override var isHighlighted: Bool {
        didSet {
            let target: CGFloat = isHighlighted ? 0.42 : 1.0
            if isHighlighted {
                alpha = target
            } else {
                UIView.animate(withDuration: 0.1) { self.alpha = target }
            }
        }
    }

    @objc private func handleTap() {
        guard !didLongPress else { didLongPress = false; return }
        onTap?()
    }
}

/// Plain-text (or single-capsule emphasized) scrolling item with icon + middle-truncating label.
private final class BarItemButton: UIControl {

    var onTap: (() -> Void)?
    var onLongPress: (() -> Void)? { didSet { holdRecognizer.isEnabled = onLongPress != nil } }
    private var didLongPress = false
    private lazy var holdRecognizer: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        g.minimumPressDuration = 0.42
        g.isEnabled = false
        return g
    }()

    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private var tightLeadingConstraint: NSLayoutConstraint?
    private var tightTrailingConstraint: NSLayoutConstraint?
    private var minWidthConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isAccessibilityElement = true
        accessibilityTraits = .button
        layer.cornerRadius = 11.5
        layer.cornerCurve = .continuous

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false

        iconView.contentMode = .center
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.numberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        addSubview(stack)

        let lead = stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 10)
        let trail = stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
        let tightLead = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        tightLead.priority = .defaultHigh
        let tightTrail = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        tightTrail.priority = .defaultHigh
        let minW = widthAnchor.constraint(greaterThanOrEqualToConstant: 0)

        leadingConstraint = lead
        trailingConstraint = trail
        tightLeadingConstraint = tightLead
        tightTrailingConstraint = tightTrail
        minWidthConstraint = minW

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            lead,
            trail,
            tightLead,
            tightTrail,
            minW
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        addGestureRecognizer(holdRecognizer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        title: String,
        symbolImage: UIImage?,
        font: UIFont,
        titleColor: UIColor,
        iconColor: UIColor,
        capsuleColor: UIColor?,
        horizontalPadding: CGFloat,
        minWidth: CGFloat = 0,
        onTap: @escaping () -> Void,
        onLongPress: (() -> Void)? = nil
    ) {
        backgroundColor = capsuleColor ?? .clear
        if let symbolImage {
            iconView.image = symbolImage
            iconView.tintColor = iconColor
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }

        if title.isEmpty {
            titleLabel.text = nil
            titleLabel.isHidden = true
        } else {
            titleLabel.text = title
            titleLabel.font = font
            titleLabel.textColor = titleColor
            titleLabel.isHidden = false
        }

        leadingConstraint?.constant = horizontalPadding
        trailingConstraint?.constant = -horizontalPadding
        tightLeadingConstraint?.constant = horizontalPadding
        tightTrailingConstraint?.constant = -horizontalPadding
        minWidthConstraint?.constant = minWidth
        accessibilityLabel = title.isEmpty ? "Action" : title
        self.onTap = onTap
        self.onLongPress = onLongPress
    }

    @objc private func handleTouchDown() { didLongPress = false }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let onLongPress else { return }
        didLongPress = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPress()
    }

    override var isHighlighted: Bool {
        didSet {
            let target: CGFloat = isHighlighted ? 0.42 : 1.0
            if isHighlighted {
                alpha = target
            } else {
                UIView.animate(withDuration: 0.1) { self.alpha = target }
            }
        }
    }

    @objc private func handleTap() {
        guard !didLongPress else { didLongPress = false; return }
        onTap?()
    }
}

/// Song, clipboard or reply text that is too long for one line: a title with a line under it, or the text
/// wrapped onto two lines. It takes the width the bar gives it and shortens at the end, never in the middle.
private final class BarChip: UIView {

    struct Theme { let text, detail, icon, close: UIColor; let capsule: UIColor? }

    private let button = HighlightableControl()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private var closeButton: ChromeIconButton?
    private let title: String
    private let detail: String?
    private let hasIcon: Bool
    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!
    private var textLeading: NSLayoutConstraint!

    private static let oneLineFont = UIFont.systemFont(ofSize: 14.5)
    private static let titleFont = UIFont.systemFont(ofSize: 13, weight: .medium)
    private static let detailFont = UIFont.systemFont(ofSize: 10.5)
    private static let wrappedFont = UIFont.systemFont(ofSize: 12)
    private static let padding: CGFloat = 10
    private static let iconSpace: CGFloat = 22
    private static let closeSpace: CGFloat = 28

    init(title: String, detail: String?, icon: UIImage?, theme: Theme, onTap: @escaping () -> Void,
         onLongPress: (() -> Void)? = nil, onClose: (() -> Void)? = nil) {
        self.title = title
        self.detail = detail
        hasIcon = icon != nil
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = theme.capsule ?? .clear
        layer.cornerCurve = .continuous

        button.onTap = onTap
        button.onLongPress = onLongPress
        button.accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: ", ")
        iconView.image = icon
        iconView.tintColor = theme.icon
        iconView.contentMode = .center
        titleLabel.text = title
        titleLabel.textColor = theme.text
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.text = detail
        detailLabel.font = Self.detailFont
        detailLabel.textColor = theme.detail
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.isHidden = detail == nil

        let text = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        text.axis = .vertical
        text.alignment = .fill
        text.isUserInteractionEnabled = false
        for v in [button, iconView, text] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(button)
        button.addSubview(iconView)
        button.addSubview(text)

        widthConstraint = widthAnchor.constraint(equalToConstant: 120)
        heightConstraint = heightAnchor.constraint(equalToConstant: 23)
        textLeading = text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding)
        NSLayoutConstraint.activate([
            widthConstraint, heightConstraint, textLeading,
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: onClose == nil ? 0 : -Self.closeSpace),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: onClose == nil ? -Self.padding : -2)
        ])
        if let onClose {
            let close = ChromeIconButton()
            close.translatesAutoresizingMaskIntoConstraints = false
            close.configure(symbolName: "xmark.circle.fill", active: false, tint: theme.close, activeFill: .clear,
                            accessibilityLabel: "Dismiss Clipboard", onTap: onClose)
            addSubview(close)
            NSLayoutConstraint.activate([
                close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                close.topAnchor.constraint(equalTo: topAnchor),
                close.bottomAnchor.constraint(equalTo: bottomAnchor),
                close.widthAnchor.constraint(equalToConstant: Self.closeSpace)
            ])
            closeButton = close
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func width(_ s: String, _ font: UIFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) + 1 }

    private func chrome(icon: Bool) -> CGFloat {
        Self.padding + (icon ? Self.iconSpace : 0) + (closeButton == nil ? Self.padding : Self.closeSpace + 2)
    }

    /// The width that shows everything on one line (or a title and its detail in full).
    private(set) lazy var naturalWidth: CGFloat = {
        let text = detail.map { max(Self.width(title, Self.titleFont), Self.width($0, Self.detailFont)) } ?? Self.width(title, Self.oneLineFont)
        return text + chrome(icon: hasIcon)
    }()

    /// Lays the text out in at most `width` points and returns the width used.
    @discardableResult
    func fit(width limit: CGFloat) -> CGFloat {
        // In a tight spot the words matter more than the icon.
        let icon = hasIcon && limit >= 150
        iconView.isHidden = !icon
        textLeading.constant = Self.padding + (icon ? Self.iconSpace : 0)
        let room = max(40, limit - chrome(icon: icon))
        var text: CGFloat
        var twoLines = detail != nil
        titleLabel.numberOfLines = 1
        if let detail {
            titleLabel.font = Self.titleFont
            text = max(Self.width(title, Self.titleFont), Self.width(detail, Self.detailFont))
        } else {
            titleLabel.font = Self.oneLineFont
            text = Self.width(title, Self.oneLineFont)
            if text > room {
                twoLines = true
                titleLabel.font = Self.wrappedFont
                titleLabel.numberOfLines = 2
                // Just wide enough for two even lines when there is room to spare.
                text = Self.width(title, Self.wrappedFont) * 0.5 + 24
            }
        }
        text = min(room, ceil(text))
        let width = text + chrome(icon: icon)
        widthConstraint.constant = width
        heightConstraint.constant = twoLines ? 30 : 23
        layer.cornerRadius = twoLines ? 9 : 11.5
        return width
    }
}

/// The bar's scrolling row. Every item in it is a button, and a plain scroll view never takes a drag
/// away from a button, so a drag that started on an item (almost all of them) couldn't scroll the row.
private final class BarScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}
