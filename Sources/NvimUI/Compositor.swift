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
