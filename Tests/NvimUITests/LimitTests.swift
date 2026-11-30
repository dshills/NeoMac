import MsgPack
import NvimUI
import Testing

// SPEC.md RPC-8: the limits the grid model enforces, each reported by its name.

@Test func aGridWiderOrTallerThanTheLimitIsRejected() throws {
  var screen = Screen()
  #expect(throws: MsgPackError.limitExceeded("grid size")) {
    try screen.redraw(["grid_resize", [1, 5000, 10]])
  }
  var tall = Screen()
  #expect(throws: MsgPackError.limitExceeded("grid size")) {
    try tall.redraw(["grid_resize", [1, 10, 2049]])
  }
  var huge = Screen()
  #expect(throws: MsgPackError.limitExceeded("grid size")) {
    try huge.redraw(["grid_resize", [1, .int(Int64.max), .int(Int64.max)]])
  }

  // The largest width and the largest height are each accepted.
  var legal = Screen()
  try legal.redraw(["grid_resize", [1, 4096, 1]], ["grid_resize", [2, 1, 2048]])
  #expect(legal.state.grid(1)?.width == 4096)
  #expect(legal.state.grid(2)?.height == 2048)
}

@Test func theGridThatPassesTheTotalCellBudgetIsRejected() throws {
  var screen = Screen()
  // Four grids of 2048 x 512 are exactly 4,194,304 cells.
  for grid in 1...4 {
    try screen.redraw(["grid_resize", [.int(Int64(grid)), 2048, 512]])
  }
  #expect(screen.state.grids.count == 4)
  #expect(throws: MsgPackError.limitExceeded("total cells")) {
    try screen.redraw(["grid_resize", [5, 1, 1]])
  }
}

@Test func growingAnExistingGridCountsAgainstTheTotalCellBudget() throws {
  var screen = Screen(limits: UILimits(maxTotalCells: 100))
  try screen.redraw(["grid_resize", [1, 10, 5]], ["grid_resize", [2, 10, 5]])
  // Shrinking one grid makes room for another to grow.
  try screen.redraw(["grid_resize", [1, 10, 2]], ["grid_resize", [2, 10, 8]])
  #expect(throws: MsgPackError.limitExceeded("total cells")) {
    try screen.redraw(["grid_resize", [2, 10, 9]])
  }
  // Destroying a grid returns its cells to the budget.
  var second = Screen(limits: UILimits(maxTotalCells: 100))
  try second.redraw(
    ["grid_resize", [1, 10, 10]], ["grid_destroy", [1]], ["grid_resize", [2, 10, 10]])
  #expect(second.state.grid(2)?.cellCount == 100)
}

@Test func theGridAfterTheLastAllowedOneIsRejected() throws {
  var screen = Screen()
  for grid in 1...4096 {
    try screen.state.gridResize(grid: grid, width: 1, height: 1)
  }
  #expect(screen.state.grids.count == 4096)
  #expect(throws: MsgPackError.limitExceeded("grid count")) {
    try screen.redraw(["grid_resize", [5000, 1, 1]])
  }
}

@Test func theHighlightAfterTheLastAllowedOneIsRejected() throws {
  var screen = Screen()
  for id in 1...262_144 {
    try screen.state.hlAttrDefine(id: id, attributes: .plain)
  }
  #expect(screen.state.highlights.count == 262_144)
  // Redefining an id that exists is not a new id.
  var red = HighlightAttributes()
  red.foreground = RGB(0xff0000)
  try screen.state.hlAttrDefine(id: 7, attributes: red)
  #expect(throws: MsgPackError.limitExceeded("highlight count")) {
    try screen.redraw(["hl_attr_define", [262_145, [:], [:], []]])
  }
}

@Test func tooManyPendingEventsSinceTheLastFlushEndTheSession() throws {
  // 4,096 titles over many batches leave one staged title and the session open.
  var titles = Screen()
  for index in 1...4096 {
    try titles.redraw(["set_title", [.string("title \(index)")]])
  }
  #expect(titles.output.events.isEmpty)
  #expect(throws: MsgPackError.limitExceeded("pending events")) {
    try titles.redraw(["set_title", ["one too many"]])
  }

  // The same 4,096, then a flush: exactly one title comes out, the last.
  var flushed = Screen()
  for index in 1...4096 {
    try flushed.redraw(["set_title", [.string("title \(index)")]])
  }
  try flushed.redraw(["flush", []])
  #expect(flushed.output.events == [.titleChanged("title 4096")])
  // The flush starts the count again.
  for index in 1...4096 {
    try flushed.redraw(["set_title", [.string("again \(index)")]])
  }

  // Distinct mode changes are each staged; 5,000 with no flush pass the limit.
  var modes = Screen()
  #expect(throws: MsgPackError.limitExceeded("pending events")) {
    for index in 0..<5000 {
      try modes.redraw([
        "mode_change", [index % 2 == 0 ? "insert" : "normal", .int(Int64(index % 2))],
      ])
    }
  }

  // Events that are reduced away, or ignored, still count.
  var ignored = Screen()
  #expect(throws: MsgPackError.limitExceeded("pending events")) {
    for _ in 0..<5000 {
      try ignored.redraw(["option_set", ["pumblend", 10]])
    }
  }
  var mixed = Screen()
  for _ in 0..<1024 {
    try mixed.redraw(
      ["bell", []], ["mouse_on", []], ["mouse_off", []], ["mode_change", ["normal", 0]])
  }
  #expect(throws: MsgPackError.limitExceeded("pending events")) {
    try mixed.redraw(["bell", []])
  }
}

// SPEC.md RPC-9: events that refer to something that does not exist are ignored and logged.

@Test func eventsNamingAGridThatWasNeverCreatedAreIgnored() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.put("abcd", row: 0)
  try screen.redraw(["grid_cursor_goto", [1, 1, 1]], ["flush", []])
  let before = try #require(screen.output.snapshots.last)
  screen.output.snapshots.removeAll()

  try screen.redraw(
    ["grid_line", [9, 0, 0, [["x", 0]], false]],
    ["grid_clear", [9]],
    ["grid_destroy", [9]],
    ["grid_cursor_goto", [9, 0, 0]],
    ["grid_scroll", [9, 0, 1, 0, 1, 1, 0]],
    ["win_pos", [9, nil, 0, 0, 4, 2]],
    ["win_float_pos", [9, nil, "NW", 1, 0.0, 0.0, true, 50, 1, 0, 0]],
    ["win_hide", [9]],
    ["win_close", [9]],
    ["msg_set_pos", [9, 1, false, "", 200, 2]],
    ["flush", []])
  #expect(screen.output.logs.count == 10)
  #expect(screen.output.logs.allSatisfy { $0.contains("unknown grid 9") })
  #expect(screen.state.grids.count == 1)
  #expect(screen.text(row: 0) == "abcd")
  #expect(screen.state.cursor == before.cursor)
  // Nothing visible changed, so nothing was published.
  #expect(screen.output.snapshots.isEmpty)
}

@Test func gridLineOutsideTheGridChangesNothing() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.put("abcd", row: 0)
  try screen.put("efgh", row: 1)
  let versions = try #require(screen.state.grid(1)?.rowVersions)

  try screen.redraw(
    ["grid_line", [1, 2, 0, [["x", 0]], false]],  // row past the end
    ["grid_line", [1, -1, 0, [["x", 0]], false]],  // negative row
    ["grid_line", [1, 0, 4, [["x", 0]], false]],  // column past the end
    ["grid_line", [1, 0, -1, [["x", 0]], false]],  // negative column
    ["grid_line", [1, 0, 2, [["x", 0], ["y"], ["z"]], false]],  // runs past the end
    ["grid_line", [1, 1, 0, [["x", 0, 5]], false]],  // repeat runs past the end
    ["grid_line", [1, 1, 0, [["x", 0, -3]], false]],  // negative repeat
    ["grid_line", [1, 1, 0, [["x", -5]], false]],  // negative highlight id
    ["grid_line", [1, 1, 0, [["x", 4_294_967_296]], false]],  // highlight id too large
    ["grid_line", [1, .int(Int64.max), .int(Int64.max), [["x", 0]], false]])
  #expect(screen.text(row: 0) == "abcd")
  #expect(screen.text(row: 1) == "efgh")
  #expect(screen.state.grid(1)?.rowVersions == versions)
  #expect(screen.output.logs.count == 10)

  // A line that exactly reaches the end is fine.
  try screen.redraw(["grid_line", [1, 0, 2, [["x", 0], ["y"]], false]])
  #expect(screen.text(row: 0) == "abxy")
}

@Test func gridScrollOutsideTheGridChangesNothing() throws {
  var screen = try Screen(columns: 4, rows: 3)
  try screen.put("abcd", row: 0)
  try screen.put("efgh", row: 1)
  try screen.put("ijkl", row: 2)
  let versions = try #require(screen.state.grid(1)?.rowVersions)
  try screen.redraw(
    ["grid_scroll", [1, 0, 4, 0, 4, 1, 0]],  // bottom past the end
    ["grid_scroll", [1, -1, 3, 0, 4, 1, 0]],
    ["grid_scroll", [1, 2, 1, 0, 4, 1, 0]],  // top after bottom
    ["grid_scroll", [1, 0, 3, 0, 5, 1, 0]],  // right past the end
    ["grid_scroll", [1, 0, 3, 3, 2, 1, 0]],  // left after right
    ["grid_scroll", [1, 0, 3, 0, 4, .int(Int64.min), 0]],
    ["grid_scroll", [1, .int(Int64.max), .int(Int64.max), 0, 4, 1, 0]])
  #expect(screen.text(row: 0) == "abcd")
  #expect(screen.text(row: 1) == "efgh")
  #expect(screen.text(row: 2) == "ijkl")
  #expect(screen.state.grid(1)?.rowVersions == versions)
  #expect(screen.output.logs.count == 7)
}

@Test func aCursorPositionOutsideItsGridIsIgnored() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.redraw(["grid_cursor_goto", [1, 1, 3]])
  try screen.redraw(
    ["grid_cursor_goto", [1, 2, 0]], ["grid_cursor_goto", [1, 0, 4]],
    ["grid_cursor_goto", [1, -1, 0]], ["grid_cursor_goto", [1, 0, .int(Int64.max)]])
  #expect(screen.state.cursor == CursorPosition(grid: 1, row: 1, col: 3))
  #expect(screen.output.logs.count == 4)
}

@Test func aHighlightIdOutOfRangeIsIgnored() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.redraw(
    ["hl_attr_define", [-1, ["bold": true], [:], []]],
    ["hl_attr_define", [4_294_967_296, ["bold": true], [:], []]])
  #expect(screen.state.highlights.count == 0)
  #expect(screen.output.logs.count == 2)
}

@Test func theCursorIsForgottenWhenItsGridGoesOrShrinksPastIt() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.redraw(["grid_resize", [2, 6, 3]], ["grid_cursor_goto", [2, 2, 5]])
  try screen.redraw(["grid_resize", [2, 6, 2]])
  #expect(screen.state.cursor == nil)
  try screen.redraw(["grid_cursor_goto", [2, 0, 0]], ["grid_destroy", [2]])
  #expect(screen.state.cursor == nil)
}

// MARK: RPC-8: which failure, when an event breaks RPC-5 and a limit at once

@Test func withinOneEventInvalidDataIsFoundBeforeALimit() throws {
  // The sign of a size and the types of the parameters are examined before any limit.
  var negativeWidth = Screen()
  #expect(throws: MsgPackError.invalid) {
    try negativeWidth.redraw(["grid_resize", [1, -1, 5000]])
  }
  var negativeHeight = Screen()
  #expect(throws: MsgPackError.invalid) {
    try negativeHeight.redraw(["grid_resize", [1, 5000, -1]])
  }
  var wrongType = Screen()
  #expect(throws: MsgPackError.unexpectedType(expected: "integer")) {
    try wrongType.redraw(["grid_resize", [1, 5000, "tall"]])
  }
}

@Test func theFirstEventThatFailsDecidesAndTheOnesBeforeItHaveBeenApplied() throws {
  var limitFirst = Screen()
  #expect(throws: MsgPackError.limitExceeded("grid size")) {
    try limitFirst.redraw(
      ["grid_resize", [1, 10, 5]], ["grid_resize", [2, 5000, 10]], ["grid_resize", [3, -1, 10]])
  }
  #expect(limitFirst.state.grid(1)?.width == 10)
  #expect(limitFirst.state.grid(2) == nil)
  #expect(limitFirst.state.grid(3) == nil)

  var invalidFirst = Screen()
  #expect(throws: MsgPackError.invalid) {
    try invalidFirst.redraw(
      ["grid_resize", [1, 10, 5]], ["grid_resize", [3, -1, 10]], ["grid_resize", [2, 5000, 10]])
  }
  #expect(invalidFirst.state.grid(1)?.width == 10)
  #expect(invalidFirst.state.grid(2) == nil)
}

// MARK: RPC-8: one grid_resize that exceeds several limits

@Test func ofSeveralLimitsOneGridResizeExceedsTheFirstInOrderIsNamed() throws {
  // Grid size, then grid count, then total cells.
  let limits = UILimits(maxGridColumns: 10, maxGridRows: 10, maxTotalCells: 20, maxGrids: 1)
  var screen = Screen(limits: limits)
  try screen.redraw(["grid_resize", [1, 5, 4]])

  // A second grid, too wide, one grid too many and over the cell budget: grid size.
  #expect(throws: MsgPackError.limitExceeded("grid size")) {
    try screen.redraw(["grid_resize", [2, 11, 10]])
  }
  // Within the size, still one too many and over the budget: grid count.
  var count = Screen(limits: limits)
  try count.redraw(["grid_resize", [1, 5, 4]])
  #expect(throws: MsgPackError.limitExceeded("grid count")) {
    try count.redraw(["grid_resize", [2, 10, 10]])
  }
  // The existing grid grown: no grid is created, so only the budget is left to exceed.
  var cells = Screen(limits: limits)
  try cells.redraw(["grid_resize", [1, 5, 4]])
  #expect(throws: MsgPackError.limitExceeded("total cells")) {
    try cells.redraw(["grid_resize", [1, 10, 10]])
  }
  // And too large as well: grid size comes first for an existing grid too.
  var both = Screen(limits: limits)
  try both.redraw(["grid_resize", [1, 5, 4]])
  #expect(throws: MsgPackError.limitExceeded("grid size")) {
    try both.redraw(["grid_resize", [1, 11, 10]])
  }
}
