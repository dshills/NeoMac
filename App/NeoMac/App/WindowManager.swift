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
    guard let device = MTLCreateSystemDefaultDevice() else {
      alert("NeoMac cannot draw on this Mac", "No Metal device is available.")
      return nil
    }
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

    do {
      let controller = try EditorWindowController(
        server: server, settings: settings, device: device)
      controller.onClosed = { [weak self] closed in self?.windowClosed(closed) }
      controller.onCloseCancelled = { [weak self] in self?.closeCancelled() }
      controllers.append(controller)
      controller.start(appVersion: AppDelegate.appVersion)
      return controller
    } catch {
      server.transport.close()
      server.child.terminate()
      alert("The editor window could not be created", "\(error)")
      return nil
    }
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

  private func alert(_ message: String, _ detail: String) {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = message
    alert.informativeText = detail
    alert.runModal()
  }
}
