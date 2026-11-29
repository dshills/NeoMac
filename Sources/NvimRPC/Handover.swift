import Foundation
import MsgPack

/// What an editor window knows about its server across `:restart` and `:connect`
/// (SPEC.md PROC-6, PROC-7, PROC-8): which server it is on, whether a restart has been
/// announced, and so what a closing channel means.
///
/// A `restart` event does not mean the server will exit. Neovim sends it before it runs
/// the command that quits, and that command can fail (`:qall` with unsaved changes) or be
/// cancelled at its prompt (`:confirm restart`). The server then carries on, and nothing
/// listens at the announced address. So an announcement is only acted on if the channel
/// closes while it still stands, and it is withdrawn when the server says it is no longer
/// exiting (`RPCSession.exitWasCancelled`).
public struct HandoverTracker: Sendable, Equatable {
  private struct Announcement: Sendable, Equatable {
    var address: String
    var serial: Int
  }

  public private(set) var endpoint: Endpoint
  /// The directory a relative socket path in a `restart` or `connect` event is relative
  /// to (SPEC.md PROC-7): where the window's spawned server was started, or the home
  /// directory for a window opened on a server that was already running. Neovim's own
  /// terminal UI resolves such a path against the directory it was started in.
  public let relativeBase: String
  private var announcement: Announcement?
  private var lastSerial = 0

  public init(endpoint: Endpoint, relativeTo relativeBase: String = NSHomeDirectory()) {
    self.endpoint = endpoint
    self.relativeBase = relativeBase
  }

  /// The address a `restart` event announced, while that restart may still happen.
  public var announcedRestart: String? { announcement?.address }

  /// Records a `restart` event.
  /// - Returns: a number for this announcement, to withdraw it by.
  public mutating func restartAnnounced(address: String) -> Int {
    lastSerial += 1
    announcement = Announcement(address: address, serial: lastSerial)
    return lastSerial
  }

  /// Withdraws an announcement: the server did not exit after all. A later announcement
  /// is left alone.
  public mutating func exitCancelled(serial: Int) {
    if announcement?.serial == serial { announcement = nil }
  }

  /// What the server closing the channel means.
  public enum Close: Sendable, Equatable {
    /// A restart was announced: connect to the new server at this address.
    case restart(to: ServerAddress)
    /// The spawned server's channel closed: how its process ends decides what is shown.
    case childEnded
    /// A server that is not NeoMac's child went away: the window closes.
    case externalEnded
    /// The window was attached to nothing.
    case nothing
  }

  /// The server closed the channel. For a restart, the endpoint becomes the new address.
  public mutating func channelClosedByServer() -> Close {
    if let announcement {
      self.announcement = nil
      let address = parseAddress(announcement.address).normalized(relativeTo: relativeBase)
      endpoint = endpoint.afterRestart(to: address)
      return .restart(to: address)
    }
    switch endpoint.connection {
    case .child: return .childEnded
    case .address: return .externalEnded
    case .none: return .nothing
    }
  }

  /// A `connect` event: the endpoint becomes the other server, which is not owned.
  public mutating func connectRequested(address: String) -> ServerAddress {
    announcement = nil
    let address = parseAddress(address).normalized(relativeTo: relativeBase)
    endpoint = endpoint.afterConnect(to: address)
    return address
  }

  /// The window is attached to no server any more: a handover failed, or the connection
  /// was closed because of an error.
  public mutating func detached() {
    announcement = nil
    endpoint.connection = .none
  }
}

extension RPCSession {
  /// After a `restart` event: finds out whether the server went on to exit.
  ///
  /// Asks for `v:exitreason` until it is empty, which Neovim makes it when an exit is
  /// refused or cancelled. While the server is still on its way out (waiting at a
  /// `:confirm` prompt, or running autocommands that process events) the answer names the
  /// restart, and the question is asked again.
  ///
  /// - Returns: true when the server says it is not exiting; false when the channel closes
  ///   first, the task is cancelled, or the server cannot say.
  public func exitWasCancelled(pollInterval: Duration = .milliseconds(100)) async -> Bool {
    while !Task.isCancelled {
      do {
        let reason = try await request("nvim_get_vvar", ["exitreason"])
        guard let text = reason.stringValue else { return false }
        if text.isEmpty { return true }
      } catch {
        return false
      }
      try? await Task.sleep(for: pollInterval)
    }
    return false
  }
}
