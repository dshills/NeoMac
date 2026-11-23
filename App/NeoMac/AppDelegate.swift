import AppKit
import Metal
import NeoMacCore
import NvimRPC

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let settings = Settings()
  private var controllers: [EditorWindowController] = []
  /// True between the user asking to quit and every window having closed or one refusing.
  private var isTerminating = false

  static var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.mainMenu = makeMainMenu()
    newWindow(nil)
    #if DEBUG
      SelfTest.runIfRequested(delegate: self)
    #endif
  }

  /// NeoMac keeps running with no editor windows (SPEC.md WIN-1).
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if controllers.isEmpty { newWindow(nil) }
    return true
  }

  /// Quitting closes every window the way its close button does: each server is asked to
  /// quit and may ask the user about unsaved changes (SPEC.md PROC-11).
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !controllers.isEmpty else { return .terminateNow }
    isTerminating = true
    for controller in controllers { controller.requestClose() }
    return .terminateLater
  }

  // MARK: - Windows

  var frontController: EditorWindowController? {
    controllers.first { $0.window.isKeyWindow } ?? controllers.last
  }

  @objc func newWindow(_ sender: Any?) {
    guard let device = MTLCreateSystemDefaultDevice() else {
      alert("NeoMac cannot draw on this Mac", "No Metal device is available.")
      return
    }
    var arguments: [String] = []
    #if DEBUG
      // The self-test types keys, so it only ever runs against a clean Neovim.
      if SelfTest.isRequested { arguments = SelfTest.serverArguments }
    #endif
    let server: ServerLauncher.Server
    do {
      server = try ServerLauncher.launch(settings: settings, cliArguments: arguments)
    } catch ServerCommand.Failure.notExecutable(let path) {
      // SPEC.md BUND-3: name the path; never fall back to the bundled binary.
      alert(
        "Neovim cannot be started",
        "\(path) does not exist or is not an executable file. "
          + "Check the Neovim binary setting.")
      return
    } catch let failure as POSIXFailure {
      // SPEC.md PROC-15: the binary and the system's error text.
      let path = settings.nvimPath.isEmpty ? ServerLauncher.bundledNvimPath : settings.nvimPath
      alert("Neovim cannot be started", "\(path): \(failure.message)")
      return
    } catch {
      alert("Neovim cannot be started", "\(error)")
      return
    }

    do {
      let controller = try EditorWindowController(
        server: server, settings: settings, device: device)
      controller.onClosed = { [weak self] closed in self?.windowClosed(closed) }
      controller.onCloseCancelled = { [weak self] in self?.closeCancelled() }
      controllers.append(controller)
      controller.start(appVersion: Self.appVersion)
    } catch {
      server.transport.close()
      server.child.terminate()
      alert("NeoMac cannot draw on this Mac", "\(error)")
    }
  }

  @objc func closeWindow(_ sender: Any?) {
    frontController?.requestClose()
  }

  private func windowClosed(_ controller: EditorWindowController) {
    controllers.removeAll { $0 === controller }
    if isTerminating && controllers.isEmpty {
      NSApp.reply(toApplicationShouldTerminate: true)
    }
  }

  /// A window stayed open, so the app does not quit.
  private func closeCancelled() {
    if isTerminating {
      isTerminating = false
      NSApp.reply(toApplicationShouldTerminate: false)
    }
  }

  private func alert(_ message: String, _ detail: String) {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = message
    alert.informativeText = detail
    alert.runModal()
  }

  // MARK: - Menu

  /// A minimal menu bar. The full one, with editable key equivalents, comes in a later
  /// phase.
  private func makeMainMenu() -> NSMenu {
    let mainMenu = NSMenu()

    let appItem = NSMenuItem()
    let appMenu = NSMenu()
    appMenu.addItem(
      withTitle: "Quit NeoMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    mainMenu.addItem(appItem)

    let fileItem = NSMenuItem()
    let fileMenu = NSMenu(title: "File")
    fileMenu.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "n")
    fileMenu.addItem(
      withTitle: "Close Window", action: #selector(closeWindow(_:)), keyEquivalent: "w")
    fileItem.submenu = fileMenu
    mainMenu.addItem(fileItem)
    return mainMenu
  }
}
