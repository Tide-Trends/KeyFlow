import Foundation

public struct TextEditOperation: Equatable {
    public let deletedText: String
    public let insertedText: String
    public let label: String

    public init(deletedText: String = "", insertedText: String = "", label: String = "Edit") {
        self.deletedText = deletedText
        self.insertedText = insertedText
        self.label = label
    }
}

public struct UndoRedoStep: Equatable {
    public let deleteBackwardCount: Int
    public let insertText: String
    public let label: String
}

/// Lightweight, deterministic Undo/Redo history stack for KeyFlow Keyboard.
/// Supports undoing and redoing compound keyboard operations (multi-word backspace scrubs,
/// autocorrects, swiped words, pastes, cuts, AI rewrites, and case transforms)
/// via both the top menu bar Undo/Redo buttons and Shake-to-Undo.
public final class KeyboardUndoManager {

    private var undoStack: [TextEditOperation] = []
    private var redoStack: [TextEditOperation] = []
    private let maxDepth: Int

    public init(maxDepth: Int = 40) {
        self.maxDepth = max(5, maxDepth)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var latestUndoLabel: String? { undoStack.last?.label }

    public func record(_ operation: TextEditOperation) {
        guard !operation.deletedText.isEmpty || !operation.insertedText.isEmpty else { return }
        undoStack.append(operation)
        if undoStack.count > maxDepth {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    /// Records plain typing and backspacing, merging keystrokes into one step per word,
    /// so undo removes (or brings back) a word at a time instead of a letter at a time.
    public func recordCoalescing(_ operation: TextEditOperation) {
        guard !operation.deletedText.isEmpty || !operation.insertedText.isEmpty else { return }
        // The space typed after a word (slid, picked or typed) finishes that word: one step, not two.
        if operation.deletedText.isEmpty, operation.insertedText.allSatisfy({ $0 == " " }),
           let last = undoStack.last, last.deletedText.isEmpty, last.label != "Delete",
           let tail = last.insertedText.last, !tail.isWhitespace {
            undoStack[undoStack.count - 1] = TextEditOperation(insertedText: last.insertedText + operation.insertedText, label: last.label)
            redoStack.removeAll()
            return
        }
        if let last = undoStack.last, last.label == operation.label {
            let isTyping = operation.deletedText.isEmpty && last.deletedText.isEmpty
            let isDeleting = operation.insertedText.isEmpty && last.insertedText.isEmpty
            if isTyping, let tail = last.insertedText.last, let head = operation.insertedText.first,
               !(tail.isWhitespace && !head.isWhitespace) {
                undoStack[undoStack.count - 1] = TextEditOperation(insertedText: last.insertedText + operation.insertedText, label: last.label)
                redoStack.removeAll()
                return
            }
            if isDeleting, let head = last.deletedText.first, let tail = operation.deletedText.last,
               !(head.isWhitespace && !tail.isWhitespace) {
                undoStack[undoStack.count - 1] = TextEditOperation(deletedText: operation.deletedText + last.deletedText, label: last.label)
                redoStack.removeAll()
                return
            }
        }
        record(operation)
    }

    public func popUndo() -> UndoRedoStep? {
        guard let op = undoStack.popLast() else { return nil }
        redoStack.append(op)
        return UndoRedoStep(
            deleteBackwardCount: op.insertedText.count,
            insertText: op.deletedText,
            label: op.label
        )
    }

    public func popRedo() -> UndoRedoStep? {
        guard let op = redoStack.popLast() else { return nil }
        undoStack.append(op)
        return UndoRedoStep(
            deleteBackwardCount: op.deletedText.count,
            insertText: op.insertedText,
            label: op.label
        )
    }

    /// Text the most recent undoable step inserted (used to check it still matches what's on screen).
    public var lastInsertedText: String? { undoStack.last?.insertedText }

    public func discardLast() { _ = undoStack.popLast() }

    /// The step the next undo would reverse, and the one the next redo would re-apply.
    public var lastOperation: TextEditOperation? { undoStack.last }
    public var nextRedoOperation: TextEditOperation? { redoStack.last }

    /// Replaces the most recent step (used to merge or trim steps the keyboard recorded in pieces).
    /// Passing nil removes it. The redo history is kept.
    public func replaceLast(with operation: TextEditOperation?) {
        guard !undoStack.isEmpty else { return }
        undoStack.removeLast()
        if let operation, !operation.deletedText.isEmpty || !operation.insertedText.isEmpty {
            undoStack.append(operation)
        }
    }

    public func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// Cycles selected text through: lowercase -> Title Case -> UPPERCASE -> lowercase.
    public static func cycleCase(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if text == text.lowercased() {
            return text.localizedCapitalized
        } else if text == text.uppercased() {
            return text.lowercased()
        } else {
            return text.uppercased()
        }
    }
}
