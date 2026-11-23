#if DEBUG
  import AppKit
  import CoreGraphics
  import ImageIO
  import Metal
  import NvimUI
  import UniformTypeIdentifiers

  /// A check of the whole path, window to Neovim and back to pixels, that needs no one at
  /// the keyboard. Debug builds only.
  ///
  /// Started with `NEOMAC_SELF_TEST=<directory>` in the environment, the app types into its
  /// first window, writes what it then shows to `<directory>/frame.png` and a few facts to
  /// `<directory>/report.txt`, quits Neovim with `:qa!`, and exits when the window has closed.
  ///
  /// It types keys, so it must never meet a real configuration: a self-test launch always
  /// starts Neovim with `serverArguments`, whatever the settings say.
  @MainActor
  enum SelfTest {
    /// True when this launch is a self-test. Checked before any window is opened.
    static var isRequested: Bool {
      !(ProcessInfo.processInfo.environment["NEOMAC_SELF_TEST"] ?? "").isEmpty
    }

    /// No user configuration, no plugins from user directories, no shada, no swap file.
    static let serverArguments = ["--clean", "-n"]

    static func runIfRequested(delegate: AppDelegate) {
      guard let directory = ProcessInfo.processInfo.environment["NEOMAC_SELF_TEST"],
        !directory.isEmpty
      else { return }
      Task {
        var report: [String] = []
        /// Writes the report and ends the process. `exit` runs no `defer`, so every way
        /// out goes through here.
        func finish(_ status: Int32) -> Never {
          try? report.joined(separator: "\n").appending("\n").write(
            toFile: directory + "/report.txt", atomically: true, encoding: .utf8)
          exit(status)
        }
        /// Polls until `condition` holds, for at most five seconds.
        @MainActor func wait(until condition: @MainActor () -> Bool) async {
          for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(25))
          }
        }

        guard let controller = delegate.frontController else {
          report.append("no window")
          finish(2)
        }
        await wait { controller.state != .starting }
        report.append("state after attach: \(controller.state)")
        report.append("server pid: \(controller.serverPID)")
        report.append("server command: \(controller.serverCommand.executable)")
        report.append("server arguments: \(controller.serverCommand.arguments)")
        guard controller.state == .attached else { finish(1) }

        controller.sendForSelfTest("iHello from NeoMac<Esc>")

        // Real key-down events through the view: "o" in normal mode is a direct key
        // (by default the input method is used in text-entry modes only), then "k", "e",
        // "y" and Shift-1 in insert mode go through the text input system, and Escape is
        // a named key.
        let view = controller.view
        @MainActor func press(_ keyCode: UInt16, _ characters: String, shift: Bool = false) {
          guard
            let event = NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
              timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: view.window?.windowNumber ?? 0,
              context: nil, characters: characters,
              charactersIgnoringModifiers: characters.lowercased(), isARepeat: false,
              keyCode: keyCode)
          else { return }
          view.keyDown(with: event)
        }
        let sentBefore = view.keysSent
        press(0x1f, "o")
        // Insert mode has to be current before the next keys are routed.
        await wait { view.modeName == "insert" }
        report.append("mode after o: \(view.modeName)")
        press(0x28, "k")
        press(0x0e, "e")
        press(0x10, "y")
        press(0x12, "!", shift: true)
        press(0x35, "\u{1b}")
        report.append("inputs sent for 6 key-downs: \(view.keysSent - sentBefore)")
        await wait { view.modeName == "normal" }

        // A click: left button down and up over row 0, column 6 of the screen. With the
        // mouse on, Neovim moves its cursor to that cell.
        await wait { view.mouseEnabled }
        report.append("mouse enabled: \(view.mouseEnabled)")
        let cell = view.cellSize
        let point = view.convert(
          NSPoint(x: cell.width * 6.5, y: view.bounds.height - cell.height * 0.5), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)
          {
            if type == .leftMouseDown {
              view.mouseDown(with: event)
            } else {
              view.mouseUp(with: event)
            }
          }
        }
        await wait { view.shownSnapshot?.cursor?.row == 0 && view.shownSnapshot?.cursor?.col == 6 }
        if let cursor = view.shownSnapshot?.cursor {
          report.append(
            "cursor after clicking row 0, column 6: row \(cursor.row), column \(cursor.col)")
        }
        report.append("grids: \(view.shownSnapshot?.grids.map(\.id).sorted() ?? [])")

        // A split (its separator is drawn from geometry) and a font change through
        // guifont, which must change the grid's size while the window keeps its own.
        let gridBefore = view.fittingGridSize
        let frameBefore = controller.window.frame
        controller.sendForSelfTest(":vsplit<CR>:set guifont=Menlo:h15<CR>")
        await wait { view.fittingGridSize != gridBefore }
        report.append(
          "font after guifont=Menlo:h15: \(view.renderer.fontSet.familyName) \(view.renderer.fontSet.size)"
        )
        report.append("grid before and after: \(gridBefore) -> \(view.fittingGridSize)")
        report.append("window frame unchanged: \(controller.window.frame == frameBefore)")
        await wait {
          guard let snapshot = view.shownSnapshot, let size = Compositor.screenSize(snapshot) else {
            return false
          }
          return size.columns == view.fittingGridSize.columns
            && size.rows == view.fittingGridSize.rows
        }
        if let snapshot = view.shownSnapshot, let size = Compositor.screenSize(snapshot) {
          report.append("neovim's screen: \(size.columns) x \(size.rows)")
        }

        controller.sendForSelfTest(":set title titlestring=self-test<CR>")
        // The title arriving shows the round trip is complete; then let the frame settle.
        await wait { controller.window.title == "self-test" }
        try? await Task.sleep(for: .milliseconds(100))

        report.append("window title: \(controller.window.title)")
        report.append("window visible: \(controller.window.isVisible)")
        report.append("window is key: \(controller.window.isKeyWindow)")
        report.append(
          "first responder is the view: \(controller.window.firstResponder === controller.view)")
        report.append("view size: \(controller.view.bounds.size)")
        report.append("grid size: \(controller.view.fittingGridSize)")
        report.append("scale: \(controller.view.renderer.scale)")
        report.append("cell: \(controller.view.renderer.metrics)")
        if let snapshot = view.shownSnapshot, let size = Compositor.screenSize(snapshot) {
          for row in 0..<min(2, size.rows) {
            let text = (0..<size.columns).map {
              Compositor.composedText(snapshot, row: row, col: $0) ?? ""
            }.joined()
            report.append("row \(row): \(text.trimmingCharacters(in: .whitespaces))")
          }
        }
        report.append("frame written: \(writeFrame(of: controller, to: directory + "/frame.png"))")

        controller.sendForSelfTest(":qa!<CR>")
        await wait { controller.state == .closed }
        report.append("state after :qa!: \(controller.state)")
        report.append("windows left: \(NSApp.windows.filter(\.isVisible).count)")
        finish(controller.state == .closed ? 0 : 1)
      }
    }

    /// Draws the view's current state into an offscreen texture and saves it as a PNG.
    private static func writeFrame(of controller: EditorWindowController, to path: String) -> Bool {
      let renderer = controller.view.renderer
      let size = controller.view.bounds.size
      let width = Int(size.width * renderer.scale)
      let height = Int(size.height * renderer.scale)
      guard width > 0, height > 0, let target = renderer.makeTarget(width: width, height: height),
        let commandBuffer = renderer.draw(into: target)
      else { return false }
      commandBuffer.waitUntilCompleted()
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      target.getBytes(
        &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
      guard
        let context = CGContext(
          data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue),
        let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithURL(
          URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
      else { return false }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination)
    }
  }
#endif
