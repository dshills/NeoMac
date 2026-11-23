/// Tracks whether anything that is on screen changed since the last published snapshot.
/// A flush after which this reports no change publishes nothing (SPEC.md REND-12).
struct VisibleChange {
  private var changed = false
  /// Highlight ids whose attributes changed. Whether that is visible depends on whether
  /// any cell on screen carries one of them, which is checked at flush.
  private var redefinedHighlights: Set<Int32> = []

  /// A cell, the cursor, the mode, the busy flag, the default colours or the layout of
  /// something that is shown changed.
  mutating func mark() {
    changed = true
  }

  mutating func highlightRedefined(_ id: Int32) {
    redefinedHighlights.insert(id)
  }

  /// Answers for the flush that is happening now, and starts tracking afresh.
  mutating func resolve(grids: [Grid], layouts: [Int: WindowLayout]) -> Bool {
    defer {
      changed = false
      redefinedHighlights.removeAll(keepingCapacity: true)
    }
    if changed { return true }
    guard !redefinedHighlights.isEmpty else { return false }
    for grid in grids where layouts[grid.id]?.isHidden != true {
      for row in grid.rows {
        for cell in row where redefinedHighlights.contains(cell.hl) {
          return true
        }
      }
    }
    return false
  }
}
