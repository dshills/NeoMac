import MsgPack
import NvimUI
import Testing

// The multigrid events (GRID-2): how grids are stacked on the screen (GRID-8, GRID-9), and
// how scrolls are recorded for animation (REND-14).

/// A 20 x 10 screen with grid 1, flushed.
private func screen() throws -> Screen {
  var screen = try Screen(columns: 20, rows: 10)
  for row in 0..<10 { try screen.put(String(repeating: ".", count: 20), row: row) }
  return screen
}

private func float(_ grid: Int, row: Int, col: Int, compindex: Int, mouse: Bool = true)
  -> MsgPackValue
{
  [
    "win_float_pos",
    [
      .int(Int64(grid)), nil, "NW", 1, 0.0, 0.0, .bool(mouse), 50, .int(Int64(compindex)),
      .int(Int64(row)), .int(Int64(col)),
    ],
  ]
}

private func text(_ snapshot: FrameSnapshot, _ row: Int, _ col: Int) -> String? {
  Compositor.composedText(snapshot, row: row, col: col)
}

@Test func windowGridsAreComposedAtTheirPositionsOverGridOne() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [2, 8, 3]], ["win_pos", [2, nil, 1, 2, 8, 3]],
    ["grid_line", [2, 0, 0, [["a", 0, 8]], false]], ["flush", []])
  let snapshot = try #require(screen.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 2])
  #expect(text(snapshot, 1, 2) == "a")
  #expect(text(snapshot, 1, 9) == "a")
  #expect(text(snapshot, 3, 2) == " ")  // the window's own blank cell, not grid 1's dot
  #expect(text(snapshot, 1, 10) == ".")
  #expect(text(snapshot, 0, 2) == ".")
  #expect(text(snapshot, 4, 2) == ".")
  #expect(text(snapshot, 10, 0) == nil)  // off the screen
  #expect(text(snapshot, 0, 20) == nil)
  #expect(Compositor.screenSize(snapshot)?.columns == 20)

  let hit = try #require(Compositor.hit(snapshot, row: 2, col: 5))
  #expect(hit == (2, 1, 3))
  #expect(try #require(Compositor.hit(snapshot, row: 9, col: 19)) == (1, 9, 19))
}

@Test func overlappingFloatsAreOrderedByCompindex() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [3, 6, 4]], ["grid_resize", [4, 6, 4]],
    ["grid_line", [3, 0, 0, [["3", 0, 6]], false]],
    ["grid_line", [4, 0, 0, [["4", 0, 6]], false]],
    // Grid 3 is created first but composed later.
    float(3, row: 2, col: 2, compindex: 2), float(4, row: 2, col: 5, compindex: 1),
    ["flush", []])
  var snapshot = try #require(screen.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 4, 3])
  #expect(text(snapshot, 2, 5) == "3")  // the overlap shows the one composed last
  #expect(text(snapshot, 2, 9) == "4")
  #expect(text(snapshot, 2, 2) == "3")

  // Swap their order.
  try screen.redraw(float(4, row: 2, col: 5, compindex: 3), ["flush", []])
  snapshot = try #require(screen.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 3, 4])
  #expect(text(snapshot, 2, 5) == "4")
}

@Test func gridsWithTheSameCompindexAreStackedByGridNumber() throws {
  // GRID-8: where compindex does not decide, the greater grid number is on top, whichever
  // was positioned first and whatever the zindex.
  var screen = try Screen(columns: 20, rows: 10)
  try screen.redraw(
    ["grid_resize", [3, 6, 4]], ["grid_resize", [4, 6, 4]], ["grid_resize", [5, 6, 4]],
    ["grid_line", [3, 0, 0, [["3", 0, 6]], false]],
    ["grid_line", [4, 0, 0, [["4", 0, 6]], false]],
    ["grid_line", [5, 0, 0, [["5", 0, 6]], false]],
    // Positioned 5, 3, 4, all with compindex 7; grid 3 has by far the highest zindex.
    ["win_float_pos", [5, nil, "NW", 1, 0.0, 0.0, true, 50, 7, 2, 2]],
    ["win_float_pos", [3, nil, "NW", 1, 0.0, 0.0, true, 900, 7, 2, 2]],
    ["win_float_pos", [4, nil, "NW", 1, 0.0, 0.0, true, 50, 7, 2, 2]],
    ["flush", []])
  var snapshot = try #require(screen.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 3, 4, 5])
  #expect(text(snapshot, 2, 2) == "5")
  // The mouse goes to the same grid.
  #expect(Compositor.hit(snapshot, row: 2, col: 2, forMouse: true)?.grid == 5)

  // A lower compindex puts grid 5 under the others, and then grid 4 is on top.
  try screen.redraw(
    ["win_float_pos", [5, nil, "NW", 1, 0.0, 0.0, true, 50, 6, 2, 2]], ["flush", []])
  snapshot = try #require(screen.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 5, 3, 4])
  #expect(text(snapshot, 2, 2) == "4")

  // Two window grids that overlap: the greater number on top.
  var windows = try Screen(columns: 20, rows: 10)
  try windows.redraw(
    ["grid_resize", [7, 6, 4]], ["grid_resize", [6, 6, 4]],
    ["grid_line", [7, 0, 0, [["7", 0, 6]], false]],
    ["grid_line", [6, 0, 0, [["6", 0, 6]], false]],
    ["win_pos", [7, nil, 1, 1, 6, 4]], ["win_pos", [6, nil, 1, 1, 6, 4]], ["flush", []])
  snapshot = try #require(windows.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 6, 7])
  #expect(text(snapshot, 1, 1) == "7")
}

@Test func aHiddenGridIsNotComposedUntilItIsPositionedAgainAndAClosedOneIsGone() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [3, 4, 2]], ["grid_line", [3, 0, 0, [["f", 0, 4]], false]],
    float(3, row: 1, col: 1, compindex: 1), ["flush", []])
  #expect(text(try #require(screen.output.snapshots.last), 1, 1) == "f")

  try screen.redraw(["win_hide", [3]], ["flush", []])
  var snapshot = try #require(screen.output.snapshots.last)
  #expect(text(snapshot, 1, 1) == ".")
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1])
  #expect(snapshot.grid(3) != nil)  // hidden, not discarded

  try screen.redraw(float(3, row: 4, col: 6, compindex: 1), ["flush", []])
  snapshot = try #require(screen.output.snapshots.last)
  #expect(text(snapshot, 4, 6) == "f")
  #expect(text(snapshot, 1, 1) == ".")

  try screen.redraw(["win_close", [3]], ["flush", []])
  snapshot = try #require(screen.output.snapshots.last)
  #expect(text(snapshot, 4, 6) == ".")
  #expect(snapshot.grid(3) == nil)
}

@Test func theMessageGridIsComposedAtItsRowInItsOrder() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [5, 20, 3]], ["grid_line", [5, 0, 0, [["m", 0, 20]], false]],
    ["msg_set_pos", [5, 7, false, "", 200, 4]],
    ["grid_resize", [3, 6, 6]], ["grid_line", [3, 5, 0, [["f", 0, 6]], false]],
    float(3, row: 2, col: 0, compindex: 1), ["flush", []])
  var snapshot = try #require(screen.output.snapshots.last)
  // The message grid has the higher compindex: it covers the float's last row.
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1, 3, 5])
  #expect(text(snapshot, 7, 0) == "m")
  #expect(text(snapshot, 6, 0) == " ")
  #expect(text(snapshot, 9, 19) == " ")

  // A long message moves the grid up.
  try screen.redraw(["msg_set_pos", [5, 4, true, "", 200, 4]], ["flush", []])
  snapshot = try #require(screen.output.snapshots.last)
  #expect(text(snapshot, 4, 0) == "m")
  #expect(snapshot.layouts[5]?.row == 4)
}

@Test func aGridThatReachesPastTheScreenHasNoCellsBeyondIt() throws {
  var screen = try screen()
  try screen.redraw(
    // The message grid as Neovim sends it: as tall as the screen, placed at its last row.
    ["grid_resize", [5, 20, 10]], ["grid_line", [5, 0, 0, [["m", 0, 20]], false]],
    ["grid_line", [5, 1, 0, [["x", 0, 20]], false]],
    ["msg_set_pos", [5, 9, false, "", 200, 4]],
    // A float placed partly off the right and bottom edges.
    ["grid_resize", [3, 6, 4]], ["grid_line", [3, 0, 0, [["f", 0, 6]], false]],
    float(3, row: 8, col: 17, compindex: 1), ["flush", []])
  let snapshot = try #require(screen.output.snapshots.last)
  // On the screen each is found where it lies.
  #expect(try #require(Compositor.hit(snapshot, row: 9, col: 0)) == (5, 0, 0))
  #expect(try #require(Compositor.hit(snapshot, row: 8, col: 19)) == (3, 0, 2))
  #expect(text(snapshot, 8, 17) == "f")
  // Past the last row and the last column there is no cell, whatever reaches there: a
  // press in the padding beside the screen is over no grid (MOUSE-3).
  #expect(Compositor.hit(snapshot, row: 10, col: 0) == nil)
  #expect(Compositor.hit(snapshot, row: 10, col: 0, forMouse: true) == nil)
  #expect(Compositor.hit(snapshot, row: 8, col: 20) == nil)
  #expect(Compositor.hit(snapshot, row: 11, col: 22) == nil)
  #expect(Compositor.hit(snapshot, row: -1, col: 0) == nil)
  #expect(Compositor.hit(snapshot, row: 0, col: -1) == nil)
  #expect(text(snapshot, 10, 0) == nil)
}

// REND-11: where the cursor is shown, and when it is not.

@Test func theCursorIsShownOnlyWhileItsGridIsShownAndKeepsItsCellMeanwhile() throws {
  var screen = try screen()
  func place() throws -> (row: Int, col: Int)? {
    try screen.redraw(["flush", []])
    let snapshot = try #require(screen.output.snapshots.last)
    return Compositor.cursorPlace(snapshot).map { ($0.screenRow, $0.screenCol) }
  }
  // Before any grid_cursor_goto there is no cursor.
  #expect(try place() == nil)
  try screen.redraw(["grid_cursor_goto", [1, 2, 3]])
  #expect(try #require(try place()) == (2, 3))

  // A grid that has not been given a position is not shown, and nor is a cursor on it.
  try screen.redraw(["grid_resize", [2, 8, 3]], ["grid_cursor_goto", [2, 1, 4]])
  #expect(try place() == nil)
  #expect(screen.state.cursor == CursorPosition(grid: 2, row: 1, col: 4))
  // Placed, the cursor is at its cell of the grid, counted from where the grid is.
  try screen.redraw(["win_pos", [2, nil, 5, 6, 8, 3]])
  #expect(try #require(try place()) == (6, 10))

  // Hidden: not shown, position kept. Shown again: at the same cell, with no new
  // grid_cursor_goto.
  try screen.redraw(["win_hide", [2]])
  #expect(try place() == nil)
  #expect(screen.state.cursor == CursorPosition(grid: 2, row: 1, col: 4))
  try screen.redraw(["win_pos", [2, nil, 0, 0, 8, 3]])
  #expect(try #require(try place()) == (1, 4))

  // A grid moved so that the cursor's cell is off the screen: not shown, position kept.
  try screen.redraw(["win_pos", [2, nil, 9, 0, 8, 3]])
  #expect(try place() == nil)
  try screen.redraw(["win_pos", [2, nil, 5, 6, 8, 3]])
  #expect(try #require(try place()) == (6, 10))

  // A float over the cursor's cell changes nothing: the cursor is drawn over every grid.
  try screen.redraw(["grid_resize", [3, 6, 4]], float(3, row: 5, col: 8, compindex: 1))
  #expect(try #require(try place()) == (6, 10))
}

@Test func aCursorWhoseCellHasGoneIsLostUntilTheNextGridCursorGoto() throws {
  var screen = try screen()
  func place() throws -> (row: Int, col: Int)? {
    try screen.redraw(["flush", []])
    let snapshot = try #require(screen.output.snapshots.last)
    return Compositor.cursorPlace(snapshot).map { ($0.screenRow, $0.screenCol) }
  }
  try screen.redraw(
    ["grid_resize", [2, 8, 3]], ["win_pos", [2, nil, 1, 1, 8, 3]],
    ["grid_cursor_goto", [2, 2, 7]])
  #expect(try #require(try place()) == (3, 8))

  // A resize that keeps the cell keeps the position, and so does clearing the grid.
  try screen.redraw(["grid_resize", [2, 9, 4]], ["grid_clear", [2]])
  #expect(try #require(try place()) == (3, 8))
  // One that does not, loses it, and growing the grid again does not bring it back.
  try screen.redraw(["grid_resize", [2, 7, 4]])
  #expect(try place() == nil)
  #expect(screen.state.cursor == nil)
  try screen.redraw(["grid_resize", [2, 9, 4]])
  #expect(try place() == nil)
  // A grid_cursor_goto outside the grid is ignored (RPC-9) and does not bring it back.
  try screen.redraw(["grid_cursor_goto", [2, 4, 0]])
  #expect(try place() == nil)
  try screen.redraw(["grid_cursor_goto", [2, 0, 1]])
  #expect(try #require(try place()) == (1, 2))

  // The grid is closed: the position is lost, and stays lost when a grid of the same
  // number is made again.
  try screen.redraw(["win_close", [2]])
  #expect(try place() == nil)
  #expect(screen.state.cursor == nil)
  try screen.redraw(["grid_resize", [2, 8, 3]], ["win_pos", [2, nil, 1, 1, 8, 3]])
  #expect(try place() == nil)
  try screen.redraw(["grid_cursor_goto", [2, 0, 0]], ["grid_destroy", [2]])
  #expect(try place() == nil)
  try screen.redraw(["grid_cursor_goto", [1, 9, 19]])
  #expect(try #require(try place()) == (9, 19))
}

@Test func aGridWithNoPositionYetIsNotShown() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [2, 5, 5]], ["grid_line", [2, 0, 0, [["w", 0, 5]], false]], ["flush", []])
  let snapshot = try #require(screen.output.snapshots.last)
  #expect(Compositor.order(snapshot).map(\.grid.id) == [1])
  #expect(text(snapshot, 0, 0) == ".")
}

@Test func aFloatThatTakesNoMouseEventsIsPassedThroughByTheMouse() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [3, 4, 2]], float(3, row: 1, col: 1, compindex: 1, mouse: false),
    ["flush", []])
  let snapshot = try #require(screen.output.snapshots.last)
  #expect(snapshot.layouts[3]?.acceptsMouse == false)
  #expect(try #require(Compositor.hit(snapshot, row: 1, col: 1)) == (3, 0, 0))
  #expect(try #require(Compositor.hit(snapshot, row: 1, col: 1, forMouse: true)) == (1, 1, 1))
}

// MARK: - Scroll assembly

/// A window grid 2 of `rows` rows named a, b, c, ..., positioned and flushed.
private func scrolling(rows: Int = 6, margins: (top: Int, bottom: Int)? = nil) throws -> Screen {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [2, 4, .int(Int64(rows))]],
    ["win_pos", [2, nil, 0, 0, 4, .int(Int64(rows))]])
  if let margins {
    try screen.redraw([
      "win_viewport_margins",
      [2, nil, .int(Int64(margins.top)), .int(Int64(margins.bottom)), 0, 0],
    ])
  }
  for row in 0..<rows {
    try screen.put(
      String(repeating: String(UnicodeScalar(UInt8(97 + row))), count: 4), row: row, grid: 2)
  }
  try screen.redraw(["flush", []])
  return screen
}

private func viewport(_ delta: Int) -> MsgPackValue {
  ["win_viewport", [2, nil, 0, 0, 0, 0, 100, .int(Int64(delta))]]
}

private func names(_ rows: [[Cell]]) -> [String] {
  rows.map { $0.map(\.text).joined() }
}

@Test func aScrollRecordsTheRowsThatWentOutOfView() throws {
  var screen = try scrolling()
  // Scroll down by two: rows a and b leave at the top, two new rows arrive at the bottom.
  try screen.redraw(
    ["grid_scroll", [2, 0, 6, 0, 4, 2, 0]],
    ["grid_line", [2, 4, 0, [["g", 0, 4]], false], [2, 5, 0, [["h", 0, 4]], false]],
    viewport(2), ["flush", []])
  var buffer = try #require(screen.state.scrollback[2])
  #expect(buffer.position == 2)
  #expect(buffer.generation == 0)
  #expect(names(buffer.above) == ["aaaa", "bbbb"])
  #expect(buffer.below.isEmpty)
  #expect(
    names(try #require(screen.state.grid(2)).rows) == [
      "cccc", "dddd", "eeee", "ffff", "gggg", "hhhh",
    ])

  // Then up by one: h leaves at the bottom, b comes back at the top.
  try screen.redraw(
    ["grid_scroll", [2, 0, 6, 0, 4, -1, 0]], ["grid_line", [2, 0, 0, [["b", 0, 4]], false]],
    viewport(-1), ["flush", []])
  buffer = try #require(screen.state.scrollback[2])
  #expect(buffer.position == 1)
  #expect(names(buffer.above) == ["aaaa"])
  #expect(names(buffer.below) == ["hhhh"])
  // The snapshot carries it.
  #expect(screen.output.snapshots.last?.scrollback[2] == buffer)
}

@Test func theOrderOfEventsWithinABatchDoesNotMatter() throws {
  var scrollFirst = try scrolling()
  try scrollFirst.redraw(
    ["grid_scroll", [2, 0, 6, 0, 4, 2, 0]],
    ["grid_line", [2, 4, 0, [["g", 0, 4]], false], [2, 5, 0, [["h", 0, 4]], false]],
    viewport(2), ["flush", []])
  var viewportFirst = try scrolling()
  try viewportFirst.redraw(
    viewport(2),
    ["grid_line", [2, 4, 0, [["g", 0, 4]], false], [2, 5, 0, [["h", 0, 4]], false]],
    ["grid_scroll", [2, 0, 6, 0, 4, 2, 0]], ["flush", []])
  #expect(scrollFirst.state.scrollback[2] == viewportFirst.state.scrollback[2])
  #expect(scrollFirst.state.scrollback[2]?.position == 2)
}

@Test func deltasBeforeOneFlushAreSummed() throws {
  var screen = try scrolling()
  try screen.redraw(viewport(1), viewport(1), viewport(1), viewport(-1), ["flush", []])
  let buffer = try #require(screen.state.scrollback[2])
  #expect(buffer.position == 2)
  #expect(names(buffer.above) == ["aaaa", "bbbb"])

  // Deltas that cancel out are no scroll at all.
  var cancelled = try scrolling()
  cancelled.output.snapshots.removeAll()
  try cancelled.redraw(viewport(3), viewport(-3), ["flush", []])
  #expect(cancelled.state.scrollback[2] == nil)
  #expect(cancelled.output.snapshots.isEmpty)
}

@Test func marginRowsDoNotScroll() throws {
  // A window bar at the top and one fixed row at the bottom.
  var screen = try scrolling(margins: (top: 1, bottom: 1))
  #expect(screen.state.layouts[2]?.margins == WindowLayout.Margins(top: 1, bottom: 1))
  try screen.redraw(viewport(2), ["flush", []])
  let buffer = try #require(screen.state.scrollback[2])
  // The rows that left are the first two of the scrolling region: b and c, not a.
  #expect(names(buffer.above) == ["bbbb", "cccc"])
  try screen.redraw(viewport(-3), ["flush", []])
  // And at the bottom the last rows of the region: e is the last, f is the margin.
  #expect(names(try #require(screen.state.scrollback[2]).below).last == "eeee")
}

@Test func aScrollOfMoreThanTheGridsHeightBreaksContinuity() throws {
  var screen = try scrolling()
  try screen.redraw(viewport(6), ["flush", []])
  // Exactly the height can still be animated.
  var buffer = try #require(screen.state.scrollback[2])
  #expect(buffer.position == 6)
  #expect(buffer.generation == 0)
  #expect(buffer.above.count == 6)

  try screen.redraw(viewport(7), ["flush", []])
  buffer = try #require(screen.state.scrollback[2])
  #expect(buffer.generation == 1)
  #expect(buffer.position == 6)
  #expect(buffer.above.isEmpty && buffer.below.isEmpty)
  // Absurd values do not trap, in either direction.
  try screen.redraw(viewport(Int.max), viewport(Int.max), ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 2)
  try screen.redraw(viewport(Int.min), ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 3)
  try screen.redraw(viewport(Int.min), viewport(Int.min), viewport(Int.max), ["flush", []])
  #expect((screen.state.scrollback[2]?.generation ?? 0) >= 3)
}

@Test func resizingClearingOrChangingMarginsBreaksContinuity() throws {
  var screen = try scrolling()
  try screen.redraw(viewport(1), ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 0)
  try screen.redraw(["grid_resize", [2, 4, 8]], ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 1)
  try screen.redraw(["grid_clear", [2]], ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 2)
  try screen.redraw(["win_viewport_margins", [2, nil, 1, 0, 0, 0]], ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 3)
  // A scroll reported in the same flush as a clear is not one that can be animated,
  // whichever of the two comes first in the batch.
  let position = screen.state.scrollback[2]?.position
  try screen.redraw(viewport(2), ["grid_clear", [2]], ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 4)
  #expect(screen.state.scrollback[2]?.position == position)
  try screen.redraw(["grid_clear", [2]], viewport(2), ["flush", []])
  #expect(screen.state.scrollback[2]?.generation == 5)
  #expect(screen.state.scrollback[2]?.above.isEmpty == true)
  // A grid that has never scrolled keeps no scroll state just for being cleared.
  #expect(screen.state.scrollback[1] == nil)

  // It applies to a grid that had never scrolled before, too.
  var fresh = try scrolling()
  try fresh.redraw(["grid_clear", [2]], viewport(1), ["flush", []])
  #expect(fresh.state.scrollback[2]?.generation == 1)
  #expect(fresh.state.scrollback[2]?.position == 0)
  // Destroying the grid forgets it.
  try screen.redraw(["grid_destroy", [2]], ["flush", []])
  #expect(screen.state.scrollback[2] == nil)
}

@Test func aScrollIsAVisibleChangeEvenWhenNoCellDiffers() throws {
  // Scrolling through identical lines changes no cell, but the scroll is still shown.
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [2, 4, 4]], ["win_pos", [2, nil, 0, 0, 4, 4]],
    ["grid_line", [2, 0, 0, [["x", 0, 4]], false], [2, 1, 0, [["x", 0, 4]], false]],
    ["grid_line", [2, 2, 0, [["x", 0, 4]], false], [2, 3, 0, [["x", 0, 4]], false]],
    ["flush", []])
  screen.output.snapshots.removeAll()
  try screen.redraw(["grid_scroll", [2, 0, 4, 0, 4, 1, 0]], viewport(1), ["flush", []])
  #expect(screen.output.snapshots.count == 1)
  // For a hidden window it is not.
  try screen.redraw(["win_hide", [2]], ["flush", []])
  screen.output.snapshots.removeAll()
  try screen.redraw(viewport(1), ["flush", []])
  #expect(screen.output.snapshots.isEmpty)
}

@Test func theScrollbackKeepsAtMostTwiceTheGridsHeight() {
  var buffer = ScrollbackBuffer()
  let row = [Cell(text: "r", hl: 0)]
  for _ in 0..<50 {
    buffer.scroll(by: 3, previousRegion: [row, row, row, row], gridHeight: 4)
  }
  #expect(buffer.position == 150)
  #expect(buffer.above.count == 8)
  for _ in 0..<50 {
    buffer.scroll(by: -3, previousRegion: [row, row, row, row], gridHeight: 4)
  }
  #expect(buffer.position == 0)
  #expect(buffer.below.count == 8)
  #expect(buffer.above.isEmpty)
  buffer.scroll(by: 0, previousRegion: [row], gridHeight: 4)
  #expect(buffer.position == 0)
}

@Test func marginsForAGridThatIsNotPlacedYetAreAppliedWhenItIs() throws {
  var screen = try screen()
  try screen.redraw(
    ["grid_resize", [4, 8, 3]], ["win_viewport_margins", [4, nil, 1, 0, 0, 0]], ["flush", []])
  // Margins alone do not put the grid on the screen.
  #expect(screen.state.layouts[4] == nil)
  try screen.redraw(["win_pos", [4, nil, 0, 0, 8, 3]], ["flush", []])
  #expect(
    screen.state.layouts[4]?.margins
      == WindowLayout.Margins(top: 1, bottom: 0, left: 0, right: 0))

  // A grid that is closed takes its margins with it.
  try screen.redraw(
    ["grid_resize", [5, 8, 3]], ["win_viewport_margins", [5, nil, 2, 0, 0, 0]],
    ["grid_destroy", [5]], ["flush", []])
  try screen.redraw(
    ["grid_resize", [5, 8, 3]], ["win_pos", [5, nil, 0, 0, 8, 3]], ["flush", []])
  #expect(screen.state.layouts[5]?.margins == WindowLayout.Margins())

  // For a grid that does not exist they are ignored and logged (SPEC.md RPC-9).
  try screen.redraw(["win_viewport_margins", [9, nil, 1, 0, 0, 0]], ["flush", []])
  #expect(screen.output.logs == ["Ignored win_viewport_margins for unknown grid 9"])
}

// MARK: RPC-9: values no other rule covers are taken as they stand

@Test func parametersNeoMacHasNoUseForAreNotExamined() throws {
  // The float is placed by its screen row and column. The anchor may be a name the
  // protocol does not have, and the window handle and anchor position of any type.
  func placed(_ parameters: MsgPackValue) throws -> (WindowLayout?, [String]) {
    var screen = try Screen(columns: 20, rows: 10)
    try screen.redraw(["grid_resize", [2, 6, 2]], ["win_float_pos", parameters], ["flush", []])
    return (screen.state.layouts[2], screen.output.logs)
  }
  let ordinary = try placed([2, nil, "NW", 1, 3.0, 4.0, true, 50, 1, 3, 4])
  let oddAnchor = try placed([2, nil, "MIDDLE", 1, 3.0, 4.0, true, 50, 1, 3, 4])
  let oddTypes = try placed([2, "window", 7, "grid", "three", [4], true, 50, 1, 3, 4])
  #expect(ordinary.0 != nil)
  #expect(oddAnchor.0 == ordinary.0)
  #expect(oddTypes.0 == ordinary.0)
  #expect(ordinary.1.isEmpty && oddAnchor.1.isEmpty && oddTypes.1.isEmpty)

  // A parameter that is read keeps its type check (RPC-5): the screen row here.
  #expect(throws: MsgPackError.unexpectedType(expected: "integer")) {
    _ = try placed([2, nil, "NW", 1, 3.0, 4.0, true, 50, 1, "three", 4])
  }
}

@Test func zindexAndTheSizeInWinPosAreTakenWhateverTheirValue() throws {
  var screen = try Screen(columns: 20, rows: 10)
  try screen.redraw(
    ["grid_resize", [2, 6, 2]], ["win_pos", [2, nil, 1, 1, -5, 9999]],
    ["grid_resize", [3, 6, 2]],
    ["win_float_pos", [3, nil, "NW", 1, 0.0, 0.0, true, -7, -1, 0, 0]],
    ["flush", []])
  #expect(screen.output.logs.isEmpty)
  // The grid is as large as its grid_resize made it.
  #expect(screen.state.grid(2)?.width == 6)
  #expect(screen.state.grid(2)?.height == 2)
  #expect(screen.state.layouts[3]?.zindex == -7)
}

@Test func aScrollOfNothingOrOfTheWholeRegionOrMoreMovesNothing() throws {
  var screen = try Screen(columns: 4, rows: 3)
  try screen.redraw(
    ["grid_line", [1, 0, 0, [["a"]]]], ["grid_line", [1, 1, 0, [["b"]]]],
    ["grid_line", [1, 2, 0, [["c"]]]], ["flush", []])
  for rows in [0, 3, -3, 400, -400] {
    try screen.redraw(["grid_scroll", [1, 0, 3, 0, 4, .int(Int64(rows)), 0]], ["flush", []])
    #expect(screen.text(row: 0).hasPrefix("a"))
    #expect(screen.text(row: 1).hasPrefix("b"))
    #expect(screen.text(row: 2).hasPrefix("c"))
  }
  #expect(screen.output.logs.isEmpty)
  // The last parameter, `cols`, is not looked at: any value, or none.
  try screen.redraw(["grid_scroll", [1, 0, 3, 0, 4, 1, "sideways"]], ["flush", []])
  #expect(screen.text(row: 0).hasPrefix("b"))
}

@Test func anOptionValueOfTheWrongTypeIsIgnoredLikeAnOptionNeoMacDoesNotHandle() throws {
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw(
    ["option_set", ["linespace", 1.5]], ["option_set", ["linespace", "wide"]],
    ["option_set", ["guifont", 12]], ["option_set", ["linespace", 2]], ["flush", []])
  #expect(screen.output.events == [.optionChanged(.linespace(2))])
  #expect(screen.output.logs.isEmpty)
}
