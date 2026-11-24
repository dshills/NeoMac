import Foundation
import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

// Menu commands (MENU-3), the buffer reports behind the proxy icon (WIN-6, CFG-2), and the
// background option at attach (APPR-2).

/// The whole screen as lines of text.
private func screenLines(_ frame: FrameSnapshot) -> [String] {
  guard let size = Compositor.screenSize(frame) else { return [] }
  return (0..<size.rows).map { row in
    (0..<size.columns).map { Compositor.composedText(frame, row: row, col: $0) ?? "" }.joined()
  }
}

@Test(.timeLimit(.minutes(1)))
func aFailingMenuCommandIsShownByNeovimAndRaisesNothing() async throws {
  let nvim = try await AttachedNvim.start()
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, ["unsaved"]])

  // File ▸ Save on a buffer with no name: Neovim's own error, E32.
  let result = try await nvim.request("nvim_exec_lua", ServerScripts.runCommand("write"))
  // The call itself succeeded; it reports that the command did not.
  #expect(result == false)
  let (_, frame) = try await nvim.session.requestCapturingFrame("nvim_eval", ["1"])
  #expect(screenLines(frame).contains { $0.contains("E32") })
  let history = try await nvim.request("nvim_exec2", ["messages", ["output": true]])
  #expect(history["output"]?.stringValue?.contains("E32") == true)
  // The server is unharmed and the buffer still unsaved.
  #expect(try await nvim.request("nvim_eval", ["&modified"]) == 1)

  // A command that works returns true and says nothing.
  #expect(
    try await nvim.request("nvim_exec_lua", ServerScripts.runCommand("set nomodified")) == true)
  #expect(try await nvim.request("nvim_eval", ["&modified"]) == 0)
  // Nothing was defined in the server by running commands (CFG-2).
  #expect(try await nvim.request("nvim_eval", ["exists('#NeoMac')"]) == 0)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func closingThroughTheCommandHelperTellsCancelFromQuit() async throws {
  // Spike S2 again, through the helper the app uses for `confirm qall`.
  let nvim = try await AttachedNvim.start()
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, ["unsaved text"]])
  let answered = Locked<MsgPackValue?>(nil)
  let closing = Task {
    let value = try? await nvim.session.rpc.request(
      "nvim_exec_lua", ServerScripts.runCommand("confirm qall"))
    answered.update { $0 = value }
  }
  let deadline = ContinuousClock.now + .seconds(10)
  while ContinuousClock.now < deadline {
    let mode = try await nvim.session.rpc.request("nvim_get_mode", [], timeout: .seconds(5))
    if mode["mode"] == "r?" { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  nvim.session.rpc.send("nvim_input", ["c"])
  await closing.value
  // Cancelled: the request is answered and Neovim is still there.
  #expect(answered.value != nil)
  #expect(try await nvim.request("nvim_eval", ["1+1"]) == 2)

  // With nothing unsaved it quits: the channel closes instead of answering.
  try await nvim.command("set nomodified")
  await #expect(throws: RPCSessionError.closed(.eof)) {
    try await nvim.session.rpc.request("nvim_exec_lua", ServerScripts.runCommand("confirm qall"))
  }
  #expect(await nvim.child.waitForExit() == .exited(code: 0))
}

/// The buffer reports received since the last call, oldest first.
private func reports(_ nvim: AttachedNvim) async throws -> [BufferInfo] {
  // A report is made just after the event that caused it, on Neovim's next pass through
  // its event loop. Two round trips make sure that pass has happened: every notification
  // sent before the second answer has arrived by then.
  try await nvim.request("nvim_eval", ["1"])
  try await nvim.request("nvim_eval", ["1"])
  return nvim.session.events.drain().compactMap { queued in
    if case .bufferInfo(let info) = queued.event { return info }
    return nil
  }
}

@Test(.timeLimit(.minutes(1)))
func theCurrentBufferIsReportedOnEachEventThatCanChangeIt() async throws {
  let directory = NSTemporaryDirectory() + "neomac-test-\(UUID().uuidString)"
  try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: directory) }
  let first = directory + "/first file.txt"
  let second = directory + "/second.txt"
  try "one\n".write(toFile: first, atomically: true, encoding: .utf8)
  try "two\n".write(toFile: second, atomically: true, encoding: .utf8)

  let nvim = try await AttachedNvim.start()
  let before = try await nvim.request(
    "nvim_exec2", ["map | command | set all", ["output": true]])

  try await nvim.request(
    "nvim_exec_lua", ServerScripts.installBufferReports(channel: nvim.info.channel))
  // Installing reports the buffer that is already current: the empty one.
  var seen = try await reports(nvim)
  #expect(seen.count == 1)
  #expect(seen.first?.name == "")
  #expect(seen.first?.representsFile == false)
  #expect((seen.first?.eventTime ?? 0) > 1_600_000_000)

  // Opening a file.
  try await nvim.command("edit \(first.replacingOccurrences(of: " ", with: "\\ "))")
  seen = try await reports(nvim)
  let opened = try #require(seen.last)
  // Neovim reports the path with symbolic links resolved, as it holds it.
  #expect(opened.name.hasSuffix("/first file.txt"))
  #expect(opened.isModified == false)
  #expect(opened.buftype == "")
  #expect(opened.representsFile)

  // Modifying it, then writing it.
  try await nvim.input("ochanged<Esc>")
  seen = try await reports(nvim)
  #expect(seen.last?.isModified == true)
  #expect(seen.last?.name == opened.name)
  try await nvim.command("write")
  seen = try await reports(nvim)
  #expect(seen.last?.isModified == false)

  // Two files in two splits: changing and writing the one that is not current still
  // reports the current one, with its own state.
  try await nvim.command("split \(second)")
  seen = try await reports(nvim)
  #expect(seen.last?.name.hasSuffix("/second.txt") == true)
  let other = try await nvim.request("nvim_eval", ["bufnr('#')"])
  try await nvim.request("nvim_buf_set_lines", [other, 0, 0, false, ["edited in the background"]])
  try await nvim.command("wall")
  seen = try await reports(nvim)
  #expect(!seen.isEmpty)
  for report in seen {
    #expect(report.name.hasSuffix("/second.txt"))
    #expect(report.isModified == false)
  }

  // A buffer with no name, and buffers that are not files.
  try await nvim.command("enew")
  seen = try await reports(nvim)
  #expect(seen.last?.name == "")
  #expect(seen.last?.representsFile == false)
  try await nvim.command("help")
  seen = try await reports(nvim)
  #expect(seen.last?.buftype == "help")
  #expect(seen.last?.representsFile == false)
  try await nvim.command("terminal")
  seen = try await reports(nvim)
  #expect(seen.last?.buftype == "terminal")
  #expect(seen.last?.representsFile == false)
  try await nvim.command("bwipeout!")
  try await nvim.command("only")
  _ = try await reports(nvim)

  // CFG-2: the only things defined are autocommands in the group NeoMac, for the four
  // events, and functions under _G.NeoMac. No mapping, command or option changed.
  let autocommands = try await nvim.request("nvim_exec2", ["autocmd NeoMac", ["output": true]])
  let listed = autocommands["output"]?.stringValue ?? ""
  for event in ["BufEnter", "BufFilePost", "BufModifiedSet", "BufWritePost"] {
    #expect(listed.contains(event))
  }
  let events = try await nvim.request(
    "nvim_exec_lua",
    [
      "local seen = {} for _, a in ipairs(vim.api.nvim_get_autocmds({ group = 'NeoMac' })) do seen[a.event] = true end return vim.tbl_keys(seen)",
      [],
    ])
  #expect(
    Set((events.arrayValue ?? []).compactMap(\.stringValue)) == [
      "BufEnter", "BufFilePost", "BufModifiedSet", "BufWritePost",
    ])
  let globals = try await nvim.request(
    "nvim_exec_lua", ["return vim.tbl_keys(_G.NeoMac)", []])
  #expect(globals == ["report_buffer"])
  try await nvim.command("enew!")
  let after = try await nvim.request(
    "nvim_exec2", ["map | command | set all", ["output": true]])
  #expect(after["output"] == before["output"])

  // Installing again does not double the autocommands.
  try await nvim.request(
    "nvim_exec_lua", ServerScripts.installBufferReports(channel: nvim.info.channel))
  let count = try await nvim.request(
    "nvim_exec_lua", ["return #vim.api.nvim_get_autocmds({ group = 'NeoMac' })", []])
  #expect(count == 4)
  #expect(await nvim.quit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aConfigurationThatSetsBackgroundWinsOverTheValueSetBeforeAttach() async throws {
  // APPR-2 (a): NeoMac sets `background` before the configuration loads, so a
  // configuration that sets it has the last word.
  func background(config: String) async throws -> MsgPackValue {
    let path = NSTemporaryDirectory() + "neomac-test-\(UUID().uuidString).lua"
    try config.write(toFile: path, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let (transport, child) = try spawn(
      executable: try VendoredNvim.executable().path,
      arguments: ["--embed", "-n", "--clean", "-u", path],
      environment: ProcessInfo.processInfo.environment, cwd: nil)
    let session = UISession(transport: transport, generation: 1, onUpdate: {})
    session.start()
    var options = UISession.AttachOptions(columns: 80, rows: 24, appVersion: "9.8.7")
    options.preAttach = { rpc in
      _ = try await rpc.request("nvim_set_option_value", ServerScripts.setBackground(dark: true))
    }
    try await session.attach(options)
    let value = try await session.rpc.request("nvim_eval", ["&background"], timeout: .seconds(5))
    session.rpc.send("nvim_command", ["qa!"])
    _ = await child.waitForExit()
    return value
  }
  // A configuration that says nothing about it keeps what NeoMac set.
  #expect(try await background(config: "vim.g.unrelated = 1") == "dark")
  // One that sets it wins.
  #expect(try await background(config: "vim.o.background = 'light'") == "light")
}

// MARK: - Dropped and opened files (OPEN-3, MOUSE-6)

@Test(.timeLimit(.minutes(1)))
func droppedFilesAreOpenedInOrderWhateverTheirNames() async throws {
  let created = NSTemporaryDirectory() + "neomac-test-\(UUID().uuidString)"
  try FileManager.default.createDirectory(atPath: created, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: created) }
  // The directory as Neovim will name it: the temporary directory is behind a link.
  let resolved = try #require(realpath(created, nil))
  defer { free(resolved) }
  let directory = String(cString: resolved)

  // Names that mean something to the command line if they are not escaped.
  let names = [
    "plain.txt", "two words.txt", "percent%and#hash.txt", "bar|pipe.txt", "back\\slash.txt",
    "+plus.txt", "quote'and\"double.txt", "dollar$HOME.txt", "tab\there.txt", "ünïcödé.txt",
    "-dash.txt", "star*.txt", "[brackets].txt", "`ticks`.txt",
  ]
  var paths: [String] = []
  for (index, name) in names.enumerated() {
    let path = directory + "/" + name
    #expect(
      FileManager.default.createFile(atPath: path, contents: Data("file \(index)\n".utf8)))
    paths.append(path)
  }

  let nvim = try await AttachedNvim.start()
  for (index, path) in paths.enumerated() {
    let opened = try await nvim.request("nvim_exec_lua", ServerScripts.dropFile(path))
    #expect(opened == true, "drop failed for \(names[index])")
    // That file, and no other, is now the current buffer.
    #expect(try await nvim.request("nvim_eval", ["expand('%:p')"]) == .string(path))
    #expect(
      try await nvim.request("nvim_buf_get_lines", [0, 0, 1, false]) == [.string("file \(index)")])
  }
  // One buffer per file, in the order they were dropped.
  let listed = try await nvim.request(
    "nvim_eval", ["map(getbufinfo({'buflisted': 1}), 'v:val.name')"])
  #expect(listed.arrayValue?.compactMap(\.stringValue).filter { $0.hasPrefix(directory) } == paths)

  // A file already open is gone back to, not opened a second time.
  let count = try await nvim.request("nvim_eval", ["len(getbufinfo({'buflisted': 1}))"])
  #expect(try await nvim.request("nvim_exec_lua", ServerScripts.dropFile(paths[0])) == true)
  #expect(try await nvim.request("nvim_eval", ["expand('%:p')"]) == .string(paths[0]))
  #expect(try await nvim.request("nvim_eval", ["len(getbufinfo({'buflisted': 1}))"]) == count)

  // With unsaved changes that cannot be hidden, Neovim opens the file in a split
  // rather than refuse; nothing is lost and nothing is raised.
  try await nvim.request("nvim_buf_set_lines", [0, 0, -1, false, ["changed"]])
  _ = try await nvim.request("nvim_command", ["set nohidden"])
  #expect(try await nvim.request("nvim_exec_lua", ServerScripts.dropFile(paths[1])) == true)
  #expect(try await nvim.request("nvim_eval", ["expand('%:p')"]) == .string(paths[1]))
  #expect(try await nvim.request("nvim_eval", ["winnr('$')"]) == 2)
  nvim.session.rpc.send("nvim_command", ["qa!"])
}
