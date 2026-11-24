/// Works out, for the end-to-end measurement (SPEC.md PERF-4), which frame first shows
/// each typed character.
///
/// The measurement types a known string into an empty line, so character k of the string
/// belongs in column k of row 0. Each time a new state is about to be drawn, the oldest
/// keys still waiting are checked against it; those whose character is now in its cell
/// are echoed by that frame, and their timing ends when it is presented. A state that
/// changed something else first (the cursor, the mode line) echoes nothing and is passed
/// over, which is the point: the sample ends at the frame that shows the character, not
/// at the next frame of any kind.
public struct EchoTracker: Sendable {
  private struct Key: Sendable {
    var character: String
    var column: Int
    var time: UInt64
  }

  private var waiting: [Key] = []

  public init() {}

  /// How many typed keys have not been seen on screen yet.
  public var waitingCount: Int { waiting.count }

  /// Records a key about to be typed.
  /// - Parameters:
  ///   - column: where its character will appear on row 0.
  ///   - time: when its key-down reached the app.
  public mutating func typed(_ character: String, column: Int, at time: UInt64) {
    waiting.append(Key(character: character, column: column, time: time))
  }

  /// The key-down times of the keys a state shows for the first time, oldest first.
  /// Keys are matched in the order typed: a later key is not looked for until every
  /// earlier one has been seen.
  /// - Parameter text: the text in a column of row 0 of the state.
  public mutating func echoed(by text: (Int) -> String?) -> [UInt64] {
    var times: [UInt64] = []
    while let key = waiting.first, text(key.column) == key.character {
      times.append(key.time)
      waiting.removeFirst()
    }
    return times
  }

  /// Forgets keys still waiting: the line they were typed into has been cleared.
  /// - Returns: how many were forgotten, which a clean run leaves at zero.
  public mutating func reset() -> Int {
    defer { waiting.removeAll() }
    return waiting.count
  }
}

/// Percentiles of a set of samples, as the PERF requirements state their limits.
public enum Percentile {
  /// The smallest sample that at least `fraction` of the samples do not exceed (the
  /// nearest-rank definition). Nil for no samples.
  public static func value<Sample: Comparable>(_ fraction: Double, of samples: [Sample]) -> Sample?
  {
    guard !samples.isEmpty else { return nil }
    let sorted = samples.sorted()
    let rank = Int((fraction * Double(sorted.count)).rounded(.up))
    return sorted[min(max(rank, 1), sorted.count) - 1]
  }
}
