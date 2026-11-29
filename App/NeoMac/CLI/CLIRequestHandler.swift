import AppKit
import CLIProtocol
import NeoMacCore

/// Acts on what the `neomac` tool asks for (SPEC.md CLI-3, CLI-5, CLI-7, CLI-9).
///
/// The socket, the framing and the checking of requests are in `CLIServer`; a request
/// that reaches here is valid. This makes the window and answers.
@MainActor
final class CLIRequestHandler {
  private let server: CLIServer

  private init(server: CLIServer) {
    self.server = server
  }

  /// Opens the socket and starts answering. If the socket cannot be created, one alert
  /// says that the command-line tool is unavailable and why, and the app carries on
  /// without it.
  static func start(
    windows: WindowManager, socketPath: String = CLISocket.defaultPath
  ) -> CLIRequestHandler? {
    do {
      let server = try CLIServer(path: socketPath) { [weak windows] request, connection in
        // Connections are served on threads of their own; windows belong to the main one.
        Task { @MainActor in
          guard let windows else {
            connection.close()
            return
          }
          await handle(request, connection, windows: windows)
        }
      }
      server.start()
      return CLIRequestHandler(server: server)
    } catch {
      let reason = (error as? CLISocket.Failure)?.message ?? "\(error)"
      windows.alert(
        "The neomac command-line tool is unavailable",
        "NeoMac could not create \(socketPath): \(reason). "
          + "Everything else works as usual.",
        style: .warning)
      return nil
    }
  }

  func stop() {
    server.stop()
  }

  private static func handle(
    _ request: CLIRequest, _ connection: CLIConnection, windows: WindowManager
  ) async {
    // A request is refused once. The window manager says why before it shows its alert,
    // so the tool has its answer while the alert is still on the screen (CLI-10); the
    // outcome it returns afterwards carries the same words.
    var replied = false
    func reject(_ message: String) {
      guard !replied else { return }
      replied = true
      connection.send(.rejected(protocolVersion: cliProtocolVersion, message: message))
      connection.close()
    }

    switch request.action {
    case .open:
      // The caller's directory, environment and files (CLI-3). The login shell is not
      // run for this window (ENV-4).
      let outcome = await windows.open(
        WindowRequest(
          files: request.files, nvimArguments: request.nvimArguments,
          workingDirectory: request.cwd, origin: .commandLine(environment: request.env)),
        refused: { reject($0) })
      switch outcome {
      case .failed(let message):
        // Already answered through `refused`. This is for a failure that did not go
        // through it, so that no request is ever left without a reply.
        reject(message)
      case .opened(let controller):
        connection.send(.accepted)
        guard request.wait else {
          connection.close()
          return
        }
        // The window closing ends the wait, with the status its last server left
        // (CLI-5). A restart or a connect in between does not: the window stays.
        controller.whenClosed { status in
          connection.send(.closed(status: status))
          connection.close()
        }
      }

    case .connect:
      // A connection that fails, or an address another window is on, leaves no window:
      // the user gets the alert and the tool the same words (CLI-7).
      switch await windows.openExternal(address: request.server, refused: { reject($0) }) {
      case .opened:
        connection.send(.accepted)
        connection.close()
      case .alreadyOpen(_, let message), .failed(let message):
        // As above: already answered, unless a failure did not go through `refused`.
        reject(message)
      }
    }
  }
}
