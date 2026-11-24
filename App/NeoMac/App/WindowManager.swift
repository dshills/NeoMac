import AppKit
import Metal
import NeoMacCore
import NvimRPC

/// The editor windows: opening them, knowing which is in front, and closing them all when
/// the app quits (SPEC.md WIN-1 to WIN-3, PROC-13).
@MainActor
final class WindowManager {
  private let settings: Settings
  private(set) var controllers: [EditorWindowController] = []
  /// True between the user asking to quit and every window having closed or one refusing.
  private var isTerminating = false
  /// True while `applicationShouldTerminate` is asking each window to close.
  private var isAskingWindows = false

  init(settings: Settings) {
    self.settings = settings
  }

  /// The editor window menu actions apply to.
  var frontController: EditorWindowController? {
    controllers.first { $0.window.isKeyWindow }
      ?? controllers.first { $0.window.isMainWindow } ?? controllers.last
  }

  /// Opens an editor window with a new spawned server (SPEC.md WIN-3).
  /// - Parameter serverArguments: arguments for Neovim beyond those the settings give.
  @discardableResult
  func newWindow(serverArguments: [String] = []) -> EditorWindowController? {
    let server: ServerLauncher.Server
    do {
      server = try ServerLauncher.launch(settings: settings, cliArguments: serverArguments)
    } catch ServerCommand.Failure.notExecutable(let path) {
      // SPEC.md BUND-3: name the path; never fall back to the bundled binary.
      alert(
        "Neovim cannot be started",
        "\(path) does not exist or is not an executable file. "
          + "Check the Neovim binary setting.")
      return nil
    } catch let failure as POSIXFailure {
      // SPEC.md PROC-15: the binary and the system's error text.
      let path = settings.nvimPath.isEmpty ? ServerLauncher.bundledNvimPath : settings.nvimPath
      alert("Neovim cannot be started", "\(path): \(failure.message)")
      return nil
    } catch {
      alert("Neovim cannot be started", "\(error)")
      return nil
    }

    return open(.spawned(server)) {
      server.transport.close()
      server.child.terminate()
    }
  }

  /// Creates the window for a server and starts attaching to it.
  private func open(
    _ origin: EditorWindowController.Origin, onFailure cleanUp: () -> Void
  ) -> EditorWindowController? {
    guard let device = MTLCreateSystemDefaultDevice() else {
      cleanUp()
      alert("NeoMac cannot draw on this Mac", "No Metal device is available.")
      return nil
    }
    do {
      let controller = try EditorWindowController(
        origin: origin, settings: settings, device: device)
      controller.onClosed = { [weak self] closed in self?.windowClosed(closed) }
      controller.onCloseCancelled = { [weak self] in self?.closeCancelled() }
      controller.isAddressInUse = { [weak self] address, asking in
        self?.controller(attachedTo: address, otherThan: asking) != nil
      }
      controllers.append(controller)
      controller.start(appVersion: AppDelegate.appVersion)
      return controller
    } catch {
      cleanUp()
      alert("The editor window could not be created", "\(error)")
      return nil
    }
  }

  // MARK: - External servers

  /// The editor window attached to, or connecting to, the server at an address
  /// (SPEC.md PROC-17). Addresses are compared in their normalized form.
  func controller(
    attachedTo address: ServerAddress, otherThan asking: EditorWindowController? = nil
  ) -> EditorWindowController? {
    let wanted = address.normalized()
    return controllers.first { $0 !== asking && $0.serverAddress == wanted }
  }

  /// What became of a request to open a window on an external server.
  enum ExternalOpen {
    case opened(EditorWindowController)
    /// The server is already open in this window, which has been brought to the front.
    case alreadyOpen(EditorWindowController)
    /// No window was opened; the user has been told why.
    case failed
  }

  /// Opens an editor window attached to a server that is already running
  /// (SPEC.md PROC-14). A relative socket path is taken from the home directory.
  ///
  /// A failure to connect is reported in an alert with the address and the system's
  /// error text, and leaves no window. An address another window is on is not attached to
  /// again: an alert says so and that window comes to the front (PROC-17).
  @discardableResult
  func openExternal(address text: String) async -> ExternalOpen {
    let address = parseAddress(text).normalized()
    if let existing = controller(attachedTo: address) {
      return alreadyOpen(address, in: existing)
    }
    let transport: FDTransport
    do {
      // One attempt, with five seconds to succeed.
      transport = try await connect(to: address, timeout: .seconds(5))
    } catch {
      alert(
        "NeoMac could not connect to Neovim",
        "\(address.text): \(ConnectError.text(for: error))")
      return .failed
    }
    // Another request for the same address may have got there while this one connected.
    if let existing = controller(attachedTo: address) {
      transport.close()
      return alreadyOpen(address, in: existing)
    }
    guard
      let controller = open(
        .external(transport: transport, address: address), onFailure: { transport.close() })
    else { return .failed }
    return .opened(controller)
  }

  private func alreadyOpen(
    _ address: ServerAddress, in controller: EditorWindowController
  ) -> ExternalOpen {
    controller.window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    alert(
      "This Neovim server is already open in another window",
      "NeoMac is already attached to \(address.text). That window is now in front.",
      style: .informational)
    return .alreadyOpen(controller)
  }

  /// Quitting closes every window the way its close button does: each server is asked to
  /// quit and may ask the user about unsaved changes. The app quits when all have closed;
  /// if the user cancels in any window, it does not, and windows already closed stay
  /// closed (SPEC.md PROC-13).
  func applicationShouldTerminate() -> NSApplication.TerminateReply {
    guard !controllers.isEmpty else { return .terminateNow }
    // A window that is still starting closes at once, inside this loop. The answer for
    // those is given by this function's return value, not by a reply.
    isAskingWindows = true
    for controller in controllers { controller.requestClose() }
    isAskingWindows = false
    guard !controllers.isEmpty else { return .terminateNow }
    isTerminating = true
    return .terminateLater
  }

  private func windowClosed(_ controller: EditorWindowController) {
    controllers.removeAll { $0 === controller }
    if isTerminating && controllers.isEmpty {
      isTerminating = false
      NSApp.reply(toApplicationShouldTerminate: true)
    }
  }

  private func closeCancelled() {
    if isTerminating {
      isTerminating = false
      NSApp.reply(toApplicationShouldTerminate: false)
    }
  }

  /// Alerts are skipped in a self-test, which has no one to dismiss them, and recorded.
  private(set) var alertsShown: [String] = []

  private func alert(
    _ message: String, _ detail: String, style: NSAlert.Style = .critical
  ) {
    alertsShown.append("\(message): \(detail)")
    #if DEBUG
      if SelfTest.isRequested { return }
    #endif
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = message
    alert.informativeText = detail
    alert.runModal()
  }
}
