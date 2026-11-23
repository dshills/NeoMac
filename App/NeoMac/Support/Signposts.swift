import os

/// Signpost intervals for measuring the performance requirements in Instruments
/// (SPEC.md PERF-9). `DecodeApply` is emitted by the package, on the reader thread.
enum Signposts {
  static let signposter = OSSignposter(
    subsystem: "com.dshills.neomac", category: .pointsOfInterest)

  /// From a direct key event arriving to its input being handed to the connection (PERF-2).
  static let keySend: StaticString = "KeySend"
  /// From a frame's state arriving on the main thread to that frame being presented (PERF-3).
  static let flushToPresent: StaticString = "FlushToPresent"
  /// From a key event arriving to the next presented frame (PERF-4).
  static let keyToPresent: StaticString = "KeyToPresent"
}
