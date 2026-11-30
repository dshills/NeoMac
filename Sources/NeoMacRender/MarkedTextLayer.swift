/// Text an input method is composing but has not committed (SPEC.md IME-2). It is drawn by
/// the renderer over the grid and is never part of Neovim's screen.
public struct MarkedText: Sendable, Equatable {
  public var text: String
  /// The characters the input method has selected, drawn with a thicker underline.
  public var selectedCharacters: Range<Int>?

  public init(text: String, selectedCharacters: Range<Int>? = nil) {
    self.text = text
    self.selectedCharacters = selectedCharacters
  }
}

extension MarkedText {
  /// The ranges of Unicode scalars that occupy two cells: East Asian wide and fullwidth
  /// characters, as Neovim counts them.
  private static let wideRanges: [ClosedRange<UInt32>] = [
    0x1100...0x115f,  // Hangul Jamo initial consonants
    0x2e80...0x303e,  // CJK radicals, Kangxi, CJK symbols and punctuation
    0x3041...0x33ff,  // Hiragana, Katakana, Bopomofo, Hangul compatibility, CJK enclosed
    0x3400...0x4dbf,  // CJK extension A
    0x4e00...0x9fff,  // CJK unified ideographs
    0xa000...0xa4cf,  // Yi
    0xac00...0xd7a3,  // Hangul syllables
    0xf900...0xfaff,  // CJK compatibility ideographs
    0xfe30...0xfe4f,  // CJK compatibility forms
    0xff00...0xff60,  // fullwidth forms
    0xffe0...0xffe6,  // fullwidth signs
    0x1f300...0x1f64f,  // pictographs and emoticons
    0x1f900...0x1f9ff,  // supplemental symbols and pictographs
    0x20000...0x3fffd,  // CJK extensions B and beyond
  ]

  /// Whether a character being composed is drawn as a blank cell: a line break, a tab or
  /// any other control character (SPEC.md IME-2).
  public static func isBlank(_ character: Character) -> Bool {
    character.isNewline
      || character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control }
  }

  /// How many cells a character being composed takes: two for a wide character or an
  /// emoji, one otherwise. Marked text is not on Neovim's screen, so NeoMac has to decide
  /// this itself; it follows the same rule Neovim will apply once the text is committed.
  public static func cellWidth(of character: Character) -> Int {
    guard let scalar = character.unicodeScalars.first else { return 1 }
    if scalar.properties.isEmojiPresentation { return 2 }
    // An emoji shown as text unless followed by the emoji variation selector.
    if character.unicodeScalars.contains(where: { $0.value == 0xfe0f }) { return 2 }
    return wideRanges.contains { $0.contains(scalar.value) } ? 2 : 1
  }
}
