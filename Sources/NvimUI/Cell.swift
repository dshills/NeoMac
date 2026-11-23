/// One grid cell: its text and the id of the highlight that styles it.
///
/// The text is whatever Neovim sent for the cell: usually one character, possibly with
/// combining characters, of any length (SPEC.md GRID-3). Empty text after a cell with text
/// is the right half of a double-width character (GRID-4).
public struct Cell: Sendable, Equatable {
  public var text: String
  public var hl: Int32

  public init(text: String, hl: Int32) {
    self.text = text
    self.hl = hl
  }

  /// What a cleared or newly created cell holds.
  public static let blank = Cell(text: " ", hl: 0)
}
