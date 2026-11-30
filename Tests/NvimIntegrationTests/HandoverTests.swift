import Darwin
import Foundation
import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

// PROC-6 and PROC-7: following a server through `:restart` and `:connect`.

/// Reads a session's events one kind at a time, keeping those it has taken from the queue
/// but not yet returned: a `restart` event and the channel closing often arrive together.
private final class EventReader {
  private let session: UISession
  private var taken: [UIEvent] = []

  init(_ session: UISession) {
    self.session = session
  }

  /// Waits for the next event `match` accepts, returning what it extracts. Events before
  /// it are dropped; events after it are kept for the next call.
  func next<Value>(
    timeout: Duration = .seconds(10), _ match: (UIEvent) -> Value?
  ) async -> Value? {
    let deadline = ContinuousClock.now + timeout
    while true {
      taken.append(contentsOf: session.events.drain().map(\.event))
      while !taken.isEmpty {
        if let value = match(taken.removeFirst()) { return value }
      }
      if ContinuousClock.now >= deadline { return nil }
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  func restartAddress(timeout: Duration = .seconds(10)) async -> String? {
    await next(timeout: timeout) { event in
      if case .restart(let address) = event { return address }
      return nil
    }
  }

  func closeReason(timeout: Duration = .seconds(10)) async -> CloseReason? {
    await next(timeout: timeout) { event in
      if case .channelClosed(let reason) = event { return reason }
      return nil
    }
  }
}

/// Attaches a new session, as a window does for the server that replaces its old one.
private func attach(
  to address: ServerAddress, generation: Int, multigrid: Bool
) async throws -> (UISession, APIInfo) {
  // The new server's socket may not exist yet: keep trying, within one deadline.
  let transport = try await connect(
    to: address, timeout: .seconds(5), retryInterval: .milliseconds(50))
  let session = UISession(transport: transport, generation: generation, onUpdate: {})
  session.start()
  let info = try await session.attach(
    UISession.AttachOptions(columns: 80, rows: 24, multigrid: multigrid, appVersion: "9.8.7"))
  return (session, info)
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func restartIsFollowedToTheNewServer(multigrid: Bool) async throws {
  let nvim = try await AttachedNvim.start(multigrid: multigrid)
  try await nvim.input("ibefore the restart<Esc>")
  try await ScreenCompare.expectMatch(nvim, "before :restart")
  let oldPID = nvim.child.pid

  // `:restart` starts a new server, tells the UI where it listens, and exits. It stops with
  // `:qall` unless told otherwise, which a modified buffer refuses, so the test says `qall!`.
  nvim.session.rpc.send("nvim_command", ["restart! +qall!"])
  let events = EventReader(nvim.session)
  let address = try #require(await events.restartAddress(), "no restart event arrived")
  #expect(!address.isEmpty)
  // The old channel closes; only then is the new server connected to (PROC-6).
  #expect(await events.closeReason() == .eof)
  #expect(await eventually(timeout: .seconds(5)) { nvim.child.exitStatus != nil })

  let (session, info) = try await attach(
    to: parseAddress(address).normalized(), generation: 2, multigrid: multigrid)
  let result = try await ScreenCompare.expectMatch(session: session, "after :restart")
  #expect(result.frame.generation == 2)
  #expect(result.columns == 80 && result.rows == 24)
  // The replacement is a different process, and knows this UI by its new channel.
  let newPID = try await session.rpc.request("nvim_eval", ["getpid()"], timeout: .seconds(5))
  #expect(newPID.intValue != Int(oldPID))
  #expect(
    try await session.rpc.request("nvim_eval", ["g:neomac_channel"], timeout: .seconds(5))
      == .int(Int64(info.channel)))

  // It is used like any other: typing, and the grid still matching.
  _ = try await session.rpc.request("nvim_input", ["iafter the restart<Esc>"], timeout: .seconds(5))
  let typed = try await ScreenCompare.expectMatch(session: session, "typing after :restart")
  #expect(typed.text(row: 0).contains("after the restart"))

  // Not NeoMac's child: it is asked to quit, and its channel closing is all that is seen.
  session.rpc.send("nvim_command", ["qa!"])
  #expect(await EventReader(session).closeReason() == .eof)
}

@Test(.timeLimit(.minutes(1)))
func aRestartedServerWhoseConnectionNeoMacClosesStaysWithItsUnsavedText() async throws {
  // PROC-9, PROC-10: after RPC-5 or RPC-8 NeoMac closes its connection to a server that is
  // not its child and leaves it alone. This is what the failure sheet's "still running
  // at" rests on: the server goes on listening where it was, with what was in it.
  let nvim = try await AttachedNvim.start()
  nvim.session.rpc.send("nvim_command", ["restart! +qall!"])
  let events = EventReader(nvim.session)
  let text = try #require(await events.restartAddress(), "no restart event arrived")
  #expect(await events.closeReason() == .eof)
  let address = parseAddress(text).normalized()

  let (first, _) = try await attach(to: address, generation: 2, multigrid: false)
  _ = try await first.rpc.request("nvim_input", ["inever saved<Esc>"], timeout: .seconds(5))
  let pid = try await first.rpc.request("nvim_eval", ["getpid()"], timeout: .seconds(5))
  // Closed as on an error: no detach, no quit.
  first.close()

  let (second, _) = try await attach(to: address, generation: 3, multigrid: false)
  #expect(try await second.rpc.request("nvim_eval", ["getpid()"], timeout: .seconds(5)) == pid)
  #expect(
    try await second.rpc.request("nvim_eval", ["getline(1)"], timeout: .seconds(5))
      == "never saved")
  #expect(try await second.rpc.request("nvim_eval", ["&modified"], timeout: .seconds(5)) == 1)

  second.rpc.send("nvim_command", ["qa!"])
  #expect(await EventReader(second).closeReason() == .eof)
}

@Test(.timeLimit(.minutes(1)))
func theServerARestartStartedIsToldToQuitWhenItsWindowHasGone() async throws {
  // PROC-6, PROC-13: the window closes between the old channel closing and the new
  // connection. The new server is owned, and nothing else would ever stop it.
  let nvim = try await AttachedNvim.start()
  nvim.session.rpc.send("nvim_command", ["restart! +qall!"])
  let events = EventReader(nvim.session)
  let text = try #require(await events.restartAddress(), "no restart event arrived")
  #expect(await events.closeReason() == .eof)
  let address = parseAddress(text).normalized()

  #expect(await quitServer(at: address))
  // It has gone: nothing listens at its address any more.
  let gone = await eventually(timeout: .seconds(10)) {
    guard let transport = try? connectBlocking(to: address, timeout: .milliseconds(200)) else {
      return true
    }
    transport.close()
    return false
  }
  #expect(gone)
  // And asking again finds nothing to ask.
  #expect(await quitServer(at: address, timeout: .milliseconds(300)) == false)
}

@Test(.timeLimit(.minutes(1)))
func connectIsFollowedToTheOtherServerAndTheFirstIsLeftAlone() async throws {
  let path = "/tmp/neomac-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
  defer { unlink(path) }
  let second = try ListeningNvim(address: path)
  // Something on the second server's screen to recognise it by.
  let setup = try await connect(
    to: .unix(path: path), timeout: .seconds(10), retryInterval: .milliseconds(50))
  let setupSession = RPCSession(transport: setup)
  setupSession.start()
  _ = try await setupSession.request(
    "nvim_buf_set_lines", [0, 0, -1, false, ["this is the second server"]], timeout: .seconds(5))
  setupSession.close()

  let nvim = try await AttachedNvim.start()
  try await nvim.input("ithis is the first server<Esc>")
  try await ScreenCompare.expectMatch(nvim, "first server")

  nvim.session.rpc.send("nvim_command", [.string("connect \(path)")])
  let address = try #require(
    await EventReader(nvim.session).next { event -> String? in
      if case .connect(let address) = event { return address }
      return nil
    }, "no connect event arrived")
  // PROC-7: close the connection to the previous server first, then connect.
  nvim.session.close()
  let (session, _) = try await attach(
    to: parseAddress(address).normalized(), generation: 2, multigrid: false)
  let result = try await ScreenCompare.expectMatch(session: session, "second server")
  #expect(result.text(row: 0).hasPrefix("this is the second server"))

  // The first server is still running: NeoMac did not terminate it.
  try await Task.sleep(for: .milliseconds(200))
  #expect(nvim.child.exitStatus == nil)
  #expect(kill(nvim.child.pid, 0) == 0)

  // Killing it now does not touch the new attachment, and it is still reaped.
  nvim.child.forceKill()
  #expect(await nvim.child.waitForExit() == .signaled(signal: SIGKILL))
  #expect(await eventually { !ChildReaper.shared.isWatching(pid: nvim.child.pid) })
  #expect(
    try await session.rpc.request("nvim_eval", ["1+1"], timeout: .seconds(5)) == 2)
  try await ScreenCompare.expectMatch(session: session, "second server after the first died")

  // PROC-12: closing detaches; the server keeps running.
  _ = try await session.rpc.request("nvim_ui_detach", [], timeout: .seconds(5))
  session.close()
  try await Task.sleep(for: .milliseconds(200))
  #expect(second.isRunning)
}

@Test(.timeLimit(.minutes(1)))
func connectingToAnAddressNothingListensOnFailsAtTheDeadline() async throws {
  let started = ContinuousClock.now
  await #expect(throws: (any Error).self) {
    _ = try await connect(
      to: .unix(path: "/tmp/neomac-test-nothing-here.sock"), timeout: .seconds(1),
      retryInterval: .milliseconds(50))
  }
  let elapsed = ContinuousClock.now - started
  #expect(elapsed >= .milliseconds(900) && elapsed < .seconds(4))
}

@Test(.timeLimit(.minutes(1)))
func aRestartNeovimDoesNotGoThroughWithIsToldApartFromOneItDoes() async throws {
  let nvim = try await AttachedNvim.start()
  try await nvim.input("iunsaved<Esc>")
  let events = EventReader(nvim.session)
  let rpc = nvim.session.rpc

  // `:qall` refuses with a modified buffer. The event has been sent all the same, and
  // nothing listens at the address it gives.
  rpc.send("nvim_command", ["restart!"])
  let refused = try #require(await events.restartAddress(), "no restart event arrived")
  #expect(await rpc.exitWasCancelled())
  #expect(try await rpc.request("nvim_eval", ["1+1"], timeout: .seconds(5)) == 2)
  await #expect(throws: (any Error).self) {
    _ = try await connect(to: parseAddress(refused), timeout: .milliseconds(300))
  }

  // `:confirm restart` asks first. The event is sent before the question; while the
  // question is up the server still counts as exiting, and cancelling ends that.
  rpc.send("nvim_command", ["confirm restart!"])
  _ = try #require(await events.restartAddress(), "no restart event for the confirmed restart")
  let answered = Locked(false)
  let cancelled = Task {
    let result = await rpc.exitWasCancelled(pollInterval: .milliseconds(20))
    answered.update { $0 = true }
    return result
  }
  try await Task.sleep(for: .milliseconds(300))
  #expect(!answered.value)
  #expect(
    try await rpc.request("nvim_get_mode", [], timeout: .seconds(5))["mode"] == "r?")
  _ = try await rpc.request("nvim_input", ["c"], timeout: .seconds(5))
  #expect(await cancelled.value)
  #expect(await events.closeReason(timeout: .milliseconds(200)) == nil)

  // A restart that does happen: the question is never answered, and the channel closes.
  rpc.send("nvim_command", ["restart! +qall!"])
  let address = try #require(await events.restartAddress(), "no restart event arrived")
  #expect(await rpc.exitWasCancelled() == false)
  #expect(await events.closeReason() == .eof)
  // Stop the replacement, which waits for a UI that this test does not give it.
  let transport = try await connect(
    to: parseAddress(address), timeout: .seconds(5), retryInterval: .milliseconds(50))
  let replacement = RPCSession(transport: transport)
  replacement.start()
  replacement.send("nvim_command", ["qa!"])
  // The request fails when the replacement has gone.
  _ = try? await replacement.request("nvim_eval", ["1"], timeout: .seconds(5))
  replacement.close()
}

/// Neovim says where a window is, and what is in it, only when that changes, and it
/// remembers what it told the last UI. A multigrid UI attaching to a server an earlier
/// multigrid UI was on is sent the windows' grids, empty and unplaced, unless the server
/// is prepared first (`ServerScripts.prepareForMultigridAttach`).
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aSecondMultigridUIOnAServerIsSentItsWindows(prepared: Bool) async throws {
  let path = "/tmp/neomac-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
  defer { unlink(path) }
  let server = try ListeningNvim(address: path)
  func open(generation: Int, prepare: Bool) async throws -> UISession {
    let transport = try await connect(
      to: .unix(path: path), timeout: .seconds(5), retryInterval: .milliseconds(50))
    let session = UISession(transport: transport, generation: generation, onUpdate: {})
    session.start()
    var options = UISession.AttachOptions(
      columns: 80, rows: 24, multigrid: true, appVersion: "9.8.7")
    if prepare {
      options.preAttach = { rpc in
        let done = try await rpc.request(
          "nvim_exec_lua", ServerScripts.prepareForMultigridAttach(), timeout: .seconds(5))
        #expect(done == true)
      }
    }
    try await session.attach(options)
    if prepare {
      #expect(
        try await session.rpc.request(
          "nvim_exec_lua", ServerScripts.resendFloatPositions(), timeout: .seconds(5)) == 1)
    }
    return session
  }

  // The first UI: three windows, a float, a second tab page with two windows, and
  // something to catch any autocommand the preparation sets off.
  let first = try await open(generation: 1, prepare: false)
  _ = try await first.rpc.request(
    "nvim_exec_lua",
    [
      """
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "first line", "second line" })
      vim.cmd("split | vsplit | tabnew | vsplit | tabprevious")
      vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
        { relative = "editor", row = 2, col = 4, width = 10, height = 2 })
      vim.g.neomac_test_events = 0
      vim.api.nvim_create_autocmd(
        { "TabNew", "TabEnter", "TabLeave", "TabClosed", "WinNew", "WinEnter", "WinLeave",
          "WinClosed", "BufEnter", "BufLeave" },
        { callback = function() vim.g.neomac_test_events = vim.g.neomac_test_events + 1 end })
      """, [],
    ], timeout: .seconds(5))
  try await ScreenCompare.expectMatch(session: first, "first multigrid UI")
  let state =
    "[tabpagenr(), tabpagenr('$'), win_getid(), len(getbufinfo()), nvim_list_wins(), winrestcmd()]"
  let stateBefore = try await first.rpc.request("nvim_eval", [.string(state)], timeout: .seconds(5))
  _ = try await first.rpc.request("nvim_ui_detach", [], timeout: .seconds(5))
  first.close()

  let second = try await open(generation: 2, prepare: prepared)
  let result = try await ScreenCompare.run(session: second)
  let placed = result.frame.layouts.filter { $0.value.kind != .message && !$0.value.isHidden }
  if prepared {
    #expect(result.mismatches.isEmpty, "\(result.mismatches.prefix(5))")
    // Row 0 is the tab line; the windows start below it.
    #expect(result.text(row: 1).hasPrefix("first line"))
    // Every window of the tab page is placed: three windows and the float.
    #expect(placed.count == 4)
    // Nothing else is different: the same tab page, window, buffers, windows and
    // window sizes, and no autocommand ran.
    #expect(
      try await second.rpc.request("nvim_eval", [.string(state)], timeout: .seconds(5))
        == stateBefore)
    #expect(
      try await second.rpc.request("nvim_eval", ["g:neomac_test_events"], timeout: .seconds(5))
        == 0)
    // The other tab page, when the user goes to it, is complete too.
    _ = try await second.rpc.request("nvim_command", ["tabnext"], timeout: .seconds(5))
    try await ScreenCompare.expectMatch(session: second, "the other tab page")
    _ = try await second.rpc.request("nvim_command", ["tabprevious"], timeout: .seconds(5))
    try await ScreenCompare.expectMatch(session: second, "back on the first tab page")
    #expect(
      try await second.rpc.request("nvim_eval", [.string(state)], timeout: .seconds(5))
        == stateBefore)
  } else {
    // What the preparation is for. If this stops failing, Neovim has changed and the
    // preparation can go.
    #expect(!result.mismatches.isEmpty)
    #expect(placed.count < 4)
  }

  _ = try await second.rpc.request("nvim_ui_detach", [], timeout: .seconds(5))
  second.close()
  #expect(server.isRunning)
}

// PROC-7: Neovim sends the address of `:connect` as it was written and leaves a relative
// socket path for the UI to resolve, which is why NeoMac has a rule for it.
@Test(.timeLimit(.minutes(1)))
func theConnectEventCarriesARelativeAddressAsItWasWritten() async throws {
  let nvim = try await AttachedNvim.start()
  nvim.session.rpc.send("nvim_command", [.string("connect neomac-test-relative.sock")])
  let address = try #require(
    await EventReader(nvim.session).next { event -> String? in
      if case .connect(let address) = event { return address }
      return nil
    }, "no connect event arrived")
  #expect(address == "neomac-test-relative.sock")
  // The server carries on after a `connect`; nothing is attached to it to ask it to quit.
  nvim.session.close()
  nvim.child.forceKill()
  #expect(await nvim.child.waitForExit() == .signaled(signal: SIGKILL))
}
