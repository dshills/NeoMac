import Darwin
import Synchronization

/// How a child process ended.
public enum ExitStatus: Sendable, Equatable {
  case exited(code: Int32)
  case signaled(signal: Int32)
}

/// What is known about one spawned child. Shared between the `ChildReaper`, which fills it
/// in, and every `ChildProcess` handle.
final class ChildState: Sendable {
  struct Inner {
    /// Set when `waitpid` has collected the child. After this the pid may be reused by the
    /// system, so no signal may be sent to it.
    var reaped = false
    /// Published after the child's remaining standard error has been drained.
    var status: ExitStatus?
    var stderrTail: [UInt8] = []
    var waiters: [CheckedContinuation<ExitStatus, Never>] = []
  }

  let pid: pid_t
  let inner = Mutex(Inner())

  init(pid: pid_t) {
    self.pid = pid
  }

  func appendStderr(_ bytes: ArraySlice<UInt8>) {
    inner.withLock { inner in
      inner.stderrTail.append(contentsOf: bytes)
      let excess = inner.stderrTail.count - ChildProcess.stderrTailCapacity
      if excess > 0 { inner.stderrTail.removeFirst(excess) }
    }
  }
}

/// A handle onto a child process started by `spawn`. Dropping the handle does not affect the
/// child: the `ChildReaper` keeps watching it and reaps it when it exits.
public final class ChildProcess: Sendable {
  /// How many trailing bytes of the child's standard error are kept (SPEC.md PROC-10).
  public static let stderrTailCapacity = 4096

  public let pid: pid_t
  private let state: ChildState

  init(state: ChildState) {
    self.pid = state.pid
    self.state = state
  }

  /// The exit status, once the child has ended.
  public var exitStatus: ExitStatus? {
    state.inner.withLock { $0.status }
  }

  /// The last `stderrTailCapacity` bytes the child wrote to standard error so far.
  public var stderrTail: [UInt8] {
    state.inner.withLock { $0.stderrTail }
  }

  /// The kept bytes of standard error as text for the failure sheet (SPEC.md PROC-10).
  ///
  /// The limit may have cut a character in two, so up to three continuation bytes at the
  /// start, which can only be the end of one, are dropped. Everything else that is not
  /// UTF-8 becomes U+FFFD and the rest is still shown.
  public static func stderrText(_ bytes: [UInt8]) -> String {
    let orphaned = bytes.prefix(3).prefix { $0 & 0xc0 == 0x80 }.count
    return String(decoding: bytes.dropFirst(orphaned), as: UTF8.self)
  }

  /// Returns when the child has ended and its standard error has been read to the end.
  public func waitForExit() async -> ExitStatus {
    await withCheckedContinuation { continuation in
      let status = state.inner.withLock { inner -> ExitStatus? in
        if let status = inner.status { return status }
        inner.waiters.append(continuation)
        return nil
      }
      if let status { continuation.resume(returning: status) }
    }
  }

  /// Sends SIGTERM. Does nothing once the child has been reaped.
  public func terminate() {
    signal(SIGTERM)
  }

  /// Sends SIGKILL. Does nothing once the child has been reaped.
  public func forceKill() {
    signal(SIGKILL)
  }

  private func signal(_ number: Int32) {
    // Under the lock so the reaper cannot collect the child, freeing its pid for reuse,
    // between the check and the signal.
    state.inner.withLock { inner in
      if !inner.reaped { _ = kill(pid, number) }
    }
  }
}
