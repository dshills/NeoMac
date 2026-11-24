import AppKit
import NeoMacCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  let settings = Settings()
  private(set) lazy var windows = WindowManager(settings: settings)
  private var appearance: AppearanceController?
  private var settingsObserver: (any NSObjectProtocol)?
  private var shortcutsInMenu = MenuShortcuts()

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

    var arguments: [String] = []
    #if DEBUG
      // The self-test types keys, so it only ever runs against a clean Neovim.
      if SelfTest.isRequested { arguments = SelfTest.serverArguments }
    #endif
    // Launched without files: one new window (SPEC.md WIN-2).
    windows.newWindow(serverArguments: arguments)
    #if DEBUG
      SelfTest.runIfRequested(delegate: self)
    #endif
  }

  private func rebuildMenu() {
    shortcutsInMenu = settings.menuShortcuts
    NSApp.mainMenu = MainMenu.make(shortcuts: shortcutsInMenu)
  }

  /// NeoMac keeps running with no editor windows (SPEC.md WIN-1).
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// Activating the app with no editor windows opens one (SPEC.md WIN-1).
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if windows.controllers.isEmpty { windows.newWindow() }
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
      let mode = frontController?.modeName
      return mode == "visual" || mode == "visual_select"
    case .save, .close, .closeWindow, .paste, .bigger, .smaller, .actualSize:
      return frontController != nil
    case .acknowledgements, .checkForUpdates, .open:
      return false  // arrive in later phases
    default:
      return true
    }
  }

  @objc func newWindow(_ sender: Any?) {
    windows.newWindow()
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

  @objc func showAcknowledgements(_ sender: Any?) {}
  @objc func checkForUpdates(_ sender: Any?) {}
  @objc func openDocument(_ sender: Any?) {}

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
