/// What a `neomac` command line asks for (SPEC.md CLI-2).
///
///     neomac [--wait|-w] [--server ADDR] [--help|-h] [--version|-V] [FILE...] [-- NVIM_ARG...]
public enum CLICommand: Equatable, Sendable {
  /// Open a new editor window on the files given, which may be none (CLI-3).
  case open(files: [String], wait: Bool, nvimArguments: [String])
  /// Open a new editor window attached to the server at an address (CLI-7).
  case connect(address: String)
  case help
  case version
  /// The command line cannot be acted on. The message goes to standard error and the
  /// exit status is 64 (CLI-8).
  case usageError(String)

  public static let synopsis =
    "usage: neomac [--wait|-w] [--server ADDR] [--help|-h] [--version|-V] [FILE...] [-- NVIM_ARG...]"

  public static let helpText = """
    \(synopsis)

      FILE...          Files to open in a new editor window.
      -w, --wait       Wait until that window closes; exit with Neovim's exit status.
      --server ADDR    Attach a new window to the Neovim server at ADDR (a socket path
                       or host:port). Not with files, --wait or --.
      -- NVIM_ARG...   Arguments passed to Neovim unchanged.
      -h, --help       Show this help.
      -V, --version    Show the version of NeoMac.
    """

  /// Parses the arguments after the program name.
  ///
  /// `--help` and `--version` win over everything else on the line, wherever they are
  /// before `--`. An argument that starts with `-` and is not an option is a usage error
  /// rather than a file name; a file whose name starts with `-` can be given as `./-name`.
  public static func parse(_ arguments: [String]) -> CLICommand {
    var files: [String] = []
    var nvimArguments: [String] = []
    var wait = false
    var server: String?
    var hasSeparator = false
    var wantsHelp = false
    var wantsVersion = false
    var error: String?

    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      index += 1
      switch argument {
      case "--":
        hasSeparator = true
        nvimArguments = Array(arguments[index...])
        index = arguments.count
      case "--wait", "-w":
        wait = true
      case "--help", "-h":
        wantsHelp = true
      case "--version", "-V":
        wantsVersion = true
      case "--server":
        guard index < arguments.count else {
          error = error ?? "--server needs an address"
          continue
        }
        server = arguments[index]
        index += 1
      default:
        if argument.hasPrefix("--server=") {
          server = String(argument.dropFirst("--server=".count))
        } else if argument.hasPrefix("-") {
          error = error ?? "unknown option \(argument)"
        } else {
          files.append(argument)
        }
      }
    }

    if wantsHelp { return .help }
    if wantsVersion { return .version }
    if let error { return .usageError(error) }
    guard let server else {
      return .open(files: files, wait: wait, nvimArguments: nvimArguments)
    }
    // CLI-7: --server stands alone.
    if server.isEmpty { return .usageError("--server needs an address") }
    if !files.isEmpty { return .usageError("--server cannot be combined with files") }
    if wait { return .usageError("--server cannot be combined with --wait") }
    if hasSeparator { return .usageError("--server cannot be combined with --") }
    return .connect(address: server)
  }
}

/// The exit statuses of the `neomac` tool (SPEC.md CLI-4, CLI-8, CLI-11).
public enum CLIExitStatus {
  public static let success: Int32 = 0
  /// A usage error.
  public static let usage: Int32 = 64
  /// The app could not be reached, refused the request, or went away.
  public static let unavailable: Int32 = 69
}

/// What the app was launched with.
public enum LaunchArguments {
  /// The argument the `neomac` tool passes when it launches the app, so that the app
  /// opens only the window the tool asks for (SPEC.md WIN-2) and does not run the login
  /// shell for it (ENV-4).
  public static let launchedByCLI = "--launched-by-cli"

  public static func isLaunchedByCLI(_ arguments: [String]) -> Bool {
    arguments.dropFirst().contains(launchedByCLI)
  }
}
