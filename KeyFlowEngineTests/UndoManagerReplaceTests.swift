import XCTest
@testable import KeyFlowEngine

/// The keyboard folds steps it recorded in pieces into one (typing over a selection, the touch-down
/// Backspace taken over by a scrub), so a single undo restores the text exactly once.
final class UndoManagerReplaceTests: XCTestCase {
    func testScrubTakesOverTouchDownDeletion() {
        let u = KeyboardUndoManager()
        for c in "ab" { u.recordCoalescing(TextEditOperation(deletedText: String(c), label: "Delete")) }
        XCTAssertEqual(u.lastOperation?.deletedText, "ba")
        // The scrub's own step includes "b" again: drop it from the earlier step.
        let last = u.lastOperation!
        u.replaceLast(with: TextEditOperation(deletedText: String(last.deletedText.dropFirst()), label: "Delete"))
        u.record(TextEditOperation(deletedText: "word b", label: "Delete"))
        XCTAssertEqual(u.popUndo()?.insertText, "word b")
        XCTAssertEqual(u.popUndo()?.insertText, "a")
        XCTAssertNil(u.popUndo())
    }

    func testReplaceLastWithNilRemovesStepAndKeepsRedo() {
        let u = KeyboardUndoManager()
        u.record(TextEditOperation(insertedText: "x", label: "Typing"))
        u.record(TextEditOperation(insertedText: "y", label: "Typing"))
        _ = u.popUndo()
        XCTAssertEqual(u.nextRedoOperation?.insertedText, "y")
        u.replaceLast(with: nil)
        XCTAssertFalse(u.canUndo)
        XCTAssertTrue(u.canRedo)
    }

    func testSelectionReplacementUndoRestoresSelectedText() {
        let u = KeyboardUndoManager()
        u.record(TextEditOperation(deletedText: "cat", insertedText: "d", label: "Replace"))
        let last = u.lastOperation!
        u.replaceLast(with: TextEditOperation(deletedText: last.deletedText, insertedText: last.insertedText + "og", label: "Replace"))
        let step = u.popUndo()
        XCTAssertEqual(step?.deleteBackwardCount, 3)
        XCTAssertEqual(step?.insertText, "cat")
    }
}
