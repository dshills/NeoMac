/// Everything needed to draw one frame, as of one `flush`.
///
/// A snapshot is immutable and complete on its own: its grids, rows and highlight table are
/// copy-on-write values, shared with the live model where they have not changed and never
/// affected by what the reader thread does afterwards (plan decision A3).
public struct FrameSnapshot: Sendable {
  /// The session generation that produced this snapshot (plan decision A3e).
  public let generation: Int
  /// The number of the flush this state is as of, counting every flush of the session.
  public let sequence: UInt64
  public let grids: [Grid]
  public let layouts: [Int: WindowLayout]
  /// For each window grid that has scrolled, where it has scrolled to and the rows that
  /// went out of view, for animating the scroll (SPEC.md REND-14).
  public let scrollback: [Int: ScrollbackBuffer]
  public let cursor: CursorPosition?
  public let highlights: HighlightTable
  public let defaultColors: DefaultColors
  public let modeName: String
  /// The `mode_info_set` entry for the current mode, when the server has sent one.
  public let mode: ModeInfo?
  public let cursorStyleEnabled: Bool
  /// True between `busy_start` and `busy_stop`: the cursor is not drawn.
  public let isBusy: Bool

  public func grid(_ id: Int) -> Grid? {
    grids.first { $0.id == id }
  }
}
