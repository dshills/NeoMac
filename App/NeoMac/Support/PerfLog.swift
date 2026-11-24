import Foundation
import Synchronization
import os

/// Where a measurement run's samples are collected (SPEC.md PERF-1 to PERF-8).
///
/// There is one only in a measurement run (`PerfRun`); otherwise `shared` is nil and
/// recording costs one nil check. Samples arrive from the main thread, the write queue
/// and Metal's presentation callbacks.
final class PerfLog: Sendable {
  /// The log of this launch, when it is a measurement run.
  static let shared: PerfLog? = PerfRun.isRequested ? PerfLog() : nil

  private struct State {
    var phase = "setup"
    var lines: [String] = ["phase,name,value"]
  }

  private let state = Mutex(State())

  /// Names the part of the run samples now belong to, such as `keys` or `scroll`.
  func begin(_ phase: String) {
    state.withLock { $0.phase = phase }
  }

  /// Records one sample: a time in nanoseconds, or a count.
  func record(_ name: String, _ value: UInt64) {
    state.withLock { $0.lines.append("\($0.phase),\(name),\(value)") }
  }

  func write(to path: String) throws {
    let text = state.withLock { $0.lines.joined(separator: "\n") + "\n" }
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }
}

/// A key-down being timed from the moment it reached the view to the moment its input
/// has been written to the server (SPEC.md PERF-2).
struct KeySample: @unchecked Sendable {
  /// When the event reached the view (`UptimeClock`).
  let start: UInt64
  /// The `KeySend` signpost interval, ended on the write queue.
  let signpost: OSSignpostIntervalState
}
