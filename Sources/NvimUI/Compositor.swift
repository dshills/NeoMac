/// A grid and where its top-left cell is on the screen.
public struct PositionedGrid: Sendable {
  public let grid: Grid
  public let row: Int
  public let col: Int
  public let layout: WindowLayout?

  /// Whether the screen cell at `row`, `col` is one of this grid's cells.
  public func contains(row screenRow: Int, col screenCol: Int) -> Bool {
    screenRow >= row && screenRow < row + grid.height && screenCol >= col
      && screenCol < col + grid.width
  }
}

/// Where the cursor is shown: a cell of a grid that is itself shown.
public struct CursorPlace: Sendable {
  /// The cursor's grid, and where that grid's top-left cell is on the screen.
  public let grid: Grid
  public let gridRow: Int
  public let gridCol: Int
  /// The cursor's cell within its grid.
  public let row: Int
  public let col: Int

  /// The cursor's cell on the screen.
  public var screenRow: Int { gridRow + row }
  public var screenCol: Int { gridCol + col }
}

/// Works out how a snapshot's grids are stacked on the screen (SPEC.md GRID-8, GRID-9).
/// The renderer draws in this order, the mouse hits the top-most grid in this order, and
/// tests compare what this order shows with Neovim's own screen.
public enum Compositor {
  /// The grids that are shown, bottom-most first: grid 1, then window grids at their
  /// `win_pos`, then floating windows and the message grid in ascending `compindex`.
  ///
  /// A hidden grid is left out. So is any grid other than grid 1 that has not been given a
  /// position yet: where it goes is not known.
  public static func order(_ snapshot: FrameSnapshot) -> [PositionedGrid] {
    var base: [PositionedGrid] = []
    var windows: [PositionedGrid] = []
    var overlays: [PositionedGrid] = []
    for grid in snapshot.grids {
      let layout = snapshot.layouts[grid.id]
      if layout?.isHidden == true { continue }
      if grid.id == 1 {
        base.append(PositionedGrid(grid: grid, row: 0, col: 0, layout: layout))
      } else if let layout {
        let positioned = PositionedGrid(
          grid: grid, row: layout.row, col: layout.col, layout: layout)
        if layout.kind == .window {
          windows.append(positioned)
        } else {
          overlays.append(positioned)
        }
      }
    }
    windows.sort { $0.grid.id < $1.grid.id }
    overlays.sort {
      (($0.layout?.compindex ?? 0), $0.grid.id) < (($1.layout?.compindex ?? 0), $1.grid.id)
    }
    return base + windows + overlays
  }

  /// The top-most grid at a screen cell, and that cell's position within it.
  /// With `forMouse`, floats that do not take mouse events are passed through.
  ///
  /// A cell outside the screen is no grid's, even where a grid reaches past it: the
  /// message grid is as tall as the screen and placed at the command line's row, and a
  /// float can be placed partly off the screen. Those parts are not shown (GRID-8).
  public static func hit(
    _ snapshot: FrameSnapshot, row: Int, col: Int, forMouse: Bool = false
  ) -> (grid: Int, row: Int, col: Int)? {
    if let screen = screenSize(snapshot) {
      guard row >= 0, row < screen.rows, col >= 0, col < screen.columns else { return nil }
    }
    for positioned in order(snapshot).reversed() where positioned.contains(row: row, col: col) {
      if forMouse && positioned.layout?.acceptsMouse == false { continue }
      return (positioned.grid.id, row - positioned.row, col - positioned.col)
    }
    return nil
  }

  /// Where the cursor is shown, or nil when it is not shown anywhere (SPEC.md REND-11).
  ///
  /// The cursor has a place only while its grid is one of those shown and its cell is on
  /// the screen. A cursor on a hidden grid, or on a grid that has not been given a position
  /// yet, keeps its position in the model and has no place: the grid is not drawn, so
  /// there is nowhere to draw the cursor, and nothing for an input method's window to
  /// stand beside. What covers the cell does not matter: the cursor is drawn over every
  /// grid.
  public static func cursorPlace(_ snapshot: FrameSnapshot) -> CursorPlace? {
    guard let cursor = snapshot.cursor,
      let positioned = order(snapshot).first(where: { $0.grid.id == cursor.grid }),
      cursor.row >= 0, cursor.row < positioned.grid.height,
      cursor.col >= 0, cursor.col < positioned.grid.width
    else { return nil }
    let place = CursorPlace(
      grid: positioned.grid, gridRow: positioned.row, gridCol: positioned.col,
      row: cursor.row, col: cursor.col)
    if let screen = screenSize(snapshot) {
      guard place.screenRow >= 0, place.screenRow < screen.rows,
        place.screenCol >= 0, place.screenCol < screen.columns
      else { return nil }
    }
    return place
  }

  /// The text shown at a screen cell: that of the top-most grid there.
  public static func composedText(_ snapshot: FrameSnapshot, row: Int, col: Int) -> String? {
    guard let found = hit(snapshot, row: row, col: col),
      let grid = snapshot.grid(found.grid)
    else { return nil }
    return grid.cell(row: found.row, col: found.col).text
  }

  /// The size of the screen in cells: grid 1's size.
  public static func screenSize(_ snapshot: FrameSnapshot) -> (columns: Int, rows: Int)? {
    snapshot.grid(1).map { ($0.width, $0.height) }
  }
}
