/// Where a grid is composed on screen when multigrid is on (SPEC.md GRID-8, GRID-9).
/// A grid with no layout is drawn at the origin, which is all there is with multigrid off.
public struct WindowLayout: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case window, float, message
  }

  public var kind: Kind
  /// The position of the grid's top-left cell, in cells of the whole screen.
  public var row: Int
  public var col: Int
  /// The size given by `win_pos`; 0 for the other kinds, whose size is the grid's.
  public var width = 0
  public var height = 0
  public var zindex = 0
  /// Composition order among floats and the message grid: lower is drawn first.
  public var compindex = 0
  /// Set by `win_hide`; cleared by the next `win_pos` or `win_float_pos`.
  public var isHidden = false

  public init(kind: Kind, row: Int, col: Int) {
    self.kind = kind
    self.row = row
    self.col = col
  }
}
