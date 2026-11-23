import Foundation

/// The text an input method is composing, as NeoMac presents it to the text input system.
///
/// The document the input method sees is empty except for this marked text. Everything the
/// view answers about ranges comes from this one value, so the answers always agree with
/// one another (SPEC.md IME-5). Ranges are in UTF-16 units, as `NSTextInputClient` uses.
public struct MarkedTextState: Sendable, Equatable {
  public private(set) var text = ""
  /// The selection inside the marked text that the input method asked to be shown.
  public private(set) var selection = NSRange(location: 0, length: 0)

  public init() {}

  private var length: Int { text.utf16.count }

  public var hasMarkedText: Bool { !text.isEmpty }

  /// The whole marked text, or "not found" when there is none.
  public var markedRange: NSRange {
    hasMarkedText ? NSRange(location: 0, length: length) : NSRange(location: NSNotFound, length: 0)
  }

  /// The insertion point or selection inside the marked text; `{0, 0}` when there is none.
  public var selectedRange: NSRange {
    hasMarkedText ? selection : NSRange(location: 0, length: 0)
  }

  /// Replaces the marked text. An empty string ends the composition with nothing marked.
  /// A selection that reaches outside the new text is brought inside it.
  public mutating func setMarkedText(_ newText: String, selectedRange: NSRange) {
    text = newText
    guard hasMarkedText, selectedRange.location != NSNotFound else {
      selection = NSRange(location: hasMarkedText ? length : 0, length: 0)
      return
    }
    let start = min(max(0, selectedRange.location), length)
    let end = min(max(start, start + max(0, selectedRange.length)), length)
    selection = NSRange(location: start, length: end - start)
  }

  /// Forgets the marked text: it was committed, or discarded.
  public mutating func clear() {
    text = ""
    selection = NSRange(location: 0, length: 0)
  }

  /// The part of the marked text in `range`, and the range it actually covers. The range is
  /// widened so that it never splits a character (a surrogate pair, or a base character and
  /// its combining marks). Returns nil when there is no marked text or no overlap.
  public func substring(in range: NSRange) -> (text: String, actualRange: NSRange)? {
    guard hasMarkedText, range.location != NSNotFound, range.location < length else { return nil }
    let start = max(0, range.location)
    let end = min(length, start + max(0, range.length))
    guard end > start else { return nil }
    let whole = text as NSString
    let actual = whole.rangeOfComposedCharacterSequences(
      for: NSRange(location: start, length: end - start))
    return (whole.substring(with: actual), actual)
  }

  /// The selection as a range of characters of `text`, for drawing: every character any
  /// part of which is selected. Nil when nothing is selected.
  public var selectedCharacters: Range<Int>? {
    guard hasMarkedText, selection.length > 0 else { return nil }
    let selected = selection.location..<(selection.location + selection.length)
    var offset = 0
    var first: Int?
    var end = 0
    for (index, character) in text.enumerated() {
      let width = character.utf16.count
      if selected.overlaps(offset..<(offset + width)) {
        if first == nil { first = index }
        end = index + 1
      }
      offset += width
    }
    return first.map { $0..<end }
  }

  /// Whether a change to `mode` discards the marked text: it does when the input method is
  /// confined to text-entry modes and the new mode is not one of them (SPEC.md IME-6).
  public func isDiscarded(byChangeTo mode: String, inputMethodInAllModes: Bool) -> Bool {
    hasMarkedText && !inputMethodInAllModes && !KeyTranslator.textEntryModes.contains(mode)
  }
}

/// Collects what the text input system produces while it handles one key-down event, so
/// that one key-down results in exactly one `nvim_input` call (SPEC.md KEY-10).
///
/// While an event is being handled, committed text and key names are appended in the order
/// the callbacks arrive. Text that arrives outside any key-down (the emoji picker,
/// dictation) is not collected: each such callback is its own input.
public struct InputEventBuffer: Sendable, Equatable {
  public private(set) var isHandlingEvent = false
  private var collected = ""

  public init() {}

  public mutating func beginEvent() {
    isHandlingEvent = true
    collected = ""
  }

  /// Adds input. Returns the text to send now, or nil when it was kept for `endEvent`.
  public mutating func add(_ input: String) -> String? {
    guard !input.isEmpty else { return nil }
    guard isHandlingEvent else { return input }
    collected += input
    return nil
  }

  /// Ends the event and returns everything collected, or nil when there was nothing (the
  /// composition is still going on).
  public mutating func endEvent() -> String? {
    isHandlingEvent = false
    defer { collected = "" }
    return collected.isEmpty ? nil : collected
  }
}
