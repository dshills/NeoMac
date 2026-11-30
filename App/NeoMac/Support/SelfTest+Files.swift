#if DEBUG
  import AppKit
  import CLIProtocol
  import NvimRPC

  extension SelfTest {
    private static func wait(until condition: @MainActor () -> Bool) async {
      for _ in 0..<320 where !condition() {
        try? await Task.sleep(for: .milliseconds(25))
      }
    }

    /// A run of the `neomac` tool that is inside this app.
    private final class ToolRun {
      let process = Process()
      private let errors = Pipe()

      init(_ arguments: [String], directory: String, socket: String) throws {
        let tool = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
          .appendingPathComponent("bin/neomac")
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        var environment = ProcessInfo.processInfo.environment
        environment["NEOMAC_CLI_SOCKET"] = socket
        environment["NEOMAC_SELF_TEST_MARK"] = "from-the-caller"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
      }

      /// The exit status, or nil if the tool is still running after `seconds`.
      @MainActor func status(within seconds: Double) async -> Int32? {
        for _ in 0..<Int(seconds * 40) where process.isRunning {
          try? await Task.sleep(for: .milliseconds(25))
        }
        return process.isRunning ? nil : process.terminationStatus
      }

      var complaint: String {
        String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }

    /// Opening files as Finder does, dropping files on a window, and the `neomac` tool
    /// against this app (SPEC.md OPEN-2, MOUSE-6, CLI-1, CLI-3, CLI-5, ENV-1).
    /// - Returns: false when any check failed.
    static func checkFilesAndCLI(
      delegate: AppDelegate, directory: String, report: inout [String]
    ) async -> Bool {
      var passed = true
      func check(_ name: String, _ value: Bool) {
        report.append("\(name): \(value)")
        if !value { passed = false }
      }
      let windows = delegate.windows

      let folder = directory + "/files"
      try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      let one = folder + "/one.txt"
      let two = folder + "/two words.txt"
      FileManager.default.createFile(atPath: one, contents: Data("first file\n".utf8))
      FileManager.default.createFile(atPath: two, contents: Data("second file\n".utf8))

      /// Waits for a window that was not there before, attached.
      @MainActor func newController(after known: [EditorWindowController]) async
        -> EditorWindowController?
      {
        await wait { windows.controllers.contains { c in !known.contains { $0 === c } } }
        guard let found = windows.controllers.first(where: { c in !known.contains { $0 === c } })
        else { return nil }
        await wait { found.state == .attached }
        return found
      }
      /// Has Neovim put the value of an expression in the window's title, and reads it.
      @MainActor func evaluate(_ expression: String, in controller: EditorWindowController) async
        -> String
      {
        controller.sendForSelfTest(":set title | let &titlestring = 'v=' . \(expression)<CR>")
        await wait { controller.window.title.hasPrefix("v=") }
        let value = String(controller.window.title.dropFirst(2))
        controller.sendForSelfTest(":let &titlestring = ''<CR>")
        await wait { !controller.window.title.hasPrefix("v=") }
        return value
      }

      // Files opened as from Finder: one new window, given both, in the first one's folder.
      var known = windows.controllers
      await windows.openFiles([one, two])
      guard let opened = await newController(after: known) else {
        report.append("open: no window for the files")
        return false
      }
      check("open: one new window", windows.controllers.count == known.count + 1)
      check("open: both files are arguments", await evaluate("argc()", in: opened) == "2")
      check(
        "open: the working directory is the first file's folder",
        await evaluate("getcwd()", in: opened) == folder)
      await wait { opened.window.representedURL?.lastPathComponent == "one.txt" }
      check(
        "open: the first file is shown",
        opened.window.representedURL?.lastPathComponent == "one.txt")

      // A file dropped on the window is opened there, whatever its name.
      opened.dropFiles([two])
      await wait { opened.window.representedURL?.lastPathComponent == "two words.txt" }
      check(
        "drop: the dropped file is shown",
        opened.window.representedURL?.lastPathComponent == "two words.txt")
      check(
        "drop: the view takes file drops", opened.view.registeredDraggedTypes.contains(.fileURL))
      opened.sendForSelfTest(":qa!<CR>")
      await wait { opened.state == .closed }

      // A folder: the working directory is the folder itself.
      known = windows.controllers
      await windows.openFiles([folder])
      if let inFolder = await newController(after: known) {
        check(
          "open: a folder is its own working directory",
          await evaluate("getcwd()", in: inFolder) == folder)
        inFolder.sendForSelfTest(":qa!<CR>")
        await wait { inFolder.state == .closed }
      } else {
        check("open: a window for the folder", false)
      }

      // The tool, waiting: the caller's directory, environment and file; and Neovim's
      // exit status comes back as the tool's.
      let toolPath = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
        .appendingPathComponent("bin/neomac").path
      check(
        "cli: the tool is inside the app", FileManager.default.isExecutableFile(atPath: toolPath))
      do {
        known = windows.controllers
        let run = try ToolRun(["--wait", "one.txt"], directory: folder, socket: socketPath)
        guard let window = await newController(after: known) else {
          run.process.terminate()
          report.append("cli: no window; the tool said: \(run.complaint)")
          return false
        }
        check(
          "cli: the caller's working directory", await evaluate("getcwd()", in: window) == folder)
        check(
          "cli: the caller's environment",
          await evaluate("$NEOMAC_SELF_TEST_MARK", in: window) == "from-the-caller")
        check("cli: the file, made absolute", await evaluate("expand('%:p')", in: window) == one)
        check("cli: a window attached to its server takes dropped files", window.view.acceptsDrop())
        check("cli: the tool is still waiting", run.process.isRunning)
        window.sendForSelfTest(":cq 3<CR>")
        let status = await run.status(within: 8)
        report.append("cli: exit status after :cq 3: \(status.map(String.init) ?? "still running")")
        check("cli: --wait gives Neovim's exit status", status == 3)
      } catch {
        report.append("cli: the tool could not be run: \(error)")
        passed = false
      }

      // Without --wait the tool exits at once, and arguments after -- reach Neovim.
      do {
        known = windows.controllers
        let run = try ToolRun(["--", "-R"], directory: folder, socket: socketPath)
        let status = await run.status(within: 8)
        check("cli: without --wait the tool exits with 0", status == 0)
        if let window = await newController(after: known) {
          check(
            "cli: arguments after -- reach Neovim",
            await evaluate("&readonly", in: window) == "1")
          window.sendForSelfTest(":qa!<CR>")
          await wait { window.state == .closed }
        } else {
          check("cli: a window without --wait", false)
        }
      } catch {
        report.append("cli: the tool could not be run: \(error)")
        passed = false
      }

      // A server that is killed: the failure sheet, and 128 + the signal once it is closed.
      do {
        known = windows.controllers
        let run = try ToolRun(["--wait"], directory: folder, socket: socketPath)
        if let window = await newController(after: known), let pid = window.serverPID {
          kill(pid, SIGKILL)
          await wait { window.state == .failed }
          check("cli: a killed server shows the failure sheet", window.state == .failed)
          check("cli: the tool waits while the sheet is up", run.process.isRunning)
          window.requestClose()
          let status = await run.status(within: 8)
          report.append(
            "cli: exit status after SIGKILL: \(status.map(String.init) ?? "still running")")
          check("cli: a killed server gives 128 + the signal", status == 128 + SIGKILL)
        } else {
          check("cli: a window to kill the server of", false)
        }
      } catch {
        report.append("cli: the tool could not be run: \(error)")
        passed = false
      }

      // A server that exceeds a NeoMac limit (RPC-8): the failure sheet, status 70, and
      // its process gone once the sheet is closed (PROC-9).
      do {
        known = windows.controllers
        let run = try ToolRun(["--wait"], directory: folder, socket: socketPath)
        if let window = await newController(after: known), let pid = window.serverPID {
          // A notification nested deeper than 64 levels.
          window.sendForSelfTest(
            ":lua local t = {} for _ = 1, 70 do t = { t } end vim.rpcnotify(0, 'deep', t)<CR>")
          await wait { window.state == .failed }
          check(
            "limit: a server that exceeds a limit shows the failure sheet", window.state == .failed)
          check("limit: the tool waits while the sheet is up", run.process.isRunning)
          check(
            "limit: a window showing the failure sheet takes no dropped files",
            !window.view.acceptsDrop())
          window.requestClose()
          let status = await run.status(within: 8)
          report.append(
            "limit: exit status after the sheet: \(status.map(String.init) ?? "still running")")
          check("limit: a failure sheet gives 70", status == 70)
          await wait { kill(pid, 0) != 0 }
          check("limit: the server's process has gone", kill(pid, 0) != 0)
        } else {
          check("limit: a window whose server exceeds a limit", false)
        }
      } catch {
        report.append("limit: the tool could not be run: \(error)")
        passed = false
      }

      // NeoMac ▸ Acknowledgements shows every license text in the bundle.
      let acknowledgements = AcknowledgementsWindowController.shared
      acknowledgements.show()
      let licenses = acknowledgements.licenses
      let bundled =
        (try? FileManager.default.contentsOfDirectory(
          atPath: (Bundle.main.resourcePath ?? "") + "/Licenses")) ?? []
      report.append("licenses: \(licenses.map(\.name))")
      check(
        "licenses: every bundled text is listed",
        !licenses.isEmpty
          && licenses.count == bundled.filter { $0 != BundledLicense.manifestName }.count)
      check("licenses: Neovim's comes first", licenses.first?.name == "neovim")
      check(
        "licenses: Neovim's text is shown",
        acknowledgements.shownText.contains("Apache License"))
      if let luajit = licenses.firstIndex(where: { $0.name == "luajit" }) {
        acknowledgements.select(row: luajit)
        check(
          "licenses: choosing a component shows its text",
          acknowledgements.shownText.contains("LuaJIT"))
      } else {
        check("licenses: LuaJIT's is among them", false)
      }
      check("licenses: none is empty", licenses.allSatisfy { $0.text.count > 200 })
      for window in NSApp.windows where window.title == "Acknowledgements" { window.close() }

      // The socket is the user's alone.
      var information = stat()
      check(
        "cli: the socket's permissions are 0600",
        stat(socketPath, &information) == 0 && information.st_mode & 0o777 == 0o600)
      return passed
    }
  }
#endif
