import AppKit
import CLIProtocol
import NeoMacCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  let settings: NeoMacCore.Settings = {
    if PerfRun.isRequested { return PerfRun.makeSettings() }
    #if DEBUG
      if SelfTest.isRequested { return SelfTest.makeSettings() }
    #endif
    return Settings()
  }()
  private(set) lazy var windows: WindowManager = {
    if PerfRun.isRequested { return PerfRun.makeWindowManager(settings: settings) }
    #if DEBUG
      if SelfTest.isRequested { return SelfTest.makeWindowManager(settings: settings) }
    #endif
    return WindowManager(settings: settings)
  }()
  private var appearance: AppearanceController?
  private var settingsObserver: (any NSObjectProtocol)?
  private var shortcutsInMenu = MenuShortcuts()
  private var cliHandler: CLIRequestHandler?
  /// True once files have been asked for, at launch or later: a launch that opens files
  /// opens no empty window as well (SPEC.md WIN-2).
  private var hasOpenRequest = false

  static var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    rebuildMenu()
    let appearance = AppearanceController(settings: settings)
    appearance.onBackgroundShouldSync = { [weak self] dark in
      for controller in self?.windows.controllers ?? [] {
        controller.syncBackground(dark: dark)
      }
    }
    self.appearance = appearance
    // The menu follows changes to its key equivalents at once (SPEC.md MENU-2).
    settingsObserver = NotificationCenter.default.addObserver(
      forName: Settings.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.settings.menuShortcuts != self.shortcutsInMenu else { return }
        self.rebuildMenu()
      }
    }

    #if DEBUG
      if SelfTest.isRequested {
        // The self-test types keys, so it only ever runs against a clean Neovim, with
        // the app's own environment and a command-line socket of its own.
        cliHandler = CLIRequestHandler.start(windows: windows, socketPath: SelfTest.socketPath)
        Task {
          _ = await windows.open(WindowRequest())
          SelfTest.runIfRequested(delegate: self)
        }
        return
      }
    #endif

    if PerfRun.isRequested {
      // A measurement run: the app drives itself and exits (scripts/perf/collect.sh).
      cliHandler = CLIRequestHandler.start(windows: windows, socketPath: PerfRun.socketPath)
      PerfRun.run(delegate: self)
      return
    }

    cliHandler = CLIRequestHandler.start(windows: windows)
    let launchedByCLI = LaunchArguments.isLaunchedByCLI(CommandLine.arguments)
    // The login shell's environment is wanted for every window but the command-line
    // tool's, so it is fetched now unless the tool is what started the app (ENV-4).
    if !launchedByCLI { windows.loginEnvironment.start() }
    // Launched without files and not by the tool: one new window (SPEC.md WIN-2). Files
    // the app was launched to open have been asked for by now; the turn of the run loop
    // is for the case that they have not quite.
    DispatchQueue.main.async { [self] in
      guard !launchedByCLI, !hasOpenRequest, windows.controllers.isEmpty else { return }
      Task { await windows.newWindow() }
    }
  }

  /// Files from Finder, the Dock or `open -a` (SPEC.md OPEN-1).
  func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    guard !paths.isEmpty else { return }
    hasOpenRequest = true
    Task { await windows.openFiles(paths) }
  }

  private func rebuildMenu() {
    shortcutsInMenu = settings.menuShortcuts
    NSApp.mainMenu = MainMenu.make(shortcuts: shortcutsInMenu)
  }

  /// The command-line socket goes with the app, so that the tool finds no stale one.
  func applicationWillTerminate(_ notification: Notification) {
    cliHandler?.stop()
  }

  /// NeoMac keeps running with no editor windows (SPEC.md WIN-1).
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// Activating the app with no editor windows opens one (SPEC.md WIN-1).
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if windows.controllers.isEmpty { Task { await windows.newWindow() } }
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    windows.applicationShouldTerminate()
  }

  var frontController: EditorWindowController? { windows.frontController }

  // MARK: - Menu

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let command = MainMenu.command(of: menuItem) else { return true }
    switch command {
    case .copy:
      // Only when there is a selection to copy.
      guard let front = frontController, front.acceptsCommands else { return false }
      return front.modeName == "visual" || front.modeName == "visual_select"
    case .save, .close, .paste:
      // These run a command in the server: not while the window has none (OPEN-3).
      return frontController?.acceptsCommands == true
    case .closeWindow, .bigger, .smaller, .actualSize:
      return frontController != nil
    case .checkForUpdates:
      return false  // arrives with Sparkle, which needs the appcast address
    default:
      return true
    }
  }

  @objc func newWindow(_ sender: Any?) {
    Task { await windows.newWindow() }
  }

  @objc func saveBuffer(_ sender: Any?) {
    frontController?.runCommand("write")
  }

  @objc func closeBuffer(_ sender: Any?) {
    frontController?.runCommand("confirm quit")
  }

  @objc func closeWindow(_ sender: Any?) {
    frontController?.requestClose()
  }

  @objc func copySelection(_ sender: Any?) {
    frontController?.copySelection()
  }

  /// Does nothing when the pasteboard holds no text.
  @objc func pasteText(_ sender: Any?) {
    guard let text = NSPasteboard.general.string(forType: .string) else { return }
    frontController?.paste(text)
  }

  @objc func makeFontBigger(_ sender: Any?) {
    frontController?.makeFontBigger()
  }

  @objc func makeFontSmaller(_ sender: Any?) {
    frontController?.makeFontSmaller()
  }

  @objc func resetFontSize(_ sender: Any?) {
    frontController?.resetFontSize()
  }

  @objc func showSettings(_ sender: Any?) {
    SettingsWindowController.shared.show(settings: settings)
  }

  /// The standard About panel, with the version of the Neovim inside the bundle.
  @objc func showAbout(_ sender: Any?) {
    let credits = NSAttributedString(
      string: "Bundled Neovim: \(BundledNeovim.version ?? "not found")",
      attributes: [
        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
        .foregroundColor: NSColor.secondaryLabelColor,
      ])
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    NSApp.activate()
  }

  /// NeoMac ▸ Acknowledgements (SPEC.md LIC-2).
  @objc func showAcknowledgements(_ sender: Any?) {
    AcknowledgementsWindowController.shared.show()
  }
  @objc func checkForUpdates(_ sender: Any?) {}

  /// File ▸ Open…: the standard panel, for any number of files and folders; what is
  /// chosen is opened as files from Finder are (SPEC.md OPEN-4).
  @objc func openDocument(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.resolvesAliases = true
    guard panel.runModal() == .OK else { return }
    let paths = panel.urls.map(\.path)
    Task { await windows.openFiles(paths) }
  }

  /// File ▸ Connect to Server… (SPEC.md PROC-14).
  @objc func connectToServer(_ sender: Any?) {
    guard let address = ConnectPanel.ask() else { return }
    Task { await windows.openExternal(address: address) }
  }
}

/// What is known about the Neovim inside the app bundle.
enum BundledNeovim {
  /// Its version, such as `0.12.6`, read once by running it with `--version`.
  @MainActor static let version: String? = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ServerLauncher.bundledNvimPath)
    process.arguments = ["--version"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    // The first line is "NVIM v0.12.6".
    let firstLine = String(decoding: data, as: UTF8.self).split(separator: "\n").first ?? ""
    return firstLine.split(separator: " ").last.map { String($0.drop { $0 == "v" }) }
  }()
}
