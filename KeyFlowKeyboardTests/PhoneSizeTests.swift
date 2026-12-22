import XCTest
@testable import KeyFlowEngine

/// An iPhone screen in points. Home button iPhones get no globe from iOS, so the keyboard shows its own.
struct Phone {
    let name: String
    let screen: CGSize
    var homeButton = false

    static let pro = Phone(name: "18 Pro", screen: CGSize(width: 402, height: 874))
    static let all: [Phone] = [
        Phone(name: "SE zoomed", screen: CGSize(width: 320, height: 568), homeButton: true),
        Phone(name: "SE", screen: CGSize(width: 375, height: 667), homeButton: true),
        Phone(name: "13 mini", screen: CGSize(width: 375, height: 812)),
        Phone(name: "17e", screen: CGSize(width: 390, height: 844)),
        Phone(name: "16", screen: CGSize(width: 393, height: 852)),
        pro,
        Phone(name: "11", screen: CGSize(width: 414, height: 896)),
        Phone(name: "Air", screen: CGSize(width: 420, height: 912)),
        Phone(name: "14 Plus", screen: CGSize(width: 428, height: 926)),
        Phone(name: "16 Plus", screen: CGSize(width: 430, height: 932)),
        Phone(name: "18 Pro Max", screen: CGSize(width: 440, height: 956)),
    ]

    var isLandscape: Bool { screen.width > screen.height }
    var sideways: Phone { Phone(name: name + " sideways", screen: CGSize(width: screen.height, height: screen.width), homeButton: homeButton) }
    /// iOS keeps the keyboard about 78 pt off each side on notched iPhones held sideways.
    var keyboardSize: CGSize { keyboardSize(settings: KeyFlowSettings()) }
    func keyboardSize(settings: KeyFlowSettings) -> CGSize {
        CGSize(width: isLandscape && !homeButton ? screen.width - 156 : screen.width,
               height: AppleKeyboardLayout.totalKeyboardHeight(isLandscape: isLandscape, screen: screen, showsGlobe: homeButton, settings: settings))
    }
}

final class PhoneSizeTests: XCTestCase {

    private func keys(_ phone: Phone, _ settings: KeyFlowSettings, layer: KeyboardLayer = .letters, type: UIKeyboardType = .default) -> (CGRect, [KeyGeometry]) {
        let size = phone.keyboardSize(settings: settings)
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height - AppleKeyboardLayout.topBarHeight)
        return (bounds, AppleKeyboardLayout.computeKeyGeometries(in: bounds, layer: layer, keyboardType: type, showsGlobe: phone.homeButton, settings: settings))
    }

    func testKeysFitEveryIPhone() {
        var numberRow = KeyFlowSettings(); numberRow.dedicatedNumberRowEnabled = true
        var compact = KeyFlowSettings(); compact.heightPreset = .compact
        var tall = KeyFlowSettings(); tall.heightPreset = .tall
        var oneHanded = KeyFlowSettings(); oneHanded.oneHandedMode = .right
        for phone in Phone.all + Phone.all.map(\.sideways) {
            for (label, settings) in [("default", KeyFlowSettings()), ("number row", numberRow), ("compact", compact), ("tall", tall), ("one-handed", oneHanded)] {
                for layer in [KeyboardLayer.letters, .numbers, .symbols] {
                    for type in [UIKeyboardType.default, .URL, .emailAddress, .webSearch, .twitter, .numberPad, .phonePad, .decimalPad] {
                        let (bounds, all) = keys(phone, settings, layer: layer, type: type)
                        let what = "\(phone.name), \(label), \(layer), type \(type.rawValue)"
                        XCTAssertFalse(all.isEmpty, what)
                        for (i, a) in all.enumerated() {
                            XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(a.frame), "\(a.key.id) leaves the keyboard: \(a.frame) in \(bounds), \(what)")
                            XCTAssertGreaterThan(a.frame.width, 18, "\(a.key.id), \(what)")
                            for b in all[(i + 1)...] {
                                XCTAssertFalse(a.frame.insetBy(dx: 0.01, dy: 0.01).intersects(b.frame), "\(a.key.id) overlaps \(b.key.id), \(what)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Letter key frames measured on Apple's keyboard in screenshots, in points.
    func testLettersMatchApple() {
        let measured: [(Phone, height: CGFloat, pitch: CGFloat, keyWidth: CGFloat)] = [
            (Phone.all[1], 42, 54, 30.6), (Phone.all[2], 45, 56, 30.8), (.pro, 43, 54, 33.5), (Phone.all[7], 45, 56, 35.3), (Phone.all[10], 45, 56, 37.3),
        ]
        for (phone, height, pitch, width) in measured {
            let all = keys(phone, KeyFlowSettings()).1
            let q = all.first { $0.key.id == "k_q" }!.frame, a = all.first { $0.key.id == "k_a" }!.frame
            XCTAssertEqual(q.height, height, accuracy: 1.05, phone.name)
            XCTAssertEqual(a.minY - q.minY, pitch, accuracy: 0.5, phone.name)
            XCTAssertEqual(q.width, width, accuracy: 0.6, phone.name)
        }
    }

    func testGlobeOnlyOnHomeButtonPhones() {
        for phone in Phone.all {
            for type in [UIKeyboardType.default, .URL, .emailAddress] {
                XCTAssertEqual(keys(phone, KeyFlowSettings(), type: type).1.contains { $0.key.kind == .globe }, phone.homeButton, phone.name)
            }
            let session = TypingSession(lag: .none, size: phone.keyboardSize, globe: phone.homeButton)
            XCTAssertEqual(session.vc.keyCanvas.keyFrame(id: "globe") != nil, phone.homeButton, phone.name)
        }
    }

    /// Every drawer opens and lays out at each size.
    func testDrawersOpenOnEveryIPhone() {
        for phone in Phone.all + Phone.all.map(\.sideways) {
            let session = TypingSession(lag: .none, size: phone.keyboardSize, globe: phone.homeButton)
            for action in [TopBarAction.openNumPad, .openEmoji, .openClipboard] {
                session.vc.topBarDidTrigger(action)
                session.vc.view.layoutIfNeeded()
                XCTAssertTrue(session.vc.keyCanvas.isHidden, "\(phone.name) \(action)")
            }
        }
    }
}
