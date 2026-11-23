import Darwin
import Dispatch

/// The process-wide owner of every spawned child for the child's whole life.
///
/// It collects the exit status (so no child is left a zombie) and drains standard error (so
/// a child never blocks writing to it), independently of any session, window or
/// `ChildProcess` handle. An entry is removed when its child has been reaped.
public final class ChildReaper: @unchecked Sendable {
  public static let shared = ChildReaper()

  private struct Entry {
    let state: ChildState
    let exitSource: any DispatchSourceProcess
    /// Nil once standard error reached end of file and its descriptor was handed to the
    /// source's cancel handler to close.
    var stderrSource: (any DispatchSourceRead)?
    let stderrFD: Int32
  }

  /// All state below is touched only on this queue.
  private let queue = DispatchQueue(label: "com.dshills.neomac.child-reaper")
  private var entries: [pid_t: Entry] = [:]

  /// The number of children that have not been reaped yet.
  public var childCount: Int {
    queue.sync { entries.count }
  }

  /// Whether the child with this pid is still waiting to be reaped.
  public func isWatching(pid: pid_t) -> Bool {
    queue.sync { entries[pid] != nil }
  }

  /// Starts watching a child. Takes ownership of `stderrFD`, the read end of the child's
  /// standard error pipe.
  func adopt(pid: pid_t, stderrFD: Int32) -> ChildProcess {
    let state = ChildState(pid: pid)
    queue.sync {
      setNonBlocking(stderrFD)
      let stderrSource = DispatchSource.makeReadSource(fileDescriptor: stderrFD, queue: queue)
      stderrSource.setEventHandler { [self] in drainStderr(pid) }
      stderrSource.setCancelHandler { close(stderrFD) }

      let exitSource = DispatchSource.makeProcessSource(
        identifier: pid, eventMask: .exit, queue: queue)
      exitSource.setEventHandler { [self] in reap(pid, childHasExited: true) }

      entries[pid] = Entry(
        state: state, exitSource: exitSource, stderrSource: stderrSource, stderrFD: stderrFD)
      stderrSource.resume()
      exitSource.resume()
      // The child may have ended before the exit source existed.
      reap(pid, childHasExited: false)
    }
    return ChildProcess(state: state)
  }

  /// Reads what standard error holds right now into the child's tail buffer. It reads at
  /// most `drainLimit` bytes per call, which is more than a pipe can hold, so a child that
  /// never stops writing cannot keep this queue from serving the other children; whatever
  /// is left raises the read source again.
  private func drainStderr(_ pid: pid_t) {
    guard var entry = entries[pid], let source = entry.stderrSource else { return }
    var chunk = [UInt8](repeating: 0, count: 4096)
    var drained = 0
    while drained < Self.drainLimit {
      let count = chunk.withUnsafeMutableBytes { read(entry.stderrFD, $0.baseAddress, $0.count) }
      if count > 0 {
        entry.state.appendStderr(chunk[..<count])
        drained += count
        continue
      }
      if count < 0 && errno == EINTR { continue }
      if count < 0 && errno == EAGAIN { return }
      // End of file, or an error that will not go away: stop watching the descriptor.
      source.cancel()
      entry.stderrSource = nil
      entries[pid] = entry
      return
    }
  }

  /// Collects the child's exit status if it has one, then finishes its entry.
  private func reap(_ pid: pid_t, childHasExited: Bool) {
    guard let entry = entries[pid] else { return }
    let status: ExitStatus? = entry.state.inner.withLock { inner in
      var raw: Int32 = 0
      // After the exit event the status is at most moments away, so waiting is safe and
      // avoids missing it; before the event, only look.
      var result: pid_t
      repeat {
        result = waitpid(pid, &raw, childHasExited ? 0 : WNOHANG)
      } while result == -1 && errno == EINTR
      if result == 0 { return nil }
      inner.reaped = true
      // -1 here means something else collected the child; its status is unknowable.
      return result == pid ? Self.decode(raw) : .exited(code: -1)
    }
    guard let status else { return }

    // Keep what the child wrote just before it ended, without waiting on descendants that
    // may still hold the pipe open.
    drainStderr(pid)
    entries[pid]?.stderrSource?.cancel()
    entry.exitSource.cancel()
    entries[pid] = nil

    let waiters = entry.state.inner.withLock { inner in
      inner.status = status
      let waiters = inner.waiters
      inner.waiters = []
      return waiters
    }
    for waiter in waiters {
      waiter.resume(returning: status)
    }
  }

  private static let drainLimit = 256 * 1024

  private static func decode(_ raw: Int32) -> ExitStatus {
    let signal = raw & 0x7f
    return signal == 0 ? .exited(code: (raw >> 8) & 0xff) : .signaled(signal: signal)
  }
}
