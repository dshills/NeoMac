import Foundation
import MsgPack
import NvimUI
import Testing

/// One `redraw` notification, as it arrives on the wire, that rewrites every cell of a
/// 200 x 60 grid: a `grid_line` per row whose cells change highlight every few columns.
private func fullScreenRedraw(seed: Int) -> [UInt8] {
  let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789(){}[]=+-*/ ")
  var lines: [MsgPackValue] = ["grid_line"]
  for row in 0..<60 {
    var cells: [MsgPackValue] = []
    for col in 0..<200 {
      let letter = String(letters[(row * 7 + col * 3 + seed) % letters.count])
      // The highlight id is sent only where it changes, as Neovim does.
      if col % 6 == 0 {
        cells.append([.string(letter), .int(Int64((row + col / 6 + seed) % 40))])
      } else {
        cells.append([.string(letter)])
      }
    }
    lines.append([1, .int(Int64(row)), 0, .array(cells), false])
  }
  let notification: MsgPackValue = [2, "redraw", [.array(lines), ["flush", []]]]
  return MsgPackEncoder.encode(notification)
}

/// SPEC.md PERF-5: decoding and applying a redraw that rewrites all 12,000 cells of a
/// 200 x 60 grid takes at most 4 ms at the 95th percentile. Measured from the bytes as
/// received to the published frame. The limit is checked in release builds
/// (`make perf`); a debug build only reports its figure.
@Test func redrawDecodePerf() throws {
  var published = 0
  var state = UIState(generation: 1, emit: { _ in }, publish: { _ in published += 1 })
  try state.gridResize(grid: 1, width: 200, height: 60)

  // Two contents, alternated, so every iteration really changes every cell.
  let messages = [fullScreenRedraw(seed: 0), fullScreenRedraw(seed: 11)]
  var decoder = StreamDecoder()
  let clock = ContinuousClock()
  var samples: [Duration] = []
  // The plan's 1,000 iterations in a release build; fewer in a debug build, which is some
  // twenty times slower and only reports its figure.
  #if DEBUG
    let iterations = 100
  #else
    let iterations = 1000
  #endif
  samples.reserveCapacity(iterations)

  for iteration in 0..<(iterations + 20) {
    let bytes = messages[iteration % 2]
    let start = clock.now
    decoder.feed(bytes)
    var message = try #require(try decoder.nextMessage())
    #expect(try message.readArrayHeader() == 3)
    #expect(try message.readInt() == 2)
    #expect(try message.readString() == "redraw")
    try RedrawParser.parse(&message, into: &state)
    let elapsed = clock.now - start
    if iteration >= 20 { samples.append(elapsed) }  // the first few warm things up
  }
  #expect(published == iterations + 20)
  #expect(state.grid(1)?.cell(row: 59, col: 199).text.isEmpty == false)

  samples.sort()
  func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
      + Double(duration.components.attoseconds) / 1e15
  }
  let median = milliseconds(samples[iterations / 2])
  let p95 = milliseconds(samples[iterations * 95 / 100])
  let worst = milliseconds(samples[iterations - 1])
  #if DEBUG
    let build = "debug"
  #else
    let build = "release"
  #endif
  print(
    "PERF-5 decode (\(build) build, \(messages[0].count) bytes, 12,000 cells): "
      + "median \(median.formatted(.number.precision(.fractionLength(3)))) ms, "
      + "p95 \(p95.formatted(.number.precision(.fractionLength(3)))) ms, "
      + "max \(worst.formatted(.number.precision(.fractionLength(3)))) ms")
  #if !DEBUG
    #expect(p95 <= 4.0)
  #endif
}
