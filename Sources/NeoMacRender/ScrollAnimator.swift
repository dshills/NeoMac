import NvimUI

/// Animates scrolling (SPEC.md REND-14): after a window scrolls by d rows its content is
/// first drawn d rows away from where it belongs, where it was before, and slides to its
/// place over the animation's duration.
///
/// The animator remembers, for each grid, the scroll position of the snapshot it last saw.
/// The distance to animate is the difference from that position, however many snapshots
/// were skipped in between, so skipped snapshots change nothing.
public struct ScrollAnimator {
  private struct State {
    var position: Int
    var generation: Int
    /// The offset, in rows, the current animation started from. Zero when idle, and
    /// then the two fields below mean nothing.
    var startOffset = 0.0
    var startTime = 0.0
    /// How long the current animation runs: the setting as it was when it started.
    var duration = 0.0
  }

  /// The animation's length in seconds, for scrolls from now on. Zero turns animation
  /// off, and ends at once any animation in progress; any other change leaves an
  /// animation in progress to finish over the length it started with (SPEC.md REND-14).
  public var duration: Double {
    didSet { if duration <= 0 { endAnimations() } }
  }
  /// The "Reduce motion" accessibility setting: no animation while it is on. Turning it
  /// on ends at once any animation in progress.
  public var reduceMotion = false {
    didSet { if reduceMotion { endAnimations() } }
  }

  private var states: [Int: State] = [:]

  public init(duration: Double = 0.08) {
    self.duration = duration
  }

  /// Takes a grid's scroll state from the snapshot about to be drawn.
  public mutating func observe(
    grid: Int, scrollback: ScrollbackBuffer, gridHeight: Int, now: Double
  ) {
    guard var state = states[grid], state.generation == scrollback.generation else {
      // A grid seen for the first time, or one whose continuity was broken: its content
      // is shown where it is.
      states[grid] = State(position: scrollback.position, generation: scrollback.generation)
      return
    }
    let delta = scrollback.position - state.position
    guard delta != 0 else { return }
    state.position = scrollback.position
    // A scroll during an animation starts again from what was left plus the new distance.
    let offset = self.offset(grid: grid, at: now) + Double(delta)
    if duration <= 0 || reduceMotion || abs(offset) > Double(gridHeight) {
      state.startOffset = 0
    } else {
      state.startOffset = offset
      state.startTime = now
      state.duration = duration
    }
    states[grid] = state
  }

  /// Puts every grid in its place: whatever was moving is where it belongs from now on.
  private mutating func endAnimations() {
    for grid in states.keys { states[grid]?.startOffset = 0 }
  }

  /// How many rows from its place a grid's scrolling region is drawn at `time`: positive
  /// is downwards. It shrinks steadily to zero over the duration.
  public func offset(grid: Int, at time: Double) -> Double {
    guard let state = states[grid], state.startOffset != 0, state.duration > 0 else { return 0 }
    let progress = (time - state.startTime) / state.duration
    guard progress < 1 else { return 0 }
    let remaining = 1 - max(0, progress)
    return state.startOffset * remaining * remaining * remaining
  }

  /// Whether any grid is still moving at `time`.
  public func isAnimating(at time: Double) -> Bool {
    states.keys.contains { offset(grid: $0, at: time) != 0 }
  }

  /// Forgets grids that no longer exist.
  public mutating func keep(only grids: Set<Int>) {
    for grid in states.keys where !grids.contains(grid) {
      states[grid] = nil
    }
  }

  /// Forgets everything: a new session's positions mean nothing to the old one's.
  public mutating func reset() {
    states.removeAll()
  }
}
