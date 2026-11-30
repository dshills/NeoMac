import MsgPack
import NeoMacRender
import NvimUI
import Testing

// REND-14: scroll animation.

/// A scrollback as it is after scrolling by each of `deltas` in turn.
private func scrolled(_ deltas: Int..., from start: ScrollbackBuffer = ScrollbackBuffer())
  -> ScrollbackBuffer
{
  var buffer = start
  let row = [Cell(text: "r", hl: 0)]
  for delta in deltas {
    buffer.scroll(by: delta, previousRegion: Array(repeating: row, count: 10), gridHeight: 10)
  }
  return buffer
}

@Test func aScrollStartsDisplacedByItsDistanceAndSettlesToZeroOverTheDuration() {
  var animator = ScrollAnimator(duration: 0.08)
  animator.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  #expect(animator.offset(grid: 2, at: 0) == 0)
  #expect(!animator.isAnimating(at: 0))

  animator.observe(grid: 2, scrollback: scrolled(3), gridHeight: 10, now: 1)
  #expect(animator.offset(grid: 2, at: 1) == 3)
  #expect(animator.isAnimating(at: 1))
  // The distance left only ever shrinks, and is gone at the end of the duration.
  var previous = 3.0
  for step in 1...80 {
    let offset = animator.offset(grid: 2, at: 1 + Double(step) / 1000)
    #expect(offset <= previous && offset >= 0)
    previous = offset
  }
  #expect(animator.offset(grid: 2, at: 1.08) == 0)
  #expect(animator.offset(grid: 2, at: 5) == 0)
  #expect(!animator.isAnimating(at: 1.08))

  // Upwards is the same with the sign turned.
  animator.observe(grid: 2, scrollback: scrolled(3, -2), gridHeight: 10, now: 2)
  #expect(animator.offset(grid: 2, at: 2) == -2)
  #expect(animator.offset(grid: 2, at: 2.04) < 0)
  #expect(animator.offset(grid: 2, at: 2.04) > -2)
}

@Test func aScrollOfTheGridsHeightAnimatesAndOneRowMoreDoesNot() {
  var animator = ScrollAnimator(duration: 0.08)
  animator.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  animator.observe(grid: 2, scrollback: scrolled(10), gridHeight: 10, now: 1)
  #expect(animator.offset(grid: 2, at: 1) == 10)

  // Eleven rows since the last frame drawn, in two flushes the renderer never saw apart.
  var second = ScrollAnimator(duration: 0.08)
  second.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  second.observe(grid: 2, scrollback: scrolled(6, 5), gridHeight: 10, now: 1)
  #expect(second.offset(grid: 2, at: 1) == 0)
}

@Test func aScrollDuringAnAnimationStartsAgainFromWhatWasLeftPlusTheNewDistance() {
  var animator = ScrollAnimator(duration: 0.1)
  animator.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  animator.observe(grid: 2, scrollback: scrolled(4), gridHeight: 10, now: 1)
  let left = animator.offset(grid: 2, at: 1.05)
  #expect(left > 0 && left < 4)

  animator.observe(grid: 2, scrollback: scrolled(4, 2), gridHeight: 10, now: 1.05)
  #expect(abs(animator.offset(grid: 2, at: 1.05) - (left + 2)) < 1e-9)
  // The full period runs again from here.
  #expect(animator.offset(grid: 2, at: 1.14) > 0)
  #expect(animator.offset(grid: 2, at: 1.16) == 0)

  // If what was left plus the new distance is more than the grid's height, it ends.
  var overflow = ScrollAnimator(duration: 0.1)
  overflow.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  overflow.observe(grid: 2, scrollback: scrolled(8), gridHeight: 10, now: 1)
  overflow.observe(grid: 2, scrollback: scrolled(8, 8), gridHeight: 10, now: 1.001)
  #expect(overflow.offset(grid: 2, at: 1.001) == 0)
  #expect(!overflow.isAnimating(at: 1.001))
}

@Test func nothingIsAnimatedWhenAnimationIsOffOrMotionIsReduced() {
  var off = ScrollAnimator(duration: 0)
  off.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  off.observe(grid: 2, scrollback: scrolled(3), gridHeight: 10, now: 1)
  #expect(off.offset(grid: 2, at: 1) == 0)

  var reduced = ScrollAnimator(duration: 0.08)
  reduced.reduceMotion = true
  reduced.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  reduced.observe(grid: 2, scrollback: scrolled(3), gridHeight: 10, now: 1)
  #expect(reduced.offset(grid: 2, at: 1) == 0)
  // Turning motion back on animates the next scroll, not the one already shown.
  reduced.reduceMotion = false
  #expect(reduced.offset(grid: 2, at: 1) == 0)
  reduced.observe(grid: 2, scrollback: scrolled(3, 1), gridHeight: 10, now: 2)
  #expect(reduced.offset(grid: 2, at: 2) == 1)
}

@Test func aChangeOfDurationLeavesARunningAnimationItsOwnLength() {
  // An animation of 100 ms, a quarter of the way through.
  var animator = ScrollAnimator(duration: 0.1)
  animator.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  animator.observe(grid: 2, scrollback: scrolled(4), gridHeight: 10, now: 1)
  let before = animator.offset(grid: 2, at: 1.025)
  #expect(before > 0 && before < 4)

  // Made longer: the offset does not jump back, and it still ends at 100 ms.
  animator.duration = 0.3
  #expect(animator.offset(grid: 2, at: 1.025) == before)
  #expect(animator.offset(grid: 2, at: 1.05) < before)
  #expect(animator.offset(grid: 2, at: 1.11) == 0)

  // The next scroll takes the new length.
  animator.observe(grid: 2, scrollback: scrolled(4, 2), gridHeight: 10, now: 2)
  #expect(animator.offset(grid: 2, at: 2) == 2)
  #expect(animator.offset(grid: 2, at: 2.2) > 0)
  #expect(animator.offset(grid: 2, at: 2.31) == 0)

  // Made shorter during an animation: again it finishes as it began.
  animator.observe(grid: 2, scrollback: scrolled(4, 2, 3), gridHeight: 10, now: 3)
  animator.duration = 0.05
  #expect(animator.offset(grid: 2, at: 3.1) > 0)
  #expect(animator.offset(grid: 2, at: 3.31) == 0)
}

@Test func turningAnimationOffOrReducingMotionEndsARunningAnimationAtOnce() {
  var off = ScrollAnimator(duration: 0.1)
  off.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  off.observe(grid: 2, scrollback: scrolled(4), gridHeight: 10, now: 1)
  #expect(off.isAnimating(at: 1.02))
  off.duration = 0
  #expect(off.offset(grid: 2, at: 1.02) == 0)
  #expect(!off.isAnimating(at: 1.02))
  // Turning it back on does not bring the old animation back.
  off.duration = 0.1
  #expect(off.offset(grid: 2, at: 1.03) == 0)

  var reduced = ScrollAnimator(duration: 0.1)
  reduced.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  reduced.observe(grid: 3, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  reduced.observe(grid: 2, scrollback: scrolled(4), gridHeight: 10, now: 1)
  reduced.observe(grid: 3, scrollback: scrolled(-2), gridHeight: 10, now: 1)
  #expect(reduced.isAnimating(at: 1.02))
  reduced.reduceMotion = true
  #expect(reduced.offset(grid: 2, at: 1.02) == 0)
  #expect(reduced.offset(grid: 3, at: 1.02) == 0)
  #expect(!reduced.isAnimating(at: 1.02))
  reduced.reduceMotion = false
  #expect(!reduced.isAnimating(at: 1.03))
}

@Test func brokenContinuityAndNewGridsShowTheirContentInPlace() {
  var animator = ScrollAnimator(duration: 0.08)
  // A grid first seen already scrolled: there is nothing to animate from.
  animator.observe(grid: 2, scrollback: scrolled(4), gridHeight: 10, now: 0)
  #expect(animator.offset(grid: 2, at: 0) == 0)

  // A new generation, even with a different position.
  var broken = scrolled(4)
  broken.invalidate()
  broken.scroll(by: 2, previousRegion: [], gridHeight: 10)
  animator.observe(grid: 2, scrollback: broken, gridHeight: 10, now: 1)
  #expect(animator.offset(grid: 2, at: 1) == 0)
  // The scroll after that animates as usual.
  broken.scroll(by: 1, previousRegion: [], gridHeight: 10)
  animator.observe(grid: 2, scrollback: broken, gridHeight: 10, now: 2)
  #expect(animator.offset(grid: 2, at: 2) == 1)

  animator.keep(only: [])
  #expect(animator.offset(grid: 2, at: 2) == 0)
  animator.observe(grid: 2, scrollback: broken, gridHeight: 10, now: 3)
  animator.reset()
  #expect(!animator.isAnimating(at: 3))
}

@Test func skippedSnapshotsGiveTheSameAnimationAsSeeingEachOne() {
  // Five scrolls of one row. One renderer sees every state; the other only the last.
  var each = ScrollAnimator(duration: 0.08)
  var last = ScrollAnimator(duration: 0.08)
  each.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  last.observe(grid: 2, scrollback: ScrollbackBuffer(), gridHeight: 10, now: 0)
  var buffer = ScrollbackBuffer()
  for _ in 0..<5 {
    buffer = scrolled(1, from: buffer)
    each.observe(grid: 2, scrollback: buffer, gridHeight: 10, now: 1)
  }
  last.observe(grid: 2, scrollback: buffer, gridHeight: 10, now: 1)
  #expect(each.offset(grid: 2, at: 1) == 5)
  #expect(last.offset(grid: 2, at: 1) == 5)
  #expect(each.offset(grid: 2, at: 1.03) == last.offset(grid: 2, at: 1.03))
}

// MARK: - Drawn

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct ScrollRenderTests {
  /// A 12 x 8 screen whose grid 2 is a 12 x 6 window at the top, showing lines
  /// `first ..< first + 6` of a made-up buffer, with an optional window bar.
  private final class Scene {
    var model = Model()
    var first = 0
    let bar: Bool

    init(bar: Bool = false) throws {
      self.bar = bar
      try model.resize(columns: 12, rows: 8)
      try model.resize(grid: 2, columns: 12, rows: 6)
      try model.redraw(["win_pos", [2, nil, 0, 0, 12, 6]])
      if bar {
        try model.redraw(["win_viewport_margins", [2, nil, 1, 0, 0, 0]])
        try model.put("WINDOW BAR  ", row: 0, grid: 2)
      }
      for row in textRows {
        try model.put(line(first + row - textRows.lowerBound), row: row, grid: 2)
      }
      try model.put("status line ", row: 6)
    }

    var textRows: Range<Int> { (bar ? 1 : 0)..<6 }

    func line(_ number: Int) -> String {
      let text = "line \(number)"
      return text + String(repeating: " ", count: 12 - text.count)
    }

    /// Scrolls the window by `delta` lines, as Neovim would report it.
    func scroll(by delta: Int) throws {
      first += delta
      let top = textRows.lowerBound
      try model.redraw(["grid_scroll", [2, .int(Int64(top)), 6, 0, 12, .int(Int64(delta)), 0]])
      for row in textRows { try model.put(line(first + row - top), row: row, grid: 2) }
      try model.redraw(["win_viewport", [2, nil, 0, 0, 0, 0, 100, .int(Int64(delta))]])
    }

    func snapshot() throws -> FrameSnapshot {
      try model.snapshot()
    }
  }

  /// A stage whose clock the test sets.
  private func stage(duration: Double) throws -> (Stage, (Double) -> Void) {
    let stage = try Stage(columns: 12, rows: 8)
    nonisolated(unsafe) var time = 0.0
    stage.renderer.scrollAnimationDuration = duration
    stage.renderer.clock = { time }
    return (stage, { time = $0 })
  }

  @Test func withAnimationOffAScrollShowsTheNewContentAtOnce() throws {
    let scene = try Scene()
    let (stage, _) = try stage(duration: 0)
    _ = try stage.render(try scene.snapshot())
    try scene.scroll(by: 2)
    let after = try scene.snapshot()
    let image = try stage.render(after)
    #expect(image == (try Stage(columns: 12, rows: 8).render(after)))
    #expect(!stage.renderer.isAnimating)
    #expect(!stage.renderer.needsDisplay)
  }

  @Test func aScrollStartsFromThePreviousPictureAndEndsAtTheNewOne() throws {
    let scene = try Scene()
    let (stage, setTime) = try stage(duration: 1)
    setTime(10)
    let before = try stage.render(try scene.snapshot())

    try scene.scroll(by: 2)
    let after = try scene.snapshot()
    setTime(20)
    // At the first instant the window looks exactly as it did before the scroll: the new
    // rows are two rows low, and the two rows that went out at the top are still there.
    let start = try stage.render(after)
    #expect(start == before)
    #expect(stage.renderer.isAnimating)
    #expect(stage.renderer.needsDisplay)

    // Part of the way through it is neither picture.
    setTime(20.3)
    let middle = try stage.render(after)
    let settled = try Stage(columns: 12, rows: 8).render(after)
    #expect(middle != before)
    #expect(middle != settled)
    #expect(stage.renderer.isAnimating)
    // Only the window's rows move: the status line beneath it is as it will be.
    for y in stage.y(6).lowerBound..<middle.height {
      for x in 0..<middle.width where middle[x, y] != settled[x, y] {
        Issue.record("pixel \(x),\(y) outside the window moved")
        return
      }
    }

    // When the time is up it is the new picture, and no further frame is wanted.
    setTime(21)
    #expect(try stage.render(after) == settled)
    #expect(!stage.renderer.isAnimating)
    #expect(!stage.renderer.needsDisplay)
  }

  @Test func theRowsThatScrolledOutAreBuiltOnceForAnAnimation() throws {
    let scene = try Scene()
    let (stage, setTime) = try stage(duration: 1)
    setTime(10)
    _ = try stage.render(try scene.snapshot())

    try scene.scroll(by: 2)
    let after = try scene.snapshot()
    setTime(20)
    // The first frame of the animation needs the two rows that went out at the top...
    _ = try stage.render(after)
    #expect(stage.renderer.scrolledOutRowsBuiltInLastDraw == 2)
    // ...and the frames after it use them as they are, and are the same pictures a
    // renderer that builds them afresh draws.
    setTime(20.3)
    let middle = try stage.render(after)
    #expect(stage.renderer.scrolledOutRowsBuiltInLastDraw == 0)
    setTime(20.6)
    let later = try stage.render(after)
    #expect(stage.renderer.scrolledOutRowsBuiltInLastDraw == 0)
    #expect(later != middle)

    // A second renderer, made to forget everything it has built before the frame at
    // 20.3, has to build what that frame still shows of them, and draws the same.
    let (other, setOtherTime) = try self.stage(duration: 1)
    let otherScene = try Scene()
    setOtherTime(10)
    _ = try other.render(try otherScene.snapshot())
    try otherScene.scroll(by: 2)
    setOtherTime(20)
    _ = try other.render(try otherScene.snapshot())
    other.renderer.ligatures = false
    other.renderer.ligatures = true
    setOtherTime(20.3)
    #expect(try other.render(try otherScene.snapshot()) == middle)
    #expect(other.renderer.scrolledOutRowsBuiltInLastDraw > 0)

    // When the animation is over they are let go; another scroll builds its own.
    setTime(22)
    _ = try stage.render(after)
    #expect(!stage.renderer.isAnimating)
    try scene.scroll(by: 1)
    setTime(30)
    _ = try stage.render(try scene.snapshot())
    #expect(stage.renderer.scrolledOutRowsBuiltInLastDraw == 1)
  }

  @Test func scrollingUpAnimatesFromThePreviousPictureToo() throws {
    let scene = try Scene()
    let (stage, setTime) = try stage(duration: 1)
    _ = try stage.render(try scene.snapshot())
    try scene.scroll(by: 3)
    setTime(5)
    _ = try stage.render(try scene.snapshot())
    // Let that animation finish, so `down` is the settled picture.
    setTime(7)
    let down = try stage.render(try scene.snapshot())
    try scene.scroll(by: -2)
    let after = try scene.snapshot()
    setTime(7.5)
    // The rows that went out at the bottom are drawn below while the content slides down.
    #expect(try stage.render(after) == down)
    setTime(9)
    #expect(try stage.render(after) == (try Stage(columns: 12, rows: 8).render(after)))
  }

  @Test func marginRowsStayStillWhileTheRestScrolls() throws {
    let scene = try Scene(bar: true)
    let (stage, setTime) = try stage(duration: 1)
    setTime(10)
    let before = try stage.render(try scene.snapshot())
    try scene.scroll(by: 2)
    let after = try scene.snapshot()
    let settled = try Stage(columns: 12, rows: 8).render(after)

    setTime(20)
    #expect(try stage.render(after) == before)
    setTime(20.4)
    let middle = try stage.render(after)
    #expect(middle != settled)
    // The window bar's row is the same in every frame.
    for y in stage.y(0) {
      for x in 0..<middle.width where middle[x, y] != settled[x, y] {
        Issue.record("the window bar moved at \(x),\(y)")
        return
      }
    }
    // The rows below it do move.
    var moved = false
    for y in stage.y(1).lowerBound..<stage.y(5).upperBound {
      for x in 0..<middle.width where middle[x, y] != settled[x, y] { moved = true }
    }
    #expect(moved)
  }

  @Test func aRendererThatSkippedSnapshotsDrawsTheSameFirstFrame() throws {
    // Five scrolls of one row. One renderer draws each state; the other only the last.
    let scene = try Scene()
    let (each, setEach) = try stage(duration: 1)
    let (last, setLast) = try stage(duration: 1)
    let initial = try scene.snapshot()
    setEach(1)
    setLast(1)
    _ = try each.render(initial)
    _ = try last.render(initial)

    setEach(2)
    setLast(2)
    var final = initial
    var eachImage = try each.render(initial)
    for _ in 0..<5 {
      try scene.scroll(by: 1)
      final = try scene.snapshot()
      eachImage = try each.render(final)
    }
    let lastImage = try last.render(final)
    #expect(eachImage == lastImage)
    // Both show the rows that scrolled out: line 0 is still at the top.
    #expect(eachImage == (try Stage(columns: 12, rows: 8).render(initial)))
  }

  @Test func aResizeOfItsGridOrNewMarginsEndARunningAnimationAtOnce() throws {
    // REND-14: the rows kept from before the scroll no longer line up with the grid.
    for change in ["resize", "margins", "same size"] {
      let scene = try Scene()
      let (stage, setTime) = try stage(duration: 1)
      setTime(1)
      _ = try stage.render(try scene.snapshot())
      try scene.scroll(by: 2)
      setTime(1.2)
      _ = try stage.render(try scene.snapshot())
      #expect(stage.renderer.isAnimating)

      switch change {
      case "resize": try scene.model.resize(grid: 2, columns: 12, rows: 5)
      case "margins": try scene.model.redraw(["win_viewport_margins", [2, nil, 1, 0, 0, 0]])
      default: try scene.model.resize(grid: 2, columns: 12, rows: 6)
      }
      let after = try scene.snapshot()
      setTime(1.3)
      let image = try stage.render(after)
      if change == "same size" {
        // Not a resize: the rows go on moving.
        #expect(stage.renderer.isAnimating, "\(change)")
      } else {
        #expect(image == (try Stage(columns: 12, rows: 8).render(after)), "\(change)")
        #expect(!stage.renderer.isAnimating, "\(change)")
      }
    }
  }

  @Test func aResizeOrANewSessionShowsTheContentInPlace() throws {
    let scene = try Scene()
    let (stage, setTime) = try stage(duration: 1)
    setTime(1)
    _ = try stage.render(try scene.snapshot())
    // The grid is cleared between the scroll and the flush: continuity is broken.
    try scene.scroll(by: 2)
    try scene.model.redraw(["grid_clear", [2]])
    for row in 0..<6 { try scene.model.put(scene.line(scene.first + row), row: row, grid: 2) }
    let after = try scene.snapshot()
    setTime(2)
    #expect(try stage.render(after) == (try Stage(columns: 12, rows: 8).render(after)))
    #expect(!stage.renderer.isAnimating)
  }
}
