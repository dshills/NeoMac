import MsgPack

/// The live model of one server's screen. It applies redraw events as they are decoded, on
/// the reader thread, and is never read from another thread: what the rest of the app sees
/// is the `FrameSnapshot` published at a `flush` and the events released then
/// (SPEC.md RPC-6, plan decisions A3 and A3b).
public struct UIState: RedrawSink {
  public let generation: Int
  private let limits: UILimits
  private let log: (String) -> Void
  private let emit: (UIEvent) -> Void
  private let publish: (FrameSnapshot) -> Void

  // Grids. `gridIndex` maps a grid id to its position in `grids`.
  public private(set) var grids: [Grid] = []
  private var gridIndex: [Int: Int] = [:]
  private var totalCells = 0
  private var lastIncarnation: UInt64 = 0
  public private(set) var layouts: [Int: WindowLayout] = [:]
  public private(set) var scrollback: [Int: ScrollbackBuffer] = [:]
  /// The `scroll_delta` values received for each grid since the last flush, summed.
  private var pendingScroll: [Int: Int] = [:]
  /// Each grid's rows as of the last flush: the rows a scroll moves out of view.
  private var rowsAtLastFlush: [Int: [[Cell]]] = [:]
  /// Grids resized or cleared, or whose margins changed, since the last flush: a scroll
  /// reported for one of them in the same flush cannot be animated.
  private var scrollBroken: Set<Int> = []
  /// Margins said for a grid that exists but has not been placed yet. They are applied
  /// when it is placed; margins alone do not put a grid on the screen.
  private var earlyMargins: [Int: WindowLayout.Margins] = [:]

  public private(set) var cursor: CursorPosition?
  public private(set) var highlights = HighlightTable()
  public private(set) var defaultColors = DefaultColors.initial
  public private(set) var modes: [ModeInfo] = []
  public private(set) var cursorStyleEnabled = false
  public private(set) var modeName = "normal"
  public private(set) var modeIndex = 0
  public private(set) var isBusy = false
  public private(set) var flushSequence: UInt64 = 0

  // Events held until the next flush, in the order they were decoded.
  private var staged: [UIEvent] = []
  private var stagedTitleIndex: Int?
  /// Every staging-kind event since the last flush, including those reduced away.
  private var pendingEventCount = 0

  private var visibleChange = VisibleChange()

  // The `grid_line` being applied.
  private var lineGridIndex = 0
  private var lineRow = 0
  private var lineCol = 0
  private var lineHL: Int32 = 0
  private var lineCells: [Cell] = []
  /// The row as it was, restored if the line turns out to run past the grid.
  private var lineOriginal: [Cell] = []
  private var lineChanged = false
  private var lineRejected = false

  /// - Parameters:
  ///   - emit: called for each discrete event when it is released, in order.
  ///   - publish: called at a flush that changed something visible.
  public init(
    generation: Int,
    limits: UILimits = .standard,
    log: @escaping (String) -> Void = { _ in },
    emit: @escaping (UIEvent) -> Void,
    publish: @escaping (FrameSnapshot) -> Void
  ) {
    self.generation = generation
    self.limits = limits
    self.log = log
    self.emit = emit
    self.publish = publish
  }

  public func grid(_ id: Int) -> Grid? {
    gridIndex[id].map { grids[$0] }
  }

  /// The state as it is now. Between flushes this is not a state the user may be shown.
  public func makeSnapshot() -> FrameSnapshot {
    FrameSnapshot(
      generation: generation, sequence: flushSequence, grids: grids, layouts: layouts,
      scrollback: scrollback,
      cursor: cursor, highlights: highlights, defaultColors: defaultColors,
      modeName: modeName, mode: modes.indices.contains(modeIndex) ? modes[modeIndex] : nil,
      cursorStyleEnabled: cursorStyleEnabled, isBusy: isBusy)
  }

  /// Drops events that were waiting for a flush that will not come: the stream ended
  /// (plan decision A3b, rule 4).
  public mutating func discardUnflushed() {
    staged.removeAll()
    stagedTitleIndex = nil
    pendingEventCount = 0
  }

  private func isHidden(_ grid: Int) -> Bool {
    layouts[grid]?.isHidden == true
  }

  private mutating func markVisible(grid: Int) {
    if !isHidden(grid) { visibleChange.mark() }
  }

  // MARK: - Grids

  public mutating func gridResize(grid id: Int, width: Int, height: Int) throws {
    guard width >= 0, height >= 0 else { throw MsgPackError.invalid }
    guard width <= limits.maxGridColumns, height <= limits.maxGridRows else {
      throw MsgPackError.limitExceeded(UILimitName.gridSize)
    }
    // Both factors are bounded above, so the product cannot overflow.
    let newCells = width * height
    if let index = gridIndex[id] {
      let total = totalCells - grids[index].cellCount + newCells
      guard total <= limits.maxTotalCells else {
        throw MsgPackError.limitExceeded(UILimitName.totalCells)
      }
      guard grids[index].width != width || grids[index].height != height else { return }
      totalCells = total
      grids[index].resize(width: width, height: height)
      scrollBroken.insert(id)
      if let cursor, cursor.grid == id, cursor.row >= height || cursor.col >= width {
        self.cursor = nil
      }
    } else {
      guard grids.count < limits.maxGrids else {
        throw MsgPackError.limitExceeded(UILimitName.gridCount)
      }
      guard totalCells + newCells <= limits.maxTotalCells else {
        throw MsgPackError.limitExceeded(UILimitName.totalCells)
      }
      totalCells += newCells
      lastIncarnation += 1
      gridIndex[id] = grids.count
      grids.append(Grid(id: id, incarnation: lastIncarnation, width: width, height: height))
    }
    markVisible(grid: id)
  }

  public mutating func gridLineBegin(grid id: Int, row: Int, colStart: Int) -> Bool {
    guard let index = gridIndex[id] else {
      log("Ignored grid_line for unknown grid \(id)")
      return false
    }
    guard row >= 0, row < grids[index].height, colStart >= 0, colStart < grids[index].width
    else {
      log("Ignored grid_line outside grid \(id): row \(row), column \(colStart)")
      return false
    }
    lineGridIndex = index
    lineRow = row
    lineCol = colStart
    lineHL = 0
    lineCells = grids[index].takeRow(row)
    lineOriginal = lineCells
    lineChanged = false
    lineRejected = false
    return true
  }

  public mutating func gridLineCell(text: String, hl: Int?, repeatCount: Int) {
    guard !lineRejected else { return }
    if let hl {
      guard let id = Int32(exactly: hl), id >= 0 else {
        lineRejected = true
        return
      }
      lineHL = id
    }
    guard repeatCount >= 0, repeatCount <= lineCells.count - lineCol else {
      lineRejected = true
      return
    }
    let cell = Cell(text: text, hl: lineHL)
    for col in lineCol..<(lineCol + repeatCount) where lineCells[col] != cell {
      lineCells[col] = cell
      lineChanged = true
    }
    lineCol += repeatCount
  }

  public mutating func gridLineEnd() {
    let id = grids[lineGridIndex].id
    if lineRejected {
      // The event must change nothing (SPEC.md RPC-9).
      log("Ignored grid_line that does not fit grid \(id), row \(lineRow)")
      grids[lineGridIndex].putRow(lineRow, lineOriginal, changed: false)
    } else {
      grids[lineGridIndex].putRow(lineRow, lineCells, changed: lineChanged)
      if lineChanged { markVisible(grid: id) }
    }
    lineCells = []
    lineOriginal = []
  }

  public mutating func gridClear(grid id: Int) {
    guard let index = gridIndex[id] else {
      log("Ignored grid_clear for unknown grid \(id)")
      return
    }
    if grids[index].clear() { markVisible(grid: id) }
    scrollBroken.insert(id)
  }

  public mutating func gridDestroy(grid id: Int) {
    guard gridIndex[id] != nil else {
      log("Ignored grid_destroy for unknown grid \(id)")
      return
    }
    discardGrid(id)
  }

  /// Forgets a grid and everything about it (SPEC.md GRID-9).
  private mutating func discardGrid(_ id: Int) {
    guard let index = gridIndex.removeValue(forKey: id) else { return }
    if !isHidden(id) { visibleChange.mark() }
    totalCells -= grids[index].cellCount
    grids.swapAt(index, grids.count - 1)
    grids.removeLast()
    if index < grids.count { gridIndex[grids[index].id] = index }
    layouts[id] = nil
    earlyMargins[id] = nil
    scrollback[id] = nil
    scrollBroken.remove(id)
    pendingScroll[id] = nil
    rowsAtLastFlush[id] = nil
    if cursor?.grid == id { cursor = nil }
  }

  public mutating func gridCursorGoto(grid id: Int, row: Int, col: Int) {
    guard let index = gridIndex[id] else {
      log("Ignored grid_cursor_goto for unknown grid \(id)")
      return
    }
    guard row >= 0, row < grids[index].height, col >= 0, col < grids[index].width else {
      log("Ignored grid_cursor_goto outside grid \(id): row \(row), column \(col)")
      return
    }
    let position = CursorPosition(grid: id, row: row, col: col)
    if cursor != position {
      cursor = position
      visibleChange.mark()
    }
  }

  public mutating func gridScroll(
    grid id: Int, top: Int, bot: Int, left: Int, right: Int, rows: Int
  ) {
    guard let index = gridIndex[id] else {
      log("Ignored grid_scroll for unknown grid \(id)")
      return
    }
    guard top >= 0, top <= bot, bot <= grids[index].height,
      left >= 0, left <= right, right <= grids[index].width,
      rows > Int.min
    else {
      log("Ignored grid_scroll outside grid \(id)")
      return
    }
    if grids[index].scroll(top: top, bot: bot, left: left, right: right, rows: rows) {
      markVisible(grid: id)
    }
  }

  // MARK: - Flush

  public mutating func flush() {
    flushSequence += 1
    for event in staged { emit(event) }
    staged.removeAll(keepingCapacity: true)
    stagedTitleIndex = nil
    pendingEventCount = 0
    assembleScrolls()
    if visibleChange.resolve(grids: grids, layouts: layouts) {
      publish(makeSnapshot())
    }
  }

  /// Turns the scroll deltas of this flush into scroll state. It is done here, at the
  /// flush, and not as events arrive, so the result does not depend on the order in which
  /// `grid_scroll`, `grid_line` and `win_viewport` came within the batch.
  private mutating func assembleScrolls() {
    for id in scrollBroken {
      // Continuity is broken whether or not the grid also scrolled. A grid that has never
      // scrolled and is not scrolling now has nothing to break.
      guard scrollback[id] != nil || (pendingScroll[id] ?? 0) != 0 else { continue }
      var state = scrollback[id] ?? ScrollbackBuffer()
      state.invalidate()
      scrollback[id] = state
    }
    for (id, delta) in pendingScroll where delta != 0 {
      guard let index = gridIndex[id] else { continue }
      markVisible(grid: id)
      guard !scrollBroken.contains(id) else { continue }
      let grid = grids[index]
      let margins = layouts[id]?.margins ?? WindowLayout.Margins()
      let top = min(max(0, margins.top), grid.height)
      let bottom = max(top, grid.height - max(0, margins.bottom))
      var state = scrollback[id] ?? ScrollbackBuffer()
      // Only a scroll of at most the grid's height can be animated (SPEC.md REND-14), and
      // only when the rows that went out of view are known.
      if abs(delta) <= grid.height, let previous = rowsAtLastFlush[id],
        previous.count == grid.height, previous.first?.count == grid.width
      {
        state.scroll(
          by: delta, previousRegion: Array(previous[top..<bottom]), gridHeight: grid.height)
      } else {
        state.invalidate()
      }
      scrollback[id] = state
    }
    scrollBroken.removeAll(keepingCapacity: true)
    pendingScroll.removeAll(keepingCapacity: true)
    for grid in grids {
      rowsAtLastFlush[grid.id] = grid.rows
    }
  }

  // MARK: - Highlights and modes

  public mutating func hlAttrDefine(id: Int, attributes: HighlightAttributes) throws {
    guard let id = Int32(exactly: id), id >= 0 else {
      log("Ignored hl_attr_define with id \(id)")
      return
    }
    if !highlights.isDefined(id) && highlights.count >= limits.maxHighlights {
      throw MsgPackError.limitExceeded(UILimitName.highlightCount)
    }
    if highlights.define(id, attributes) {
      visibleChange.highlightRedefined(id)
    }
  }

  public mutating func defaultColorsSet(foreground: Int, background: Int, special: Int) {
    func color(_ value: Int, or fallback: RGB) -> RGB {
      (0...0xff_ffff).contains(value) ? RGB(UInt32(value)) : fallback
    }
    let colors = DefaultColors(
      foreground: color(foreground, or: defaultColors.foreground),
      background: color(background, or: defaultColors.background),
      special: color(special, or: defaultColors.special))
    if colors != defaultColors {
      defaultColors = colors
      visibleChange.mark()
    }
  }

  public mutating func modeInfoSet(cursorStyleEnabled enabled: Bool, modes newModes: [ModeInfo]) {
    if enabled != cursorStyleEnabled || newModes != modes {
      cursorStyleEnabled = enabled
      modes = newModes
      visibleChange.mark()
    }
  }

  public mutating func modeChange(name: String, index: Int) throws {
    try countPendingEvent()
    // Re-assigning the mode that is already current has no effect, so it is not staged.
    guard name != modeName || index != modeIndex else { return }
    modeName = name
    modeIndex = index
    staged.append(.modeChanged(name: name, index: index))
    visibleChange.mark()
  }

  public mutating func busyStart() {
    if !isBusy {
      isBusy = true
      visibleChange.mark()
    }
  }

  public mutating func busyStop() {
    if isBusy {
      isBusy = false
      visibleChange.mark()
    }
  }

  // MARK: - Discrete events

  /// Counts one staging-kind event against the RPC-8 "pending events" limit. Every such
  /// event counts, whether or not it ends up staged: blocking instead could never reach the
  /// flush that would release the events.
  private mutating func countPendingEvent() throws {
    pendingEventCount += 1
    guard pendingEventCount <= limits.maxPendingEvents else {
      throw MsgPackError.limitExceeded(UILimitName.pendingEvents)
    }
  }

  public mutating func optionSet(name: String, value: MsgPackValue) throws {
    try countPendingEvent()
    // Each option event is kept, in order: each has its own effect (plan decision A3b).
    switch name {
    case "guifont":
      if let font = value.stringValue { staged.append(.optionChanged(.guifont(font))) }
    case "linespace":
      if let space = value.intValue { staged.append(.optionChanged(.linespace(space))) }
    default:
      break  // SPEC.md GRID-12: other options are ignored
    }
  }

  public mutating func mouseOn() throws {
    try countPendingEvent()
    staged.append(.mouseEnabledChanged(true))
  }

  public mutating func mouseOff() throws {
    try countPendingEvent()
    staged.append(.mouseEnabledChanged(false))
  }

  public mutating func setTitle(_ title: String) throws {
    try countPendingEvent()
    // Only the last title of a flush can ever be seen, so it replaces an earlier one where
    // that one stood.
    if let index = stagedTitleIndex {
      staged[index] = .titleChanged(title)
    } else {
      stagedTitleIndex = staged.count
      staged.append(.titleChanged(title))
    }
  }

  public mutating func bell() throws {
    try countPendingEvent()
    staged.append(.bell)
  }

  // Lifecycle events do not wait for a flush that may never come.

  public mutating func restart(address: String) {
    emit(.restart(address: address))
  }

  public mutating func connect(address: String) {
    emit(.connect(address: address))
  }

  // MARK: - Layout (multigrid)

  /// The margins a grid being placed has: those it already had, or those that arrived
  /// before it was placed.
  private mutating func margins(for grid: Int) -> WindowLayout.Margins {
    if let known = layouts[grid]?.margins { return known }
    guard gridIndex[grid] != nil else { return WindowLayout.Margins() }
    return earlyMargins.removeValue(forKey: grid) ?? WindowLayout.Margins()
  }

  private mutating func setLayout(_ layout: WindowLayout, grid id: Int, event: String) {
    guard gridIndex[id] != nil else {
      log("Ignored \(event) for unknown grid \(id)")
      return
    }
    if layouts[id] != layout {
      layouts[id] = layout
      visibleChange.mark()
    }
  }

  public mutating func winPos(grid: Int, row: Int, col: Int, width: Int, height: Int) {
    var layout = WindowLayout(kind: .window, row: row, col: col)
    layout.width = width
    layout.height = height
    layout.margins = margins(for: grid)
    setLayout(layout, grid: grid, event: "win_pos")
  }

  public mutating func winFloatPos(
    grid: Int, mouseEnabled: Bool, zindex: Int, compindex: Int, row: Int, col: Int
  ) {
    var layout = WindowLayout(kind: .float, row: row, col: col)
    layout.zindex = zindex
    layout.compindex = compindex
    layout.acceptsMouse = mouseEnabled
    layout.margins = margins(for: grid)
    setLayout(layout, grid: grid, event: "win_float_pos")
  }

  public mutating func winViewport(grid id: Int, scrollDelta: Int) {
    guard gridIndex[id] != nil else {
      log("Ignored win_viewport for unknown grid \(id)")
      return
    }
    guard scrollDelta != 0 else { return }
    // Several viewport events before one flush are summed (SPEC.md REND-14). Each delta and
    // the sum are kept within a bound far beyond any grid's height, so that no value a
    // server sends can overflow here or later.
    let bound = 1 << 30
    let delta = min(max(scrollDelta, -bound), bound)
    pendingScroll[id] = min(max((pendingScroll[id] ?? 0) + delta, -bound), bound)
  }

  public mutating func winViewportMargins(
    grid id: Int, top: Int, bottom: Int, left: Int, right: Int
  ) {
    let margins = WindowLayout.Margins(
      top: max(0, top), bottom: max(0, bottom), left: max(0, left), right: max(0, right))
    guard gridIndex[id] != nil else {
      log("Ignored win_viewport_margins for unknown grid \(id)")
      return
    }
    guard var layout = layouts[id] else {
      // Not placed yet: kept until it is.
      earlyMargins[id] = margins
      return
    }
    guard layout.margins != margins else { return }
    layout.margins = margins
    layouts[id] = layout
    // What scrolls is a different region now: nothing kept from before applies to it.
    scrollBroken.insert(id)
    visibleChange.mark()
  }

  public mutating func msgSetPos(grid: Int, row: Int, zindex: Int, compindex: Int) {
    var layout = WindowLayout(kind: .message, row: row, col: 0)
    layout.zindex = zindex
    layout.compindex = compindex
    setLayout(layout, grid: grid, event: "msg_set_pos")
  }

  public mutating func winHide(grid id: Int) {
    guard gridIndex[id] != nil else {
      log("Ignored win_hide for unknown grid \(id)")
      return
    }
    var layout = layouts[id] ?? WindowLayout(kind: .window, row: 0, col: 0)
    if !layout.isHidden {
      layout.isHidden = true
      layouts[id] = layout
      visibleChange.mark()
    }
  }

  public mutating func winClose(grid id: Int) {
    guard gridIndex[id] != nil else {
      log("Ignored win_close for unknown grid \(id)")
      return
    }
    discardGrid(id)
  }
}
