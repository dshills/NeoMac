import os

/// Signpost intervals for measuring the performance requirements in Instruments
/// (SPEC.md PERF-9). `DecodeApply` and `FlushToPresent` are emitted by the package:
/// the first on the reader thread, the second from a flush being published there to the
/// presentation of the frame that shows it, with the exact time from read to presentation
/// noted at its end.
enum Signposts {
  static let signposter = OSSignposter(
    subsystem: "com.dshills.neomac", category: .pointsOfInterest)

  /// From a direct key event arriving to its input having been written to the
  /// connection (PERF-2).
  static let keySend: StaticString = "KeySend"
  /// From a key event arriving to the next presented frame, whatever that frame shows.
  /// The figure PERF-4 limits, to the frame that shows the key's character, needs to know
  /// what was typed and is worked out only in a measurement run (`PerfRun`).
  static let keyToPresent: StaticString = "KeyToPresent"
  /// An event at the first frame that shows a file opened with `neomac`, in a measurement
  /// run (PERF-7).
  static let firstFileFrame: StaticString = "FirstFileFrame"
}
