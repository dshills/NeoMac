/// One call to `nvim_input_mouse`.
public struct MouseInput: Sendable, Equatable {
  public var button: String
  public var action: String
  public var modifier: String
  public var grid: Int
  public var row: Int
  public var col: Int

  public init(button: String, action: String, modifier: String, grid: Int, row: Int, col: Int) {
    self.button = button
    self.action = action
    self.modifier = modifier
    self.grid = grid
    self.row = row
    self.col = col
  }
}

public enum MouseButton: String, Sendable, CaseIterable {
  case left, right, middle
}

public enum ScrollDirection: String, Sendable {
  case up, down, left, right
}

/// A cell of one grid.
public struct GridCell: Sendable, Equatable {
  public var grid: Int
  public var row: Int
  public var col: Int

  public init(grid: Int, row: Int, col: Int) {
    self.grid = grid
    self.row = row
    self.col = col
  }
}

/// Turns button presses, drags and releases into mouse input (SPEC.md MOUSE-1 to MOUSE-3).
///
/// It remembers, for each button, the press that was sent: its grid and the cell last
/// reported. Drags and releases belong to that press and to its grid, wherever the pointer
/// has gone since, and are still sent if the mouse is switched off meanwhile.
public struct MouseTracker: Sendable, Equatable {
  private var pressed: [MouseButton: GridCell] = [:]

  public init() {}

  /// Held Shift, Control, Option and Command as `S`, `C`, `A` and `D` (MOUSE-2).
  public static func modifierString(_ modifiers: KeyModifiers) -> String {
    (modifiers.contains(.shift) ? "S" : "") + (modifiers.contains(.control) ? "C" : "")
      + (modifiers.hasOption ? "A" : "") + (modifiers.contains(.command) ? "D" : "")
  }

  /// The grid of the press that is in progress for a button, if one was sent.
  public func pressedGrid(_ button: MouseButton) -> Int? {
    pressed[button]?.grid
  }

  /// A button went down. Nothing is sent while the mouse is off, or when the pointer is
  /// not over any grid cell.
  public mutating func press(
    _ button: MouseButton, at cell: GridCell?, modifiers: KeyModifiers, mouseEnabled: Bool
  ) -> MouseInput? {
    guard mouseEnabled, let cell else {
      pressed[button] = nil
      return nil
    }
    pressed[button] = cell
    return input(button, "press", cell, modifiers)
  }

  /// The pointer moved with a button down. `row` and `col` are in the grid of the press,
  /// already brought inside it. Sent only when the cell is a different one.
  public mutating func drag(
    _ button: MouseButton, row: Int, col: Int, modifiers: KeyModifiers
  ) -> MouseInput? {
    guard let last = pressed[button], last.row != row || last.col != col else { return nil }
    let cell = GridCell(grid: last.grid, row: row, col: col)
    pressed[button] = cell
    return input(button, "drag", cell, modifiers)
  }

  /// A button came up. Sent whenever its press was.
  public mutating func release(
    _ button: MouseButton, row: Int, col: Int, modifiers: KeyModifiers
  ) -> MouseInput? {
    guard let last = pressed.removeValue(forKey: button) else { return nil }
    return input(button, "release", GridCell(grid: last.grid, row: row, col: col), modifiers)
  }

  /// One wheel step over a cell. Scrolling is sent whether or not the mouse is on.
  public static func wheel(
    _ direction: ScrollDirection, at cell: GridCell, modifiers: KeyModifiers
  ) -> MouseInput {
    MouseInput(
      button: "wheel", action: direction.rawValue, modifier: modifierString(modifiers),
      grid: cell.grid, row: cell.row, col: cell.col)
  }

  /// The cell of a grid nearest to a position that may be outside it (MOUSE-3).
  public static func nearest(row: Int, col: Int, gridWidth: Int, gridHeight: Int) -> (
    row: Int, col: Int
  ) {
    (min(max(0, row), max(0, gridHeight - 1)), min(max(0, col), max(0, gridWidth - 1)))
  }

  private func input(
    _ button: MouseButton, _ action: String, _ cell: GridCell, _ modifiers: KeyModifiers
  ) -> MouseInput {
    MouseInput(
      button: button.rawValue, action: action, modifier: Self.modifierString(modifiers),
      grid: cell.grid, row: cell.row, col: cell.col)
  }
}

/// Turns scroll deltas into whole wheel steps (SPEC.md MOUSE-4, MOUSE-5).
public struct ScrollAccumulator: Sendable, Equatable {
  private var x = 0.0
  private var y = 0.0

  public init() {}

  /// A scroll with precise deltas, in points (a trackpad or Magic Mouse). The deltas
  /// accumulate per axis; each whole cell reached is one step, and what is left over waits
  /// for the next event.
  ///
  /// A positive vertical delta scrolls up, towards the start of the buffer; a positive
  /// horizontal delta scrolls left.
  public mutating func precise(
    deltaX: Double, deltaY: Double, cellWidth: Double, cellHeight: Double
  ) -> [ScrollDirection] {
    var steps: [ScrollDirection] = []
    y += deltaY
    if cellHeight > 0 {
      while y >= cellHeight {
        steps.append(.up)
        y -= cellHeight
      }
      while y <= -cellHeight {
        steps.append(.down)
        y += cellHeight
      }
    }
    x += deltaX
    if cellWidth > 0 {
      while x >= cellWidth {
        steps.append(.left)
        x -= cellWidth
      }
      while x <= -cellWidth {
        steps.append(.right)
        x += cellWidth
      }
    }
    return steps
  }

  /// The gesture and its momentum are over: what was left over is dropped.
  public mutating func reset() {
    x = 0
    y = 0
  }

  /// A scroll with coarse deltas (a wheel mouse): per event and axis, as many steps as the
  /// size of the delta rounded up to a whole number.
  public static func coarse(deltaX: Double, deltaY: Double) -> [ScrollDirection] {
    var steps: [ScrollDirection] = []
    if deltaY != 0 {
      let count = Int(min(abs(deltaY).rounded(.up), 100))
      steps.append(contentsOf: repeatElement(deltaY > 0 ? .up : .down, count: count))
    }
    if deltaX != 0 {
      let count = Int(min(abs(deltaX).rounded(.up), 100))
      steps.append(contentsOf: repeatElement(deltaX > 0 ? .left : .right, count: count))
    }
    return steps
  }
}
