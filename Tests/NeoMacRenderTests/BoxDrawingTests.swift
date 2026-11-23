import CoreGraphics
import Testing

@testable import NeoMacRender

// REND-8: box drawing, block elements and Powerline separators fill the cell exactly, so
// lines in adjacent cells connect at every font size and linespace.

/// The cell sizes of the system font at sizes 9 to 24 pt with linespace 0 to 6, at scales 1
/// and 2.
private func cellSizes() -> [(width: Int, height: Int)] {
  var sizes: Set<[Int]> = []
  for scale in [1.0, 2.0] as [CGFloat] {
    for size in 9...24 {
      for linespace in 0...6 {
        let metrics = CellMetrics(
          fontSet: .systemMonospaced(size: CGFloat(size)), linespace: CGFloat(linespace),
          scale: scale)
        sizes.insert([metrics.cellWidth, metrics.cellHeight])
      }
    }
  }
  return sizes.map { ($0[0], $0[1]) }.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
}

private struct Glyph {
  let width: Int
  let height: Int
  let pixels: [UInt8]

  init(_ codePoint: UInt32, _ size: (width: Int, height: Int)) throws {
    let bitmap = try #require(
      BoxDrawing.bitmap(codePoint: codePoint, width: size.width, height: size.height))
    width = bitmap.width
    height = bitmap.height
    pixels = bitmap.pixels
  }

  subscript(x: Int, y: Int) -> UInt8 { pixels[y * width + x] }

  var leftEdge: [UInt8] { (0..<height).map { self[0, $0] } }
  var rightEdge: [UInt8] { (0..<height).map { self[width - 1, $0] } }
  var topEdge: [UInt8] { (0..<width).map { self[$0, 0] } }
  var bottomEdge: [UInt8] { (0..<width).map { self[$0, height - 1] } }
  var coverage: Int { pixels.reduce(0) { $0 + Int($1) } }
}

@Test func theRangesHandledAreBoxDrawingBlocksAndPowerline() {
  #expect(BoxDrawing.handles(0x2500) && BoxDrawing.handles(0x257f))
  #expect(BoxDrawing.handles(0x2580) && BoxDrawing.handles(0x259f))
  #expect(BoxDrawing.handles(0xe0b0) && BoxDrawing.handles(0xe0b3))
  #expect(!BoxDrawing.handles(0x24ff) && !BoxDrawing.handles(0x25a0))
  #expect(!BoxDrawing.handles(0xe0af) && !BoxDrawing.handles(0xe0b4))
  #expect(!BoxDrawing.handles(0x41))
  #expect(BoxDrawing.bitmap(codePoint: 0x41, width: 8, height: 16) == nil)
  #expect(BoxDrawing.arms.count == 128)
  // Every character in the ranges draws something, at the exact size of the cell.
  for codePoint in Array(0x2500...0x259f) + Array(0xe0b0...0xe0b3) {
    let bitmap = BoxDrawing.bitmap(codePoint: UInt32(codePoint), width: 9, height: 19)
    #expect(bitmap?.width == 9 && bitmap?.height == 19)
    #expect((bitmap?.pixels.contains { $0 > 0 }) == true, "U+\(String(codePoint, radix: 16))")
  }
}

@Test func aHorizontalAndAVerticalLineCoverTheirBandFromEdgeToEdge() throws {
  for size in cellSizes() {
    let t = BoxDrawing.lightThickness(cellWidth: size.width)
    let horizontal = try Glyph(0x2500, size)
    let band = ((size.height - t) / 2)..<((size.height - t) / 2 + t)
    for y in 0..<size.height {
      for x in 0..<size.width {
        // Every pixel column of the band is covered, and nothing else is.
        #expect(horizontal[x, y] == (band.contains(y) ? 255 : 0))
      }
    }
    let vertical = try Glyph(0x2502, size)
    let column = ((size.width - t) / 2)..<((size.width - t) / 2 + t)
    for y in 0..<size.height {
      for x in 0..<size.width {
        #expect(vertical[x, y] == (column.contains(x) ? 255 : 0))
      }
    }
  }
}

@Test func everyLineCharacterMeetsEachEdgeExactlyWhereAStraightLineOfThatWeightDoes() throws {
  // What a light, heavy or double line looks like where it crosses a cell edge is taken
  // from the plain horizontal and vertical lines. Any character with an arm of that
  // weight towards an edge must look the same there, and one with no arm must be blank,
  // which is what makes any two neighbours connect.
  for size in [(8, 16), (16, 31), (7, 15), (10, 23), (13, 26), (9, 30)] as [(Int, Int)] {
    let horizontal: [Character: Glyph] = [
      "l": try Glyph(0x2500, size), "h": try Glyph(0x2501, size), "d": try Glyph(0x2550, size),
    ]
    let vertical: [Character: Glyph] = [
      "l": try Glyph(0x2502, size), "h": try Glyph(0x2503, size), "d": try Glyph(0x2551, size),
    ]
    let blankColumn = [UInt8](repeating: 0, count: size.1)
    let blankRow = [UInt8](repeating: 0, count: size.0)
    for (offset, spec) in BoxDrawing.arms.enumerated() where !spec.isEmpty {
      let codePoint = UInt32(0x2500 + offset)
      let glyph = try Glyph(codePoint, size)
      let arms = Array(spec)
      let name = "U+\(String(codePoint, radix: 16)) at \(size)"
      #expect(glyph.topEdge == (vertical[arms[0]]?.topEdge ?? blankRow), "top of \(name)")
      #expect(
        glyph.rightEdge == (horizontal[arms[1]]?.rightEdge ?? blankColumn), "right of \(name)")
      #expect(glyph.bottomEdge == (vertical[arms[2]]?.bottomEdge ?? blankRow), "bottom of \(name)")
      #expect(glyph.leftEdge == (horizontal[arms[3]]?.leftEdge ?? blankColumn), "left of \(name)")
    }
  }
}

@Test func doubleLinesKeepTheirChannelOpenThroughCornersAndJunctions() throws {
  let size = (16, 32)
  let t = BoxDrawing.lightThickness(cellWidth: 16)
  let cx = (16 - t) / 2
  let cy = (32 - t) / 2
  // ═: two strokes with a clear channel between them, the whole width.
  let horizontal = try Glyph(0x2550, size)
  for x in 0..<16 {
    #expect(horizontal[x, cy] == 0)
    #expect(horizontal[x, cy - 1] == 255)
    #expect(horizontal[x, cy + t] == 255)
  }
  // ╔: the outer strokes meet at the outer corner, the channel turns the corner.
  let corner = try Glyph(0x2554, size)
  #expect(corner[cx - t, cy - t] == 255)
  #expect(corner[cx, cy] == 0)
  #expect(corner[cx + t, cy + t] == 255)
  #expect(corner[cx - t - 1, cy] == 0)
  #expect(corner[cx, cy - t - 1] == 0)
  // ╬: the channels cross.
  let cross = try Glyph(0x256c, size)
  #expect(cross[cx, cy] == 0)
  #expect(cross[cx, 0] == 0 && cross[0, cy] == 0)
  #expect(cross[cx - t, cy - t] == 255 && cross[cx + t, cy + t] == 255)
  // ╒: a single line down from a double line: the two strokes are joined at their end.
  let capped = try Glyph(0x2552, size)
  #expect(capped[cx, cy] == 255)
  #expect(capped[cx + t, cy] == 0)
  #expect(capped[cx, 31] == 255)
  // ╟: the single line stops at the stroke on its side and leaves the channel open.
  let stub = try Glyph(0x255f, size)
  #expect(stub[cx, cy] == 0)
  #expect(stub[cx + t, cy] == 255)
  #expect(stub[15, cy] == 255)
  #expect(stub[0, cy] == 0)
}

@Test func dashedLinesAreBrokenLinesOfTheRightWeightAndDirection() throws {
  let size = (16, 32)
  let cy = (32 - 2) / 2
  let cx = (16 - 2) / 2
  for (codePoint, count, vertical) in [
    (0x2504, 3, false), (0x2508, 4, false), (0x254c, 2, false), (0x2506, 3, true),
    (0x250a, 4, true), (0x254e, 2, true),
  ] as [(UInt32, Int, Bool)] {
    let glyph = try Glyph(codePoint, size)
    let line = vertical ? (0..<32).map { glyph[cx, $0] } : (0..<16).map { glyph[$0, cy] }
    // Count the dashes: runs of covered pixels along the line.
    var runs = 0
    var previous: UInt8 = 0
    for value in line {
      if value == 255 && previous == 0 { runs += 1 }
      previous = value
    }
    #expect(runs == count, "U+\(String(codePoint, radix: 16))")
    #expect(line.contains(0))
  }
  // Heavy dashes cover more than light ones.
  #expect(try Glyph(0x2505, size).coverage > (try Glyph(0x2504, size).coverage))
}

@Test func roundedCornersReachTheSameEdgesAsSquareOnes() throws {
  let size = (16, 32)
  for (rounded, square) in [(0x256d, 0x250c), (0x256e, 0x2510), (0x256f, 0x2518), (0x2570, 0x2514)]
    as [(UInt32, UInt32)]
  {
    let arc = try Glyph(rounded, size)
    let corner = try Glyph(square, size)
    // Covered at the same edges, in the same places, and blank at the other two.
    func covered(_ edge: [UInt8]) -> [Bool] { edge.map { $0 > 127 } }
    #expect(covered(arc.topEdge) == covered(corner.topEdge))
    #expect(covered(arc.bottomEdge) == covered(corner.bottomEdge))
    #expect(covered(arc.leftEdge) == covered(corner.leftEdge))
    #expect(covered(arc.rightEdge) == covered(corner.rightEdge))
    // But it is a curve: the square corner's own corner pixel is not on it.
    #expect(arc.pixels != corner.pixels)
  }
  // Diagonals run corner to corner.
  let slash = try Glyph(0x2571, size)
  #expect(slash[15, 0] > 0 && slash[0, 31] > 0)
  #expect(slash[0, 0] == 0 && slash[15, 31] == 0)
  let backslash = try Glyph(0x2572, size)
  #expect(backslash[0, 0] > 0 && backslash[15, 31] > 0)
  #expect(try Glyph(0x2573, size).coverage > slash.coverage)
}

@Test func blockElementsFillExactFractionsOfTheCell() throws {
  for size in cellSizes() {
    let cell = size.width * size.height
    let full = try Glyph(0x2588, size)
    #expect(full.pixels.allSatisfy { $0 == 255 })

    // The halves make exactly one whole, with no pixel covered twice or left out.
    for (first, second) in [(0x2580, 0x2584), (0x258c, 0x2590)] as [(UInt32, UInt32)] {
      let a = try Glyph(first, size)
      let b = try Glyph(second, size)
      for index in 0..<cell {
        #expect(Int(a.pixels[index]) + Int(b.pixels[index]) == 255)
      }
    }
    // So do the four quadrants.
    let quadrants = try [0x2596, 0x2597, 0x2598, 0x259d].map { try Glyph($0, size) }
    for index in 0..<cell {
      #expect(quadrants.reduce(0) { $0 + Int($1.pixels[index]) } == 255)
    }
    // The eighths grow steadily from the bottom and from the left.
    var previous = 0
    for codePoint in 0x2581...0x2588 as ClosedRange<UInt32> {
      let coverage = try Glyph(codePoint, size).coverage
      #expect(coverage >= previous)
      previous = coverage
    }
    previous = cell * 255 + 1
    for codePoint in 0x2588...0x258f as ClosedRange<UInt32> {
      let coverage = try Glyph(codePoint, size).coverage
      #expect(coverage <= previous && coverage > 0)
      previous = coverage
    }
    // Shades are even tones over the whole cell.
    #expect(try Glyph(0x2591, size).pixels.allSatisfy { $0 == 64 })
    #expect(try Glyph(0x2592, size).pixels.allSatisfy { $0 == 128 })
    #expect(try Glyph(0x2593, size).pixels.allSatisfy { $0 == 191 })
  }
  // The lower one-eighth block is at the bottom; the left one-eighth at the left.
  let lower = try Glyph(0x2581, (16, 32))
  #expect(lower[0, 31] == 255 && lower[0, 0] == 0)
  let left = try Glyph(0x258f, (16, 32))
  #expect(left[0, 0] == 255 && left[15, 0] == 0)
  #expect(try Glyph(0x2594, (16, 32))[8, 0] == 255)
  #expect(try Glyph(0x2595, (16, 32))[15, 16] == 255)
  // A three-quadrant block and its missing quadrant make one whole.
  let three = try Glyph(0x259b, (16, 32))
  let missing = try Glyph(0x2597, (16, 32))
  #expect(zip(three.pixels, missing.pixels).allSatisfy { Int($0) + Int($1) == 255 })
}

@Test func powerlineSeparatorsSpanTheCellsFullHeight() throws {
  let size = (16, 32)
  let right = try Glyph(0xe0b0, size)
  // Solid, pointing right: the whole left edge, and only the middle at the right.
  #expect(right.leftEdge.filter { $0 > 127 }.count >= 30)
  #expect(right.rightEdge.filter { $0 > 127 }.count <= 4)
  #expect(right[0, 0] > 0 && right[0, 31] > 0)
  let left = try Glyph(0xe0b2, size)
  #expect(left.rightEdge.filter { $0 > 127 }.count >= 30)
  #expect(left.leftEdge.filter { $0 > 127 }.count <= 4)
  // The outlines are thin.
  #expect(try Glyph(0xe0b1, size).coverage < right.coverage / 2)
  #expect(try Glyph(0xe0b3, size).coverage < left.coverage / 2)
}

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct BoxDrawingRenderTests {
  @Test(arguments: [(9.0, 0.0), (13.0, 0.0), (13.0, 3.0), (17.5, 6.0), (24.0, 2.0)])
  func linesDrawnAcrossCellsHaveNoGaps(size: Double, linespace: Double) throws {
    // Monaco's own box-drawing glyphs do not fill a cell with linespace added.
    let fonts = try #require(FontSet(family: "Monaco", size: size))
    let stage = try Stage(columns: 10, rows: 5, fontSet: fonts, linespace: linespace)
    var model = Model()
    try model.resize(columns: 10, rows: 5)
    try model.colors(foreground: 0x000000, background: 0xffffff)
    try model.put(String(repeating: "─", count: 10), row: 0)
    for row in 1..<5 { try model.put("│", row: row, col: 3) }
    let image = try stage.render(try model.snapshot())

    let metrics = stage.metrics
    let t = BoxDrawing.lightThickness(cellWidth: metrics.cellWidth)
    // The horizontal line: every pixel column of its band, across all ten cells.
    for y in ((metrics.cellHeight - t) / 2)..<((metrics.cellHeight - t) / 2 + t) {
      for x in 0..<image.width where image[x, y] != black {
        Issue.record("gap in the horizontal line at \(x),\(y)")
        return
      }
    }
    // The vertical line: every pixel row from the top of row 1 to the bottom of row 4.
    let left = stage.x(3).lowerBound + (metrics.cellWidth - t) / 2
    for y in stage.y(1).lowerBound..<image.height {
      for x in left..<(left + t) where image[x, y] != black {
        Issue.record("gap in the vertical line at \(x),\(y)")
        return
      }
    }
  }
}
