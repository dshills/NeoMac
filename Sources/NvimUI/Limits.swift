/// Limits on what one server may make the grid model hold (SPEC.md RPC-8). Tests inject
/// smaller values.
public struct UILimits: Sendable, Equatable {
  public var maxGridColumns: Int
  public var maxGridRows: Int
  /// Cells summed over all grids of one server.
  public var maxTotalCells: Int
  public var maxGrids: Int
  /// Distinct highlight ids defined by one server.
  public var maxHighlights: Int
  /// `set_title`, `option_set`, `mode_change`, `bell`, `mouse_on` and `mouse_off` events
  /// received since the last `flush`.
  public var maxPendingEvents: Int

  public init(
    maxGridColumns: Int = 4096, maxGridRows: Int = 2048, maxTotalCells: Int = 4_194_304,
    maxGrids: Int = 4096, maxHighlights: Int = 262_144, maxPendingEvents: Int = 4096
  ) {
    self.maxGridColumns = maxGridColumns
    self.maxGridRows = maxGridRows
    self.maxTotalCells = maxTotalCells
    self.maxGrids = maxGrids
    self.maxHighlights = maxHighlights
    self.maxPendingEvents = maxPendingEvents
  }

  public static let standard = UILimits()
}

/// The names SPEC.md RPC-8 gives the limits the grid model enforces.
public enum UILimitName {
  public static let gridSize = "grid size"
  public static let totalCells = "total cells"
  public static let gridCount = "grid count"
  public static let highlightCount = "highlight count"
  public static let pendingEvents = "pending events"
}
