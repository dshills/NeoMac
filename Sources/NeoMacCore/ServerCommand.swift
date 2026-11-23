import Foundation

/// The command line for a spawned server (SPEC.md PROC-2).
public struct ServerCommand: Sendable, Equatable {
  public var executable: String
  public var arguments: [String]

  public init(executable: String, arguments: [String]) {
    self.executable = executable
    self.arguments = arguments
  }

  public enum Failure: Error, Equatable, Sendable {
    /// The binary to run does not exist or is not an executable file (SPEC.md BUND-3).
    case notExecutable(path: String)
  }

  /// Chooses the binary and builds the arguments.
  ///
  /// The "Neovim binary" setting is used when it is not empty, and the bundled binary
  /// otherwise. A configured path that cannot be run is an error naming that path; the
  /// bundled binary is never used in its place (BUND-3).
  ///
  /// - Parameters:
  ///   - configuredPath: the "Neovim binary" setting.
  ///   - extraArguments: the "Extra Neovim arguments" setting, split here on whitespace.
  ///   - cliArguments: the arguments after `--` on the command line.
  ///   - files: the paths to open.
  ///   - isExecutableFile: whether a path names a file this process may execute.
  public static func make(
    configuredPath: String, bundledPath: String, extraArguments: String = "",
    cliArguments: [String] = [], files: [String] = [],
    isExecutableFile: (String) -> Bool = ServerCommand.isExecutableFile
  ) throws -> ServerCommand {
    let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let path = trimmed.isEmpty ? bundledPath : (trimmed as NSString).expandingTildeInPath
    guard isExecutableFile(path) else { throw Failure.notExecutable(path: path) }
    let extra = extraArguments.split(whereSeparator: \.isWhitespace).map(String.init)
    return ServerCommand(executable: path, arguments: ["--embed"] + extra + cliArguments + files)
  }

  /// True for an existing regular file (or a link to one) that this process may execute.
  public static func isExecutableFile(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
      && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
  }
}

/// How many cells fit a window (SPEC.md WIN-4).
public enum GridSize {
  public static let minimumColumns = 20
  public static let minimumRows = 4

  /// The whole number of columns and rows that fit `content`, never fewer than 20 by 4.
  public static func fitting(
    contentWidth: Int, contentHeight: Int, cellWidth: Int, cellHeight: Int
  ) -> (columns: Int, rows: Int) {
    (
      max(minimumColumns, contentWidth / max(1, cellWidth)),
      max(minimumRows, contentHeight / max(1, cellHeight))
    )
  }
}
