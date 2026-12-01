import MsgPack
import NvimUI
import Testing

// The events that change the grid model, the cursor and the highlight table
// (SPEC.md GRID-1, GRID-3, GRID-4).

@Test func gridResizeCreatesABlankGridAndKeepsCellsWhenResizing() throws {
  var screen = Screen()
  try screen.redraw(["grid_resize", [1, 4, 2]])
  #expect(screen.text(row: 0) == "    ")
  #expect(screen.text(row: 1) == "    ")

  try screen.put("abcd", row: 0)
  try screen.put("efgh", row: 1)
  try screen.redraw(["grid_resize", [1, 6, 3]])
  #expect(screen.text(row: 0) == "abcd  ")
  #expect(screen.text(row: 1) == "efgh  ")
  #expect(screen.text(row: 2) == "      ")

  try screen.redraw(["grid_resize", [1, 2, 1]])
  #expect(screen.text(row: 0) == "ab")
  #expect(screen.state.grid(1)?.height == 1)
}

@Test func gridLineHonoursRepeatCountsAndInheritedHighlights() throws {
  // SPEC.md GRID-5.
  var screen = try Screen(columns: 10, rows: 2)
  // "a" with highlight 5; "b" inherits 5; "c" three times with 7; "d" inherits 7.
  try screen.redraw(["grid_line", [1, 0, 1, [["a", 5], ["b"], ["c", 7, 3], ["d"]], false]])
  #expect(screen.text(row: 0) == " abcccd   ")
  #expect(screen.highlights(row: 0) == [0, 5, 5, 7, 7, 7, 7, 0, 0, 0])

  // A repeated blank clears to the end of the line.
  try screen.redraw(["grid_line", [1, 0, 3, [[" ", 0, 7]], false]])
  #expect(screen.text(row: 0) == " ab       ")
  // The row that was not addressed is untouched.
  #expect(screen.text(row: 1) == "          ")
}

@Test func twoTuplesOfOneEventAreBothApplied() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.redraw([
    "grid_line", [1, 0, 0, [["a", 0], ["b"]], false], [1, 1, 2, [["c", 0], ["d"]], false],
  ])
  #expect(screen.text(row: 0) == "ab  ")
  #expect(screen.text(row: 1) == "  cd")
}

@Test func aDoubleWidthCharacterIsFollowedByAnEmptyCell() throws {
  var screen = try Screen(columns: 6, rows: 1)
  try screen.redraw([
    "grid_line", [1, 0, 0, [["你", 0], ["", 0], ["好", 0], [""], ["!", 0]], false],
  ])
  let cells = try #require(screen.state.grid(1)?.rows[0])
  #expect(cells.map(\.text) == ["你", "", "好", "", "!", " "])
}

@Test func cellTextOfAnyLengthIsStoredAsReceived() throws {
  var screen = try Screen(columns: 4, rows: 1)
  let accented = "e\u{0301}"
  let fourMarks = "a\u{0301}\u{0302}\u{0303}\u{0304}"
  // 31 bytes of UTF-8, and more than 31: neither is cut.
  let thirtyOneBytes = "x" + String(repeating: "\u{0301}", count: 15)
  let longer = "x" + String(repeating: "\u{0301}", count: 40)
  #expect(thirtyOneBytes.utf8.count == 31)
  #expect(longer.utf8.count == 81)
  try screen.redraw([
    "grid_line",
    [
      1, 0, 0,
      [
        [.string(accented), 0], [.string(fourMarks)], [.string(thirtyOneBytes)],
        [.string(longer)],
      ],
      false,
    ],
  ])
  let cells = try #require(screen.state.grid(1)?.rows[0])
  #expect(cells.map(\.text) == [accented, fourMarks, thirtyOneBytes, longer])
  #expect(Array(cells[3].text.utf8) == Array(longer.utf8))
}

@Test func gridClearBlanksEveryCell() throws {
  var screen = try Screen(columns: 3, rows: 2)
  try screen.redraw(["grid_line", [1, 0, 0, [["a", 4], ["b"], ["c"]], false]])
  try screen.redraw(["grid_clear", [1]])
  #expect(screen.text(row: 0) == "   ")
  #expect(screen.highlights(row: 0) == [0, 0, 0])
}

private func fiveRows() throws -> Screen {
  var screen = try Screen(columns: 4, rows: 5)
  for (row, text) in ["aaaa", "bbbb", "cccc", "dddd", "eeee"].enumerated() {
    try screen.put(text, row: row)
  }
  return screen
}

private func allRows(_ screen: Screen) -> [String] {
  (0..<(screen.state.grid(1)?.height ?? 0)).map { screen.text(row: $0) }
}

@Test func gridScrollUpMovesRowsTowardsTheTop() throws {
  var screen = try fiveRows()
  let versions = try #require(screen.state.grid(1)?.rowVersions)
  // Region rows 1..<5, scrolled up by 2. The rows scrolled in keep their old cells.
  try screen.redraw(["grid_scroll", [1, 1, 5, 0, 4, 2, 0]])
  #expect(allRows(screen) == ["aaaa", "dddd", "eeee", "dddd", "eeee"])

  // A row moved whole takes its version with it (plan decision D21).
  let after = try #require(screen.state.grid(1)?.rowVersions)
  #expect(after == [versions[0], versions[3], versions[4], versions[3], versions[4]])

  // Writing to a row scrolled into view gives that row, and no other, a new version.
  try screen.put("ffff", row: 3)
  let written = try #require(screen.state.grid(1)?.rowVersions)
  #expect(written[3] != after[3] && !versions.contains(written[3]))
  #expect(written[1] == after[1])
}

@Test func gridScrollDownMovesRowsTowardsTheBottom() throws {
  var screen = try fiveRows()
  try screen.redraw(["grid_scroll", [1, 0, 4, 0, 4, -1, 0]])
  #expect(allRows(screen) == ["aaaa", "aaaa", "bbbb", "cccc", "eeee"])
}

@Test func gridScrollOfAPartialWidthRegionLeavesTheOtherColumnsAlone() throws {
  var screen = try fiveRows()
  try screen.redraw(["grid_scroll", [1, 0, 5, 1, 3, 1, 0]])
  #expect(allRows(screen) == ["abba", "bccb", "cddc", "deed", "eeee"])

  try screen.redraw(["grid_scroll", [1, 0, 5, 1, 3, -2, 0]])
  #expect(allRows(screen) == ["abba", "bccb", "cbbc", "dccd", "edde"])
}

@Test func aRowOnlyPartOfWhichMovedGetsAVersionNoRowHadBefore() throws {
  // Plan decision D21: a version stands for a whole row's cells.
  var screen = try fiveRows()
  let versions = try #require(screen.state.grid(1)?.rowVersions)
  try screen.redraw(["grid_scroll", [1, 0, 5, 1, 3, 1, 0]])
  let after = try #require(screen.state.grid(1)?.rowVersions)
  #expect(after[4] == versions[4])
  for row in 0..<4 { #expect(!versions.contains(after[row])) }
  #expect(Set(after).count == 5)
}

@Test func gridScrollByTheWholeRegionOrMoreMovesNothing() throws {
  var screen = try fiveRows()
  try screen.redraw(["grid_scroll", [1, 0, 5, 0, 4, 5, 0]])
  try screen.redraw(["grid_scroll", [1, 0, 5, 0, 4, -9, 0]])
  try screen.redraw(["grid_scroll", [1, 0, 5, 0, 4, 0, 0]])
  #expect(allRows(screen) == ["aaaa", "bbbb", "cccc", "dddd", "eeee"])
}

@Test func anUnknownEventIsSkippedWhole() throws {
  // SPEC.md PLAT-6.
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw(
    ["some_future_event", [1, ["nested": [1, 2, 3]], "text"], [nil]],
    ["grid_line", [1, 0, 0, [["o", 0], ["k"]], false]],
    ["another_one"])
  #expect(screen.text(row: 0) == "ok  ")
}

@Test func extraTrailingParametersAreIgnored() throws {
  // SPEC.md PLAT-6.
  var screen = Screen()
  try screen.redraw(
    ["grid_resize", [1, 4, 1, "extra", 99]],
    ["grid_line", [1, 0, 0, [["a", 0, 2, "future field"], ["b"]], false, "extra", [1, 2]]],
    ["grid_cursor_goto", [1, 0, 3, "extra"]],
    ["set_title", ["title", "extra"]],
    ["flush", ["extra"]])
  #expect(screen.text(row: 0) == "aab ")
  #expect(screen.state.cursor == CursorPosition(grid: 1, row: 0, col: 3))
  #expect(screen.output.events == [.titleChanged("title")])
}

@Test func aKnownEventWithTooFewOrWrongParametersIsInvalid() throws {
  var screen = try Screen(columns: 4, rows: 1)
  #expect(throws: MsgPackError.invalid) { try screen.redraw(["grid_resize", [1, 4]]) }
  #expect(throws: MsgPackError.invalid) { try screen.redraw(["grid_line", [1, 0, 0]]) }
  #expect(throws: MsgPackError.self) { try screen.redraw(["grid_resize", [1, "wide", 4]]) }
  #expect(throws: MsgPackError.self) { try screen.redraw(["grid_line", [1, 0, 0, [[5]], false]]) }
  #expect(throws: MsgPackError.invalid) { try screen.redraw([]) }
  #expect(throws: MsgPackError.invalid) { try screen.redraw(["grid_resize", [2, -1, 4]]) }
}

@Test func theCursorFollowsGridCursorGoto() throws {
  var screen = try Screen(columns: 10, rows: 5)
  #expect(screen.state.cursor == nil)
  try screen.redraw(["grid_cursor_goto", [1, 3, 7]])
  #expect(screen.state.cursor == CursorPosition(grid: 1, row: 3, col: 7))
}

@Test func modeInfoAndModeChangeSelectTheCursorStyle() throws {
  var screen = try Screen(columns: 4, rows: 1)
  #expect(screen.state.modeName == "normal")
  try screen.redraw(
    [
      "mode_info_set",
      [
        true,
        [
          ["name": "normal", "short_name": "n", "cursor_shape": "block", "attr_id": 0],
          [
            "name": "insert", "short_name": "i", "cursor_shape": "vertical",
            "cell_percentage": 25, "blinkwait": 700, "blinkon": 400, "blinkoff": 250,
            "attr_id": 12, "mouse_shape": 0, "future_key": [1, 2],
          ],
          ["name": "replace", "cursor_shape": "horizontal", "cell_percentage": 20],
        ],
      ],
    ],
    ["mode_change", ["insert", 1]],
    ["flush", []])
  let snapshot = try #require(screen.output.snapshots.last)
  #expect(snapshot.cursorStyleEnabled)
  #expect(snapshot.modeName == "insert")
  let mode = try #require(snapshot.mode)
  #expect(mode.name == "insert")
  #expect(mode.shortName == "i")
  #expect(mode.cursorShape == .vertical)
  #expect(mode.cellPercentage == 25)
  #expect(mode.blinkWait == 700)
  #expect(mode.blinkOn == 400)
  #expect(mode.blinkOff == 250)
  #expect(mode.attrID == 12)
  #expect(screen.state.modes[2].cursorShape == .horizontal)
  #expect(screen.output.events == [.modeChanged(name: "insert", index: 1)])
}

@Test func highlightAttributesAreReadFromTheRGBMap() throws {
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw([
    "hl_attr_define",
    [
      7,
      [
        "foreground": 0xff0000, "background": 0x00ff00, "special": 0x0000ff, "bold": true,
        "italic": true, "reverse": true, "strikethrough": true, "undercurl": true,
        "blend": 30, "url": "https://example.com", "altfont": true, "future": [1],
      ],
      ["foreground": 1], [],
    ],
    [8, ["underline": true], [:], []],
    [9, ["underdouble": true], [:], []],
    [10, ["underdotted": true], [:], []],
    [11, ["underdashed": true], [:], []],
    [12, [:], [:], []],
  ])
  let seven = screen.state.highlights[7]
  #expect(seven.foreground == RGB(0xff0000))
  #expect(seven.background == RGB(0x00ff00))
  #expect(seven.special == RGB(0x0000ff))
  #expect(seven.foreground?.red == 0xff)
  #expect(seven.background?.green == 0xff)
  #expect(seven.special?.blue == 0xff)
  #expect(seven.bold && seven.italic && seven.reverse && seven.strikethrough)
  #expect(seven.underline == .curl)
  #expect(seven.blend == 30)
  #expect(seven.url == "https://example.com")
  #expect(screen.state.highlights[8].underline == .single)
  #expect(screen.state.highlights[9].underline == .double)
  #expect(screen.state.highlights[10].underline == .dotted)
  #expect(screen.state.highlights[11].underline == .dashed)
  #expect(screen.state.highlights[12] == .plain)
  // An id that was never defined, and id 0, are plain: default colours, no styles.
  #expect(screen.state.highlights[999] == .plain)
  #expect(screen.state.highlights[0].foreground == nil)
}

@Test func defaultColoursChangeWithoutTouchingCellsThatUseThem() throws {
  var screen = try Screen(columns: 3, rows: 1)
  try screen.put("abc", row: 0)
  try screen.redraw(["flush", []])
  let before = try #require(screen.output.snapshots.last)
  #expect(before.defaultColors == .initial)

  try screen.redraw(["default_colors_set", [0x112233, 0x445566, 0x778899, 7, 0]], ["flush", []])
  let after = try #require(screen.output.snapshots.last)
  #expect(after.sequence > before.sequence)
  #expect(
    after.defaultColors
      == DefaultColors(
        foreground: RGB(0x112233), background: RGB(0x445566), special: RGB(0x778899)))
  // The cells still say "default": they resolve to the new colours when drawn (GRID-6).
  #expect(after.grid(1)?.rows[0].map(\.hl) == [0, 0, 0])
  #expect(after.highlights[0].foreground == nil)
  #expect(after.grid(1)?.rowVersions == before.grid(1)?.rowVersions)
}

@Test func aSnapshotKeepsTheHighlightAttributesItWasTakenWith() throws {
  var screen = try Screen(columns: 2, rows: 1)
  try screen.redraw(
    ["hl_attr_define", [3, ["foreground": 0x111111], [:], []]],
    ["grid_line", [1, 0, 0, [["x", 3], ["y"]], false]],
    ["flush", []])
  let before = try #require(screen.output.snapshots.last)

  try screen.redraw(["hl_attr_define", [3, ["foreground": 0x222222], [:], []]], ["flush", []])
  let after = try #require(screen.output.snapshots.last)
  #expect(after.sequence > before.sequence)
  #expect(before.highlights[3].foreground == RGB(0x111111))
  #expect(after.highlights[3].foreground == RGB(0x222222))
  #expect(after.highlights.version != before.highlights.version)
  // The redefinition applies to cells that already carry the id (GRID-7).
  #expect(after.grid(1)?.rows[0].map(\.hl) == [3, 3])
}

@Test func aSnapshotKeepsTheCellsItWasTakenWith() throws {
  var screen = try Screen(columns: 3, rows: 2)
  try screen.put("abc", row: 0)
  try screen.redraw(["flush", []])
  let before = try #require(screen.output.snapshots.last)

  try screen.put("xyz", row: 0)
  try screen.redraw(["grid_scroll", [1, 0, 2, 0, 3, -1, 0]], ["flush", []])
  let after = try #require(screen.output.snapshots.last)
  #expect(before.grid(1)?.rows[0].map(\.text).joined() == "abc")
  #expect(before.grid(1)?.rows[1].map(\.text).joined() == "   ")
  #expect(after.grid(1)?.rows[1].map(\.text).joined() == "xyz")
}

@Test func aGridCreatedAgainUnderTheSameIdIsADifferentIncarnation() throws {
  var screen = Screen()
  try screen.redraw(["grid_resize", [2, 4, 1]])
  let first = try #require(screen.state.grid(2)?.incarnation)
  try screen.redraw(["grid_destroy", [2]], ["grid_resize", [2, 4, 1]])
  let second = try #require(screen.state.grid(2)?.incarnation)
  #expect(second != first)

  // Destroying one grid leaves the others reachable.
  try screen.redraw(
    ["grid_resize", [3, 2, 1]], ["grid_resize", [4, 3, 1]], ["grid_destroy", [2]])
  #expect(screen.state.grid(2) == nil)
  #expect(screen.state.grid(3)?.width == 2)
  #expect(screen.state.grid(4)?.width == 3)
  #expect(screen.state.grids.count == 2)
}

@Test func rowVersionsChangeOnlyForRowsWhoseCellsChange() throws {
  var screen = try Screen(columns: 3, rows: 2)
  let initial = try #require(screen.state.grid(1)?.rowVersions)
  try screen.put("abc", row: 1)
  let afterWrite = try #require(screen.state.grid(1)?.rowVersions)
  #expect(afterWrite[0] == initial[0])
  #expect(afterWrite[1] != initial[1])

  // Writing the same cells again changes nothing.
  try screen.put("abc", row: 1)
  #expect(screen.state.grid(1)?.rowVersions == afterWrite)

  let sizeVersion = try #require(screen.state.grid(1)?.sizeVersion)
  try screen.redraw(["grid_resize", [1, 5, 2]])
  #expect(screen.state.grid(1)?.sizeVersion != sizeVersion)
  // A resize to the size the grid already has is not a change.
  let resized = try #require(screen.state.grid(1)?.sizeVersion)
  try screen.redraw(["grid_resize", [1, 5, 2]])
  #expect(screen.state.grid(1)?.sizeVersion == resized)
}

// MARK: RPC-9: cursor values the protocol does not allow

@Test func cursorValuesTheProtocolDoesNotAllowAreBroughtIntoRange() throws {
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw(
    [
      "mode_info_set",
      [
        true,
        [
          ["name": "a", "cursor_shape": "triangle", "cell_percentage": 25],
          ["name": "b", "cursor_shape": "vertical", "cell_percentage": -40],
          ["name": "c", "cursor_shape": "horizontal", "cell_percentage": 250],
          ["name": "d", "blinkwait": -700, "blinkon": 400, "blinkoff": 250],
          ["name": "e", "blinkwait": 700, "blinkon": -1, "blinkoff": -1],
        ],
      ],
    ],
    ["mode_change", ["e", -3]],
    ["flush", []])
  let modes = screen.state.modes
  // A shape that is none of the three is a block.
  #expect(modes[0].cursorShape == .block)
  // A percentage is never below 0 or above 100 once read; drawing takes 0 as 1.
  #expect(modes[1].cellPercentage == 0)
  #expect(modes[2].cellPercentage == 100)
  // A negative time is 0, which turns blinking off.
  #expect(modes[3].blinkWait == 0)
  #expect(modes[3].blinkOn == 400)
  #expect(modes[4].blinkOn == 0)
  #expect(modes[4].blinkOff == 0)
  // A negative mode index has no entry: the cursor of REND-9, and nothing is thrown.
  let snapshot = try #require(screen.output.snapshots.last)
  #expect(snapshot.mode == nil)
  #expect(snapshot.modeName == "e")
}

// MARK: REND-3: one underline style to a highlight

/// One `hl_attr_define` batch as it stands on the wire, with the attribute map's keys in
/// the order given: a map written as a value has no order of its own.
private func defineHighlight(_ id: UInt8, _ attributes: [(String, Bool)]) -> [UInt8] {
  // The one-byte headers hold a string of up to 31 bytes and a map of up to 15 pairs.
  precondition(attributes.count < 16 && attributes.allSatisfy { $0.0.utf8.count < 32 })
  func string(_ text: String) -> [UInt8] { [0xa0 | UInt8(text.utf8.count)] + Array(text.utf8) }
  var bytes: [UInt8] = [0x92] + string("hl_attr_define") + [0x94, id]
  bytes.append(0x80 | UInt8(attributes.count))
  for (key, value) in attributes { bytes += string(key) + [value ? 0xc3 : 0xc2] }
  return bytes + [0x80, 0x90]
}

@Test func ofSeveralUnderlineStylesOnOneHighlightTheLastOneGivenAsTrueIsTheStyle() throws {
  var screen = Screen()
  // Neovim gives at most one. Given several, the last that is true counts, and one given
  // as false changes nothing wherever it stands.
  let batches = [
    defineHighlight(1, [("underline", true), ("undercurl", true)]),
    defineHighlight(2, [("undercurl", true), ("underline", true)]),
    defineHighlight(
      3,
      [
        ("underdouble", true), ("underdotted", true), ("underdashed", true),
        ("underline", false), ("undercurl", false),
      ]),
    defineHighlight(4, [("underdashed", false), ("underdotted", false)]),
    defineHighlight(5, [("underdotted", true), ("underdouble", true), ("bold", true)]),
  ]
  var reader = MsgPackReader([0x90 | UInt8(batches.count)] + batches.joined())
  try RedrawParser.parse(&reader, into: &screen.state)
  #expect(screen.state.highlights[1].underline == UnderlineStyle.curl)
  #expect(screen.state.highlights[2].underline == UnderlineStyle.single)
  #expect(screen.state.highlights[3].underline == UnderlineStyle.dashed)
  #expect(screen.state.highlights[4].underline == UnderlineStyle.none)
  #expect(screen.state.highlights[5].underline == UnderlineStyle.double)
  #expect(screen.state.highlights[5].bold)
}
