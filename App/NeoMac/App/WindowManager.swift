import AppKit
import Metal
import NeoMacCore
import NvimRPC
import NvimUI

/// What a new editor window with a spawned server is opened on.
struct WindowRequest {
  /// Files for Neovim to open, as its arguments.
  var files: [String] = []
  /// Arguments for Neovim beyond those the settings give: the ones after `--` on the
  /// command line (SPEC.md CLI-6).
  var nvimArguments: [String] = []
  /// The server's working directory; the home directory when nil.
  var workingDirectory: String?
  /// Who asked, which decides the server's environment (SPEC.md ENV-1).
  var origin = LoginEnvironmentSource.Origin.app
}

/// The editor windows: opening them, knowing which is in front, and closing them all when
/// the app quits (SPEC.md WIN-1 to WIN-3, PROC-13).
@MainActor
final class WindowManager {
  private let settings: Settings
  /// The login shell's environment, worked out once, and only if a window that is not
  /// from the command-line tool needs it (SPEC.md ENV-2, ENV-4).
  let loginEnvironment: LoginEnvironmentSource
  /// Arguments given to every server this manager starts, ahead of a request's own. Empty
  /// except in a self-test, which must never meet the user's configuration.
  private let argumentsForEveryServer: [String]
  /// False in a self-test or a measurement run, which have no one to dismiss an alert:
  /// what it would have said is kept in `alertsShown` instead.
  private let showsAlerts: Bool
  /// Called when a window with a spawned server has been created. For measurement.
  var onWindowOpened: ((EditorWindowController, WindowRequest) -> Void)?
  /// Whether new windows attach with multigrid, for a measurement run's record.
  var settingsMultigrid: Bool { settings.multigrid }
  private(set) var controllers: [EditorWindowController] = []
  /// True between the user asking to quit and every window having closed or one refusing.
  private var isTerminating = false
  /// True while `applicationShouldTerminate` is asking each window to close.
  private var isAskingWindows = false

  init(
    settings: Settings, loginEnvironment: LoginEnvironmentSource = LoginEnvironmentSource(),
    argumentsForEveryServer: [String] = [], showsAlerts: Bool = true
  ) {
    self.settings = settings
    self.loginEnvironment = loginEnvironment
    self.argumentsForEveryServer = argumentsForEveryServer
    self.showsAlerts = showsAlerts
  }

  /// The editor window menu actions apply to.
  var frontController: EditorWindowController? {
    controllers.first { $0.window.isKeyWindow }
      ?? controllers.first { $0.window.isMainWindow } ?? controllers.last
  }

  /// What became of a request to open a window.
  enum OpenOutcome {
    case opened(EditorWindowController)
    /// No window was opened; the user has been told why, in these words.
    case failed(String)
  }

  /// Opens an editor window with a new spawned server (SPEC.md WIN-3), as File ▸ New
  /// Window does.
  @discardableResult
  func newWindow() async -> EditorWindowController? {
    if case .opened(let controller) = await open(WindowRequest()) { return controller }
    return nil
  }

  /// Opens an editor window with a new spawned server.
  ///
  /// A window that is not from the command-line tool waits here for the login shell's
  /// environment, which has its own time limit (SPEC.md ENV-2).
  ///
  /// - Parameter refused: told why no window will be opened, before the alert that tells
  ///   the user (see `Refusal`).
  func open(_ request: WindowRequest, refused: Refusal? = nil) async -> OpenOutcome {
    let environment = await loginEnvironment.environment(for: request.origin)
    let server: ServerLauncher.Server
    do {
      server = try ServerLauncher.launch(
        settings: settings, files: request.files,
        cliArguments: argumentsForEveryServer + request.nvimArguments,
        environment: environment, workingDirectory: request.workingDirectory)
    } catch ServerCommand.Failure.notExecutable(let path) {
      // SPEC.md BUND-3: name the path; never fall back to the bundled binary.
      return .failed(
        refuse(
          "Neovim cannot be started",
          "\(path) does not exist or is not an executable file. "
            + "Check the Neovim binary setting.", telling: refused))
    } catch ServerCommand.Failure.notAbsolute(let path) {
      // SPEC.md BUND-3: a relative path is relative to nothing.
      return .failed(
        refuse(
          "Neovim cannot be started",
          "\(path) is not a full path. The Neovim binary setting takes a path that starts "
            + "with / or ~, or is left empty for the bundled Neovim.", telling: refused))
    } catch let failure as POSIXFailure {
      // SPEC.md PROC-15: the binary and the system's error text.
      let path = settings.nvimPath.isEmpty ? ServerLauncher.bundledNvimPath : settings.nvimPath
      return .failed(
        refuse("Neovim cannot be started", "\(path): \(failure.message)", telling: refused))
    } catch {
      return .failed(refuse("Neovim cannot be started", "\(error)", telling: refused))
    }

    let outcome = makeWindow(.spawned(server), from: request.origin, refused: refused) {
      server.transport.close()
      server.child.terminate()
    }
    if case .opened(let controller) = outcome { onWindowOpened?(controller, request) }
    return outcome
  }

  /// Creates the window for a server and starts attaching to it.
  private func makeWindow(
    _ origin: EditorWindowController.Origin, from source: LoginEnvironmentSource.Origin? = nil,
    refused: Refusal?, onFailure cleanUp: () -> Void
  ) -> OpenOutcome {
    guard let device = MTLCreateSystemDefaultDevice() else {
      cleanUp()
      return .failed(
        refuse(
          "NeoMac cannot draw on this Mac", "No Metal device is available.", telling: refused))
    }
    do {
      let controller = try EditorWindowController(
        origin: origin, settings: settings, device: device)
      controller.onClosed = { [weak self] closed in self?.windowClosed(closed) }
      controller.onCloseCancelled = { [weak self] in self?.closeCancelled() }
      controller.isAddressInUse = { [weak self] address, asking in
        self?.controller(attachedTo: address, otherThan: asking) != nil
      }
      // Once per launch, in the first window to attach whose server was started with the
      // app's own environment because the capture failed (SPEC.md ENV-3). A window for an
      // external server has no `source` and never asks; one from the tool is refused the
      // warning. A window asks at its first attach only: after a handover it is on a
      // server that NeoMac did not start. Nothing is waited for between asking and
      // sending, so the window is still attached to that server when the warning goes.
      var hasAsked = source == nil
      controller.onAttached = { [weak self, weak controller] in
        guard let self, let controller, let source, !hasAsked else { return }
        hasAsked = true
        if self.loginEnvironment.takeWarning(forWindowFrom: source) {
          controller.echoWarning(LoginEnvironmentSource.warningText)
        }
      }
      controllers.append(controller)
      controller.start(appVersion: AppDelegate.appVersion)
      return .opened(controller)
    } catch {
      cleanUp()
      return .failed(
        refuse("The editor window could not be created", "\(error)", telling: refused))
    }
  }

  // MARK: - Opening files

  /// Handles an open request: files from Finder, the Dock, `open -a` or File ▸ Open…
  /// (SPEC.md OPEN-1 to OPEN-4). They go to the frontmost window when the setting says so
  /// and there is one attached to a server; otherwise to one new window, whose server is
  /// given them all and starts in the first item's folder.
  func openFiles(_ paths: [String]) async {
    guard !paths.isEmpty else { return }
    let front = frontController
    let destination = OpenRequest.destination(
      setting: settings.openFilesIn, frontmostIsAttached: front?.acceptsCommands == true)
    if destination == .frontmostWindow, let front {
      front.dropFiles(paths)
      front.window.makeKeyAndOrderFront(nil)
      NSApp.activate()
    } else {
      _ = await open(
        WindowRequest(files: paths, workingDirectory: OpenRequest.workingDirectory(for: paths)))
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
    /// The server is already open in this window, which has been brought to the front;
    /// the user has been told so, in these words.
    case alreadyOpen(EditorWindowController, String)
    /// No window was opened; the user has been told why, in these words.
    case failed(String)
  }

  /// Opens an editor window attached to a server that is already running
  /// (SPEC.md PROC-14). A relative socket path is taken from the home directory.
  ///
  /// A failure to connect is reported in an alert with the address and the system's
  /// error text, and leaves no window. An address another window is on is not attached to
  /// again: an alert says so and that window comes to the front (PROC-17).
  ///
  /// - Parameter refused: told why no window will be opened, before the alert that tells
  ///   the user (see `Refusal`).
  @discardableResult
  func openExternal(address text: String, refused: Refusal? = nil) async -> ExternalOpen {
    let address = parseAddress(text).normalized()
    if let existing = controller(attachedTo: address) {
      return alreadyOpen(address, in: existing, refused: refused)
    }
    let transport: FDTransport
    do {
      // One attempt, with five seconds to succeed.
      transport = try await connect(to: address, timeout: .seconds(5))
    } catch {
      return .failed(
        refuse(
          "NeoMac could not connect to Neovim",
          "\(address.text): \(ConnectError.text(for: error))", telling: refused))
    }
    // Another request for the same address may have got there while this one connected.
    if let existing = controller(attachedTo: address) {
      transport.close()
      return alreadyOpen(address, in: existing, refused: refused)
    }
    switch makeWindow(
      .external(transport: transport, address: address), refused: refused,
      onFailure: { transport.close() })
    {
    case .opened(let controller): return .opened(controller)
    case .failed(let message): return .failed(message)
    }
  }

  private func alreadyOpen(
    _ address: ServerAddress, in controller: EditorWindowController, refused: Refusal?
  ) -> ExternalOpen {
    controller.window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    let message = refuse(
      "This Neovim server is already open in another window",
      "NeoMac is already attached to \(address.text). That window is now in front.",
      style: .informational, telling: refused)
    return .alreadyOpen(controller, message)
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

  /// Told why no window will be opened, in the words of the alert that is about to say
  /// so. It is called before that alert is shown: an alert waits for the user, and the
  /// command-line tool's reply must not (SPEC.md CLI-10).
  typealias Refusal = (String) -> Void

  /// Tells whoever asked for a window why there will be none, then tells the user with
  /// an alert. Returns what both were told.
  private func refuse(
    _ message: String, _ detail: String, style: NSAlert.Style = .critical,
    telling refused: Refusal?
  ) -> String {
    refused?(Self.alertText(message, detail))
    return alert(message, detail, style: style)
  }

  /// An alert's two parts as one line.
  private static func alertText(_ message: String, _ detail: String) -> String {
    "\(message): \(detail)"
  }

  /// Shows an alert and returns what it said, as one line.
  @discardableResult
  func alert(
    _ message: String, _ detail: String, style: NSAlert.Style = .critical
  ) -> String {
    let text = Self.alertText(message, detail)
    alertsShown.append(text)
    guard showsAlerts else { return text }
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = message
    alert.informativeText = detail
    alert.runModal()
    return text
  }
}
