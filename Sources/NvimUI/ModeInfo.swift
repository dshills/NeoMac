public enum CursorShape: Sendable, Equatable {
  case block, horizontal, vertical
}

/// How the cursor looks in one editor mode: one entry of `mode_info_set`.
public struct ModeInfo: Sendable, Equatable {
  public var name = ""
  public var shortName = ""
  public var cursorShape = CursorShape.block
  /// The part of the cell a horizontal or vertical cursor covers, as a percentage.
  public var cellPercentage = 100
  /// Blink timings in milliseconds. Blinking is off when any of them is 0.
  public var blinkWait = 0
  public var blinkOn = 0
  public var blinkOff = 0
  /// The highlight id that colours the cursor. 0 swaps the cell's foreground and background.
  public var attrID: Int32 = 0

  public init() {}
}

/// Where the cursor is: a cell of one grid.
public struct CursorPosition: Sendable, Equatable {
  public var grid: Int
  public var row: Int
  public var col: Int

  public init(grid: Int, row: Int, col: Int) {
    self.grid = grid
    self.row = row
    self.col = col
  }
}
