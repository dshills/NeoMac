#if DEBUG
  import AppKit
  import CoreGraphics
  import ImageIO
  import Metal
  import NeoMacCore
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

    /// The settings of a self-test launch: the defaults, in a store of its own, so that
    /// it neither goes by what the user has chosen nor changes it.
    static func makeSettings() -> NeoMacCore.Settings {
      let name = "com.dshills.neomac.selftest"
      // Never the user's own store: a run that cannot have its own does not run.
      guard let defaults = UserDefaults(suiteName: name) else {
        fatalError("no settings store named \(name)")
      }
      defaults.removePersistentDomain(forName: name)
      return NeoMacCore.Settings(defaults: defaults)
    }

    /// The window manager of a self-test launch: every server it starts is a clean
    /// Neovim, and the login shell, and with it the user's startup files, is never run;
    /// the app's own environment stands in for the shell's.
    static func makeWindowManager(settings: NeoMacCore.Settings) -> WindowManager {
      let own = ProcessInfo.processInfo.environment
      return WindowManager(
        settings: settings,
        loginEnvironment: LoginEnvironmentSource { .init(environment: own, succeeded: true) },
        argumentsForEveryServer: serverArguments, showsAlerts: false)
    }

    /// The socket the self-test's command-line checks use, so that a NeoMac the user has
    /// running keeps its own.
    static var socketPath: String {
      (ProcessInfo.processInfo.environment["NEOMAC_SELF_TEST"] ?? NSTemporaryDirectory())
        + "/cli.sock"
    }

    static func runIfRequested(delegate: AppDelegate) {
      guard let directory = ProcessInfo.processInfo.environment["NEOMAC_SELF_TEST"],
        !directory.isEmpty
      else { return }
      Task { @MainActor in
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

        @MainActor func closeSettings() {
          for window in NSApp.windows where window.title == "Settings" { window.close() }
        }
        guard let controller = delegate.frontController else {
          report.append("no window")
          finish(2)
        }
        await wait { controller.state != .starting }
        report.append("state after attach: \(controller.state)")
        report.append("server pid: \(controller.serverPID ?? 0)")
        report.append("server command: \(controller.serverCommand?.executable ?? "none")")
        report.append("server arguments: \(controller.serverCommand?.arguments ?? [])")
        guard controller.state == .attached else { finish(1) }
        report.append("grid of a new window: \(controller.view.fittingGridSize)")

        // The menu bar.
        let menu = NSApp.mainMenu
        report.append("menus: \(menu?.items.map(\.title) ?? [])")
        var equivalents: [String] = []
        var copyItem: NSMenuItem?
        for top in menu?.items ?? [] {
          for item in top.submenu?.items ?? [] where !item.isSeparatorItem {
            if MainMenu.command(of: item) == .copy { copyItem = item }
            if !item.keyEquivalent.isEmpty, let command = MainMenu.command(of: item) {
              equivalents.append(
                "\(command.rawValue)=\(delegate.settings.menuShortcuts.shortcut(for: command)?.display ?? "?")"
              )
            }
          }
        }
        report.append("key equivalents: \(equivalents.joined(separator: " "))")
        // The items macOS puts in the menu bar itself, whose chords cannot be given to
        // one of NeoMac's (MENU-2). What they are depends on the macOS version.
        let provided = MainMenu.systemItems().map { "\($0.name)=\($0.shortcut.display)" }
        report.append("key equivalents of items macOS provides: \(provided)")
        if let copyItem {
          report.append("Copy enabled in normal mode: \(delegate.validateMenuItem(copyItem))")
        }

        // File ▸ Save in a buffer with no name: Neovim shows its own error (E32).
        @MainActor func screenText() -> String {
          guard let snapshot = controller.view.shownSnapshot,
            let size = Compositor.screenSize(snapshot)
          else { return "" }
          return (0..<size.rows).map { row in
            (0..<size.columns).map { Compositor.composedText(snapshot, row: row, col: $0) ?? "" }
              .joined()
          }.joined(separator: "\n")
        }
        controller.sendForSelfTest("ix<Esc>")
        delegate.saveBuffer(nil)
        await wait { screenText().contains("E32") }
        report.append("Save with no file name shows E32 in Neovim: \(screenText().contains("E32"))")
        report.append(
          "alerts or sheets shown by the app: \(NSApp.windows.filter { $0.isSheet || $0 is NSPanel }.count)"
        )
        controller.sendForSelfTest("u")

        // The proxy icon: the file being edited, and whether it has unsaved changes.
        let file = directory + "/proxy test.txt"
        try? "saved\n".write(toFile: file, atomically: true, encoding: .utf8)
        controller.sendForSelfTest(":edit! \(file.replacingOccurrences(of: " ", with: "\\ "))<CR>")
        await wait { controller.window.representedURL?.lastPathComponent == "proxy test.txt" }
        report.append(
          "represented file: \(controller.window.representedURL?.lastPathComponent ?? "none")")
        report.append("edited before a change: \(controller.window.isDocumentEdited)")
        controller.sendForSelfTest("ochanged<Esc>")
        await wait { controller.window.isDocumentEdited }
        report.append("edited after a change: \(controller.window.isDocumentEdited)")
        if let copyItem {
          controller.sendForSelfTest("v")
          await wait { controller.modeName == "visual" }
          report.append("Copy enabled in visual mode: \(delegate.validateMenuItem(copyItem))")
          controller.sendForSelfTest("<Esc>")
        }
        controller.sendForSelfTest(":enew!<CR>")
        await wait { controller.window.representedURL == nil }
        report.append(
          "represented file for an unnamed buffer: \(controller.window.representedURL?.lastPathComponent ?? "none")"
        )

        // The Settings window, saved to a file as it is on screen. Drawing its view into
        // a bitmap is the fallback, and is not a true picture: it leaves out what the
        // window server composes, so the selected tab's label, which sits under a glass
        // capsule, is hidden.
        delegate.showSettings(nil)
        try? await Task.sleep(for: .milliseconds(400))
        let settingsPath = directory + "/settings.png"
        if let number = SettingsWindowController.shared.windowNumber,
          let size = writeScreenImage(ofWindow: number, to: settingsPath)
        {
          report.append("settings window drawn: true, from the screen, \(size) pixels")
        } else if let content = SettingsWindowController.shared.contentView,
          let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)
        {
          content.cacheDisplay(in: content.bounds, to: bitmap)
          let written =
            (try? bitmap.representation(using: .png, properties: [:])?.write(
              to: URL(fileURLWithPath: settingsPath))) != nil
          report.append("settings window drawn: \(written), from its view")
        }
        closeSettings()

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

        // A Command chord whose menu item is disabled is consumed: the item does nothing
        // and the chord is not sent to Neovim (KEY-8). Copy is disabled in normal mode.
        if let chord = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: "c",
          charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 0x08)
        {
          let sentBeforeChord = view.keysSent
          // Whether the app is in front, and the window key, before and after: a run
          // started while another app is in use may never be given the keyboard, and
          // that must be told apart from the chord taking it away.
          let focusBefore = (NSApp.isActive, view.window?.isKeyWindow == true)
          let claimed = view.performKeyEquivalent(with: chord)
          report.append(
            "Command-C with Copy disabled: consumed \(claimed), inputs sent "
              + "\(view.keysSent - sentBeforeChord), view has the keyboard "
              + "\(view.window?.firstResponder === view)")
          report.append(
            "focus around Command-C: app active \(focusBefore.0) -> \(NSApp.isActive), "
              + "window key \(focusBefore.1) -> \(view.window?.isKeyWindow == true)")
        }

        // A click: left button down and up over row 0, column 6 of the screen. With the
        // mouse on, Neovim moves its cursor to that cell.
        await wait { view.mouseEnabled }
        report.append("mouse enabled: \(view.mouseEnabled)")
        let cell = view.cellSize
        /// Left button down and up over a cell of row 0 of the screen.
        @MainActor func click(column: Double, holding flags: NSEvent.ModifierFlags = []) {
          let point = view.convert(
            NSPoint(x: cell.width * (column + 0.5), y: view.bounds.height - cell.height * 0.5),
            to: nil)
          for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
              with: type, location: point, modifierFlags: flags,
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
        }
        click(column: 6)
        await wait { view.shownSnapshot?.cursor?.row == 0 && view.shownSnapshot?.cursor?.col == 6 }
        if let cursor = view.shownSnapshot?.cursor {
          report.append(
            "cursor after clicking row 0, column 6: row \(cursor.row), column \(cursor.col)")
        }
        report.append("grids: \(view.shownSnapshot?.grids.map(\.id).sorted() ?? [])")

        // A Command-click on a link that cannot be opened (REND-16): the link is asked for
        // once, the failure is signalled once, and the click is not Neovim's, so the cursor
        // stays where the click before left it. Nothing is opened and no sound is played:
        // the view's two hooks are replaced for the check.
        let namespace = "vim.api.nvim_create_namespace('neomac-self-test')"
        controller.sendForSelfTest(
          ":lua vim.api.nvim_buf_set_extmark(0, \(namespace), 0, 0, "
            + "{end_col = 3, url = 'https://example.invalid/self-test'})<CR>")
        @MainActor func linkAtColumnOne() -> String? {
          guard let snapshot = view.shownSnapshot,
            let hit = Compositor.hit(snapshot, row: 0, col: 1), let grid = snapshot.grid(hit.grid)
          else { return nil }
          return snapshot.highlights[grid.cell(row: hit.row, col: hit.col).hl].url
        }
        await wait { linkAtColumnOne() != nil }
        var asked: [String] = []
        var failures = 0
        let hooks = (view.openLink, view.linkFailed)
        view.openLink = { url in
          asked.append(url.absoluteString)
          return false
        }
        view.linkFailed = { failures += 1 }
        click(column: 1, holding: .command)
        // Long enough for a click that was wrongly sent to move the cursor.
        try? await Task.sleep(for: .milliseconds(200))
        (view.openLink, view.linkFailed) = hooks
        let after = view.shownSnapshot?.cursor
        report.append(
          "Command-click on a link that cannot be opened: link in the cell "
            + "\(linkAtColumnOne() ?? "none"), asked to open \(asked), failures signalled "
            + "\(failures), cursor row \(after?.row ?? -1), column \(after?.col ?? -1)")
        controller.sendForSelfTest(
          ":lua vim.api.nvim_buf_clear_namespace(0, \(namespace), 0, -1)<CR>")
        await wait { linkAtColumnOne() == nil }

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
        // By now a command long enough to wrap has been typed, so the message grid has
        // text in the row just under the screen; the window is not a whole number of
        // rows high. None of it may show in the strip below the last row (GRID-8).
        if let stray = pixelsDrawnOutsideTheScreen(of: controller) {
          report.append("nothing is drawn outside the screen: \(stray == 0) (\(stray) pixels)")
        } else {
          report.append("nothing is drawn outside the screen: not checked, no frame to look at")
        }

        controller.sendForSelfTest(":qa!<CR>")
        await wait { controller.state == .closed }
        report.append("state after :qa!: \(controller.state)")
        report.append("windows left: \(NSApp.windows.filter(\.isVisible).count)")
        guard controller.state == .closed else { finish(1) }

        let scenes = await checkScenes(delegate: delegate, directory: directory, report: &report)
        let handover = await checkHandover(delegate: delegate, report: &report)
        let files = await checkFilesAndCLI(
          delegate: delegate, directory: directory, report: &report)
        report.append("windows left at the end: \(delegate.windows.controllers.count)")
        finish(scenes && handover && files && delegate.windows.controllers.isEmpty ? 0 : 1)
      }
    }

    /// Saves a window as the window server shows it. An app may read its own windows
    /// without the screen-recording permission. The call is looked up by name: the SDK
    /// no longer declares it, and its replacement asks for that permission.
    /// - Returns: the image's size in pixels; nil when the call is gone or gives no image.
    private static func writeScreenImage(ofWindow number: Int, to path: String) -> String? {
      // CGImageRef CGWindowListCreateImage(CGRect, CGWindowListOption, CGWindowID,
      // CGWindowImageOption), with the values CGWindow.h gives its options.
      typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
      let listOptionIncludingWindow: UInt32 = 1 << 3  // kCGWindowListOptionIncludingWindow
      let imageBoundsIgnoreFraming: UInt32 = 1 << 0  // kCGWindowImageBoundsIgnoreFraming
      // -2 is RTLD_DEFAULT: every image the process has loaded.
      guard
        let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
      else { return nil }
      let create = unsafeBitCast(symbol, to: CreateImage.self)
      guard
        let image = create(
          .null, listOptionIncludingWindow, UInt32(number), imageBoundsIgnoreFraming)?
          .takeRetainedValue(),
        image.width > 0, image.height > 0,
        let destination = CGImageDestinationCreateWithURL(
          URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination) ? "\(image.width) x \(image.height)" : nil
    }

    /// Draws the view's current state into an offscreen texture the size of the view.
    /// - Returns: the pixels as BGRA, rows from the top; nil when the frame cannot be drawn.
    private static func drawFrame(
      of controller: EditorWindowController
    ) -> (bytes: [UInt8], width: Int, height: Int)? {
      let renderer = controller.view.renderer
      let size = controller.view.bounds.size
      let width = Int(size.width * renderer.scale)
      let height = Int(size.height * renderer.scale)
      guard width > 0, height > 0, let target = renderer.makeTarget(width: width, height: height),
        let commandBuffer = renderer.draw(into: target)
      else { return nil }
      commandBuffer.waitUntilCompleted()
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      target.getBytes(
        &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
      return (bytes, width, height)
    }

    /// How many pixels of the view outside the screen (grid 1's area) are anything but
    /// the default background (SPEC.md GRID-8). Nil when there is no frame to look at.
    static func pixelsDrawnOutsideTheScreen(of controller: EditorWindowController) -> Int? {
      guard let snapshot = controller.view.shownSnapshot,
        let screen = Compositor.screenSize(snapshot), let frame = drawFrame(of: controller)
      else { return nil }
      let metrics = controller.view.renderer.metrics
      let right = min(frame.width, screen.columns * metrics.cellWidth)
      let bottom = min(frame.height, screen.rows * metrics.cellHeight)
      let background = snapshot.defaultColors.background
      var stray = 0
      for y in 0..<frame.height {
        for x in (y < bottom ? right : 0)..<frame.width {
          let index = (y * frame.width + x) * 4
          if frame.bytes[index] != background.blue || frame.bytes[index + 1] != background.green
            || frame.bytes[index + 2] != background.red
          {
            stray += 1
          }
        }
      }
      return stray
    }

    /// Draws the view's current state into an offscreen texture and saves it as a PNG.
    static func writeFrame(of controller: EditorWindowController, to path: String) -> Bool {
      guard let frame = drawFrame(of: controller) else { return false }
      var bytes = frame.bytes
      let (width, height) = (frame.width, frame.height)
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
