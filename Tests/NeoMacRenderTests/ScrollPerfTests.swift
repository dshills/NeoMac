import Foundation
import Metal
import MsgPack
import NeoMacRender
import NvimUI
import Testing

// How long a scroll frame takes to draw, without a window. PERF-6 is about sustained
// scrolling. Measured in a release build on an M4 Pro:
//
// - frames drawn back to back: about 0.6 ms at the median;
// - a frame every 1/60 s with the thread asleep in between, as the app draws them:
//   about 2.9 ms at the median and 4.2 ms at the 95th percentile, which is what a
//   scroll frame takes in the running app (docs/perf-results.md).
//
// The work is the same; the processor has slowed down in the pause. Waiting in a busy
// loop instead of sleeping gives 0.6 ms again, and the thread's quality of service
// makes no difference. Of the 2.9 ms, 2.4 ms is building the 59 rows that moved.

/// Line n of the specification's reference file: n in six digits, a space, 73 x's, and
/// blanks to the window's width.
private func referenceLine(_ number: Int, width: Int) -> String {
  let text = String(format: "%06d ", number) + String(repeating: "x", count: 73)
  return text + String(repeating: " ", count: max(0, width - text.count))
}

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct ScrollPerfTests {
  /// One window of the reference configuration, 200 by 60 cells with the buffer in a
  /// window grid of 58 rows, scrolled a line at a time as `<C-e>` does. Reports the time
  /// the app spends drawing each frame (everything up to handing it to the GPU), with
  /// the scroll animation as the app has it and with it off, and with the frames a
  /// refresh interval apart as they are in the app.
  @Test(arguments: [(0.08, false), (0.0, false), (0.08, true)])
  func scrollFrameDrawPerf(animation: Double, paced: Bool) throws {
    let columns = 200
    let windowRows = 58
    let stage = try Stage(columns: columns, rows: 60)
    stage.renderer.scrollAnimationDuration = animation
    // Time moves a frame at a time, so the animation is always part-way through.
    var now = 100.0
    stage.renderer.clock = { now }

    var model = Model()
    try model.resize(columns: columns, rows: 60)
    try model.resize(grid: 2, columns: columns, rows: windowRows)
    try model.redraw(
      ["win_pos", [2, nil, 0, 0, .int(Int64(columns)), .int(Int64(windowRows))]])
    for row in 0..<windowRows {
      try model.put(referenceLine(row + 1, width: columns), row: row, grid: 2)
    }
    try model.put(referenceLine(0, width: columns), row: 58)
    _ = try stage.render(try model.snapshot())

    #if DEBUG
      let frames = 60
    #else
      let frames = 600
    #endif
    let clock = ContinuousClock()
    var samples: [Duration] = []
    var rebuilt: [Int] = []
    for frame in 0..<frames {
      // What Neovim sends for one line of scrolling: the region moves up, the new last
      // line is drawn, the ruler changes, and the viewport says how far it went.
      let top = frame + 2
      try model.redraw(
        ["grid_scroll", [2, 0, .int(Int64(windowRows)), 0, .int(Int64(columns)), 1, 0]])
      try model.put(
        referenceLine(top + windowRows - 1, width: columns), row: windowRows - 1, grid: 2)
      try model.put(String(format: "%6d,1", top), row: 59, col: 180)
      try model.redraw(["win_viewport", [2, nil, .int(Int64(top)), 0, 0, 0, 10000, 1]])
      let snapshot = try model.snapshot()
      now += 1.0 / 60
      // The app draws a frame a refresh, with the thread idle in between. The pause is
      // what matters here, not its exact length.
      if paced { Thread.sleep(forTimeInterval: 1.0 / 60) }

      let start = clock.now
      let commandBuffer = try #require(stage.renderer.draw(snapshot: snapshot, into: stage.target))
      samples.append(clock.now - start)
      rebuilt.append(stage.renderer.rowsRebuiltInLastDraw)
      commandBuffer.waitUntilCompleted()
    }

    let sorted = samples.sorted()
    func milliseconds(_ duration: Duration) -> Double {
      Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000
    }
    let median = milliseconds(sorted[sorted.count / 2])
    let p95 = milliseconds(sorted[Int(Double(sorted.count) * 0.95)])
    let rows = rebuilt.sorted()[rebuilt.count / 2]
    #if DEBUG
      let build = "debug"
    #else
      let build = "release"
    #endif
    print(
      "scroll frame draw (\(build) build, 200 x 60, animation \(Int(animation * 1000)) ms, "
        + (paced ? "a frame every 1/60 s" : "frames back to back") + "): "
        + String(format: "median %.2f ms, p95 %.2f ms", median, p95)
        + ", rows rebuilt per frame: \(rows)")
    // Every row that moved is built again (59 of them). This guards the figures: back
    // to back a scroll frame is to stay far inside a refresh interval, and paced as in
    // the app it is to fit a 120 Hz interval (8.33 ms) with room to spare.
    #expect(rows <= 60)
    #if !DEBUG
      let limit = paced ? 6.0 : 3.0
      #expect(p95 < limit, "a scroll frame took \(p95) ms to draw at the 95th percentile")
    #endif
  }
}
