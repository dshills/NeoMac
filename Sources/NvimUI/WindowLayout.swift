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
  /// False for a float that does not take mouse events: clicks go to what is beneath it.
  public var acceptsMouse = true
  /// The rows and columns at the grid's edges that do not scroll with its text, such as a
  /// window bar or a border (`win_viewport_margins`).
  public var margins = Margins()

  public struct Margins: Sendable, Equatable {
    public var top = 0
    public var bottom = 0
    public var left = 0
    public var right = 0

    public init(top: Int = 0, bottom: Int = 0, left: Int = 0, right: Int = 0) {
      self.top = top
      self.bottom = bottom
      self.left = left
      self.right = right
    }
  }

  public init(kind: Kind, row: Int, col: Int) {
    self.kind = kind
    self.row = row
    self.col = col
  }
}
