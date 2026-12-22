import UIKit
import KeyFlowEngine

/// Shared chrome for in-keyboard list drawers: a title row with a Done button and a table.
public class KeyboardListDrawerView: UIView, UITableViewDataSource, UITableViewDelegate {

    var onClose: (() -> Void)?
    var palette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current)
    let titleLabel = UILabel()
    let trailingButton = UIButton(type: .system)
    let doneButton = UIButton(type: .system)
    let tableView = UITableView(frame: .zero, style: .plain)
    let emptyLabel = UILabel()

    init(title: String) {
        super.init(frame: .zero)
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        doneButton.setTitle("Done", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        doneButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        trailingButton.titleLabel?.font = .systemFont(ofSize: 15)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel, spacer, trailingButton, doneButton])
        header.spacing = 16
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        tableView.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        [header, tableView, emptyLabel].forEach(addSubview)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            header.heightAnchor.constraint(equalToConstant: 28),
            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyPalette(_ palette: KeyboardPalette) {
        self.palette = palette
        // System controls (the Clipboard | Snippets switch) follow the theme, not the phone's light or dark mode.
        overrideUserInterfaceStyle = palette.isDark ? .dark : .light
        backgroundColor = .clear
        titleLabel.textColor = palette.keyText
        doneButton.tintColor = palette.accentBlue
        trailingButton.tintColor = palette.keyText.withAlphaComponent(0.7)
        emptyLabel.textColor = palette.keyText.withAlphaComponent(0.5)
        tableView.separatorColor = palette.topBarSeparator
        reload()
    }

    func reload() {
        emptyLabel.isHidden = tableView(tableView, numberOfRowsInSection: 0) > 0
        tableView.reloadData()
    }

    func configureCell(_ cell: UITableViewCell, text: String, secondary: String?, symbol: String?, lines: Int = 1) {
        var c = cell.defaultContentConfiguration()
        c.text = text
        c.textProperties.numberOfLines = lines
        c.textProperties.lineBreakMode = .byTruncatingTail
        c.textProperties.font = .systemFont(ofSize: 15)
        c.textProperties.color = palette.keyText
        c.secondaryText = secondary
        c.secondaryTextProperties.color = palette.keyText.withAlphaComponent(0.5)
        if let symbol {
            c.image = UIImage(systemName: symbol)
            c.imageProperties.tintColor = palette.keyText.withAlphaComponent(0.6)
        }
        cell.contentConfiguration = c
        cell.backgroundColor = .clear
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 0 }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath)
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        didSelectRow(indexPath.row)
    }

    func didSelectRow(_ row: Int) {}
}

/// Clipboard history + Snippets: tap to paste/insert, pin to keep, swipe left to delete a clip.
public final class ClipboardHistoryDrawerView: KeyboardListDrawerView {

    var onSelect: ((String) -> Void)?
    var onSelectSnippet: ((String) -> Void)?
    var onLongPressClip: ((String) -> Void)?
    private let store: ClipboardStore
    private let snippetStore: TextSnippetStore
    private let modeControl = UISegmentedControl(items: ["Clipboard", "Snippets"])

    public init(store: ClipboardStore = .shared, snippetStore: TextSnippetStore = .shared) {
        self.store = store
        self.snippetStore = snippetStore
        super.init(title: "Clipboard")
        titleLabel.isHidden = true
        modeControl.selectedSegmentIndex = 0
        modeControl.apportionsSegmentWidthsByContent = true
        modeControl.addAction(UIAction { [weak self] _ in
            self?.updateModeUI()
            self?.reload()
        }, for: .valueChanged)
        if let header = titleLabel.superview as? UIStackView {
            header.insertArrangedSubview(modeControl, at: 0)
        }
        trailingButton.setTitle("Clear", for: .normal)
        trailingButton.addAction(UIAction { [weak self] _ in
            self?.store.clearUnpinnedHistory()
            self?.reload()
        }, for: .touchUpInside)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleRowHold(_:)))
        hold.minimumPressDuration = 0.42
        tableView.addGestureRecognizer(hold)
        updateModeUI()
    }

    /// The switch's own text color comes from the phone's light or dark mode, which can differ from the theme.
    override func applyPalette(_ palette: KeyboardPalette) {
        super.applyPalette(palette)
        for state in [UIControl.State.normal, .selected] {
            modeControl.setTitleTextAttributes([.foregroundColor: palette.keyText], for: state)
        }
    }

    @objc private func handleRowHold(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, !showingSnippets else { return }
        let pt = g.location(in: tableView)
        guard let ip = tableView.indexPathForRow(at: pt), ip.row < store.items.count else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onLongPressClip?(store.items[ip.row].text)
    }

    private static func relativeAge(_ date: Date) -> String {
        let sec = max(0, Int(Date().timeIntervalSince(date)))
        if sec < 60 { return "now" }
        if sec < 3600 { return "\(sec / 60)m ago" }
        if sec < 86400 { return "\(sec / 3600)h ago" }
        return "\(sec / 86400)d ago"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var showingSnippets: Bool { modeControl.selectedSegmentIndex == 1 }

    private func updateModeUI() {
        trailingButton.isHidden = showingSnippets
        emptyLabel.text = showingSnippets
            ? "No snippets yet. Add shortcuts in KeyFlow under More > Text Replacement."
            : "Nothing copied yet. Clipboard history needs Allow Full Access."
    }

    public override func reload() {
        if showingSnippets { snippetStore.reload() }
        updateModeUI()
        super.reload()
    }

    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        showingSnippets ? snippetStore.snippets.count : store.items.count
    }

    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        if showingSnippets {
            let snip = snippetStore.snippets[indexPath.row]
            let preview = TextSnippetStore.resolve(snip.expansion, clipboard: store.activeBannerText ?? "")
            configureCell(cell, text: preview.replacingOccurrences(of: "\n", with: " "), secondary: snip.shortcut, symbol: "text.badge.plus", lines: 2)
            cell.accessoryView = nil
            return cell
        }
        let item = store.items[indexPath.row]
        let age = Self.relativeAge(item.timestamp)
        let meta = item.detectedOTP.map { "Code \($0) · \(age)" } ?? "\(age) · \(item.text.count) chars"
        // Links as site and page, long text on two lines.
        let chip = item.chip
        configureCell(cell, text: chip.title, secondary: chip.detail.map { "\($0.prefix(60)) · \(age)" } ?? meta, symbol: nil, lines: 2)
        let pin = UIButton(type: .system)
        pin.setImage(UIImage(systemName: item.isPinned ? "pin.fill" : "pin"), for: .normal)
        pin.tintColor = item.isPinned ? palette.accentBlue : palette.keyText.withAlphaComponent(0.4)
        pin.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        pin.addAction(UIAction { [weak self] _ in
            self?.store.togglePin(item.id)
            self?.reload()
        }, for: .touchUpInside)
        cell.accessoryView = pin
        return cell
    }

    public func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        !showingSnippets
    }

    public func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard !showingSnippets, editingStyle == .delete, indexPath.row < store.items.count else { return }
        store.delete(store.items[indexPath.row].id)
        reload()
    }

    override func didSelectRow(_ row: Int) {
        if showingSnippets {
            guard row < snippetStore.snippets.count else { return }
            let resolved = TextSnippetStore.resolve(snippetStore.snippets[row].expansion, clipboard: store.activeBannerText ?? "")
            (onSelectSnippet ?? onSelect)?(resolved)
        } else {
            guard row < store.items.count else { return }
            onSelect?(store.items[row].text)
        }
    }
}

/// Email picker for email fields: your own addresses first, then saved Hide My Email aliases.
public final class EmailDrawerView: KeyboardListDrawerView {

    var onSelect: ((String) -> Void)?
    private let store: HideMyEmailStore
    private var rows: [(address: String, label: String, symbol: String)] = []
    var baseEmail = ""

    public init(store: HideMyEmailStore = .shared) {
        self.store = store
        super.init(title: "Email")
        trailingButton.setTitle("New Alias", for: .normal)
        trailingButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let entry = self.store.generateQuickAlias(tag: "alias", baseEmail: self.baseEmail)
            self.onSelect?(entry.address)
        }, for: .touchUpInside)
        emptyLabel.text = "Add your emails and Hide My Email addresses in the KeyFlow app under AutoFill."
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func reload() {
        store.reload()
        rows = store.personalEmails.map { ($0, "Personal", "person.crop.circle") }
            + store.aliases.map { ($0.address, $0.label, "envelope.badge.shield.half.filled") }
        super.reload()
    }

    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        let row = rows[indexPath.row]
        configureCell(cell, text: row.address, secondary: row.label, symbol: row.symbol)
        cell.accessoryView = nil
        return cell
    }

    override func didSelectRow(_ row: Int) {
        onSelect?(rows[row].address)
    }
}

/// Full-size, scrollable view of the current clipboard text.
public final class ClipboardReaderView: UIView {

    var onClose: (() -> Void)?
    var onPaste: ((String) -> Void)?
    private let titleLabel = UILabel()
    private let pasteButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private let textView = UITextView()
    private var text = ""

    public override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.text = "Clipboard"
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        pasteButton.setTitle("Paste", for: .normal)
        pasteButton.titleLabel?.font = .systemFont(ofSize: 15)
        pasteButton.addAction(UIAction { [weak self] _ in guard let self else { return }; self.onPaste?(self.text) }, for: .touchUpInside)
        doneButton.setTitle("Done", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        doneButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel, spacer, pasteButton, doneButton])
        header.spacing = 16
        header.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.backgroundColor = .clear
        textView.font = .systemFont(ofSize: 16)
        textView.textContainerInset = UIEdgeInsets(top: 4, left: 12, bottom: 12, right: 12)
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(textView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            header.heightAnchor.constraint(equalToConstant: 28),
            textView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(text: String, palette: KeyboardPalette) {
        self.text = text
        backgroundColor = .clear
        titleLabel.textColor = palette.keyText
        textView.textColor = palette.keyText
        textView.text = text
        textView.setContentOffset(.zero, animated: false)
        pasteButton.tintColor = palette.accentBlue
        doneButton.tintColor = palette.accentBlue
    }
}

/// Full-size thumb-friendly 5×4 Number Pad + Math Grid right inside the keyboard surface.
/// Left column: math operators; middle 3×4: giant digits 0–9 + decimal/comma; right column: ⌫, =, space, ABC.
public final class NumPadDrawerView: UIView {

    var onCharacter: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    var onSpace: (() -> Void)?
    var onClose: (() -> Void)?

    private let grid = UIStackView()
    private var keyButtons: [(button: UIButton, isSpecial: Bool, isDigit: Bool)] = []
    private var palette = KeyboardPalette.palette(settings: KeyFlowSettings(), traitCollection: .current)
    private var settings = KeyFlowSettings()
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var deleteDelayTimer: Timer?
    private var deleteRepeatTimer: Timer?

    private enum KeyKind {
        case char(String, isDigit: Bool)
        case backspace
        case space
        case close
    }

    private let layoutRows: [[KeyKind]] = [
        [.char("+", isDigit: false), .char("7", isDigit: true), .char("8", isDigit: true), .char("9", isDigit: true), .backspace],
        [.char("-", isDigit: false), .char("4", isDigit: true), .char("5", isDigit: true), .char("6", isDigit: true), .char("=", isDigit: false)],
        [.char("*", isDigit: false), .char("1", isDigit: true), .char("2", isDigit: true), .char("3", isDigit: true), .space],
        [.char("/", isDigit: false), .char(".", isDigit: false), .char("0", isDigit: true), .char(",", isDigit: false), .close]
    ]

    public override init(frame: CGRect) {
        super.init(frame: frame)
        grid.axis = .vertical
        grid.distribution = .fillEqually
        grid.spacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            grid.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            grid.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])

        for row in layoutRows {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 6
            for kind in row {
                let b = UIButton(type: .system)
                b.layer.cornerCurve = .continuous
                b.layer.shadowOffset = CGSize(width: 0, height: 1)
                b.layer.shadowRadius = 0
                switch kind {
                case .char(let ch, let isDigit):
                    let title = ch == "*" ? "×" : (ch == "/" ? "÷" : ch)
                    b.setTitle(title, for: .normal)
                    b.titleLabel?.font = .systemFont(ofSize: isDigit ? 24 : 20, weight: isDigit ? .regular : .medium)
                    b.addAction(UIAction { [weak self] _ in
                        self?.tick()
                        self?.onCharacter?(ch)
                    }, for: .touchUpInside)
                    keyButtons.append((b, !isDigit, isDigit))
                case .backspace:
                    b.setImage(UIImage(systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)), for: .normal)
                    b.addTarget(self, action: #selector(deleteDown), for: .touchDown)
                    b.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
                    keyButtons.append((b, true, false))
                case .space:
                    b.setImage(UIImage(systemName: "space", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
                    b.addAction(UIAction { [weak self] _ in
                        self?.tick()
                        self?.onSpace?()
                    }, for: .touchUpInside)
                    keyButtons.append((b, true, false))
                case .close:
                    b.setTitle("ABC", for: .normal)
                    b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
                    b.addAction(UIAction { [weak self] _ in
                        self?.tick()
                        self?.onClose?()
                    }, for: .touchUpInside)
                    keyButtons.append((b, true, false))
                }
                rowStack.addArrangedSubview(b)
            }
            grid.addArrangedSubview(rowStack)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { stopDeleteRepeat() }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopDeleteRepeat() }
    }

    func apply(palette: KeyboardPalette, settings: KeyFlowSettings) {
        self.palette = palette
        self.settings = settings
        backgroundColor = .clear
        let r = CGFloat(settings.keyCornerRadius)
        for entry in keyButtons {
            let b = entry.button
            b.layer.cornerRadius = r
            b.layer.shadowOpacity = settings.keyShadowEnabled ? 1 : 0
            b.layer.shadowColor = palette.keyShadow.cgColor
            b.backgroundColor = entry.isSpecial ? palette.specialKeyBackground : palette.regularKeyBackground
            b.setTitleColor(palette.keyText, for: .normal)
            b.tintColor = palette.keyText
        }
    }

    private func tick() {
        if settings.hapticStrength != .off { haptic.impactOccurred(intensity: 0.5) }
        if settings.keyClickSoundEnabled { UIDevice.current.playInputClick() }
    }

    @objc private func deleteDown() {
        stopDeleteRepeat()
        tick()
        onBackspace?()
        deleteDelayTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
                self?.onBackspace?()
            }
        }
    }

    @objc private func deleteUp() { stopDeleteRepeat() }

    private func stopDeleteRepeat() {
        deleteDelayTimer?.invalidate(); deleteDelayTimer = nil
        deleteRepeatTimer?.invalidate(); deleteRepeatTimer = nil
    }
}
