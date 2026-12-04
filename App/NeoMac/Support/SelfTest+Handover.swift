#if DEBUG
  import AppKit
  import NvimRPC
  import NvimUI

  extension SelfTest {
    /// The text of one row of what a window shows.
    static func rowText(_ controller: EditorWindowController, row: Int) -> String {
      guard let snapshot = controller.view.shownSnapshot,
        let size = Compositor.screenSize(snapshot), row < size.rows
      else { return "" }
      return (0..<size.columns).map { Compositor.composedText(snapshot, row: row, col: $0) ?? "" }
        .joined().trimmingCharacters(in: .whitespaces)
    }

    private static func wait(until condition: @MainActor () -> Bool) async {
      for _ in 0..<320 where !condition() {
        try? await Task.sleep(for: .milliseconds(25))
      }
    }

    /// `:restart`, `:connect`, a window on an external server, the duplicate rule, and
    /// closing without quitting (SPEC.md PROC-1, PROC-6, PROC-7, PROC-12, PROC-14,
    /// PROC-17).
    /// - Returns: false when any check failed.
    static func checkHandover(delegate: AppDelegate, report: inout [String]) async -> Bool {
      var passed = true
      func check(_ name: String, _ value: Bool) {
        report.append("\(name): \(value)")
        if !value { passed = false }
      }
      let windows = delegate.windows

      // A second Neovim, running on its own, to connect to.
      let socket = "/tmp/neomac-self-test-\(getpid()).sock"
      unlink(socket)
      let external = Process()
      external.executableURL = URL(fileURLWithPath: ServerLauncher.bundledNvimPath)
      external.arguments = serverArguments + ["--headless", "--listen", socket]
      external.standardInput = FileHandle.nullDevice
      external.standardOutput = FileHandle.nullDevice
      external.standardError = FileHandle.nullDevice
      do {
        try external.run()
      } catch {
        report.append("external server did not start: \(error)")
        return false
      }
      defer {
        external.terminate()
        unlink(socket)
      }
      await wait { access(socket, F_OK) == 0 }

      // A window on a spawned server, which then restarts.
      guard case .opened(let window) = await windows.open(WindowRequest()) else {
        report.append("no window for the handover checks")
        return false
      }
      await wait { window.state == .attached }
      let firstPID = window.serverPID
      // The Multigrid setting is read when a window opens and holds for every attach in
      // it (PROC-4). The window opened with it on; turned off now, the restarted server
      // must still be attached to with multigrid, which shows as more than the one grid.
      let multigridSetting = delegate.settings.multigrid
      // A window is attached before its first frame is shown: the count is of that
      // frame, so it is waited for, and with multigrid for the window's own grid too.
      await wait {
        (window.view.shownSnapshot?.grids.count ?? 0) > (multigridSetting ? 1 : 0)
      }
      let gridsBefore = window.view.shownSnapshot?.grids.count ?? 0
      delegate.settings.multigrid = false
      window.sendForSelfTest(":restart! +qall!<CR>")
      await wait { window.serverPID == nil && window.state == .attached }
      // The setting only matters at an attach: put it back before anything else runs.
      delegate.settings.multigrid = multigridSetting
      check("restart: attached to the new server", window.state == .attached)
      check("restart: the new server is reached by address", window.serverAddress != nil)
      check("restart: the new server is still owned", window.ownsServer)
      window.sendForSelfTest("iafter the restart<Esc>")
      await wait { rowText(window, row: 0) == "after the restart" }
      check(
        "restart: typing reaches the new server", rowText(window, row: 0) == "after the restart")
      let gridsAfter = window.view.shownSnapshot?.grids.count ?? 0
      report.append(
        "restart: Multigrid was \(multigridSetting) when the window opened and off at the restart; "
          + "grids before \(gridsBefore), after \(gridsAfter)")
      if multigridSetting {
        check("restart: the window keeps the Multigrid value it opened with", gridsAfter > 1)
      }
      if let firstPID {
        await wait { kill(firstPID, 0) != 0 }
        check("restart: the old server has gone", kill(firstPID, 0) != 0)
      }

      // File ▸ Connect to Server…, without the prompt: a window on the external server.
      guard case .opened(let attached) = await windows.openExternal(address: socket) else {
        report.append("connect: no window on the external server \(windows.alertsShown)")
        return false
      }
      await wait { attached.state == .attached }
      check("connect: attached to the external server", attached.state == .attached)
      check("connect: the external server is not owned", !attached.ownsServer)
      attached.sendForSelfTest("ion the external server<Esc>")
      await wait { rowText(attached, row: 0) == "on the external server" }
      check("connect: typing reaches it", rowText(attached, row: 0) == "on the external server")

      // The same address again, written differently: refused, and that window is found.
      // Whoever asked is told why before the alert goes up, in the alert's words: that
      // is what the command-line tool is sent (CLI-7, CLI-10).
      let alertsBefore = windows.alertsShown.count
      var toldDuplicate: (text: String, alerts: Int)?
      let again = await windows.openExternal(
        address: "/tmp/../tmp/neomac-self-test-\(getpid()).sock",
        refused: { toldDuplicate = ($0, windows.alertsShown.count) })
      if case .alreadyOpen(let found, _) = again {
        check("duplicate: the window already on the server is found", found === attached)
      } else {
        check("duplicate: refused", false)
      }
      check("duplicate: an alert was raised", windows.alertsShown.count == alertsBefore + 1)
      check(
        "duplicate: the caller is told before the alert, in its words",
        toldDuplicate?.alerts == alertsBefore && toldDuplicate?.text == windows.alertsShown.last)
      report.append("duplicate alert: \(windows.alertsShown.last ?? "")")

      // `:connect` to that address from the other window: refused with the failure sheet.
      // `:connect!` has Neovim stop the server being left, which nothing else would.
      window.sendForSelfTest(":connect! \(socket)<CR>")
      await wait { window.state == .failed }
      check("duplicate by :connect: the failure sheet is shown", window.state == .failed)
      check("duplicate by :connect: a sheet is attached", window.window.attachedSheet != nil)
      check("duplicate by :connect: attached to no server", window.serverAddress == nil)
      window.requestClose()
      await wait { window.state == .closed }
      check("duplicate by :connect: the window closes", window.state == .closed)

      // An address nothing listens on: an alert with the address and the system's words.
      let missing = "/tmp/neomac-self-test-nothing-\(getpid()).sock"
      let alertsBeforeFailure = windows.alertsShown.count
      var toldFailure: (text: String, alerts: Int)?
      let failed = await windows.openExternal(
        address: missing, refused: { toldFailure = ($0, windows.alertsShown.count) })
      if case .failed = failed {
        let text = windows.alertsShown.last ?? ""
        report.append("connect failure alert: \(text)")
        check(
          "connect failure: the alert names the address and the error",
          text.contains("neomac-self-test-nothing") && text.contains("No such file or directory"))
        check(
          "connect failure: the caller is told before the alert, in its words",
          toldFailure?.alerts == alertsBeforeFailure && toldFailure?.text == text)
      } else {
        check("connect failure: no window", false)
      }

      // Closing the window detaches; the server keeps running.
      attached.requestClose()
      await wait { attached.state == .closed }
      check("detach: the window closes", attached.state == .closed)
      try? await Task.sleep(for: .milliseconds(300))
      check("detach: the external server is still running", external.isRunning)

      // A spawned window sent to the external server with `:connect`. Its own server is
      // left running by NeoMac; `:connect!` has Neovim stop it, so none is left behind.
      guard case .opened(let mover) = await windows.open(WindowRequest()) else {
        report.append("no window for the :connect check")
        return false
      }
      await wait { mover.state == .attached }
      let moverPID = mover.serverPID
      mover.sendForSelfTest(":connect! \(socket)<CR>")
      await wait { mover.serverPID == nil && mover.state == .attached }
      check(":connect: attached to the other server", mover.state == .attached)
      check(":connect: it is not owned", !mover.ownsServer)
      await wait { rowText(mover, row: 0) == "on the external server" }
      check(
        ":connect: the other server's screen is shown",
        rowText(mover, row: 0) == "on the external server")
      mover.requestClose()
      await wait { mover.state == .closed }
      check(":connect: closing detaches", mover.state == .closed && external.isRunning)
      if let moverPID {
        await wait { kill(moverPID, 0) != 0 }
        check(":connect!: the first server was stopped by Neovim", kill(moverPID, 0) != 0)
      }
      return passed
    }
  }
#endif
