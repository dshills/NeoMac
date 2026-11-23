/// Where a window grid has scrolled to, and the rows that have scrolled out of view, kept so
/// a scroll can be animated: for a moment the old rows are shown sliding out while the new
/// ones slide in (SPEC.md REND-14).
///
/// Every snapshot carries this by value and whole, so a renderer that skipped snapshots
/// still finds out how far the grid has moved since the one it last drew: the difference in
/// `position`, as long as `generation` is the same.
public struct ScrollbackBuffer: Sendable, Equatable {
  /// The running sum of the scroll deltas that could be animated, in rows.
  public private(set) var position = 0
  /// Changes whenever continuity is broken: a scroll too large to animate, a resize, a
  /// cleared grid. A renderer that sees a new generation shows the content as it is.
  public private(set) var generation = 0
  /// Rows that scrolled out above the viewport; the last one is just above its top row.
  public private(set) var above: [[Cell]] = []
  /// Rows that scrolled out below the viewport; the first one is just below its bottom row.
  public private(set) var below: [[Cell]] = []

  public init() {}

  /// Records a scroll of `delta` rows: positive when the text moved up (the view moved
  /// down the buffer), negative when it moved down.
  ///
  /// - Parameters:
  ///   - previousRegion: the rows of the scrolling region as they were before the scroll,
  ///     margins left out.
  ///   - gridHeight: how many rows each side keeps is bounded by twice this.
  public mutating func scroll(by delta: Int, previousRegion: [[Cell]], gridHeight: Int) {
    guard delta != 0 else { return }
    let count = min(abs(delta), previousRegion.count)
    if delta > 0 {
      // The top rows went out above; rows that were waiting below have come into view.
      above.append(contentsOf: previousRegion.prefix(count))
      below.removeFirst(min(count, below.count))
    } else {
      below.insert(contentsOf: previousRegion.suffix(count), at: 0)
      above.removeLast(min(count, above.count))
    }
    let limit = max(1, gridHeight) * 2
    if above.count > limit { above.removeFirst(above.count - limit) }
    if below.count > limit { below.removeLast(below.count - limit) }
    position += delta
  }

  /// Breaks continuity: what was kept no longer lines up with the grid.
  public mutating func invalidate() {
    generation += 1
    above.removeAll()
    below.removeAll()
  }
}
