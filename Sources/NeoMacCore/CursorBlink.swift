/// When a blinking cursor is shown (SPEC.md REND-10).
///
/// After a restart the cursor stays on for `blinkwait`, then repeats: off for `blinkoff`,
/// on for `blinkon`. It blinks only when all three are greater than zero. Times are in
/// seconds on any steadily increasing clock.
public struct CursorBlink: Sendable, Equatable {
  public private(set) var wait: Double
  public private(set) var on: Double
  public private(set) var off: Double
  private var start: Double

  /// - Parameters: the three timings from `mode_info_set`, in milliseconds.
  public init(waitMilliseconds: Int, onMilliseconds: Int, offMilliseconds: Int, now: Double) {
    wait = Double(max(0, waitMilliseconds)) / 1000
    on = Double(max(0, onMilliseconds)) / 1000
    off = Double(max(0, offMilliseconds)) / 1000
    start = now
  }

  public var isBlinking: Bool { wait > 0 && on > 0 && off > 0 }

  /// Starts again from the `blinkwait` phase: the cursor moved, or a key was sent.
  public mutating func restart(now: Double) {
    start = now
  }

  /// Whether the cursor is in an "on" phase at `time`.
  public func isOn(at time: Double) -> Bool {
    guard isBlinking else { return true }
    let elapsed = time - start
    if elapsed < wait { return true }
    let phase = (elapsed - wait).truncatingRemainder(dividingBy: off + on)
    return phase >= off
  }

  /// The next moment the cursor turns on or off after `time`, or nil when it does not blink.
  public func nextChange(after time: Double) -> Double? {
    guard isBlinking else { return nil }
    let elapsed = time - start
    if elapsed < wait { return start + wait }
    let cycle = off + on
    let cycles = ((elapsed - wait) / cycle).rounded(.down)
    let phase = elapsed - wait - cycles * cycle
    let cycleStart = start + wait + cycles * cycle
    return phase < off ? cycleStart + off : cycleStart + cycle
  }
}
