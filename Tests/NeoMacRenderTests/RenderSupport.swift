import Metal
import MsgPack
import NeoMacRender
import NvimUI
import Testing

/// Render tests need a GPU. On a machine without one they are skipped, not failed.
let metalDevice = MTLCreateSystemDefaultDevice()

struct Pixel: Equatable, CustomStringConvertible {
  var red: UInt8
  var green: UInt8
  var blue: UInt8

  init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  init(rgb: UInt32) {
    self.init(UInt8((rgb >> 16) & 0xff), UInt8((rgb >> 8) & 0xff), UInt8(rgb & 0xff))
  }

  var description: String { String(format: "#%02x%02x%02x", red, green, blue) }
}

/// The pixels of a rendered frame.
struct Image: Equatable {
  let width: Int
  let height: Int
  /// BGRA, rows from the top.
  let bytes: [UInt8]

  subscript(x: Int, y: Int) -> Pixel {
    let index = (y * width + x) * 4
    return Pixel(bytes[index + 2], bytes[index + 1], bytes[index])
  }

  /// How many pixels in a rectangle are not `background`.
  func inkCount(x: Range<Int>, y: Range<Int>, background: Pixel) -> Int {
    var count = 0
    for py in y {
      for px in x where self[px, py] != background { count += 1 }
    }
    return count
  }

  /// The rows of a rectangle that hold at least one pixel satisfying `predicate`.
  func rows(x: Range<Int>, y: Range<Int>, where predicate: (Pixel) -> Bool) -> [Int] {
    y.filter { py in x.contains { predicate(self[$0, py]) } }
  }
}

/// Builds `FrameSnapshot`s the way the app gets them: by feeding redraw events to a model.
struct Model {
  final class Output {
    var latest: FrameSnapshot?
  }

  private let output: Output
  var state: UIState

  init(generation: Int = 1) {
    let output = Output()
    self.output = output
    state = UIState(generation: generation, emit: { _ in }, publish: { output.latest = $0 })
  }

  mutating func redraw(_ batches: MsgPackValue...) throws {
    var reader = MsgPackReader(MsgPackEncoder.encode(.array(batches)))
    try RedrawParser.parse(&reader, into: &state)
  }

  mutating func resize(grid: Int = 1, columns: Int, rows: Int) throws {
    try redraw(["grid_resize", [.int(Int64(grid)), .int(Int64(columns)), .int(Int64(rows))]])
  }

  /// Black text on white unless changed.
  mutating func colors(foreground: UInt32, background: UInt32, special: UInt32 = 0) throws {
    try redraw([
      "default_colors_set",
      [.int(Int64(foreground)), .int(Int64(background)), .int(Int64(special)), 0, 0],
    ])
  }

  mutating func define(_ id: Int, _ attributes: MsgPackValue) throws {
    try redraw(["hl_attr_define", [.int(Int64(id)), attributes, [:], []]])
  }

  /// Writes cells from `col`. Each element is one cell's text; a double-width character is
  /// followed by an empty string.
  mutating func put(_ cells: [String], row: Int, col: Int = 0, grid: Int = 1, hl: Int = 0) throws {
    var entries: [MsgPackValue] = []
    for (index, text) in cells.enumerated() {
      entries.append(index == 0 ? [.string(text), .int(Int64(hl))] : [.string(text)])
    }
    try redraw([
      "grid_line",
      [.int(Int64(grid)), .int(Int64(row)), .int(Int64(col)), .array(entries), false],
    ])
  }

  /// Writes one character per cell.
  mutating func put(_ text: String, row: Int, col: Int = 0, grid: Int = 1, hl: Int = 0) throws {
    try put(text.map(String.init), row: row, col: col, grid: grid, hl: hl)
  }

  /// Flushes and returns the state as a snapshot.
  mutating func snapshot() throws -> FrameSnapshot {
    try redraw(["flush", []])
    return state.makeSnapshot()
  }
}

/// A renderer and a target to draw into.
struct Stage {
  let renderer: GridRenderer
  let target: MTLTexture

  /// A stage whose target is exactly `columns` x `rows` cells.
  init(
    columns: Int, rows: Int, fontSet: FontSet = .systemMonospaced(), linespace: CGFloat = 0,
    scale: CGFloat = 2, atlasLimits: GlyphAtlasLimits = .standard
  ) throws {
    let device = try #require(metalDevice)
    renderer = try GridRenderer(
      device: device, fontSet: fontSet, linespace: linespace, scale: scale,
      atlasLimits: atlasLimits)
    target = try #require(
      renderer.makeTarget(
        width: columns * renderer.metrics.cellWidth, height: rows * renderer.metrics.cellHeight))
  }

  var metrics: CellMetrics { renderer.metrics }

  /// Draws `snapshot` and reads the frame back.
  func render(_ snapshot: FrameSnapshot) throws -> Image {
    let commandBuffer = try #require(renderer.draw(snapshot: snapshot, into: target))
    commandBuffer.waitUntilCompleted()
    #expect(commandBuffer.error == nil)
    var bytes = [UInt8](repeating: 0, count: target.width * target.height * 4)
    target.getBytes(
      &bytes, bytesPerRow: target.width * 4,
      from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
    return Image(width: target.width, height: target.height, bytes: bytes)
  }

  /// The horizontal pixel range of a cell, or of several cells starting at it.
  func x(_ col: Int, span: Int = 1) -> Range<Int> {
    (col * metrics.cellWidth)..<((col + span) * metrics.cellWidth)
  }

  /// The vertical pixel range of a row.
  func y(_ row: Int) -> Range<Int> {
    (row * metrics.cellHeight)..<((row + 1) * metrics.cellHeight)
  }
}

let white = Pixel(0xff, 0xff, 0xff)
let black = Pixel(0, 0, 0)
