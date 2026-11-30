import Foundation
import KeyInput
import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

// TEST-2: scripted scenarios against a real Neovim, each ending with NeoMac's grid equal to
// Neovim's own screen in every cell. Sessions attach at 80 x 24 with --clean.

@Test(.timeLimit(.minutes(1)))
func attachingReportsTheServerAndProducesAScreen() async throws {
  let nvim = try await AttachedNvim.start()
  #expect(nvim.info.version.apiLevel >= NvimVersion.minimumAPILevel)
  #expect(nvim.info.version.description == String(try VendoredNvim.pinnedVersion().dropFirst()))
  #expect(nvim.info.channel > 0)

  let result = try await ScreenCompare.expectMatch(nvim, "after attach")
  #expect(result.columns == 80)
  #expect(result.rows == 24)
  #expect(result.frame.generation == 1)
  #expect(result.frame.cursor == CursorPosition(grid: 1, row: 0, col: 0))
  // An empty buffer shows "~" on the lines past its end.
  #expect(result.text(row: 1).hasPrefix("~"))
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aBlockCursorComesWithACellPercentageOfZero() async throws {
  // Why RPC-9 brings a percentage below 1 into range without logging it: for a block,
  // which is what normal mode has by default, 0 is what Neovim sends.
  let nvim = try await AttachedNvim.start()
  let result = try await ScreenCompare.expectMatch(nvim, "after attach")
  let mode = try #require(result.frame.mode)
  #expect(mode.cursorShape == .block)
  #expect(mode.cellPercentage == 0)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func typingText() async throws {
  let nvim = try await AttachedNvim.start()
  try await nvim.input("ihello world<Esc>")
  var result = try await ScreenCompare.expectMatch(nvim, "one line")
  #expect(result.text(row: 0).hasPrefix("hello world "))
  #expect(result.frame.cursor == CursorPosition(grid: 1, row: 0, col: 10))

  try await nvim.input("osecond line<CR>third<Esc>")
  result = try await ScreenCompare.expectMatch(nvim, "three lines")
  #expect(result.text(row: 1).hasPrefix("second line "))
  #expect(result.text(row: 2).hasPrefix("third "))

  // Insert mode shows in the message area and changes the mode.
  try await nvim.input("A")
  result = try await ScreenCompare.expectMatch(nvim, "insert mode")
  #expect(result.text(row: 23).hasPrefix("-- INSERT --"))
  #expect(result.frame.modeName == "insert")
  #expect(result.frame.mode?.cursorShape == .vertical)
  try await nvim.input("<Esc>ddx")
  try await ScreenCompare.expectMatch(nvim, "after deleting")
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func scrollingA500LineBuffer() async throws {
  let nvim = try await AttachedNvim.start()
  let lines = MsgPackValue.array((1...500).map { .string("line number \($0)") })
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  var result = try await ScreenCompare.expectMatch(nvim, "buffer loaded")
  #expect(result.text(row: 0).hasPrefix("line number 1 "))

  for keys in [
    "<C-e>", "<C-e><C-e><C-e>", "<C-y>", "<C-f>", "<C-f>", "<C-b>", "G", "gg", "250G", "zt",
  ] {
    try await nvim.input(keys)
    result = try await ScreenCompare.expectMatch(nvim, "after \(keys)")
  }
  // 250G then zt puts line 250 on the first row.
  #expect(result.text(row: 0).hasPrefix("line number 250 "))
  try await nvim.input("G")
  result = try await ScreenCompare.expectMatch(nvim, "at the end")
  // Row 22 is the status line and row 23 the command line, so the last text row is 21.
  #expect(result.text(row: 21).hasPrefix("line number 500 "))
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func windowSplits() async throws {
  let nvim = try await AttachedNvim.start()
  try await nvim.input("ione<CR>two<CR>three<Esc>")
  try await nvim.command("split")
  try await ScreenCompare.expectMatch(nvim, "after :split")
  try await nvim.command("vsplit")
  var result = try await ScreenCompare.expectMatch(nvim, "after :vsplit")
  // The vertical separator and a status line are on screen.
  #expect(result.text(row: 0).contains("│"))
  try await nvim.input("<C-w>jGoin the lower window<Esc>")
  try await ScreenCompare.expectMatch(nvim, "typing in another window")
  try await nvim.command("only")
  result = try await ScreenCompare.expectMatch(nvim, "after :only")
  #expect(!result.text(row: 0).contains("│"))
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func doubleWidthCharacters() async throws {
  let nvim = try await AttachedNvim.start()
  let lines: MsgPackValue = ["你好 world", "emoji 😀 here 👍 done", "ｆｕｌｌ width"]
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  let result = try await ScreenCompare.expectMatch(nvim, "wide characters")
  let first = try #require(result.frame.grid(1)?.rows[0])
  // A wide character takes two cells, the second of them empty (GRID-4).
  #expect(first.prefix(6).map(\.text) == ["你", "", "好", "", " ", "w"])
  let second = try #require(result.frame.grid(1)?.rows[1])
  #expect(second[6].text == "😀")
  #expect(second[7].text == "")

  // Moving over and editing around wide characters keeps the grid right.
  try await nvim.input("llix<Esc>jA!<Esc>")
  try await ScreenCompare.expectMatch(nvim, "editing around wide characters")
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func combiningCharacters() async throws {
  let nvim = try await AttachedNvim.start()
  let accented = "e\u{0301}"
  let fourMarks = "a\u{0301}\u{0302}\u{0303}\u{0304}"
  let lines: MsgPackValue = [.string("x\(accented)y"), .string("x\(fourMarks)y")]
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  let result = try await ScreenCompare.expectMatch(nvim, "combining characters")
  // The marks stay in the cell of the character they combine with (GRID-3).
  #expect(result.frame.grid(1)?.rows[0].prefix(3).map(\.text) == ["x", accented, "y"])
  #expect(result.frame.grid(1)?.rows[1].prefix(3).map(\.text) == ["x", fourMarks, "y"])
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aLinkGivesItsCellsAHighlightWithItsURL() async throws {
  // REND-16: what a Command-click goes by. The pinned Neovim reports the URL of an
  // extmark in the highlight of the cells it covers, and in no other cell's.
  let nvim = try await AttachedNvim.start()
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, [.string("see the link here")]])
  let namespace = try await nvim.request("nvim_create_namespace", ["neomac-test"])
  let link = "https://example.com/a?b=c"
  let options: MsgPackValue = ["end_col": 12, "url": .string(link)]
  _ = try await nvim.request("nvim_buf_set_extmark", [0, namespace, 0, 8, options])
  let result = try await ScreenCompare.expectMatch(nvim, "a link")
  let frame = result.frame
  let urls = (frame.grid(1)?.rows[0].prefix(17) ?? []).map { frame.highlights[$0.hl].url }
  #expect(urls == (0..<17).map { (8..<12).contains($0) ? link : nil })
  #expect(ClickableURL.click(on: urls[8]) == .open(URL(string: link)!))
  #expect(ClickableURL.click(on: urls[0]) == .sendToNeovim)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func resizing() async throws {
  let nvim = try await AttachedNvim.start()
  let lines = MsgPackValue.array((1...60).map { .string(String(repeating: "\($0) ", count: 40)) })
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, lines])
  try await ScreenCompare.expectMatch(nvim, "before resizing")

  try await nvim.request("nvim_ui_try_resize", [100, 30])
  var result = try await ScreenCompare.expectMatch(nvim, "100 x 30")
  #expect(result.columns == 100)
  #expect(result.rows == 30)

  try await nvim.request("nvim_ui_try_resize", [40, 10])
  result = try await ScreenCompare.expectMatch(nvim, "40 x 10")
  #expect(result.columns == 40)
  #expect(result.rows == 10)

  try await nvim.input("<C-f>")
  try await ScreenCompare.expectMatch(nvim, "scrolling after a resize")
  #expect(await nvim.quit() == .exited(code: 0))
}

// MARK: - Attach behaviour

/// Writes a Lua configuration file for one test and returns its path.
private func temporaryConfig(_ lua: String) throws -> String {
  let path = NSTemporaryDirectory() + "neomac-test-\(UUID().uuidString).lua"
  try lua.write(toFile: path, atomically: true, encoding: .utf8)
  return path
}

@Test(.timeLimit(.minutes(1)))
func inputIsAcceptedWhileTheConfigurationIsStillLoading() async throws {
  // SPEC.md RPC-4 as well: the keys go out while the attach request is unanswered.
  // The configuration stops at a prompt: Neovim cannot finish starting until it is answered.
  let config = try temporaryConfig(#"vim.g.neomac_test_answer = vim.fn.input("ready? ")"#)
  defer { try? FileManager.default.removeItem(atPath: config) }

  let sent = Locked(false)
  let nvim = try await AttachedNvim.start(
    arguments: ["--clean", "-u", config],
    willSendAttach: { session in
      // PROC-5: from the moment nvim_ui_attach is sent, input must go through. It is sent
      // here, before the attach call has returned.
      session.rpc.send("nvim_input", ["yes<CR>"])
      sent.update { $0 = true }
    })
  #expect(sent.value)
  // The configuration finishes once the prompt has its answer.
  var answered = false
  let deadline = ContinuousClock.now + .seconds(10)
  while !answered && ContinuousClock.now < deadline {
    let value = try? await nvim.session.rpc.request(
      "nvim_eval", ["get(g:, 'neomac_test_answer', '')"], timeout: .seconds(2))
    answered = value == "yes"
    if !answered { try await Task.sleep(for: .milliseconds(10)) }
  }
  #expect(answered)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func theNeoMacVariablesAreSetBeforeTheUserConfigurationRuns() async throws {
  // CFG-1: the configuration's only job is to write down what it sees.
  let output = NSTemporaryDirectory() + "neomac-test-\(UUID().uuidString).txt"
  let config = try temporaryConfig(
    """
    local file = assert(io.open(os.getenv("NEOMAC_TEST_OUTPUT"), "w"))
    file:write(tostring(vim.g.neomac), "\\n", tostring(vim.g.neomac_version), "\\n",
      tostring(vim.g.neomac_channel), "\\n")
    file:close()
    """)
  defer {
    try? FileManager.default.removeItem(atPath: config)
    try? FileManager.default.removeItem(atPath: output)
  }
  let nvim = try await AttachedNvim.start(
    arguments: ["--clean", "-u", config], environment: ["NEOMAC_TEST_OUTPUT": output])
  #expect(await nvim.quit() == .exited(code: 0))

  let seen = try String(contentsOfFile: output, encoding: .utf8).split(separator: "\n")
  #expect(seen.count == 3)
  #expect(seen.first == "true")
  #expect(seen.dropFirst().first == "9.8.7")
  let channel = try #require(Int(seen.last ?? ""))
  #expect(channel > 0)
  #expect(channel == nvim.info.channel)
}
