/// One grid of cells.
///
/// Rows are separate copy-on-write arrays, so a published `FrameSnapshot` shares every row
/// that has not changed since. Each row carries a version that stands for its cells: a
/// new one whenever they are edited, and the same one wherever a whole row is moved by a
/// scroll. So within one incarnation and width of a grid, two rows with one version hold
/// the same cells, in the same snapshot or in different ones. The renderer rebuilds
/// exactly the rows whose version it has not built (plan decisions A3d and D21). The
/// incarnation changes whenever a grid id is created again.
public struct Grid: Sendable {
  public let id: Int
  /// Distinguishes this grid from an earlier grid that had the same id in this session.
  public let incarnation: UInt64
  public private(set) var width: Int
  public private(set) var height: Int
  public private(set) var rows: [[Cell]]
  public private(set) var rowVersions: [UInt64]
  /// Replaced whenever the grid's size changes.
  public private(set) var sizeVersion: UInt64
  private var lastVersion: UInt64 = 0

  init(id: Int, incarnation: UInt64, width: Int, height: Int) {
    self.id = id
    self.incarnation = incarnation
    self.width = width
    self.height = height
    rows = Array(repeating: Array(repeating: .blank, count: width), count: height)
    rowVersions = Array(repeating: 0, count: height)
    sizeVersion = 0
    for row in 0..<height { rowVersions[row] = nextVersion() }
    sizeVersion = nextVersion()
  }

  public var cellCount: Int { width * height }

  /// The cell at a position inside the grid.
  public func cell(row: Int, col: Int) -> Cell {
    rows[row][col]
  }

  private mutating func nextVersion() -> UInt64 {
    lastVersion += 1
    return lastVersion
  }

  /// Changes the size, keeping the cells in the area both sizes cover.
  mutating func resize(width newWidth: Int, height newHeight: Int) {
    guard newWidth != width || newHeight != height else { return }
    var newRows: [[Cell]] = []
    newRows.reserveCapacity(newHeight)
    for row in 0..<newHeight {
      if row < height && newWidth == width {
        newRows.append(rows[row])
      } else if row < height {
        var cells = Array(rows[row].prefix(newWidth))
        if cells.count < newWidth {
          cells.append(contentsOf: repeatElement(.blank, count: newWidth - cells.count))
        }
        newRows.append(cells)
      } else {
        newRows.append(Array(repeating: .blank, count: newWidth))
      }
    }
    rows = newRows
    width = newWidth
    height = newHeight
    rowVersions = (0..<newHeight).map { _ in nextVersion() }
    sizeVersion = nextVersion()
  }

  /// Blanks every cell. Returns whether anything changed.
  mutating func clear() -> Bool {
    let blankRow = [Cell](repeating: .blank, count: width)
    var changed = false
    for row in 0..<height where rows[row] != blankRow {
      rows[row] = blankRow
      rowVersions[row] = nextVersion()
      changed = true
    }
    return changed
  }

  /// Removes a row's cells for editing. `putRow` must follow before anything else reads it.
  mutating func takeRow(_ row: Int) -> [Cell] {
    var cells: [Cell] = []
    swap(&cells, &rows[row])
    return cells
  }

  /// Puts a row's cells back, giving the row a new version when they changed.
  mutating func putRow(_ row: Int, _ cells: consuming [Cell], changed: Bool) {
    rows[row] = cells
    if changed { rowVersions[row] = nextVersion() }
  }

  /// Copies cells within the region `[top, bot) x [left, right)`: up by `count` rows when
  /// `count` is positive, down when negative. The rows scrolled into view keep their old
  /// cells; Neovim sends their new content separately. A row moved whole takes its
  /// version with it, which is how the renderer knows it has already built it; a row
  /// only part of which moved is a new row. The caller has checked the bounds.
  mutating func scroll(top: Int, bot: Int, left: Int, right: Int, rows count: Int) -> Bool {
    let regionHeight = bot - top
    guard count != 0, abs(count) < regionHeight, right > left else { return false }
    let fullWidth = left == 0 && right == width
    let destinations =
      count > 0
      ? Array(top..<(bot - count))
      : Array(((top - count)..<bot).reversed())
    var changed = false
    for destination in destinations {
      let source = destination + count
      if fullWidth {
        // Moving the whole row array keeps it shared with any snapshot that holds it.
        guard rows[destination] != rows[source] else { continue }
        rows[destination] = rows[source]
        rowVersions[destination] = rowVersions[source]
      } else {
        guard rows[destination][left..<right] != rows[source][left..<right] else { continue }
        let moved = Array(rows[source][left..<right])
        rows[destination].replaceSubrange(left..<right, with: moved)
        rowVersions[destination] = nextVersion()
      }
      changed = true
    }
    return changed
  }
}
