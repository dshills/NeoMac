import AppKit
import KeyInput

/// The view as a client of the macOS text input system: dead keys, input methods, the
/// emoji picker and dictation (SPEC.md section 11).
///
/// The document presented to the input method is empty except for the text it is
/// composing. Every answer about ranges comes from the one `MarkedTextState`, so the
/// answers agree with each other whatever order they are asked in (IME-5).
extension EditorView: @preconcurrency NSTextInputClient {
  /// Committed text: sent to Neovim, with `<` spelled out (IME-1).
  func insertText(_ string: Any, replacementRange: NSRange) {
    let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
    if marked.hasMarkedText {
      marked.clear()
      markedTextChanged()
    }
    // With no server there is nowhere for it to go, and it is not kept (PROC-1).
    guard marked.takesText, !text.isEmpty else { return }
    deliver(KeyTranslator.escapeText(text))
  }

  /// Text being composed: drawn over the grid, never sent (IME-2).
  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
    guard marked.setMarkedText(text, selectedRange: selectedRange) else {
      // The window has no server (PROC-1): nothing is composed, and the input method
      // is told so once it has returned from this call, or when a server comes if that
      // is sooner.
      if !text.isEmpty {
        refusedComposition = true
        DispatchQueue.main.async { [weak self] in self?.discardRefusedComposition() }
      }
      return
    }
    markedTextChanged()
  }

  /// The input method is done with the marked text as it stands: it is accepted as if it
  /// had been typed.
  func unmarkText() {
    let text = marked.text
    marked.clear()
    markedTextChanged()
    if !text.isEmpty {
      deliver(KeyTranslator.escapeText(text))
    }
  }

  func hasMarkedText() -> Bool {
    marked.hasMarkedText
  }

  func markedRange() -> NSRange {
    marked.markedRange
  }

  func selectedRange() -> NSRange {
    marked.selectedRange
  }

  func attributedSubstring(
    forProposedRange range: NSRange, actualRange: NSRangePointer?
  ) -> NSAttributedString? {
    guard let found = marked.substring(in: range) else { return nil }
    actualRange?.pointee = found.actualRange
    return NSAttributedString(string: found.text)
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  /// The screen rectangle of the cursor cell, whatever range is asked about, so candidate
  /// windows and the emoji picker appear at the cursor (IME-4). It is the cursor of the
  /// frame last shown, never a position still on its way.
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    actualRange?.pointee = marked.markedRange
    guard let window else { return .zero }
    let cell = cellSize
    let position = cursorCell ?? (row: 0, col: 0)
    // The view's origin is its bottom-left corner; rows count from the top.
    let rect = NSRect(
      x: CGFloat(position.col) * cell.width,
      y: bounds.height - CGFloat(position.row + 1) * cell.height,
      width: cell.width, height: cell.height)
    return window.convertToScreen(convert(rect, to: nil))
  }

  func characterIndex(for point: NSPoint) -> Int {
    // The document has no characters to hit other than the marked text at the cursor.
    0
  }

  /// A key the input method did not use, handed back as a command (IME-3): sent as the
  /// key it is when it has a notation of its own, and otherwise as the command's key.
  override func doCommand(by selector: Selector) {
    deliverCommand(selectorNamed: NSStringFromSelector(selector))
  }
}
