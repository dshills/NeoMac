import MsgPack
import NeoMacRender
import NvimUI
import Testing

// Plan decision D21: a row that a scroll moved is not built again. Each test compares
// the frame with the one a renderer that has drawn nothing before makes of the same
// state, so a row kept from an earlier place must be drawn exactly as a row built in
// the new one.

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct RowReuseTests {
  private static let columns = 10
  private static let rows = 12

  /// Twelve rows that differ from each other, with everything a row can hold: plain
  /// text, a background, bold, every kind of line under the text, a line through it,
  /// a double-width character and box drawing.
  private func scene() throws -> Model {
    var model = Model()
    try model.resize(columns: Self.columns, rows: Self.rows)
    try model.colors(foreground: 0x202020, background: 0xf8f8f8, special: 0xcc0000)
    try model.define(1, ["background": 0x204080, "foreground": 0xffffff])
    try model.define(2, ["bold": true, "italic": true])
    try model.define(3, ["undercurl": true])
    try model.define(4, ["underdouble": true, "strikethrough": true])
    try model.define(5, ["underdashed": true, "reverse": true])
    for row in 0..<Self.rows {
      try model.put("row \(row) abc", row: row, hl: row % 6)
    }
    try model.put(["日", "", "本", ""], row: 4, col: 6)
    try model.put("┌─┐█", row: 7, col: 6)
    return model
  }

  /// Draws `model`'s state on `stage` and checks it against a fresh renderer's frame.
  private func check(
    _ model: inout Model, on stage: Stage, builds expected: Int,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    let snapshot = try model.snapshot()
    let image = try stage.render(snapshot)
    #expect(stage.renderer.rowsRebuiltInLastDraw == expected, sourceLocation: sourceLocation)
    let fresh = try Stage(columns: Self.columns, rows: Self.rows)
    #expect(image == (try fresh.render(snapshot)), sourceLocation: sourceLocation)
  }

  private func scroll(
    _ model: inout Model, top: Int = 0, bottom: Int = RowReuseTests.rows, left: Int = 0,
    right: Int = RowReuseTests.columns, by count: Int
  ) throws {
    try model.redraw([
      "grid_scroll",
      [
        1, .int(Int64(top)), .int(Int64(bottom)), .int(Int64(left)), .int(Int64(right)),
        .int(Int64(count)), 0,
      ],
    ])
  }

  @Test func aScrollUpBuildsOnlyTheRowThatCameIntoView() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    try scroll(&model, by: 1)
    try model.put("new line 1", row: Self.rows - 1, hl: 3)
    try check(&model, on: stage, builds: 1)
  }

  @Test func aScrollDownBuildsOnlyTheRowsThatCameIntoView() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    try scroll(&model, by: -3)
    for row in 0..<3 { try model.put("above \(row)  ", row: row, hl: 1) }
    try check(&model, on: stage, builds: 3)
  }

  @Test func aScrollOfARegionLeavesTheRowsOutsideItAlone() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    // Rows 2..<10 move up by two; rows 8 and 9 keep their cells until they are written.
    try scroll(&model, top: 2, bottom: 10, by: 2)
    try check(&model, on: stage, builds: 0)
    try model.put("eight     ", row: 8)
    try model.put("nine      ", row: 9, hl: 4)
    try check(&model, on: stage, builds: 2)
  }

  @Test func scrollsTheRendererNeverSawApartAreFollowed() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    // Three flushes, of which only the last is drawn.
    try scroll(&model, by: 2)
    try model.put("first     ", row: 10)
    try model.put("second    ", row: 11, hl: 2)
    _ = try model.snapshot()
    try scroll(&model, by: -1)
    try model.put("on top    ", row: 0, hl: 5)
    _ = try model.snapshot()
    try scroll(&model, by: 4)
    for row in 8..<12 { try model.put("tail \(row)   ", row: row, hl: 3) }
    // What is left is rows 5 to 11 of the start, "first", and the four tail rows:
    // "on top" and "second" went out again without ever being drawn.
    try check(&model, on: stage, builds: 5)
  }

  @Test func aMovedRowThatIsThenEditedIsBuiltAgain() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    try scroll(&model, by: 1)
    try model.put("new line 1", row: Self.rows - 1)
    try model.put("X", row: 3, col: 2, hl: 1)
    try check(&model, on: stage, builds: 2)
  }

  @Test func aRowThatComesBackToItsPlaceIsNotBuiltAgain() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    // Up by one and down by one again with nothing drawn in between: the top row is
    // the only one whose cells were lost, and Neovim sends it again.
    try scroll(&model, by: 1)
    try scroll(&model, by: -1)
    try model.put("row 0 abc ", row: 0)
    try check(&model, on: stage, builds: 1)
  }

  @Test func aScrollOfPartOfTheWidthBuildsEveryRowItChanged() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    // Columns 2..<8 of every row move up by one: eleven rows hold a mixture that was
    // in no row before.
    try scroll(&model, left: 2, right: 8, by: 1)
    try check(&model, on: stage, builds: Self.rows - 1)
  }

  @Test func aNewRowThatAScrollCopiedBeforeItWasDrawnIsBuiltOnce() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    // Written and then moved in one flush: rows 10 and 11 both hold the new cells.
    try model.put("written   ", row: 11, hl: 2)
    try scroll(&model, by: 1)
    try check(&model, on: stage, builds: 1)
  }

  @Test func rowsWithTheSameCellsInTwoPlacesAreBothDrawn() throws {
    let stage = try Stage(columns: Self.columns, rows: Self.rows)
    var model = try scene()
    try check(&model, on: stage, builds: Self.rows)

    // After the scroll the last two rows hold the same cells, under one version.
    try scroll(&model, by: 1)
    try check(&model, on: stage, builds: 0)
    try scroll(&model, by: 1)
    try check(&model, on: stage, builds: 0)
  }
}
