import UIKit
import KeyFlowEngine

public protocol EmojiPickerDelegate: AnyObject {
    func emojiPickerDidSelectEmoji(_ emoji: String)
    func emojiPickerDidTapReturnToABC()
    func emojiPickerDidTapBackspace()
    func emojiPickerDidRequestSearch()
    func emojiPickerDidCancelAssign()
    func emojiPickerDidResetAssign(forWord word: String)
}

/// Emoji keyboard laid out like Apple's: one continuous horizontal scroll filled column by column,
/// starting with Frequently Used, followed by every category in Apple's order. The bottom bar jumps
/// between categories and tracks the one currently on screen.
public final class EmojiPickerView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {

    public weak var delegate: EmojiPickerDelegate?

    private let engine = EmojiEngine.shared
    private var sections: [(EmojiCategory, [String])] = []
    private var palette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current)
    private let headerRow = UIStackView()
    private let header = UILabel()
    private let searchButton = UIButton(type: .system)
    private let assignContainer = UIView()
    private let assignTitleLabel = UILabel()
    private let assignResetButton = UIButton(type: .system)
    private let assignCancelButton = UIButton(type: .system)
    private let assignQuickScroll = UIScrollView()
    private let assignQuickStack = UIStackView()
    private var assignHeightConstraint: NSLayoutConstraint?
    private var assignTargetWord: String?
    private let collectionView: UICollectionView
    private let bottomBar = UIStackView()
    private var categoryButtons: [UIButton] = []
    private var deleteButton: UIButton?
    private var currentSection = 0
    private static let rows: CGFloat = 5

    // Hold-to-repeat delete timers
    private var deleteDelayTimer: Timer?
    private var deleteRepeatTimer: Timer?

    // Skin-tone modifier picker & persistence in App Group UserDefaults
    private static let skinToneStorageKey = "keyflow.emojiskintones.v1"
    private static let skinToneModifiers: [Unicode.Scalar] = [
        Unicode.Scalar(0x1F3FB)!, // Light
        Unicode.Scalar(0x1F3FC)!, // Medium-Light
        Unicode.Scalar(0x1F3FD)!, // Medium
        Unicode.Scalar(0x1F3FE)!, // Medium-Dark
        Unicode.Scalar(0x1F3FF)!  // Dark
    ]
    private var preferredSkinTones: [String: String] = [:]
    private var strippedToBase: [String: String] = [:]
    private let skinTonePicker = SkinTonePickerView()
    private var activeSkinToneBase: String?
    private var activeSkinToneVariants: [String] = []
    private var activeSkinToneIndex = 0
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)

    public override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 14)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        clipsToBounds = false

        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.setContentHuggingPriority(.defaultLow, for: .horizontal)

        var searchConfig = UIButton.Configuration.plain()
        searchConfig.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        searchConfig.title = "Search"
        searchConfig.imagePadding = 4
        searchConfig.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 9, bottom: 3, trailing: 10)
        searchConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .medium)
            return out
        }
        searchButton.configuration = searchConfig
        searchButton.layer.cornerRadius = 11
        searchButton.layer.cornerCurve = .continuous
        searchButton.clipsToBounds = true
        searchButton.addAction(UIAction { [weak self] _ in self?.delegate?.emojiPickerDidRequestSearch() }, for: .touchUpInside)

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addArrangedSubview(header)
        headerRow.addArrangedSubview(searchButton)

        // Assign-default banner (hidden unless user pressed-and-held a suggested emoji)
        assignContainer.translatesAutoresizingMaskIntoConstraints = false
        assignContainer.clipsToBounds = true
        assignContainer.isHidden = true

        assignTitleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        assignTitleLabel.lineBreakMode = .byTruncatingTail
        assignTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        assignResetButton.setTitle("Reset", for: .normal)
        assignResetButton.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
        assignResetButton.addAction(UIAction { [weak self] _ in
            guard let self, let word = self.assignTargetWord else { return }
            self.delegate?.emojiPickerDidResetAssign(forWord: word)
        }, for: .touchUpInside)

        assignCancelButton.setTitle("Cancel", for: .normal)
        assignCancelButton.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
        assignCancelButton.addAction(UIAction { [weak self] _ in
            self?.delegate?.emojiPickerDidCancelAssign()
        }, for: .touchUpInside)

        let assignTopRow = UIStackView(arrangedSubviews: [assignTitleLabel, assignResetButton, assignCancelButton])
        assignTopRow.axis = .horizontal
        assignTopRow.alignment = .center
        assignTopRow.spacing = 12
        assignTopRow.translatesAutoresizingMaskIntoConstraints = false

        assignQuickScroll.showsHorizontalScrollIndicator = false
        assignQuickScroll.translatesAutoresizingMaskIntoConstraints = false
        assignQuickStack.axis = .horizontal
        assignQuickStack.alignment = .center
        assignQuickStack.spacing = 4
        assignQuickStack.translatesAutoresizingMaskIntoConstraints = false
        assignQuickScroll.addSubview(assignQuickStack)

        assignContainer.addSubview(assignTopRow)
        assignContainer.addSubview(assignQuickScroll)
        NSLayoutConstraint.activate([
            assignTopRow.topAnchor.constraint(equalTo: assignContainer.topAnchor, constant: 4),
            assignTopRow.leadingAnchor.constraint(equalTo: assignContainer.leadingAnchor, constant: 14),
            assignTopRow.trailingAnchor.constraint(equalTo: assignContainer.trailingAnchor, constant: -14),
            assignTopRow.heightAnchor.constraint(equalToConstant: 20),

            assignQuickScroll.topAnchor.constraint(equalTo: assignTopRow.bottomAnchor, constant: 2),
            assignQuickScroll.leadingAnchor.constraint(equalTo: assignContainer.leadingAnchor, constant: 10),
            assignQuickScroll.trailingAnchor.constraint(equalTo: assignContainer.trailingAnchor, constant: -10),
            assignQuickScroll.heightAnchor.constraint(equalToConstant: 36),

            assignQuickStack.leadingAnchor.constraint(equalTo: assignQuickScroll.contentLayoutGuide.leadingAnchor),
            assignQuickStack.trailingAnchor.constraint(equalTo: assignQuickScroll.contentLayoutGuide.trailingAnchor),
            assignQuickStack.topAnchor.constraint(equalTo: assignQuickScroll.frameLayoutGuide.topAnchor),
            assignQuickStack.bottomAnchor.constraint(equalTo: assignQuickScroll.frameLayoutGuide.bottomAnchor)
        ])

        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmojiCell.self, forCellWithReuseIdentifier: "e")
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.36
        longPress.allowableMovement = 18
        collectionView.addGestureRecognizer(longPress)

        bottomBar.axis = .horizontal
        bottomBar.alignment = .center
        bottomBar.spacing = 2
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        skinTonePicker.isHidden = true

        [assignContainer, headerRow, collectionView, bottomBar, skinTonePicker].forEach(addSubview)

        let assignH = assignContainer.heightAnchor.constraint(equalToConstant: 0)
        assignHeightConstraint = assignH

        NSLayoutConstraint.activate([
            assignContainer.topAnchor.constraint(equalTo: topAnchor),
            assignContainer.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            assignContainer.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            assignH,

            headerRow.topAnchor.constraint(equalTo: assignContainer.bottomAnchor, constant: 4),
            headerRow.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            headerRow.heightAnchor.constraint(equalToConstant: 24),

            collectionView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 2),
            collectionView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -2),
            bottomBar.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            bottomBar.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            bottomBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            bottomBar.heightAnchor.constraint(equalToConstant: 36)
        ])
        buildBottomBar()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        stopDeleteRepeat()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopDeleteRepeat()
            hideSkinTonePicker()
        }
    }

    public func reloadData() {
        loadSkinTonePreferences()
        sections = EmojiCategory.allCases.map { cat in (cat, engine.emojis(in: cat).map(\.glyph)) }.filter { !$0.1.isEmpty }
        var map: [String: String] = [:]
        for (cat, glyphs) in sections where cat != .frequent {
            for g in glyphs {
                map[Self.stripModifiersAndFE0F(g)] = g
            }
        }
        strippedToBase = map
        collectionView.reloadData()
        updateCurrentSection(0)
    }

    public func applyPalette(_ palette: KeyboardPalette) {
        self.palette = palette
        backgroundColor = .clear
        header.textColor = palette.keyText.withAlphaComponent(0.55)
        searchButton.tintColor = palette.keyText.withAlphaComponent(0.72)
        searchButton.backgroundColor = palette.isDark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.06)
        assignTitleLabel.textColor = palette.keyText
        assignResetButton.tintColor = palette.keyText.withAlphaComponent(0.7)
        assignCancelButton.tintColor = palette.accentBlue
        buildBottomBar()
        updateCurrentSection(currentSection)
    }

    public func enterAssignMode(forWord word: String, currentEmoji: String, alternatives: [String], hasCustomDefault: Bool) {
        assignTargetWord = word
        assignTitleLabel.text = "Default for \u{201C}\(word)\u{201D}"
        assignResetButton.isHidden = !hasCustomDefault
        assignQuickStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for emoji in alternatives {
            let b = UIButton(type: .system)
            b.setTitle(emoji, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 24)
            b.layer.cornerRadius = 8
            b.layer.cornerCurve = .continuous
            if emoji == currentEmoji {
                b.backgroundColor = palette.isDark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.09)
            }
            b.widthAnchor.constraint(equalToConstant: 38).isActive = true
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            b.addAction(UIAction { [weak self] _ in
                self?.delegate?.emojiPickerDidSelectEmoji(emoji)
            }, for: .touchUpInside)
            assignQuickStack.addArrangedSubview(b)
        }
        assignContainer.isHidden = false
        assignHeightConstraint?.constant = 62
        collectionView.collectionViewLayout.invalidateLayout()
        layoutIfNeeded()
    }

    public func exitAssignMode() {
        assignTargetWord = nil
        assignContainer.isHidden = true
        assignHeightConstraint?.constant = 0
        assignQuickStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        collectionView.collectionViewLayout.invalidateLayout()
    }

    private func buildBottomBar() {
        stopDeleteRepeat()
        bottomBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        categoryButtons.removeAll()

        let abc = UIButton(type: .system)
        abc.setTitle("ABC", for: .normal)
        abc.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        abc.setTitleColor(palette.keyText, for: .normal)
        abc.widthAnchor.constraint(equalToConstant: 46).isActive = true
        abc.addAction(UIAction { [weak self] _ in self?.delegate?.emojiPickerDidTapReturnToABC() }, for: .touchUpInside)
        bottomBar.addArrangedSubview(abc)

        let cats = UIStackView()
        cats.axis = .horizontal
        cats.distribution = .fillEqually
        cats.alignment = .center
        cats.spacing = 2
        for (i, cat) in EmojiCategory.allCases.enumerated() {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: cat.iconSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
            b.layer.cornerRadius = 15
            b.layer.cornerCurve = .continuous
            b.heightAnchor.constraint(equalToConstant: 30).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.scrollTo(category: cat, index: i) }, for: .touchUpInside)
            categoryButtons.append(b)
            cats.addArrangedSubview(b)
        }
        bottomBar.addArrangedSubview(cats)

        let del = UIButton(type: .system)
        del.setImage(Self.deleteIcon(filled: false), for: .normal)
        del.tintColor = palette.keyText
        del.widthAnchor.constraint(equalToConstant: 46).isActive = true
        del.addTarget(self, action: #selector(deleteTouchDown), for: .touchDown)
        del.addTarget(self, action: #selector(deleteTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        deleteButton = del
        bottomBar.addArrangedSubview(del)
    }

    private static func deleteIcon(filled: Bool) -> UIImage? {
        UIImage(
            systemName: filled ? "delete.left.fill" : "delete.left",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        )
    }

    @objc private func deleteTouchDown() {
        stopDeleteRepeat()
        deleteButton?.setImage(Self.deleteIcon(filled: true), for: .normal)
        delegate?.emojiPickerDidTapBackspace()
        deleteDelayTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
                self?.delegate?.emojiPickerDidTapBackspace()
            }
        }
    }

    @objc private func deleteTouchUp() {
        stopDeleteRepeat()
    }

    private func stopDeleteRepeat() {
        deleteDelayTimer?.invalidate()
        deleteDelayTimer = nil
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
        deleteButton?.setImage(Self.deleteIcon(filled: false), for: .normal)
    }

    private func scrollTo(category: EmojiCategory, index: Int) {
        guard let section = sections.firstIndex(where: { $0.0 == category }) else { return }
        collectionView.scrollToItem(at: IndexPath(item: 0, section: section), at: .left, animated: false)
        collectionView.contentOffset.x = max(0, collectionView.contentOffset.x - 6)
        updateCurrentSection(section)
    }

    private func updateCurrentSection(_ section: Int) {
        guard section < sections.count else { return }
        currentSection = section
        header.text = sections[section].0.rawValue.uppercased()
        let active = sections[section].0
        let activePill = palette.isDark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 0, alpha: 0.10)
        for (i, cat) in EmojiCategory.allCases.enumerated() where i < categoryButtons.count {
            let isActive = cat == active
            categoryButtons[i].tintColor = isActive ? palette.keyText : palette.keyText.withAlphaComponent(0.45)
            categoryButtons[i].backgroundColor = isActive ? activePill : .clear
        }
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let probe = CGPoint(x: scrollView.contentOffset.x + 20, y: scrollView.bounds.midY)
        if let ip = collectionView.indexPathForItem(at: probe), ip.section != currentSection {
            updateCurrentSection(ip.section)
        }
    }

    // MARK: - Skin-tone picker

    /// Highest Y (in `self`'s coordinates) that the keyboard extension window can draw without clipping.
    private var drawableMinY: CGFloat {
        var cursor = superview
        while let v = cursor {
            if v is UIInputView {
                return convert(CGPoint(x: 0, y: v.bounds.minY), from: v).y
            }
            cursor = v.superview
        }
        return KeyFlowSettingsStore.shared.settings.showTopMenuBar ? -AppleKeyboardLayout.topBarHeight : bounds.minY
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        let ptInCollection = recognizer.location(in: collectionView)
        let ptInSelf = recognizer.location(in: self)

        switch recognizer.state {
        case .began:
            guard let ip = collectionView.indexPathForItem(at: ptInCollection),
                  let cell = collectionView.cellForItem(at: ip) else { return }
            let raw = sections[ip.section].1[ip.item]
            guard let info = skinToneVariants(for: raw) else { return }

            activeSkinToneBase = info.base
            activeSkinToneVariants = info.variants
            let preferred = preferredSkinTones[info.base] ?? info.base
            activeSkinToneIndex = info.variants.firstIndex(of: preferred) ?? 0
            collectionView.isScrollEnabled = false

            let cellFrame = cell.convert(cell.bounds, to: self)
            let isLandscape = bounds.width > 500 || (bounds.height > 0 && bounds.width / bounds.height > 2.4)
            let availableW = max(120, bounds.width - safeAreaInsets.left - safeAreaInsets.right - 12)
            let cellSlotW: CGFloat = isLandscape ? 40 : 44
            let pickerW: CGFloat = min(availableW, CGFloat(info.variants.count) * cellSlotW + 14)
            let pickerH: CGFloat = isLandscape ? 42 : 48
            let minX = safeAreaInsets.left + 6
            let maxX = max(minX, bounds.width - safeAreaInsets.right - pickerW - 6)
            let x = max(minX, min(maxX, cellFrame.midX - pickerW / 2))
            let minTopY = drawableMinY + 2
            let maxTopY = max(minTopY, bounds.maxY - pickerH - 2)
            let y = max(minTopY, min(maxTopY, cellFrame.minY - pickerH - 6))

            skinTonePicker.frame = CGRect(x: x, y: y, width: pickerW, height: pickerH)
            skinTonePicker.configure(options: info.variants, selectedIndex: activeSkinToneIndex, palette: palette, compact: isLandscape)
            skinTonePicker.isHidden = false
            bringSubviewToFront(skinTonePicker)

            if KeyFlowSettingsStore.shared.settings.hapticStrength != .off {
                mediumHaptic.impactOccurred()
            }

        case .changed:
            guard !skinTonePicker.isHidden else { return }
            let ptInPicker = convert(ptInSelf, to: skinTonePicker)
            if let idx = skinTonePicker.index(for: ptInPicker), idx != activeSkinToneIndex {
                activeSkinToneIndex = idx
                skinTonePicker.highlight(idx)
                if KeyFlowSettingsStore.shared.settings.hapticStrength != .off {
                    lightHaptic.impactOccurred(intensity: 0.5)
                }
            }

        case .ended:
            guard !skinTonePicker.isHidden, let base = activeSkinToneBase, !activeSkinToneVariants.isEmpty else {
                hideSkinTonePicker()
                return
            }
            let chosen = activeSkinToneVariants[min(activeSkinToneIndex, activeSkinToneVariants.count - 1)]
            saveSkinTonePreference(chosen, forBase: base)
            hideSkinTonePicker()
            collectionView.reloadData()
            engine.recordUsedEmoji(chosen)
            delegate?.emojiPickerDidSelectEmoji(chosen)

        case .cancelled, .failed:
            hideSkinTonePicker()

        default:
            break
        }
    }

    private func hideSkinTonePicker() {
        skinTonePicker.isHidden = true
        activeSkinToneBase = nil
        activeSkinToneVariants = []
        collectionView.isScrollEnabled = true
    }

    private func loadSkinTonePreferences() {
        if let saved = KeyFlowConstants.sharedDefaults.dictionary(forKey: Self.skinToneStorageKey) as? [String: String] {
            preferredSkinTones = saved
        }
    }

    private func saveSkinTonePreference(_ chosen: String, forBase base: String) {
        if chosen == base {
            preferredSkinTones.removeValue(forKey: base)
        } else {
            preferredSkinTones[base] = chosen
        }
        KeyFlowConstants.sharedDefaults.set(preferredSkinTones, forKey: Self.skinToneStorageKey)
    }

    private static func stripModifiersAndFE0F(_ glyph: String) -> String {
        let filtered = glyph.unicodeScalars.filter { !$0.properties.isEmojiModifier && $0.value != 0xFE0F }
        return String(String.UnicodeScalarView(filtered))
    }

    private func skinToneVariants(for raw: String) -> (base: String, variants: [String])? {
        let stripped = Self.stripModifiersAndFE0F(raw)
        let base = strippedToBase[stripped] ?? String(String.UnicodeScalarView(raw.unicodeScalars.filter { !$0.properties.isEmojiModifier }))
        let scalars = Array(base.unicodeScalars)
        guard let first = scalars.first, first.properties.isEmojiModifierBase else { return nil }
        // Only single-person / single-hand bases support a single Fitzpatrick modifier cleanly.
        let baseCount = scalars.filter { $0.properties.isEmojiModifierBase }.count
        guard baseCount == 1 else { return nil }

        var tail = Array(scalars.dropFirst())
        // Per Unicode UTS #51, a skin-tone modifier replaces an immediately trailing VS16 (U+FE0F).
        if tail.first?.value == 0xFE0F {
            tail.removeFirst()
        }

        var variants: [String] = [base]
        for mod in Self.skinToneModifiers {
            var composed = String.UnicodeScalarView()
            composed.append(first)
            composed.append(mod)
            composed.append(contentsOf: tail)
            variants.append(String(composed))
        }
        return (base, variants)
    }

    // MARK: - UICollectionView

    public func numberOfSections(in collectionView: UICollectionView) -> Int { sections.count }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].1.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "e", for: indexPath) as! EmojiCell
        let (cat, items) = sections[indexPath.section]
        let raw = items[indexPath.item]
        cell.label.text = cat == .frequent ? raw : (preferredSkinTones[raw] ?? raw)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let (cat, items) = sections[indexPath.section]
        let raw = items[indexPath.item]
        let emoji = cat == .frequent ? raw : (preferredSkinTones[raw] ?? raw)
        engine.recordUsedEmoji(emoji)
        delegate?.emojiPickerDidSelectEmoji(emoji)
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let height = max(30, collectionView.bounds.height)
        // Sideways there is only room for about three rows.
        let rowCount = min(assignTargetWord == nil ? Self.rows : 3, max(2, floor(height / 26)))
        let h = floor(height / rowCount)
        return CGSize(width: h + 10, height: h)
    }
}

private final class EmojiCell: UICollectionViewCell {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 30)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class SkinTonePickerView: UIView {
    private let stack = UIStackView()
    private var labels: [UILabel] = []
    private var palette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 11
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 7
        layer.shadowOffset = CGSize(width: 0, height: 3)

        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func configure(options: [String], selectedIndex: Int, palette: KeyboardPalette, compact: Bool = false) {
        self.palette = palette
        backgroundColor = palette.popupBackground
        labels.forEach { $0.removeFromSuperview() }
        labels = options.map { opt in
            let l = UILabel()
            l.text = opt
            l.font = .systemFont(ofSize: compact ? 24 : 28)
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.7
            l.textAlignment = .center
            l.layer.cornerRadius = 7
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
        }
    }

    func index(for pt: CGPoint) -> Int? {
        guard !labels.isEmpty else { return nil }
        let innerW = max(1, bounds.width - 12)
        let rel = max(0, min(innerW - 0.01, pt.x - 6))
        return max(0, min(labels.count - 1, Int(rel / innerW * CGFloat(labels.count))))
    }
}
