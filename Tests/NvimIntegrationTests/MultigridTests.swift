import Foundation
import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

// TEST-2 with multigrid on: every window has its own grid, and what NeoMac composes from
// them in Neovim's order must equal Neovim's own screen in every cell (GRID-8, GRID-9).

@Test(.timeLimit(.minutes(1)))
func multigridSplitsComposeToNeovimsScreen() async throws {
  let nvim = try await AttachedNvim.start(multigrid: true)
  let lines = MsgPackValue.array((1...50).map { .string("line \($0) of the buffer") })
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  var result = try await ScreenCompare.expectMatch(nvim, "one window")
  // The window has a grid of its own, placed on the screen.
  #expect(result.frame.grids.count >= 2)
  #expect(result.frame.layouts.values.contains { $0.kind == .window })
  #expect(result.text(row: 0).hasPrefix("line 1 of the buffer"))

  try await nvim.command("split")
  try await ScreenCompare.expectMatch(nvim, "after :split")
  try await nvim.command("vsplit")
  result = try await ScreenCompare.expectMatch(nvim, "after :vsplit")
  #expect(result.frame.layouts.values.filter { $0.kind == .window && !$0.isHidden }.count == 3)

  try await nvim.input("<C-w>jG")
  try await ScreenCompare.expectMatch(nvim, "moving in another window")
  try await nvim.input("<C-f><C-b><C-e><C-e>")
  try await ScreenCompare.expectMatch(nvim, "scrolling in a split")

  // :only closes the other windows; their grids must go from the screen (GRID-9).
  try await nvim.command("only")
  result = try await ScreenCompare.expectMatch(nvim, "after :only")
  #expect(result.frame.layouts.values.filter { $0.kind == .window && !$0.isHidden }.count == 1)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aFloatingWindowIsComposedOverTheSplitsBeneathIt() async throws {
  let nvim = try await AttachedNvim.start(multigrid: true)
  let lines = MsgPackValue.array((1...40).map { .string(String(repeating: "\($0) ", count: 30)) })
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  try await nvim.command("vsplit")
  try await ScreenCompare.expectMatch(nvim, "two splits")

  // A float across the boundary between the two splits.
  let open = """
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "FLOAT ONE", "second line", "third" })
    return vim.api.nvim_open_win(buf, false, {
      relative = "editor", row = 3, col = 30, width = 24, height = 3, border = "single",
    })
    """
  try await nvim.request("nvim_exec_lua", [.string(open), []])
  let result = try await ScreenCompare.expectMatch(nvim, "a float over two splits")
  #expect(result.frame.layouts.values.contains { $0.kind == .float })
  // The float's text is what shows where it sits; the border is drawn round it.
  #expect(result.text(row: 4).contains("FLOAT ONE"))
  #expect(result.text(row: 3).contains("┌"))

  // The cell under the float is the float's, and elsewhere the window's.
  let inFloat = try #require(Compositor.hit(result.frame, row: 4, col: 32))
  #expect(result.frame.layouts[inFloat.grid]?.kind == .float)
  let outside = try #require(Compositor.hit(result.frame, row: 10, col: 5))
  #expect(result.frame.layouts[outside.grid]?.kind == .window)
  #expect(outside.row == 10)

  // Typing in a window behind the float does not disturb the composition.
  try await nvim.input("ggIedited <Esc>")
  try await ScreenCompare.expectMatch(nvim, "editing behind the float")
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func overlappingFloatsAreStackedByTheirOrder() async throws {
  let nvim = try await AttachedNvim.start(multigrid: true)
  let open = """
    local function float(text, row, col, zindex)
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text, text, text, text })
      return vim.api.nvim_open_win(buf, false, {
        relative = "editor", row = row, col = col, width = 20, height = 4, zindex = zindex,
      })
    end
    vim.g.low = float("LOWLOWLOWLOWLOWLOWLO", 2, 5, 40)
    vim.g.high = float("HIGHHIGHHIGHHIGHHIGH", 4, 12, 60)
    """
  try await nvim.request("nvim_exec_lua", [.string(open), []])
  var result = try await ScreenCompare.expectMatch(nvim, "two overlapping floats")
  // Where they overlap, the one with the higher zindex shows.
  #expect(result.text(row: 4).contains("HIGH"))
  let overlap = try #require(Compositor.hit(result.frame, row: 4, col: 14))
  let lowOnly = try #require(Compositor.hit(result.frame, row: 3, col: 14))
  #expect(overlap.grid != lowOnly.grid)
  #expect("HIGH".contains(Compositor.composedText(result.frame, row: 4, col: 14) ?? "?"))
  #expect("LOW".contains(Compositor.composedText(result.frame, row: 3, col: 14) ?? "?"))

  // Raise the lower one above the other: the order on screen follows.
  try await nvim.request(
    "nvim_exec_lua", ["vim.api.nvim_win_set_config(vim.g.low, { zindex = 80 })", []])
  result = try await ScreenCompare.expectMatch(nvim, "after changing zindex")
  #expect(Compositor.hit(result.frame, row: 4, col: 14)?.grid == lowOnly.grid)
  #expect("LOW".contains(Compositor.composedText(result.frame, row: 4, col: 14) ?? "?"))

  // Hide one, then close the other.
  try await nvim.request(
    "nvim_exec_lua", ["vim.api.nvim_win_set_config(vim.g.high, { hide = true })", []])
  try await ScreenCompare.expectMatch(nvim, "one float hidden")
  try await nvim.request("nvim_exec_lua", ["vim.api.nvim_win_close(vim.g.low, true)", []])
  result = try await ScreenCompare.expectMatch(nvim, "one float closed")
  #expect(!result.text(row: 3).contains("LOW"))
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aMultiLineMessageScrollsTheMessageGridOverTheWindows() async throws {
  let nvim = try await AttachedNvim.start(multigrid: true)
  let lines = MsgPackValue.array((1...40).map { .string("buffer line \($0)") })
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  try await ScreenCompare.expectMatch(nvim, "before the message")

  // A message of several lines pushes the message area up over the window and waits at
  // the "Press ENTER" prompt. It is typed, not requested: a request would not be answered
  // until the prompt is dismissed.
  nvim.session.rpc.send(
    "nvim_input", [":echo \"one\\ntwo\\nthree\\nfour\\nfive\"<CR>"])
  let deadline = ContinuousClock.now + .seconds(10)
  var waiting = false
  while !waiting && ContinuousClock.now < deadline {
    let mode = try await nvim.session.rpc.request("nvim_get_mode", [], timeout: .seconds(5))
    waiting = mode["mode"] == "r"
    if !waiting { try await Task.sleep(for: .milliseconds(5)) }
  }
  #expect(waiting)

  let frame = try #require(nvim.session.takeSnapshot())
  let message = try #require(frame.layouts.first { $0.value.kind == .message })
  // The message grid has moved up from the last row to make room.
  #expect(message.value.row < 23)
  let rows = (0..<24).map { row in
    (0..<80).map { Compositor.composedText(frame, row: row, col: $0) ?? "" }.joined()
  }
  #expect(rows.contains { $0.hasPrefix("one") })
  #expect(rows.contains { $0.hasPrefix("five") })
  #expect(rows.contains { $0.contains("Press ENTER") })
  #expect(rows[0].hasPrefix("buffer line 1"))
  // Neovim sends the message grid as tall as the screen, so placed anywhere below the top
  // row it reaches past the bottom of the screen. Those rows are no part of what is shown
  // (GRID-8), and a point there is over no grid.
  let messageGrid = try #require(frame.grid(message.key))
  #expect(messageGrid.height == 24)
  #expect(message.value.row + messageGrid.height > 24)
  #expect(Compositor.hit(frame, row: 24, col: 0) == nil)

  // Dismissing it puts the window back.
  nvim.session.rpc.send("nvim_input", ["<CR>"])
  let result = try await ScreenCompare.expectMatch(nvim, "after dismissing the message")
  #expect(result.text(row: 20).hasPrefix("buffer line 21"))
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func withMultigridOffThereIsOneGridAndNoWindowEvents() async throws {
  let nvim = try await AttachedNvim.start(multigrid: false)
  try await nvim.command("vsplit")
  let result = try await ScreenCompare.expectMatch(nvim, "splits on one grid")
  #expect(result.frame.grids.map(\.id) == [1])
  #expect(result.frame.layouts.isEmpty)
  #expect(result.frame.scrollback.isEmpty)
  #expect(await nvim.quit() == .exited(code: 0))
}

// MOUSE-3: a press whose grid goes before the button is released. The release is still
// sent, to the grid of the press at row 0, column 0. Neovim must take it without an
// error, and the mouse must go on working afterwards.
@Test(.timeLimit(.minutes(1)))
func aReleaseSentToAGridThatHasGoneIsTakenAndTheMouseStillWorks() async throws {
  let nvim = try await AttachedNvim.start(multigrid: true)
  let lines = MsgPackValue.array((1...40).map { .string("line \($0) of the buffer") })
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  try await nvim.command("set mouse=a")
  let open = """
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "FLOAT", "second line" })
    return vim.api.nvim_open_win(buf, false, {
      relative = "editor", row = 3, col = 30, width = 24, height = 2,
    })
    """
  let float = try await nvim.request("nvim_exec_lua", [.string(open), []])
  var result = try await ScreenCompare.expectMatch(nvim, "a float")
  let floatGrid = try #require(
    result.frame.layouts.first { $0.value.kind == .float && !$0.value.isHidden }?.key)
  let windowGrid = try #require(
    result.frame.layouts.first { $0.value.kind == .window && !$0.value.isHidden }?.key)

  // Press in the float, then the float is closed with the button still down.
  try await nvim.request(
    "nvim_input_mouse", ["left", "press", "", .int(Int64(floatGrid)), 0, 0])
  try await nvim.request("nvim_win_close", [float, true])
  result = try await ScreenCompare.expectMatch(nvim, "the float closed")
  #expect(result.frame.grid(floatGrid) == nil)

  // The release, as NeoMac sends it: the grid of the press, row 0, column 0.
  try await nvim.request(
    "nvim_input_mouse", ["left", "release", "", .int(Int64(floatGrid)), 0, 0])
  try await ScreenCompare.expectMatch(nvim, "after the release")

  // A click in the window that is left moves the cursor to that cell.
  try await nvim.request(
    "nvim_input_mouse", ["left", "press", "", .int(Int64(windowGrid)), 5, 3])
  try await nvim.request(
    "nvim_input_mouse", ["left", "release", "", .int(Int64(windowGrid)), 5, 3])
  let cursor = try await nvim.request("nvim_win_get_cursor", [0])
  #expect(cursor == [6, 3])
  let mode = try await nvim.request("nvim_get_mode", [])
  #expect(mode["mode"] == "n")
  #expect(await nvim.quit() == .exited(code: 0))
}
