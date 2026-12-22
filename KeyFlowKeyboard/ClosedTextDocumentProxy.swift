import UIKit

/// Stands in for the app's text field while the keyboard is closed: empty, and edits do nothing.
final class ClosedTextDocumentProxy: NSObject, UITextDocumentProxy {
    static let shared = ClosedTextDocumentProxy()

    var documentContextBeforeInput: String? { nil }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    /// Never the identity of a real field, so late results for one aren't applied.
    let documentIdentifier = UUID()
    var hasText: Bool { false }

    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
    func insertText(_ text: String) {}
    func deleteBackward() {}
}
