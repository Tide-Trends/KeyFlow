import XCTest
@testable import KeyFlowEngine

/// Where a finger lands and which key it types.
final class HitBoxTests: XCTestCase {

    private func tap(_ session: TypingSession, _ p: CGPoint) {
        let finger = NSObject(), t = session.clock.now
        session.vc.keyCanvas.handleTouchesBegan([.init(id: ObjectIdentifier(finger), location: p, timestamp: t)], event: nil)
        session.clock.advance(by: 0.06)
        session.vc.keyCanvas.handleTouchesEnded([.init(id: ObjectIdentifier(finger), location: p, timestamp: session.clock.now)], event: nil)
        session.driver.pause(0.3)
    }

    /// The empty strips beside A and L belong to A and L over the whole height of the row.
    func testStripsBesideAAndL() {
        for size in [CGSize(width: 320, height: 292), CGSize(width: 402, height: 300), CGSize(width: 440, height: 308)] {
            let session = TypingSession(lag: .none, size: size)
            let a = session.vc.keyCanvas.keyFrame(id: "k_a")!, l = session.vc.keyCanvas.keyFrame(id: "k_l")!
            for part in [0.02, 0.25, 0.5, 0.75, 0.98] {
                for (x, frame, want) in [(CGFloat(1.5), a, "a"), (a.minX - 5, a, "a"), (l.maxX + 5, l, "l"), (size.width - 1.5, l, "l")] {
                    session.proxy.reset(to: "so ")
                    session.vc.textDidChange(nil)
                    session.driver.pause(0.3)
                    tap(session, CGPoint(x: x, y: frame.minY + frame.height * CGFloat(part)))
                    XCTAssertEqual(session.proxy.document, "so " + want, "x \(x) at \(part) of the row, \(size.width) wide")
                }
            }
        }
    }

    /// The middle of every key still types that key, whatever was typed before.
    func testKeyMiddlesAreNeverTakenOver() {
        let session = TypingSession(lag: .none)
        for before in ["", "th", "goi", "xq"] {
            for c in "qwertyuiopasdfghjklzxcvbnm" {
                session.proxy.reset(to: "so " + before)
                session.vc.textDidChange(nil)
                session.driver.pause(0.3)
                let f = session.vc.keyCanvas.keyFrame(id: "k_\(c)")!
                tap(session, CGPoint(x: f.midX, y: f.midY))
                XCTAssertEqual(session.proxy.document, "so " + before + String(c))
            }
        }
    }

    func testRimOfTheSpaceBar() {
        let session = TypingSession(lag: .none)
        let space = session.vc.keyCanvas.keyFrame(id: "space")!
        func typed(_ word: String, under key: String, _ y: CGFloat) -> String {
            session.proxy.reset(to: "")
            session.vc.textDidChange(nil)
            session.driver.pause(0.3)
            session.driver.type(word)
            tap(session, CGPoint(x: session.vc.keyCanvas.keyFrame(id: "k_" + key)!.midX, y: y))
            session.driver.noteIntended("")
            return session.proxy.document
        }
        // Letters that fell just short of N and V.
        XCTAssertEqual(typed("goi", under: "n", space.minY - 2), "Goin")
        XCTAssertEqual(typed("ha", under: "v", space.minY + 1), "Ha ", "\"ha\" is a word: the space stands")
        // Space bar presses stay spaces: after a word, and anywhere lower on the key.
        XCTAssertEqual(typed("the", under: "n", space.minY - 2), "The ")
        XCTAssertEqual(typed("goi", under: "n", space.midY).last, " ")
        XCTAssertEqual(typed("goi", under: "n", space.minY + 8).last, " ")
    }

    /// The space bar a letter early, a letter late, inside a word and instead of a letter, on the real keyboard.
    func testMisplacedSpacesAreMoved() {
        for (typed, want) in [("on th ebest day ", "On the best day "), ("put it ont he table ", "Put it on the table "), ("see you tomor row ", "See you tomorrow "),
                              ("we are goi g home ", "We are going home "), ("salt an dpepper ", "Salt and pepper "), ("the keyboardi s good ", "The keyboard is good "), ("one oft he best ", "One of the best "),
                              ("hes hot ", "He's hot "), ("thats low ", "That's low "), ("such a swell day ", "Such a swell day "), ("the word for e is ", "The word for e is ")] {
            let session = TypingSession(lag: .time(0.05))
            session.driver.type(typed)
            session.driver.pause(0.5)
            XCTAssertEqual(session.proxy.document.trimmingCharacters(in: .whitespaces), want.trimmingCharacters(in: .whitespaces), typed)
        }
    }

    /// Undoing a moved space brings back exactly what was typed, and it isn't moved again.
    func testMovedSpaceCanBeUndone() {
        let session = TypingSession(lag: .none)
        session.driver.type("on th ebest")
        session.driver.press("space")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document.trimmingCharacters(in: .whitespaces), "On the best")
        // The space goes first, then the correction, as after any corrected word.
        for _ in 0..<2 { session.driver.press("backspace"); session.driver.pause(0.3) }
        let undone = session.proxy.document
        XCTAssertTrue(undone.hasSuffix("ebest") || undone.hasSuffix("ebest "), undone)
        session.driver.press("space")
        session.driver.pause(0.3)
        XCTAssertTrue(session.proxy.document.contains("ebest"), session.proxy.document)
    }
}
