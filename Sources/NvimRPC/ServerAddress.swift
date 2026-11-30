import Foundation

extension ServerAddress {
  /// The address in the form two addresses are compared in (SPEC.md PROC-17): a socket
  /// path made absolute with symbolic links resolved, or `host:port` with the host in
  /// lower case.
  ///
  /// - Parameter base: the directory a relative socket path is relative to. The app uses
  ///   the user's home directory; the CLI its working directory.
  public func normalized(relativeTo base: String = NSHomeDirectory()) -> ServerAddress {
    switch self {
    case .tcp(let host, let port):
      return .tcp(host: host.lowercased(), port: port)
    case .unix(let path):
      let expanded = (path as NSString).expandingTildeInPath
      let absolute =
        expanded.hasPrefix("/") ? expanded : (base as NSString).appendingPathComponent(expanded)
      // Symbolic links are resolved as far as the path exists; a socket that is not
      // there yet still gets its directory resolved.
      let url = URL(fileURLWithPath: absolute).standardizedFileURL
      let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
      let resolved = directory.appendingPathComponent(url.lastPathComponent)
        .resolvingSymlinksInPath()
      return .unix(path: resolved.path)
    }
  }

  /// The address as the user would write it.
  public var text: String {
    switch self {
    case .unix(let path): return path
    case .tcp(let host, let port):
      return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
  }
}

/// What an editor window is attached to, and whether it is NeoMac's to quit
/// (SPEC.md, "owned server").
public struct Endpoint: Sendable, Equatable {
  public enum Connection: Sendable, Equatable {
    /// A server NeoMac spawned and still holds as its child process.
    case child
    /// A server reached at an address: one NeoMac was told to connect to, or the
    /// replacement Neovim started for itself on `:restart`.
    case address(ServerAddress)
    /// No server: during a handover, or after a failure.
    case none
  }

  public var connection: Connection
  /// True for a spawned server, and for a server that replaced an owned one through a
  /// `restart`. False after a `connect`, and for a window opened on an external server.
  public var owned: Bool

  public init(connection: Connection, owned: Bool) {
    self.connection = connection
    self.owned = owned
  }

  /// A server NeoMac has just spawned.
  public static let spawned = Endpoint(connection: .child, owned: true)

  /// A server the user asked NeoMac to attach to (SPEC.md PROC-14, CLI-7).
  public static func external(_ address: ServerAddress) -> Endpoint {
    Endpoint(connection: .address(address), owned: false)
  }

  /// The endpoint after `:restart`: the replacement at `address`, owned if this one was.
  public func afterRestart(to address: ServerAddress) -> Endpoint {
    Endpoint(connection: .address(address), owned: owned)
  }

  /// The endpoint after `:connect`: another server, which is not NeoMac's to quit.
  public func afterConnect(to address: ServerAddress) -> Endpoint {
    Endpoint(connection: .address(address), owned: false)
  }

  /// What the failure sheet says about a server NeoMac closed its connection to because
  /// of an error and has left running (SPEC.md PROC-9, PROC-10): one reached at an
  /// address, which is not NeoMac's process to end and may hold unsaved changes. Nil for
  /// NeoMac's own child, which it ends when the sheet is closed.
  public var leftRunningNote: String? {
    guard case .address(let address) = connection else { return nil }
    return "Neovim is still running at \(address.text)."
  }

  /// What closing the window does to the server.
  public enum CloseAction: Sendable, Equatable {
    /// Ask the server to quit with `confirm qall`; the window closes when its channel
    /// does (SPEC.md PROC-11).
    case quitServer
    /// Detach the UI and close the connection; the server keeps running (PROC-12).
    case detach
  }

  public var closeAction: CloseAction {
    owned ? .quitServer : .detach
  }

  /// The address, for the rule that no two windows attach to one address (PROC-17).
  public var address: ServerAddress? {
    if case .address(let address) = connection { return address }
    return nil
  }
}

/// How an attachment ended, for the exit status of `neomac --wait` (SPEC.md CLI-5).
public enum AttachmentEnd: Sendable, Equatable {
  /// The spawned server exited or was killed; NeoMac saw how.
  case childEnded(ExitStatus)
  /// NeoMac showed a failure sheet for a reason other than the child being signalled.
  case failure
  /// Anything else: the server is still running, or it was not NeoMac's child, so its
  /// exit status could not be observed.
  case other

  /// The status the CLI exits with.
  public var cliStatus: Int32 {
    switch self {
    case .childEnded(.exited(let code)): return code
    case .childEnded(.signaled(let signal)): return 128 + signal
    case .failure: return 70
    case .other: return 0
    }
  }
}
