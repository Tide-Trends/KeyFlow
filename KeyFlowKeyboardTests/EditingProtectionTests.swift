import XCTest
@testable import KeyFlowEngine

/// What you fix by hand, paste in, or leave in place stays exactly as you wrote it.
final class EditingProtectionTests: XCTestCase {

    private func backspace(_ session: TypingSession, _ n: Int) {
        for _ in 0..<n {
            session.vc.canvasDidTapBackspace()
            session.driver.pause(0.12)
        }
    }

    func testAutocorrectStillFixesTheTypo() {
        let session = TypingSession(lag: .none)
        session.driver.type("ok thw ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok the ")
    }

    /// Going back into a corrected word and changing it back isn't undone by the space after it,
    /// nor by the word typed after that.
    func testWordFixedInPlaceIsNotCorrectedAgain() {
        let session = TypingSession(lag: .none)
        session.driver.type("ok thw cat ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok the cat ")
        // " ", "cat", " ", "e": back into "the".
        backspace(session, 6)
        XCTAssertEqual(session.proxy.document, "Ok th")
        session.driver.type("w ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok thw ")
        session.driver.type("now ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok thw now ")
    }

    /// Deleting the corrected word completely and typing it again the way you want it keeps it.
    func testRetypedWordIsNotTurnedBack() {
        let session = TypingSession(lag: .none)
        session.driver.type("ok thw ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok the ")
        session.driver.type("is ")
        session.driver.pause(0.3)
        // "is " and "the " deleted.
        backspace(session, 7)
        XCTAssertEqual(session.proxy.document, "Ok ")
        session.driver.type("thw ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok thw ")
    }

    /// Tapping back after a word that was already there and typing a space leaves it alone.
    func testSpaceAfterExistingWordLeavesItAlone() {
        let session = TypingSession(lag: .none)
        session.proxy.reset(to: "Ok thw")
        session.vc.selectionDidChange(nil)
        session.vc.textDidChange(nil)
        session.driver.pause(0.3)
        session.driver.type(" ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok thw ")
    }

    /// The same after typing, a pause and a tap back to the end of an older word.
    func testTappingBackAfterAPauseLeavesTheWordAlone() {
        let session = TypingSession(lag: .none)
        session.proxy.reset(to: "Thw cat ")
        session.vc.textDidChange(nil)
        session.driver.type("ran ")
        session.driver.pause(3)
        session.proxy.userPlaceCaret(at: 3)
        session.vc.selectionDidChange(nil)
        session.driver.pause(0.3)
        session.driver.type(" ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Thw  cat ran ")
    }

    /// Words pasted in by the app (iOS Paste, a shared song) aren't corrected when you type them again.
    func testWordsPastedByTheAppStayProtected() {
        let session = TypingSession(lag: .none)
        session.driver.type("ok ")
        session.driver.pause(0.3)
        session.proxy.reset(to: "Ok Thw Lumineers - Ophelia ")
        session.vc.textDidChange(nil)
        session.driver.pause(0.3)
        session.driver.type("thw ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "Ok Thw Lumineers - Ophelia thw ")
    }

    /// A word changed only because of the word before it goes back when the next word disagrees.
    func testContextFixUndoneByNextWord() {
        let session = TypingSession(lag: .none)
        session.driver.type("i no longer care ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "I no longer care ")
    }

    /// Sentence context fixes a real word that doesn't fit ("by" -> "buy").
    func testSentenceContextFixesRealWord() {
        let session = TypingSession(lag: .none)
        session.driver.type("i want to by a new car ")
        session.driver.pause(0.3)
        XCTAssertEqual(session.proxy.document, "I want to buy a new car ")
    }

    /// Holding the clipboard button with text selected copies it and leaves the text alone.
    func testClipboardHoldCopiesSelection() {
        let session = TypingSession(lag: .none)
        session.proxy.resetSelection(before: "say ", selected: "copy me", after: "")
        session.vc.textDidChange(nil)
        session.vc.topBarDidLongPressLeftButton()
        XCTAssertEqual(session.proxy.document, "say copy me")
        XCTAssertEqual(ClipboardStore.shared.items.first?.text, "copy me")
    }
}
