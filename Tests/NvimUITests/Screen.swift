import MsgPack
import NvimUI

/// A `UIState` with everything it emits recorded, fed by redraw batches written as values.
///
///     try screen.redraw(["grid_resize", [1, 10, 3]], ["flush", []])
struct Screen {
  final class Output {
    var events: [UIEvent] = []
    var snapshots: [FrameSnapshot] = []
    var logs: [String] = []
  }

  let output: Output
  var state: UIState

  init(limits: UILimits = .standard) {
    let output = Output()
    self.output = output
    state = UIState(
      generation: 1, limits: limits,
      log: { output.logs.append($0) },
      emit: { output.events.append($0) },
      publish: { output.snapshots.append($0) })
  }

  /// A screen that already has grid 1 at the given size, flushed.
  init(columns: Int, rows: Int) throws {
    self.init()
    try redraw(["grid_resize", [1, .int(Int64(columns)), .int(Int64(rows))]], ["flush", []])
    output.snapshots.removeAll()
  }

  /// Parses one redraw notification made of the given batches.
  mutating func redraw(_ batches: MsgPackValue...) throws {
    var reader = MsgPackReader(MsgPackEncoder.encode(.array(batches)))
    try RedrawParser.parse(&reader, into: &state)
  }

  /// The text of one row of a grid, cells joined.
  func text(row: Int, grid: Int = 1) -> String {
    state.grid(grid)?.rows[row].map(\.text).joined() ?? "<no grid>"
  }

  func highlights(row: Int, grid: Int = 1) -> [Int32] {
    state.grid(grid)?.rows[row].map(\.hl) ?? []
  }

  /// Writes `text` at the start of a row, one cell per character, with highlight 0.
  mutating func put(_ text: String, row: Int, grid: Int = 1) throws {
    let cells = MsgPackValue.array(text.map { [.string(String($0)), 0] })
    try redraw(["grid_line", [.int(Int64(grid)), .int(Int64(row)), 0, cells, false]])
  }
}
