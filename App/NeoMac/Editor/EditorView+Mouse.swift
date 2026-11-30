import AppKit
import KeyInput
import NvimUI

/// Mouse buttons and scrolling (SPEC.md section 12).
extension EditorView {
  /// The screen cell under an event's pointer. It may be outside the screen.
  private func screenCell(of event: NSEvent) -> (row: Int, col: Int) {
    let point = convert(event.locationInWindow, from: nil)
    let cell = cellSize
    // The view's origin is its bottom-left corner; rows count from the top.
    return (
      Int(((bounds.height - point.y) / cell.height).rounded(.down)),
      Int((point.x / cell.width).rounded(.down))
    )
  }

  /// The grid cell under the pointer: that of the top-most grid there that takes mouse
  /// events. Nil over no grid, such as the padding beside the last column (MOUSE-3).
  private func gridCell(of event: NSEvent) -> GridCell? {
    guard let snapshot = shownSnapshot else { return nil }
    let position = screenCell(of: event)
    guard
      let hit = Compositor.hit(snapshot, row: position.row, col: position.col, forMouse: true)
    else { return nil }
    return GridCell(grid: hit.grid, row: hit.row, col: hit.col)
  }

  /// The cell of `grid` nearest the pointer, for a drag or release that has left it.
  private func nearestCell(of event: NSEvent, inGrid grid: Int) -> (row: Int, col: Int)? {
    guard let snapshot = shownSnapshot,
      let positioned = Compositor.order(snapshot).first(where: { $0.grid.id == grid })
    else { return nil }
    let position = screenCell(of: event)
    return MouseTracker.nearest(
      row: position.row - positioned.row, col: position.col - positioned.col,
      gridWidth: positioned.grid.width, gridHeight: positioned.grid.height)
  }

  /// The URL of the highlight of the cell under the pointer, when it has one.
  private func linkText(at event: NSEvent) -> String? {
    guard let snapshot = shownSnapshot else { return nil }
    let position = screenCell(of: event)
    guard let hit = Compositor.hit(snapshot, row: position.row, col: position.col),
      let grid = snapshot.grid(hit.grid)
    else { return nil }
    return snapshot.highlights[grid.cell(row: hit.row, col: hit.col).hl].url
  }

  private func pressed(_ button: MouseButton, _ event: NSEvent) {
    // Command-click on a web or mail link opens it and is not a click for Neovim. No
    // press is recorded, so the drag and release that follow are not sent either. A link
    // that cannot be opened is still not Neovim's click: the alert sound says that
    // nothing happened (SPEC.md REND-16).
    if button == .left, event.modifierFlags.contains(.command) {
      switch ClickableURL.click(on: linkText(at: event)) {
      case .sendToNeovim: break
      case .open(let url):
        if !openLink(url) { linkFailed() }
        return
      case .cannotOpen:
        linkFailed()
        return
      }
    }
    if let input = mouse.press(
      button, at: gridCell(of: event), modifiers: modifiers(of: event),
      mouseEnabled: mouseEnabled)
    {
      onMouse?(input)
    }
  }

  private func dragged(_ button: MouseButton, _ event: NSEvent) {
    guard let grid = mouse.pressedGrid(button), let cell = nearestCell(of: event, inGrid: grid),
      let input = mouse.drag(button, row: cell.row, col: cell.col, modifiers: modifiers(of: event))
    else { return }
    onMouse?(input)
  }

  private func released(_ button: MouseButton, _ event: NSEvent) {
    guard let grid = mouse.pressedGrid(button) else { return }
    // If the grid has gone meanwhile, the release still ends the press, at its last cell.
    let cell = nearestCell(of: event, inGrid: grid) ?? (0, 0)
    if let input = mouse.release(
      button, row: cell.row, col: cell.col, modifiers: modifiers(of: event))
    {
      onMouse?(input)
    }
  }

  override func mouseDown(with event: NSEvent) {
    pressed(.left, event)
  }

  override func mouseDragged(with event: NSEvent) {
    dragged(.left, event)
  }

  override func mouseUp(with event: NSEvent) {
    released(.left, event)
  }

  override func rightMouseDown(with event: NSEvent) {
    pressed(.right, event)
  }

  override func rightMouseDragged(with event: NSEvent) {
    dragged(.right, event)
  }

  override func rightMouseUp(with event: NSEvent) {
    released(.right, event)
  }

  override func otherMouseDown(with event: NSEvent) {
    if event.buttonNumber == 2 { pressed(.middle, event) }
  }

  override func otherMouseDragged(with event: NSEvent) {
    if event.buttonNumber == 2 { dragged(.middle, event) }
  }

  override func otherMouseUp(with event: NSEvent) {
    if event.buttonNumber == 2 { released(.middle, event) }
  }

  /// Scrolling is sent whether or not the mouse is on (MOUSE-1).
  override func scrollWheel(with event: NSEvent) {
    let steps: [ScrollDirection]
    if event.hasPreciseScrollingDeltas {
      // A new gesture starts with nothing left over from the one before.
      if event.phase == .began { scrollAccumulator.reset() }
      let cell = cellSize
      steps = scrollAccumulator.precise(
        deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
        cellWidth: cell.width, cellHeight: cell.height)
      // The gesture and its momentum are over: the remainder is dropped (MOUSE-4).
      if event.momentumPhase == .ended || event.momentumPhase == .cancelled
        || (event.phase == .cancelled)
      {
        scrollAccumulator.reset()
      }
    } else {
      steps = ScrollAccumulator.coarse(
        deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
    }
    guard !steps.isEmpty, let cell = gridCell(of: event) else { return }
    let held = modifiers(of: event)
    for direction in steps {
      onMouse?(MouseTracker.wheel(direction, at: cell, modifiers: held))
    }
  }
}
