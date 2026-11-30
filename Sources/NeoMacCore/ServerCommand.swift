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
    /// The "Neovim binary" setting is a relative path, which no directory gives a meaning
    /// to (SPEC.md BUND-3). The path is as it was entered.
    case notAbsolute(path: String)
  }

  /// Chooses the binary and builds the arguments.
  ///
  /// The "Neovim binary" setting is used when it is not empty, and the bundled binary
  /// otherwise. A configured path that cannot be run is an error naming that path; the
  /// bundled binary is never used in its place (BUND-3). The setting is trimmed, a leading
  /// `~` is expanded, and what results has to be an absolute path.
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
    let path: String
    if trimmed.isEmpty {
      path = bundledPath
    } else {
      path = (trimmed as NSString).expandingTildeInPath
      // A `~name` for a user there is not stays as it was, and is relative too.
      guard path.hasPrefix("/") else { throw Failure.notAbsolute(path: trimmed) }
    }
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

  /// The smallest content size, in points, that shows 20 by 4 cells of the given size.
  public static func minimumContentSize(cellWidth: Double, cellHeight: Double) -> (
    width: Double, height: Double
  ) {
    (
      (cellWidth * Double(minimumColumns)).rounded(.up),
      (cellHeight * Double(minimumRows)).rounded(.up)
    )
  }

  /// The content size of a window whose cells have changed size (SPEC.md FONT-6): the
  /// size it has, made larger in each dimension only where 20 by 4 cells no longer fit.
  public static func contentSize(
    keeping current: (width: Double, height: Double), cellWidth: Double, cellHeight: Double
  ) -> (width: Double, height: Double) {
    let minimum = minimumContentSize(cellWidth: cellWidth, cellHeight: cellHeight)
    return (max(current.width, minimum.width), max(current.height, minimum.height))
  }

  /// The grid a new window opens with (SPEC.md WIN-3): the one asked for, with fewer
  /// columns or rows where that many would not fit the space there is on the screen, and
  /// never fewer than 20 by 4.
  ///
  /// - Parameter available: the largest content size, in points, a window can have on
  ///   the screen it opens on. Nil when that is not known: the grid is then used as it is.
  public static func opening(
    _ grid: (columns: Int, rows: Int), cellWidth: Double, cellHeight: Double,
    available: (width: Double, height: Double)?
  ) -> (columns: Int, rows: Int) {
    guard let available, cellWidth > 0, cellHeight > 0 else {
      return (max(minimumColumns, grid.columns), max(minimumRows, grid.rows))
    }
    let fitting = (
      columns: Int((available.width / cellWidth).rounded(.down)),
      rows: Int((available.height / cellHeight).rounded(.down))
    )
    return (
      max(minimumColumns, min(grid.columns, fitting.columns)),
      max(minimumRows, min(grid.rows, fitting.rows))
    )
  }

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

/// A request to open files, from Finder, the Dock, `open -a`, File ▸ Open… or a drop
/// (SPEC.md OPEN-1 to OPEN-4).
public enum OpenRequest {
  /// The working directory of the server a request's files are opened in (OPEN-2): the
  /// folder itself when the first item is a folder, otherwise the folder that contains
  /// the first file. Nil when there are no files.
  public static func workingDirectory(
    for paths: [String], isDirectory: (String) -> Bool
  ) -> String? {
    guard let first = paths.first else { return nil }
    if isDirectory(first) { return first }
    let parent = (first as NSString).deletingLastPathComponent
    return parent.isEmpty ? "/" : parent
  }

  /// `workingDirectory(for:isDirectory:)` asking the file system.
  public static func workingDirectory(for paths: [String]) -> String? {
    workingDirectory(for: paths) { path in
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        && isDirectory.boolValue
    }
  }

  /// Where an open request's files go.
  public enum Destination: Equatable, Sendable {
    /// A new editor window whose server is given the files as arguments (OPEN-2).
    case newWindow
    /// The frontmost editor window, by `:drop` (OPEN-3).
    case frontmostWindow
  }

  /// OPEN-3: the frontmost window takes the files only when the setting says so and
  /// there is a frontmost editor window attached to a server.
  public static func destination(
    setting: Settings.OpenFilesIn, frontmostIsAttached: Bool
  ) -> Destination {
    setting == .frontmostWindow && frontmostIsAttached ? .frontmostWindow : .newWindow
  }
}
