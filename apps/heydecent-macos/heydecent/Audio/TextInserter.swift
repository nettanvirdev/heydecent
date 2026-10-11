import AppKit

/// Types dictated text into whatever app has focus. STUB — replaced by the real implementation.
enum TextInserter {
    /// Inserts `text` at the focused cursor. Returns false if it couldn't (e.g. no Accessibility access).
    @discardableResult
    static func insert(_ text: String) -> Bool { false }
}
