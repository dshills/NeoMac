import Foundation
import NeoMacCore
import NvimRPC

/// Starts the Neovim server for a new editor window (SPEC.md PROC-2, BUND-3).
enum ServerLauncher {
  struct Server {
    let transport: FDTransport
    let child: ChildProcess
    let command: ServerCommand
    /// The directory the server was started in.
    let workingDirectory: String
  }

  /// The Neovim inside the app bundle (SPEC.md BUND-1).
  static var bundledNvimPath: String {
    (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
      .appendingPathComponent("nvim/bin/nvim").path
  }

  /// - Throws: `ServerCommand.Failure` when the binary's path is relative or cannot be run, and
  ///   `POSIXFailure` when the system could not start the process (SPEC.md PROC-15).
  static func launch(
    settings: Settings, files: [String] = [], cliArguments: [String] = [],
    environment: [String: String]? = nil, workingDirectory: String? = nil
  ) throws -> Server {
    let command = try ServerCommand.make(
      configuredPath: settings.nvimPath, bundledPath: bundledNvimPath,
      extraArguments: settings.nvimExtraArguments, cliArguments: cliArguments, files: files)
    // The environment is passed through as it is; in particular NVIM_APPNAME is neither
    // set nor changed (SPEC.md PLAT-7). Until the login environment is captured in a
    // later phase, the app's own environment is used.
    let directory = workingDirectory ?? NSHomeDirectory()
    let (transport, child) = try spawn(
      executable: command.executable, arguments: command.arguments,
      environment: environment ?? ProcessInfo.processInfo.environment,
      cwd: directory)
    return Server(
      transport: transport, child: child, command: command, workingDirectory: directory)
  }
}
