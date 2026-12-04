import KeyInput
import Testing

private func input(
  _ button: String, _ action: String, _ grid: Int, _ row: Int, _ col: Int, _ modifier: String = ""
) -> MouseInput {
  MouseInput(button: button, action: action, modifier: modifier, grid: grid, row: row, col: col)
}

// MARK: - MOUSE-1 to MOUSE-3

@Test func aClickIsAPressAndAReleaseAtTheCellUnderThePointer() {
  var mouse = MouseTracker()
  let cell = GridCell(grid: 4, row: 7, col: 12)
  #expect(
    mouse.press(.left, at: cell, modifiers: [], mouseEnabled: true)
      == input("left", "press", 4, 7, 12))
  #expect(mouse.pressedGrid(.left) == 4)
  #expect(
    mouse.release(.left, row: 7, col: 12, modifiers: []) == input("left", "release", 4, 7, 12))
  #expect(mouse.pressedGrid(.left) == nil)
  // Each button has its own name.
  #expect(mouse.press(.right, at: cell, modifiers: [], mouseEnabled: true)?.button == "right")
  #expect(mouse.press(.middle, at: cell, modifiers: [], mouseEnabled: true)?.button == "middle")
}

@Test func aDragIsSentOnlyWhenThePointerReachesAnotherCell() {
  var mouse = MouseTracker()
  _ = mouse.press(.left, at: GridCell(grid: 2, row: 1, col: 1), modifiers: [], mouseEnabled: true)
  // Movement within the cell.
  #expect(mouse.drag(.left, row: 1, col: 1, modifiers: []) == nil)
  #expect(mouse.drag(.left, row: 1, col: 2, modifiers: []) == input("left", "drag", 2, 1, 2))
  #expect(mouse.drag(.left, row: 1, col: 2, modifiers: []) == nil)
  #expect(mouse.drag(.left, row: 3, col: 2, modifiers: []) == input("left", "drag", 2, 3, 2))
  // Back to where it started is a move to another cell too.
  #expect(mouse.drag(.left, row: 1, col: 1, modifiers: []) == input("left", "drag", 2, 1, 1))
  #expect(mouse.release(.left, row: 1, col: 1, modifiers: []) == input("left", "release", 2, 1, 1))
}

@Test func nothingIsSentWhileTheMouseIsOffOrOverNoGrid() {
  var mouse = MouseTracker()
  let cell = GridCell(grid: 2, row: 0, col: 0)
  #expect(mouse.press(.left, at: cell, modifiers: [], mouseEnabled: false) == nil)
  #expect(mouse.drag(.left, row: 0, col: 5, modifiers: []) == nil)
  #expect(mouse.release(.left, row: 0, col: 5, modifiers: []) == nil)
  // A press in the padding beside the grid.
  #expect(mouse.press(.left, at: nil, modifiers: [], mouseEnabled: true) == nil)
  #expect(mouse.drag(.left, row: 0, col: 5, modifiers: []) == nil)
  #expect(mouse.release(.left, row: 0, col: 5, modifiers: []) == nil)
}

@Test func aPressThatWasNotSentHasNoDragAndNoReleaseWhateverHappensMeanwhile() {
  // MOUSE-1: Neovim never receives a drag or a release without the press before it.
  var mouse = MouseTracker()
  // Pressed while the mouse is off; mouse_on arrives with the button still down. The
  // tracker is not asked about the mouse for a drag or a release: it goes by the press.
  #expect(
    mouse.press(.left, at: GridCell(grid: 2, row: 0, col: 0), modifiers: [], mouseEnabled: false)
      == nil)
  #expect(mouse.pressedGrid(.left) == nil)
  #expect(mouse.drag(.left, row: 3, col: 3, modifiers: []) == nil)
  #expect(mouse.release(.left, row: 3, col: 3, modifiers: []) == nil)
  // Pressed in the padding, dragged over a grid and released there.
  #expect(mouse.press(.left, at: nil, modifiers: [], mouseEnabled: true) == nil)
  #expect(mouse.drag(.left, row: 1, col: 1, modifiers: []) == nil)
  #expect(mouse.release(.left, row: 1, col: 1, modifiers: []) == nil)
  // Another button pressed meanwhile is its own press, sent and followed through.
  #expect(mouse.press(.left, at: nil, modifiers: [], mouseEnabled: true) == nil)
  let cell = GridCell(grid: 2, row: 1, col: 1)
  #expect(
    mouse.press(.right, at: cell, modifiers: [], mouseEnabled: true)
      == input("right", "press", 2, 1, 1))
  #expect(mouse.drag(.left, row: 4, col: 4, modifiers: []) == nil)
  #expect(
    mouse.release(.right, row: 1, col: 1, modifiers: []) == input("right", "release", 2, 1, 1))
  #expect(mouse.release(.left, row: 4, col: 4, modifiers: []) == nil)
  // Once the button has come up, the next press of it is judged afresh.
  #expect(
    mouse.press(.left, at: cell, modifiers: [], mouseEnabled: true)
      == input("left", "press", 2, 1, 1))
  #expect(mouse.release(.left, row: 1, col: 1, modifiers: []) == input("left", "release", 2, 1, 1))
}

@Test func aPressThatWasSentIsFollowedThroughAfterTheMouseIsSwitchedOff() {
  var mouse = MouseTracker()
  _ = mouse.press(.left, at: GridCell(grid: 2, row: 1, col: 1), modifiers: [], mouseEnabled: true)
  // mouse_off arrives here. The drag and release of that press are still sent; the
  // tracker is not asked about the mouse again for them.
  #expect(mouse.drag(.left, row: 2, col: 1, modifiers: []) == input("left", "drag", 2, 2, 1))
  #expect(mouse.release(.left, row: 2, col: 1, modifiers: []) == input("left", "release", 2, 2, 1))
  // The next press is not.
  #expect(
    mouse.press(.left, at: GridCell(grid: 2, row: 1, col: 1), modifiers: [], mouseEnabled: false)
      == nil)
}

@Test func aDragOutsideTheGridUsesThePressesGridAndItsNearestCell() {
  var mouse = MouseTracker()
  _ = mouse.press(.left, at: GridCell(grid: 3, row: 2, col: 2), modifiers: [], mouseEnabled: true)
  // The pointer is above and to the left of a 10 x 5 grid, then far below and right.
  var nearest = MouseTracker.nearest(row: -4, col: -9, gridWidth: 10, gridHeight: 5)
  #expect(nearest == (0, 0))
  #expect(
    mouse.drag(.left, row: nearest.row, col: nearest.col, modifiers: [])
      == input("left", "drag", 3, 0, 0))
  nearest = MouseTracker.nearest(row: 40, col: 99, gridWidth: 10, gridHeight: 5)
  #expect(nearest == (4, 9))
  #expect(
    mouse.release(.left, row: nearest.row, col: nearest.col, modifiers: [])
      == input("left", "release", 3, 4, 9))
  #expect(MouseTracker.nearest(row: 3, col: 4, gridWidth: 10, gridHeight: 5) == (3, 4))
  #expect(MouseTracker.nearest(row: 3, col: 4, gridWidth: 0, gridHeight: 0) == (0, 0))
  // A grid with no columns still has rows to be near, and the other way round.
  #expect(MouseTracker.nearest(row: 3, col: 4, gridWidth: 0, gridHeight: 5) == (3, 0))
  #expect(MouseTracker.nearest(row: 9, col: 4, gridWidth: 10, gridHeight: 0) == (0, 4))
}

@Test func buttonsAreTrackedSeparately() {
  var mouse = MouseTracker()
  _ = mouse.press(.left, at: GridCell(grid: 2, row: 1, col: 1), modifiers: [], mouseEnabled: true)
  _ = mouse.press(.right, at: GridCell(grid: 5, row: 0, col: 0), modifiers: [], mouseEnabled: true)
  #expect(mouse.drag(.right, row: 0, col: 1, modifiers: [])?.grid == 5)
  #expect(mouse.release(.left, row: 1, col: 1, modifiers: [])?.grid == 2)
  #expect(mouse.pressedGrid(.right) == 5)
}

@Test func heldModifiersAreSentAsLetters() {
  #expect(MouseTracker.modifierString([]) == "")
  #expect(MouseTracker.modifierString(.shift) == "S")
  #expect(MouseTracker.modifierString(.control) == "C")
  #expect(MouseTracker.modifierString(.leftOption) == "A")
  #expect(MouseTracker.modifierString(.rightOption) == "A")
  #expect(MouseTracker.modifierString(.command) == "D")
  #expect(MouseTracker.modifierString([.shift, .control, .leftOption, .command]) == "SCAD")
  var mouse = MouseTracker()
  #expect(
    mouse.press(
      .left, at: GridCell(grid: 1, row: 0, col: 0), modifiers: [.control, .shift],
      mouseEnabled: true)?
      .modifier == "SC")
  #expect(
    MouseTracker.wheel(.down, at: GridCell(grid: 2, row: 3, col: 4), modifiers: .shift)
      == input("wheel", "down", 2, 3, 4, "S"))
}

// MARK: - MOUSE-4

@Test func preciseScrollingSendsOneStepPerCellOfTravel() {
  var scroll = ScrollAccumulator()
  // A cell is 16 points high. 5 + 5 + 5 is not a cell yet; the next 5 makes one.
  for _ in 0..<3 {
    #expect(scroll.precise(deltaX: 0, deltaY: 5, cellWidth: 8, cellHeight: 16).isEmpty)
  }
  #expect(scroll.precise(deltaX: 0, deltaY: 5, cellWidth: 8, cellHeight: 16) == [.up])
  // 4 points are left over; 12 more makes exactly one more.
  #expect(scroll.precise(deltaX: 0, deltaY: 12, cellWidth: 8, cellHeight: 16) == [.up])
  // One large delta is several steps.
  #expect(scroll.precise(deltaX: 0, deltaY: 50, cellWidth: 8, cellHeight: 16) == [.up, .up, .up])
  // Exactly one cell height is exactly one step.
  var exact = ScrollAccumulator()
  #expect(exact.precise(deltaX: 0, deltaY: -16, cellWidth: 8, cellHeight: 16) == [.down])
  #expect(exact.precise(deltaX: 0, deltaY: -15.9, cellWidth: 8, cellHeight: 16).isEmpty)
}

@Test func preciseScrollingReversesWithoutLosingTheRemainder() {
  var scroll = ScrollAccumulator()
  #expect(scroll.precise(deltaX: 0, deltaY: 10, cellWidth: 8, cellHeight: 16).isEmpty)
  // 10 up then 20 down is 10 down: not a cell.
  #expect(scroll.precise(deltaX: 0, deltaY: -20, cellWidth: 8, cellHeight: 16).isEmpty)
  #expect(scroll.precise(deltaX: 0, deltaY: -6, cellWidth: 8, cellHeight: 16) == [.down])
}

@Test func theAxesAccumulateSeparately() {
  var scroll = ScrollAccumulator()
  #expect(scroll.precise(deltaX: 9, deltaY: 0, cellWidth: 8, cellHeight: 16) == [.left])
  #expect(
    scroll.precise(deltaX: -20, deltaY: 17, cellWidth: 8, cellHeight: 16) == [.up, .right, .right])
  #expect(scroll.precise(deltaX: 0, deltaY: 0, cellWidth: 8, cellHeight: 16).isEmpty)
  // A cell of no size sends nothing rather than looping.
  #expect(scroll.precise(deltaX: 50, deltaY: 50, cellWidth: 0, cellHeight: 0).isEmpty)
}

@Test func theRemainderIsDroppedWhenTheGestureEnds() {
  var scroll = ScrollAccumulator()
  _ = scroll.precise(deltaX: 7, deltaY: 15, cellWidth: 8, cellHeight: 16)
  scroll.reset()
  // Without the reset, one more point each way would complete a step.
  #expect(scroll.precise(deltaX: 1, deltaY: 1, cellWidth: 8, cellHeight: 16).isEmpty)
  #expect(
    scroll
      == {
        var fresh = ScrollAccumulator()
        _ = fresh.precise(deltaX: 1, deltaY: 1, cellWidth: 8, cellHeight: 16)
        return fresh
      }())
}

// MARK: - MOUSE-5

@Test func aWheelMouseSendsTheDeltaRoundedUpPerEventAndAxis() {
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 1) == [.up])
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 0.1) == [.up])
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: -0.1) == [.down])
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 2.3) == [.up, .up, .up])
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: -3) == [.down, .down, .down])
  #expect(ScrollAccumulator.coarse(deltaX: 1.5, deltaY: 0) == [.left, .left])
  #expect(ScrollAccumulator.coarse(deltaX: -1, deltaY: 1) == [.up, .right])
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 0).isEmpty)
  // A runaway delta is bounded.
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 1e9).count == 100)
}

// MOUSE-4, MOUSE-5: one event with steps on both axes

@Test func anEventWithStepsOnBothAxesGivesAllItsVerticalStepsFirst() {
  var scroll = ScrollAccumulator()
  #expect(
    scroll.precise(deltaX: 17, deltaY: -50, cellWidth: 8, cellHeight: 16)
      == [.down, .down, .down, .left, .left])
  var other = ScrollAccumulator()
  #expect(
    other.precise(deltaX: -24, deltaY: 32, cellWidth: 8, cellHeight: 16)
      == [.up, .up, .right, .right, .right])
  #expect(
    ScrollAccumulator.coarse(deltaX: 2, deltaY: -3) == [.down, .down, .down, .left, .left])
  #expect(ScrollAccumulator.coarse(deltaX: -1.2, deltaY: 0.5) == [.up, .right, .right])
}

@Test func aWheelEventIsNeverMoreThanAHundredStepsOnAnAxis() {
  let steps = ScrollAccumulator.coarse(deltaX: -250, deltaY: 100.5)
  #expect(steps.count == 200)
  #expect(steps.prefix(100).allSatisfy { $0 == .up })
  #expect(steps.suffix(100).allSatisfy { $0 == .right })
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 100).count == 100)
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 99.5).count == 100)
  #expect(ScrollAccumulator.coarse(deltaX: 0, deltaY: 99).count == 99)
}
