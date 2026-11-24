import MsgPack
import NvimUI
import Testing

// What reaches the rest of the app, and when: frames only at a flush that changed something
// visible (SPEC.md RPC-6, REND-12), discrete events in order (plan decision A3b).

@Test func nothingIsPublishedBetweenFlushes() throws {
  var screen = Screen()
  try screen.redraw(["grid_resize", [1, 4, 2]], ["grid_line", [1, 0, 0, [["a", 0]], false]])
  try screen.redraw(["grid_cursor_goto", [1, 0, 1]], ["default_colors_set", [1, 2, 3, 0, 0]])
  try screen.redraw(["set_title", ["t"]], ["bell", []], ["mode_change", ["insert", 1]])
  #expect(screen.output.snapshots.isEmpty)
  #expect(screen.output.events.isEmpty)

  try screen.redraw(["flush", []])
  #expect(screen.output.snapshots.count == 1)
  #expect(screen.output.snapshots[0].sequence == 1)
  #expect(screen.output.snapshots[0].generation == 1)
  #expect(
    screen.output.events == [.titleChanged("t"), .bell, .modeChanged(name: "insert", index: 1)])
}

@Test func aFlushWithNoVisibleChangePublishesNothing() throws {
  var screen = try Screen(columns: 4, rows: 2)
  try screen.put("abcd", row: 0)
  try screen.redraw(["grid_cursor_goto", [1, 0, 0]], ["flush", []])
  screen.output.snapshots.removeAll()

  // Nothing at all.
  try screen.redraw(["flush", []])
  // The same cells, the same cursor position, the same colours, the same mode again.
  try screen.put("abcd", row: 0)
  try screen.redraw(
    ["grid_cursor_goto", [1, 0, 0]], ["default_colors_set", [0x000000, 0xffffff, 0x000000, 0, 0]],
    ["mode_change", ["normal", 0]], ["busy_stop", []], ["flush", []])
  // Discrete events alone: they are released, but they are not a frame.
  try screen.redraw(["set_title", ["t"]], ["bell", []], ["mouse_on", []], ["flush", []])
  // A highlight id that no cell on screen carries is defined, then redefined.
  try screen.redraw(["hl_attr_define", [50, ["bold": true], [:], []]], ["flush", []])
  try screen.redraw(["hl_attr_define", [50, ["italic": true], [:], []]], ["flush", []])
  #expect(screen.output.snapshots.isEmpty)
  #expect(screen.output.events == [.titleChanged("t"), .bell, .mouseEnabledChanged(true)])
  // Every flush is counted, published or not.
  #expect(screen.state.flushSequence == 7)
}

@Test func eachKindOfVisibleChangePublishes() throws {
  var screen = try Screen(columns: 4, rows: 2)
  func published(_ batches: MsgPackValue...) throws -> Bool {
    screen.output.snapshots.removeAll()
    for batch in batches { try screen.redraw(batch) }
    try screen.redraw(["flush", []])
    return !screen.output.snapshots.isEmpty
  }
  #expect(try published(["grid_line", [1, 0, 0, [["a", 4]], false]]))
  #expect(try published(["grid_cursor_goto", [1, 1, 1]]))
  #expect(try published(["mode_change", ["insert", 1]]))
  #expect(try published(["busy_start", []]))
  #expect(try published(["busy_stop", []]))
  #expect(try published(["default_colors_set", [1, 2, 3, 0, 0]]))
  #expect(try published(["mode_info_set", [true, [["name": "normal"]]]]))
  #expect(try published(["grid_scroll", [1, 0, 2, 0, 4, 1, 0]]))
  // The scroll left the grid blank, so clearing it now changes nothing.
  #expect(try !published(["grid_clear", [1]]))
  #expect(try published(["grid_line", [1, 1, 0, [["b", 0]], false]]))
  #expect(try published(["grid_clear", [1]]))
  #expect(try published(["grid_resize", [1, 5, 2]]))
  #expect(try published(["grid_resize", [2, 3, 1]]))
  #expect(try published(["grid_destroy", [2]]))
  // Highlight 4 is carried by no cell now (the grid was cleared), so defining it is not
  // visible; once a cell carries it, redefining it is.
  #expect(try !published(["hl_attr_define", [4, ["bold": true], [:], []]]))
  #expect(try published(["grid_line", [1, 0, 0, [["a", 4]], false]]))
  #expect(try published(["hl_attr_define", [4, ["italic": true], [:], []]]))
  // Redefining it to the attributes it already has is not a change.
  #expect(try !published(["hl_attr_define", [4, ["italic": true], [:], []]]))
}

@Test func changesToAHiddenGridPublishNothingButLayoutChangesDo() throws {
  var screen = try Screen(columns: 10, rows: 5)
  try screen.redraw(
    ["grid_resize", [2, 4, 2]],
    ["win_float_pos", [2, nil, "NW", 1, 1.0, 1.0, true, 50, 1, 1, 1]],
    ["hl_attr_define", [6, ["bold": true], [:], []]],
    ["grid_line", [2, 0, 0, [["f", 6]], false]],
    ["flush", []])
  func published(_ batches: MsgPackValue...) throws -> Bool {
    screen.output.snapshots.removeAll()
    for batch in batches { try screen.redraw(batch) }
    try screen.redraw(["flush", []])
    return !screen.output.snapshots.isEmpty
  }

  // A flush whose only event moves a float, changes its composition order, or hides it.
  #expect(try published(["win_float_pos", [2, nil, "NW", 1, 2.0, 3.0, true, 50, 1, 2, 3]]))
  #expect(screen.state.layouts[2]?.row == 2)
  #expect(screen.state.layouts[2]?.col == 3)
  #expect(try published(["win_float_pos", [2, nil, "NW", 1, 2.0, 3.0, true, 50, 2, 2, 3]]))
  #expect(screen.state.layouts[2]?.compindex == 2)
  // The same position again is not a change.
  #expect(try !published(["win_float_pos", [2, nil, "NW", 1, 2.0, 3.0, true, 50, 2, 2, 3]]))
  #expect(try published(["win_hide", [2]]))
  #expect(screen.state.layouts[2]?.isHidden == true)

  // While it is hidden, nothing that happens only to it is visible.
  #expect(try !published(["grid_line", [2, 1, 0, [["x", 6], ["y"]], false]]))
  #expect(try !published(["grid_clear", [2]]))
  #expect(try !published(["grid_line", [2, 0, 0, [["z", 6]], false]]))
  #expect(try !published(["grid_scroll", [2, 0, 2, 0, 4, -1, 0]]))
  #expect(try !published(["hl_attr_define", [6, ["italic": true], [:], []]]))
  #expect(try !published(["win_hide", [2]]))

  // Showing it again is.
  #expect(try published(["win_float_pos", [2, nil, "NW", 1, 2.0, 3.0, true, 50, 2, 2, 3]]))
  #expect(screen.state.layouts[2]?.isHidden == false)
  #expect(try published(["hl_attr_define", [6, ["bold": true], [:], []]]))

  // Other layout events.
  #expect(try published(["win_pos", [2, nil, 0, 5, 4, 2]]))
  #expect(screen.state.layouts[2]?.kind == .window)
  #expect(screen.state.layouts[2]?.width == 4)
  #expect(try published(["msg_set_pos", [2, 3, false, "", 200, 4]]))
  #expect(screen.state.layouts[2]?.kind == .message)
  #expect(screen.state.layouts[2]?.row == 3)
  #expect(try published(["win_close", [2]]))
  #expect(screen.state.grid(2) == nil)
  #expect(screen.state.layouts[2] == nil)
}

@Test func stagedEventsAreReleasedInTheOrderTheyWereReceived() throws {
  var screen = try Screen(columns: 4, rows: 1)
  // A change to normal and back to insert inside one flush must both be seen: the first
  // discards marked text under IME-6.
  try screen.redraw(
    ["mode_change", ["insert", 1]], ["bell", []], ["mode_change", ["normal", 0]],
    ["bell", []], ["bell", []], ["mode_change", ["insert", 1]], ["flush", []])
  #expect(
    screen.output.events == [
      .modeChanged(name: "insert", index: 1), .bell,
      .modeChanged(name: "normal", index: 0), .bell, .bell,
      .modeChanged(name: "insert", index: 1),
    ])
}

@Test func onlyTwoReductionsAreApplied() throws {
  var screen = try Screen(columns: 4, rows: 1)
  // A change to the mode that is already current is dropped; every bell is kept.
  try screen.redraw(
    ["mode_change", ["normal", 0]], ["bell", []], ["mode_change", ["normal", 0]], ["bell", []],
    ["flush", []])
  #expect(screen.output.events == [.bell, .bell])
  screen.output.events.removeAll()

  // A later title replaces an earlier one where the earlier one stood.
  try screen.redraw(
    ["set_title", ["first"]], ["bell", []], ["set_title", ["second"]], ["mouse_off", []],
    ["set_title", ["third"]], ["flush", []])
  #expect(screen.output.events == [.titleChanged("third"), .bell, .mouseEnabledChanged(false)])
  screen.output.events.removeAll()

  // Mouse events are not reduced.
  try screen.redraw(["mouse_on", []], ["mouse_on", []], ["mouse_off", []], ["flush", []])
  #expect(
    screen.output.events == [
      .mouseEnabledChanged(true), .mouseEnabledChanged(true), .mouseEnabledChanged(false),
    ])
}

@Test func everyOptionEventIsKeptInOrderAndOtherOptionsAreIgnored() throws {
  // SPEC.md GRID-12; the events themselves are among those of GRID-1.
  var screen = try Screen(columns: 4, rows: 1)
  // Each guifont value has its own effect: FONT-3 needs a message for each unavailable one.
  try screen.redraw(
    [
      "option_set", ["guifont", "NoSuchFont"], ["linespace", 2], ["pumblend", 10],
      ["guifont", "Menlo:h14"], ["ext_multigrid", false], ["linespace", "not a number"],
    ],
    ["flush", []])
  #expect(
    screen.output.events == [
      .optionChanged(.guifont("NoSuchFont")), .optionChanged(.linespace(2)),
      .optionChanged(.guifont("Menlo:h14")),
    ])
}

@Test func restartAndConnectDoNotWaitForAFlush() throws {
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw(["set_title", ["staged"]], ["connect", ["/tmp/other.sock"]])
  #expect(screen.output.events == [.connect(address: "/tmp/other.sock")])
  try screen.redraw(["restart", ["127.0.0.1:7777"]])
  #expect(
    screen.output.events == [
      .connect(address: "/tmp/other.sock"), .restart(address: "127.0.0.1:7777"),
    ])
}

@Test func eventsStagedForAFlushThatNeverComesAreDiscarded() throws {
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw(
    ["set_title", ["never shown"]], ["bell", []], ["mode_change", ["insert", 1]])
  screen.state.discardUnflushed()
  try screen.redraw(["flush", []])
  #expect(screen.output.events.isEmpty)
}

@Test func busyHidesTheCursorInTheSnapshot() throws {
  var screen = try Screen(columns: 4, rows: 1)
  try screen.redraw(["busy_start", []], ["flush", []])
  #expect(screen.output.snapshots.last?.isBusy == true)
  try screen.redraw(["busy_stop", []], ["flush", []])
  #expect(screen.output.snapshots.last?.isBusy == false)
}
