import XCTest
@testable import KeyFlowEngine

/// Songs, links and long text in the bar: readable, inside the bar and never cut in the middle.
final class ChipTests: XCTestCase {

    private func bar(_ items: [TopBarItem], width: CGFloat = 402, dark: Bool = false) -> SmartTopBarView {
        let bar = SmartTopBarView(frame: CGRect(x: 0, y: 0, width: width, height: AppleKeyboardLayout.topBarHeight))
        var state = SmartTopBarState()
        state.items = items
        state.leftButtonSymbol = "doc.on.clipboard"
        let settings = KeyFlowSettings()
        bar.render(state: state, palette: KeyboardPalette.palette(settings: settings, traitCollection: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)))
        bar.layoutIfNeeded()
        bar.render(state: state, palette: KeyboardPalette.palette(settings: settings, traitCollection: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)))
        bar.layoutIfNeeded()
        return bar
    }

    private func labels(_ v: UIView) -> [UILabel] {
        (v as? UILabel).map { [$0] } ?? v.subviews.filter { !$0.isHidden }.flatMap(labels)
    }

    static let long = "Hey are you still coming over tonight? We were thinking of ordering food around seven, let me know what you want"
    static let song = TopBarItem.song(title: "Total Eclipse of the Heart", artist: "Bonnie Tyler", text: "total eclipse of the heart bonnie tyler")
    static func clip(_ s: String) -> TopBarItem { let c = ClipboardItem(text: s).chip; return .clipboard(title: c.title, detail: c.detail, full: s) }

    func testChipsFitTheBar() {
        let sets: [(String, [TopBarItem])] = [
            ("song", [Self.song]), ("long clip", [Self.clip(Self.long)]), ("link", [Self.clip("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42")]),
            ("short clip", [Self.clip("555 0142")]), ("song and clip", [Self.song, Self.clip(Self.long)]), ("song and short clip", [Self.song, Self.clip("milk")]),
            ("one endless word", [Self.clip(String(repeating: "abcdefghij", count: 40))]),
        ]
        for width in [CGFloat(320), 402, 440] {
            for (name, items) in sets {
                let view = bar(items, width: width)
                let shown = labels(view).filter { !($0.text ?? "").isEmpty }
                XCTAssertFalse(shown.isEmpty, name)
                for l in shown {
                    let f = l.convert(l.bounds, to: view)
                    XCTAssertGreaterThanOrEqual(f.minY, 0, "\(name) \(width)")
                    XCTAssertLessThanOrEqual(f.maxY, view.bounds.maxY, "\(name) \(width)")
                    XCTAssertGreaterThan(f.width, 20, "\(name) \(width)")
                    if width >= 402 { XCTAssertTrue(f.minX >= 0 && f.maxX <= width, "\(name) \(width): \(f)") }
                    XCTAssertEqual(l.lineBreakMode, .byTruncatingTail, name)
                }
                if ProcessInfo.processInfo.environment["CHIP_SHOTS"] != nil {
                    for dark in [false, true] {
                        let v = bar(items, width: width, dark: dark)
                        v.backgroundColor = dark ? UIColor(white: 0.14, alpha: 1) : UIColor(red: 0.84, green: 0.85, blue: 0.87, alpha: 1)
                        let png = UIGraphicsImageRenderer(bounds: v.bounds).pngData { v.layer.render(in: $0.cgContext) }
                        try? png.write(to: URL(fileURLWithPath: "/tmp/kfdata/chip_\(Int(width))_\(dark ? "dark" : "light")_\(name.replacingOccurrences(of: " ", with: "_")).png"))
                    }
                }
            }
        }
    }

    func testWhatAChipShows() {
        func chip(_ s: String) -> [String?] { let c = ClipboardItem(text: s).chip; return [c.title, c.detail] }
        XCTAssertEqual(chip("https://www.youtube.com/watch?v=abc"), ["youtube.com", "watch?v=abc"])
        XCTAssertEqual(chip("https://example.com/"), ["example.com", nil])
        XCTAssertEqual(chip("http is a protocol"), ["http is a protocol", nil])
        XCTAssertEqual(chip("  first line\n\nsecond   line "), ["first line second line", nil])
        XCTAssertEqual(chip(""), ["", nil])
        XCTAssertLessThanOrEqual(chip(String(repeating: "x", count: 1_000_000))[0]!.count, 160)
        let s = KeyFlowSettings()
        let a = NowPlayingCleaner.display(title: "Like I'm Gonna Lose You (feat. John Legend) - Remastered 2011", artist: "Meghan Trainor", settings: s)
        XCTAssertEqual([a.title, a.artist], ["Like I'm Gonna Lose You", "Meghan Trainor"])
        XCTAssertEqual(NowPlayingCleaner.display(title: "Stand by Me", artist: "Ben E. King", settings: s).title, "Stand by Me")
    }
}
