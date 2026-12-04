import Metal
import MsgPack
import NeoMacRender
import NvimUI
import Testing

// SPEC.md REND-1: the one renderer, drawing with Metal what Core Text shaped and
// rasterized. Offscreen rendering, checked by reading pixels back. No reference image files: each test
// states what must be true of the pixels, or compares with a second, fresh render.

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct RenderTests {
  // MARK: REND-2

  @Test(arguments: [
    (11.0, 1.0), (12.0, 1.0), (13.0, 1.0), (13.5, 1.0), (11.0, 2.0), (12.0, 2.0),
    (13.0, 2.0), (13.5, 2.0),
  ])
  func adjacentCellBackgroundsMeetExactly(size: Double, scale: Double) throws {
    let columns = 12
    let stage = try Stage(
      columns: columns, rows: 2, fontSet: .systemMonospaced(size: size), scale: scale)
    var model = Model()
    try model.resize(columns: columns, rows: 2)
    try model.define(1, ["background": 0xff0000])
    try model.define(2, ["background": 0x0000ff])
    for row in 0..<2 {
      for col in 0..<columns {
        try model.put(" ", row: row, col: col, hl: col % 2 == 0 ? 1 : 2)
      }
    }
    let image = try stage.render(try model.snapshot())

    let red = Pixel(0xff, 0, 0)
    let blue = Pixel(0, 0, 0xff)
    #expect(image.width == columns * stage.metrics.cellWidth)
    for y in [0, stage.metrics.cellHeight - 1, stage.metrics.cellHeight, image.height - 1] {
      for x in 0..<image.width {
        // Every pixel is its own cell's colour: runs are exactly a cell wide, with no gap,
        // no overlap and no blended pixel between them.
        let expected = (x / stage.metrics.cellWidth) % 2 == 0 ? red : blue
        if image[x, y] != expected {
          Issue.record("pixel \(x),\(y) is \(image[x, y]), expected \(expected)")
          return
        }
      }
    }
  }

  // MARK: REND-4

  @Test func coloursAreReadBackExactlyAsSRGB() throws {
    let stage = try Stage(columns: 3, rows: 1)
    var model = Model()
    try model.resize(columns: 3, rows: 1)
    try model.colors(foreground: 0x000000, background: 0x102030)
    try model.define(1, ["foreground": 0x336699])
    try model.define(2, ["background": 0xabcdef])
    try model.put("█", row: 0, col: 0, hl: 1)
    try model.put(" ", row: 0, col: 2, hl: 2)
    let image = try stage.render(try model.snapshot())

    let middle = stage.metrics.cellHeight / 2
    // A full block is full coverage in the middle of its cell: the foreground, unblended.
    #expect(image[stage.metrics.cellWidth / 2, middle] == Pixel(rgb: 0x336699))
    #expect(
      image[stage.x(1).lowerBound + stage.metrics.cellWidth / 2, middle] == Pixel(rgb: 0x102030))
    #expect(
      image[stage.x(2).lowerBound + stage.metrics.cellWidth / 2, middle] == Pixel(rgb: 0xabcdef))
  }

  @Test func reverseSwapsForegroundAndBackground() throws {
    let stage = try Stage(columns: 2, rows: 1)
    var model = Model()
    try model.resize(columns: 2, rows: 1)
    try model.colors(foreground: 0x112233, background: 0xddeeff)
    try model.define(1, ["reverse": true])
    try model.define(2, ["reverse": true, "foreground": 0xff0000, "background": 0x00ff00])
    try model.put(" ", row: 0, col: 0, hl: 1)
    try model.put(" ", row: 0, col: 1, hl: 2)
    let image = try stage.render(try model.snapshot())
    #expect(image[2, 2] == Pixel(rgb: 0x112233))
    #expect(image[stage.x(1).lowerBound + 2, 2] == Pixel(rgb: 0xff0000))
  }

  // MARK: REND-5

  @Test func boldIsHeavierAndAFamilyWithoutItalicIsSlanted() throws {
    func ink(_ fonts: FontSet, _ attributes: MsgPackValue) throws -> (count: Int, image: Image) {
      let stage = try Stage(columns: 8, rows: 1, fontSet: fonts)
      var model = Model()
      try model.resize(columns: 8, rows: 1)
      try model.define(1, attributes)
      try model.put("mmmmHHll", row: 0, hl: 1)
      let image = try stage.render(try model.snapshot())
      return (image.inkCount(x: 0..<image.width, y: 0..<image.height, background: white), image)
    }

    let system = FontSet.systemMonospaced()
    let regular = try ink(system, [:])
    let bold = try ink(system, ["bold": true])
    #expect(regular.count > 0)
    #expect(bold.count > regular.count)
    #expect(try ink(system, ["italic": true]).image != regular.image)

    // Monaco has no italic and no bold face.
    let monaco = try #require(FontSet(family: "Monaco", size: 13))
    let upright = try ink(monaco, [:])
    #expect(try ink(monaco, ["italic": true]).image != upright.image)
    // With no bold face, bold is drawn with the regular one.
    #expect(try ink(monaco, ["bold": true]).image == upright.image)
  }

  // MARK: REND-6

  @Test func aCharacterMissingFromTheFontIsDrawnWithAFallbackFontAcrossTwoCells() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    try model.put(["好", "", " ", " "], row: 0)
    let image = try stage.render(try model.snapshot())
    let rows = 0..<image.height
    // The glyph has ink in the cell it starts in and in the cell to its right.
    #expect(image.inkCount(x: stage.x(0), y: rows, background: white) > 0)
    #expect(image.inkCount(x: stage.x(1), y: rows, background: white) > 0)
    #expect(image.inkCount(x: stage.x(2, span: 2), y: rows, background: white) == 0)
  }

  @Test func emojiAreDrawnInColour() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    try model.put(["😀", "", " ", " "], row: 0)
    let image = try stage.render(try model.snapshot())
    var coloured = 0
    for y in 0..<image.height {
      for x in stage.x(0, span: 2) {
        let pixel = image[x, y]
        if pixel.red != pixel.green || pixel.green != pixel.blue { coloured += 1 }
      }
    }
    #expect(coloured > 20)
    #expect(image.inkCount(x: stage.x(1), y: 0..<image.height, background: white) > 0)
  }

  @Test func anEmojiUnderABlockCursorKeepsItsColoursOnTheCursorsBackground() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    try model.put(["😀", "", " ", " "], row: 0)
    try model.redraw(["grid_cursor_goto", [1, 0, 0]])
    let image = try stage.render(try model.snapshot())
    var coloured = 0
    for y in 0..<image.height {
      for x in stage.x(0, span: 2) {
        let pixel = image[x, y]
        if pixel.red != pixel.green || pixel.green != pixel.blue { coloured += 1 }
      }
    }
    // The emoji has no one colour to change: it is drawn as it is anywhere else.
    #expect(coloured > 20)
    // The block is behind it, across both of its cells: black where the face does not
    // reach, at the corners.
    #expect(image[stage.x(0).lowerBound, 0] == black)
    #expect(image[stage.x(1).upperBound - 1, 0] == black)
    #expect(image[stage.x(2).lowerBound, 0] == white)
  }

  @Test func theTextOfTheCellAfterAnEmojiGivenOneCellIsDrawnWholeOverIt() throws {
    let stage = try Stage(columns: 4, rows: 1)
    // The letter alone first, as in an editor, where plain text is drawn long before any
    // emoji: its glyphs are then the older ones in the atlas.
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    try model.put([" ", "H", " ", " "], row: 0)
    let alone = try stage.render(try model.snapshot())
    // Neovim has given the emoji one cell, and the next cell a letter of its own.
    try model.put(["😀", "H", " ", " "], row: 0)
    let image = try stage.render(try model.snapshot())

    // The emoji is drawn at its own size, so part of it lies in the letter's cell.
    var coloured = 0
    var solid = 0
    for y in 0..<image.height {
      for x in stage.x(1) {
        let pixel = image[x, y]
        if pixel.red != pixel.green || pixel.green != pixel.blue { coloured += 1 }
        // Where the letter's strokes are solid without the emoji, they are with it.
        if alone[x, y] == black {
          solid += 1
          #expect(pixel == black, "the letter is covered at \(x), \(y)")
        }
      }
    }
    #expect(coloured > 0)
    #expect(solid > 0)
  }

  // MARK: REND-3

  @Test(arguments: ["underline", "undercurl", "underdouble", "underdotted", "underdashed"])
  func underlinesAreDrawnInTheSpecialColourBelowTheBaseline(style: String) throws {
    let stage = try Stage(columns: 6, rows: 2)
    var model = Model()
    try model.resize(columns: 6, rows: 2)
    try model.colors(foreground: 0xffffff, background: 0x000000)
    try model.define(1, [.string(style): true, "special": 0xff00ff])
    try model.put("      ", row: 0, hl: 1)
    let image = try stage.render(try model.snapshot())

    // Magenta, possibly blended with the black background at an antialiased edge.
    func isSpecial(_ pixel: Pixel) -> Bool {
      pixel.red > 0 && pixel.green == 0 && pixel.blue == pixel.red
    }
    let marked = image.rows(x: 0..<image.width, y: 0..<image.height, where: isSpecial)
    #expect(!marked.isEmpty)
    let metrics = stage.metrics
    // All of it in the first row of cells, in the band around the underline position.
    let band = (metrics.underlineTop - 2 * metrics.lineThickness)..<metrics.cellHeight
    #expect(marked.allSatisfy { band.contains($0) }, "rows \(marked), band \(band)")
    // Straight lines are the special colour at full strength. A curl is antialiased along
    // its whole length, so its strongest pixels are close to full strength.
    let strongest: UInt8 = style == "undercurl" ? 0xc0 : 0xff
    let strong = image.rows(x: 0..<image.width, y: 0..<image.height) {
      isSpecial($0) && $0.red >= strongest
    }
    #expect(!strong.isEmpty)
    // Nothing else is drawn: there is no text.
    #expect(
      image.inkCount(x: 0..<image.width, y: 0..<image.height, background: black)
        == image.rows(x: 0..<image.width, y: 0..<image.height, where: isSpecial).reduce(0) {
          count, y in count + (0..<image.width).filter { isSpecial(image[$0, y]) }.count
        })

    switch style {
    case "underdouble":
      // Two separate lines.
      #expect(marked.count == 2 * metrics.lineThickness)
      #expect(marked.last! - marked.first! + 1 > marked.count)
    case "underline":
      #expect(
        marked == Array(metrics.underlineTop..<(metrics.underlineTop + metrics.lineThickness)))
    case "underdotted", "underdashed":
      // Broken along its length: some pixels of the line's row are background.
      let y = metrics.underlineTop
      let gaps = (0..<image.width).filter { image[$0, y] == black }.count
      #expect(gaps > 0 && gaps < image.width)
    default:
      // The curl covers more rows than a straight line of the same thickness.
      #expect(marked.count > metrics.lineThickness)
    }
  }

  @Test func underlinesFallBackToTheForegroundColour() throws {
    let stage = try Stage(columns: 2, rows: 1)
    var model = Model()
    try model.resize(columns: 2, rows: 1)
    try model.colors(foreground: 0xffffff, background: 0x000000)
    try model.define(1, ["underline": true, "foreground": 0x00ff00])
    try model.put("  ", row: 0, hl: 1)
    let image = try stage.render(try model.snapshot())
    #expect(image[3, stage.metrics.underlineTop] == Pixel(rgb: 0x00ff00))
  }

  @Test func strikethroughIsDrawnThroughTheMiddleInTheForegroundColour() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    try model.colors(foreground: 0xffffff, background: 0x000000)
    try model.define(1, ["strikethrough": true, "foreground": 0x00ffff])
    try model.put("    ", row: 0, hl: 1)
    let image = try stage.render(try model.snapshot())
    let metrics = stage.metrics
    let marked = image.rows(x: 0..<image.width, y: 0..<image.height) { $0 == Pixel(rgb: 0x00ffff) }
    #expect(
      marked == Array(metrics.strikethroughTop..<(metrics.strikethroughTop + metrics.lineThickness))
    )
    // Above the baseline and below the top: through the letters, not under them.
    #expect(marked.allSatisfy { $0 > 0 && $0 < metrics.baseline })
  }

  // MARK: REND-12

  @Test func needsDisplayIsSetByEachInputAndClearedByDrawing() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    let snapshot = try model.snapshot()
    let renderer = stage.renderer
    #expect(!renderer.needsDisplay)

    renderer.setSnapshot(snapshot)
    #expect(renderer.needsDisplay)
    renderer.draw(into: stage.target)?.waitUntilCompleted()
    #expect(!renderer.needsDisplay)

    renderer.setScale(1)
    #expect(renderer.needsDisplay)
    renderer.draw(into: stage.target)?.waitUntilCompleted()
    #expect(!renderer.needsDisplay)

    renderer.setFont(.systemMonospaced(size: 15), linespace: 2)
    #expect(renderer.needsDisplay)
    renderer.draw(into: stage.target)?.waitUntilCompleted()
    #expect(!renderer.needsDisplay)

    // A change to the Ligatures setting is a reason for a frame (REND-12); setting it to
    // what it already is, is not.
    renderer.ligatures = false
    #expect(renderer.needsDisplay)
    renderer.draw(into: stage.target)?.waitUntilCompleted()
    #expect(!renderer.needsDisplay)
    renderer.ligatures = false
    #expect(!renderer.needsDisplay)
    renderer.ligatures = true
    #expect(renderer.needsDisplay)
  }

  // MARK: REND-15

  @Test func changingTheScaleRasterizesGlyphsAgainAtTheNewScale() throws {
    let stage = try Stage(columns: 6, rows: 1, scale: 1)
    var model = Model()
    try model.resize(columns: 6, rows: 1)
    try model.put("abcabc", row: 0)
    let snapshot = try model.snapshot()
    _ = try stage.render(snapshot)
    #expect(stage.renderer.glyphsRasterized == 3)
    let small = stage.metrics

    stage.renderer.setScale(2)
    #expect(
      stage.metrics.cellWidth == 2 * small.cellWidth || stage.metrics.cellWidth > small.cellWidth)
    #expect(stage.renderer.glyphsRasterized == 0)
    // The same content now needs twice the pixels: draw into a target of the new size.
    let large = try Stage(columns: 6, rows: 1, scale: 2)
    let expected = try large.render(snapshot)
    let commandBuffer = try #require(stage.renderer.draw(snapshot: snapshot, into: large.target))
    commandBuffer.waitUntilCompleted()
    #expect(stage.renderer.glyphsRasterized == 3)
    var bytes = [UInt8](repeating: 0, count: large.target.width * large.target.height * 4)
    large.target.getBytes(
      &bytes, bytesPerRow: large.target.width * 4,
      from: MTLRegionMake2D(0, 0, large.target.width, large.target.height), mipmapLevel: 0)
    #expect(bytes == expected.bytes)
  }

  // MARK: Caches

  @Test func aGlyphUsedManyTimesIsRasterizedAndShapedOnce() throws {
    let stage = try Stage(columns: 8, rows: 3)
    var model = Model()
    try model.resize(columns: 8, rows: 3)
    try model.define(1, ["bold": true])
    try model.put("aaaaaaaa", row: 0)
    try model.put("abababab", row: 1)
    try model.put("aaaa", row: 2, hl: 1)
    let snapshot = try model.snapshot()
    _ = try stage.render(snapshot)
    // "a" regular, "b" regular, "a" bold.
    #expect(stage.renderer.glyphsRasterized == 3)
    #expect(stage.renderer.runsShaped == 3)
    #expect(stage.renderer.rowsRebuiltInLastDraw == 3)

    // Drawing the same state again rebuilds nothing.
    _ = try stage.render(snapshot)
    #expect(stage.renderer.glyphsRasterized == 3)
    #expect(stage.renderer.runsShaped == 3)
    #expect(stage.renderer.rowsRebuiltInLastDraw == 0)
  }

  @Test func aSkippedSnapshotsChangesAreStillDrawn() throws {
    let stage = try Stage(columns: 6, rows: 10)
    var model = Model()
    try model.resize(columns: 6, rows: 10)
    for row in 0..<10 { try model.put("row \(row) ", row: row) }
    let first = try model.snapshot()
    let firstImage = try stage.render(first)
    #expect(stage.renderer.rowsRebuiltInLastDraw == 10)

    // The second snapshot changes row 3 and is never given to the renderer.
    try model.put("THREE!", row: 3)
    _ = try model.snapshot()
    try model.put("SEVEN!", row: 7)
    let third = try model.snapshot()

    let image = try stage.render(third)
    // Exactly the two rows that differ from what was last drawn were rebuilt...
    #expect(stage.renderer.rowsRebuiltInLastDraw == 2)
    // ...and the frame is what a renderer that had drawn nothing before produces.
    let fresh = try Stage(columns: 6, rows: 10)
    #expect(image == (try fresh.render(third)))
    #expect(image != firstImage)
    for row in [3, 7] {
      #expect(
        image.inkCount(x: 0..<image.width, y: stage.y(row), background: white)
          != firstImage.inkCount(x: 0..<image.width, y: stage.y(row), background: white))
    }
  }

  @Test func aGridCreatedAgainUnderTheSameIdIsDrawnAfresh() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(grid: 5, columns: 4, rows: 1)
    try model.redraw(["win_pos", [5, nil, 0, 0, 4, 1]])
    try model.put("AAAA", row: 0, grid: 5)
    let before = try model.snapshot()
    let beforeImage = try stage.render(before)

    try model.redraw(["grid_destroy", [5]])
    try model.resize(grid: 5, columns: 4, rows: 1)
    try model.redraw(["win_pos", [5, nil, 0, 0, 4, 1]])
    try model.put("BBBB", row: 0, grid: 5)
    let after = try model.snapshot()
    // The premise: the new grid's row has the same version number the old one had.
    #expect(after.grid(5)?.rowVersions == before.grid(5)?.rowVersions)
    #expect(after.grid(5)?.incarnation != before.grid(5)?.incarnation)

    let image = try stage.render(after)
    let fresh = try Stage(columns: 4, rows: 1)
    #expect(image == (try fresh.render(after)))
    #expect(image != beforeImage)
  }

  @Test func aNewSessionGenerationDiscardsWhatWasDrawnForTheOldOne() throws {
    func session(generation: Int, text: String) throws -> FrameSnapshot {
      var model = Model(generation: generation)
      try model.resize(grid: 2, columns: 4, rows: 1)
      try model.redraw(["win_pos", [2, nil, 0, 0, 4, 1]])
      try model.put(text, row: 0, grid: 2)
      return try model.snapshot()
    }
    let old = try session(generation: 1, text: "AAAA")
    let new = try session(generation: 2, text: "BBBB")
    // The premise: grid ids, incarnations and row versions all repeat in a new session.
    #expect(new.grid(2)?.rowVersions == old.grid(2)?.rowVersions)
    #expect(new.grid(2)?.incarnation == old.grid(2)?.incarnation)
    #expect(new.highlights.version == old.highlights.version)

    let stage = try Stage(columns: 4, rows: 1)
    let oldImage = try stage.render(old)
    let image = try stage.render(new)
    let fresh = try Stage(columns: 4, rows: 1)
    #expect(image == (try fresh.render(new)))
    #expect(image != oldImage)
  }

  @Test func redefiningAHighlightRedrawsTheCellsThatCarryIt() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = Model()
    try model.resize(columns: 4, rows: 2)
    try model.define(1, ["background": 0xff0000])
    try model.put("    ", row: 0, hl: 1)
    #expect(try stage.render(try model.snapshot())[2, 2] == Pixel(rgb: 0xff0000))

    try model.define(1, ["background": 0x00ff00])
    #expect(try stage.render(try model.snapshot())[2, 2] == Pixel(rgb: 0x00ff00))

    // Default colours too: cells that use them change without being sent again (GRID-6).
    try model.colors(foreground: 0x000000, background: 0x0000ff)
    let image = try stage.render(try model.snapshot())
    #expect(image[2, stage.y(1).lowerBound + 2] == Pixel(rgb: 0x0000ff))
    #expect(image[2, 2] == Pixel(rgb: 0x00ff00))
  }

  @Test func aGridWithALayoutIsDrawnAtItsPositionOverTheGridsBeneath() throws {
    let stage = try Stage(columns: 8, rows: 4)
    var model = Model()
    try model.resize(columns: 8, rows: 4)
    try model.define(1, ["background": 0xff0000])
    try model.define(2, ["background": 0x0000ff])
    for row in 0..<4 { try model.put("        ", row: row, hl: 1) }
    try model.resize(grid: 3, columns: 2, rows: 1)
    try model.put("  ", row: 0, grid: 3, hl: 2)
    try model.redraw(["win_float_pos", [3, nil, "NW", 1, 2.0, 5.0, true, 50, 1, 2, 5]])
    let image = try stage.render(try model.snapshot())

    let red = Pixel(rgb: 0xff0000)
    let blue = Pixel(rgb: 0x0000ff)
    func center(_ col: Int, _ row: Int) -> Pixel {
      image[stage.x(col).lowerBound + 2, stage.y(row).lowerBound + 2]
    }
    #expect(center(5, 2) == blue)
    #expect(center(6, 2) == blue)
    #expect(center(4, 2) == red)
    #expect(center(7, 2) == red)
    #expect(center(5, 1) == red)
    #expect(center(5, 3) == red)

    // Hidden, it is not drawn at all (GRID-9).
    try model.redraw(["win_hide", [3]])
    let hidden = try stage.render(try model.snapshot())
    #expect(hidden[stage.x(5).lowerBound + 2, stage.y(2).lowerBound + 2] == red)
  }

  // MARK: GRID-8: nothing is drawn outside the screen

  @Test func aGridThatReachesPastTheScreenIsNotDrawnInThePaddingBesideIt() throws {
    // The target is two columns wider and one row taller than the screen, as a window is
    // whose size is not a whole number of cells.
    let stage = try Stage(columns: 10, rows: 4)
    var model = Model()
    try model.resize(columns: 8, rows: 3)
    try model.colors(foreground: 0x000000, background: 0xffffff)
    try model.define(1, ["background": 0xff0000])
    try model.define(2, ["background": 0x0000ff])
    // The message grid as Neovim sends it: as tall as the screen and placed at its last
    // row, with something left over in the row under the one that shows.
    try model.resize(grid: 5, columns: 8, rows: 3)
    try model.put("        ", row: 0, grid: 5, hl: 1)
    try model.put("        ", row: 1, grid: 5, hl: 2)
    try model.redraw(["msg_set_pos", [5, 2, false, "", 200, 4]])
    // A float placed half off the right edge.
    try model.resize(grid: 3, columns: 4, rows: 1)
    try model.put("    ", row: 0, grid: 3, hl: 2)
    try model.redraw(["win_float_pos", [3, nil, "NW", 1, 0.0, 6.0, true, 50, 1, 0, 6]])
    let image = try stage.render(try model.snapshot())

    let red = Pixel(rgb: 0xff0000)
    let blue = Pixel(rgb: 0x0000ff)
    func center(_ col: Int, _ row: Int) -> Pixel {
      image[stage.x(col).lowerBound + 2, stage.y(row).lowerBound + 2]
    }
    // What lies on the screen is drawn: the message grid's first row, the float's left half.
    #expect(center(0, 2) == red)
    #expect(center(7, 2) == red)
    #expect(center(6, 0) == blue)
    #expect(center(7, 0) == blue)
    #expect(center(5, 0) == white)
    // The padding is the default background and nothing else, to the last pixel.
    #expect(image.inkCount(x: stage.x(8, span: 2), y: 0..<image.height, background: white) == 0)
    #expect(image.inkCount(x: 0..<image.width, y: stage.y(3), background: white) == 0)

    // The cursor in a cell that is not shown is not drawn either.
    try model.redraw(["grid_cursor_goto", [5, 1, 0]])
    let withCursor = try stage.render(try model.snapshot())
    #expect(withCursor == image)
  }

  // MARK: REND-11: a cursor whose grid is not shown is not drawn

  @Test func theCursorOfAGridThatIsNotShownIsNotDrawn() throws {
    let stage = try Stage(columns: 8, rows: 3)
    var model = Model()
    try model.resize(columns: 8, rows: 3)
    try model.colors(foreground: 0x000000, background: 0xffffff)
    let empty = try stage.render(try model.snapshot())

    // A window grid that has not been placed yet: the grid is not drawn, and the cursor
    // on it is not drawn at the top-left corner in its stead.
    try model.resize(grid: 2, columns: 4, rows: 2)
    try model.redraw(["grid_cursor_goto", [2, 0, 0]])
    #expect(try stage.render(try model.snapshot()) == empty)

    // Placed, the cursor shows in its cell of the grid.
    try model.redraw(["win_pos", [2, nil, 1, 3, 4, 2]])
    let placed = try stage.render(try model.snapshot())
    let black = Pixel(rgb: 0x000000)
    #expect(placed[stage.x(3).lowerBound + 2, stage.y(1).lowerBound + 2] == black)
    #expect(placed[stage.x(0).lowerBound + 2, stage.y(0).lowerBound + 2] == white)

    // Hidden, it goes with its grid; shown again, it is back with no new position sent.
    try model.redraw(["win_hide", [2]])
    #expect(try stage.render(try model.snapshot()) == empty)
    try model.redraw(["win_pos", [2, nil, 1, 3, 4, 2]])
    #expect(try stage.render(try model.snapshot()) == placed)
  }

  // MARK: Atlas limits

  /// `count` different characters that the system monospaced font has glyphs for.
  private func distinctCharacters(_ count: Int) -> [String] {
    var characters: [String] = []
    // Latin Extended-A and -B, Greek, Cyrillic.
    for range in [0x0100...0x024f, 0x0391...0x03a1, 0x03b1...0x03c9, 0x0410...0x044f] {
      for scalar in range {
        characters.append(String(Unicode.Scalar(scalar)!))
        if characters.count == count { return characters }
      }
    }
    return characters
  }

  @Test func aFrameThatNeedsMoreGlyphsThanTheAtlasHoldsIsStillDrawnWhole() throws {
    let columns = 40
    let rows = 10
    let characters = distinctCharacters(columns * rows)
    #expect(characters.count == columns * rows)
    var model = Model()
    try model.resize(columns: columns, rows: rows)
    for row in 0..<rows {
      try model.put(Array(characters[(row * columns)..<((row + 1) * columns)]), row: row)
    }
    let snapshot = try model.snapshot()

    // One small page for everything: far too little for 400 different glyphs.
    let tiny = GlyphAtlasLimits(pageSize: 256, maxCoveragePages: 1, maxColorPages: 1)
    let stage = try Stage(columns: columns, rows: rows, atlasLimits: tiny)
    let image = try stage.render(snapshot)
    #expect(stage.renderer.atlasPageCounts.coverage == 1)
    #expect(stage.renderer.atlasPageCounts.overflow > 0)

    // The frame is complete and correct, first row to last, in that one frame.
    let reference = try Stage(columns: columns, rows: rows)
    let expected = try reference.render(snapshot)
    #expect(reference.renderer.atlasPageCounts.overflow == 0)
    #expect(image == expected)
    for row in [0, rows - 1] {
      #expect(image.inkCount(x: 0..<image.width, y: stage.y(row), background: white) > 0)
    }

    // The overflow is cleared at the start of the next frame, which is again complete.
    let resets = stage.renderer.atlasResetCount
    #expect(try stage.render(snapshot) == expected)
    #expect(stage.renderer.atlasResetCount == resets + 1)
  }

  @Test func theCachesStayWithinTheirLimitsUnderALongRunOfNewText() throws {
    // 200 frames of 300 double-width characters each: 60,000 different graphemes, each
    // its own run. At 16 pt and scale 2 the eight coverage pages hold fewer glyphs than
    // that, so the atlas must be reset along the way.
    let columns = 200
    let rows = 3
    let perFrame = columns / 2 * rows
    var scalars: [UInt32] = []
    for range in [0x4e00...0x9fff, 0xac00...0xd7a3, 0x3400...0x4dbf, 0x20000...0x2a6df]
      as [ClosedRange<UInt32>]
    {
      scalars.append(contentsOf: range)
    }
    #expect(scalars.count >= 200 * perFrame)

    let fonts = FontSet.systemMonospaced(size: 16)
    let stage = try Stage(columns: columns, rows: rows, fontSet: fonts)
    var model = Model()
    try model.resize(columns: columns, rows: rows)

    var lastSnapshot: FrameSnapshot?
    var checkedAfterReset = false
    for frame in 0..<200 {
      for row in 0..<rows {
        var cells: [String] = []
        for index in 0..<(columns / 2) {
          let scalar = scalars[frame * perFrame + row * (columns / 2) + index]
          cells.append(String(Unicode.Scalar(scalar)!))
          cells.append("")
        }
        try model.put(cells, row: row)
      }
      let snapshot = try model.snapshot()
      lastSnapshot = snapshot
      let resetsBefore = stage.renderer.atlasResetCount
      let commandBuffer = try #require(stage.renderer.draw(snapshot: snapshot, into: stage.target))
      commandBuffer.waitUntilCompleted()

      let pages = stage.renderer.atlasPageCounts
      #expect(pages.coverage <= GlyphAtlasLimits.standard.maxCoveragePages)
      #expect(pages.color <= GlyphAtlasLimits.standard.maxColorPages)
      #expect(stage.renderer.shapedRunCacheCount <= 20_000)

      // The first frame drawn right after a reset shows its own snapshot, correctly.
      if stage.renderer.atlasResetCount > resetsBefore && !checkedAfterReset {
        checkedAfterReset = true
        let image = try stage.render(snapshot)
        let fresh = try Stage(columns: columns, rows: rows, fontSet: fonts)
        let expected = try fresh.render(snapshot)
        for (col, row) in [(0, 0), (100, 1), (198, 2)] {
          for y in stage.y(row) {
            for x in stage.x(col, span: 2) where image[x, y] != expected[x, y] {
              Issue.record("frame \(frame): cell \(col),\(row) differs at pixel \(x),\(y)")
              return
            }
          }
        }
        #expect(image.inkCount(x: stage.x(0, span: 2), y: stage.y(0), background: white) > 0)
      }
    }
    #expect(stage.renderer.atlasResetCount >= 1)
    #expect(checkedAfterReset)
    #expect(stage.renderer.runsShaped >= 50_000)

    // And the last frame is right.
    let final = try #require(lastSnapshot)
    let fresh = try Stage(columns: columns, rows: rows, fontSet: fonts)
    #expect(try stage.render(final) == (try fresh.render(final)))
  }
}

// MARK: - Cursor (REND-9, REND-11)

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct CursorRenderTests {
  /// A 4 x 2 grid, black on white, with "A" at row 0, column 1, and the cursor on it.
  private func model(mode: MsgPackValue) throws -> Model {
    var model = Model()
    try model.resize(columns: 4, rows: 2)
    try model.colors(foreground: 0x000000, background: 0xffffff)
    try model.define(5, ["foreground": 0xff0000, "background": 0x00ff00])
    try model.put("A", row: 0, col: 1)
    try model.redraw(
      ["mode_info_set", [true, [mode]]], ["mode_change", ["some_mode", 0]],
      ["grid_cursor_goto", [1, 0, 1]])
    return model
  }

  /// Counts the pixels of a cell that are each given colour.
  private func count(_ image: Image, _ stage: Stage, col: Int, row: Int, _ pixel: Pixel) -> Int {
    var total = 0
    for y in stage.y(row) {
      for x in stage.x(col) where image[x, y] == pixel { total += 1 }
    }
    return total
  }

  @Test func aBlockCursorFillsItsCellAndRedrawsTheCharacterInTheCursorsForeground() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(mode: ["cursor_shape": "block", "attr_id": 0])
    let image = try stage.render(try model.snapshot())
    let cell = stage.metrics.cellWidth * stage.metrics.cellHeight
    // attr_id 0: the default colours swapped. The cell is black with a white "A".
    let blackPixels = count(image, stage, col: 1, row: 0, black)
    let whitePixels = count(image, stage, col: 1, row: 0, white)
    #expect(blackPixels > cell / 2)
    #expect(whitePixels > 0)
    #expect(image[stage.x(1).lowerBound, 0] == black)
    #expect(image[stage.x(1).upperBound - 1, stage.metrics.cellHeight - 1] == black)
    // Its neighbours are untouched.
    #expect(count(image, stage, col: 0, row: 0, white) == cell)
    #expect(count(image, stage, col: 2, row: 0, white) == cell)
    #expect(count(image, stage, col: 1, row: 1, white) == cell)
  }

  @Test func theCursorTakesItsColoursFromItsHighlight() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(mode: ["cursor_shape": "block", "attr_id": 5])
    let image = try stage.render(try model.snapshot())
    // Background green, the character red.
    #expect(image[stage.x(1).lowerBound, 0] == Pixel(rgb: 0x00ff00))
    #expect(count(image, stage, col: 1, row: 0, Pixel(rgb: 0x00ff00)) > 0)
    #expect(count(image, stage, col: 1, row: 0, Pixel(rgb: 0xff0000)) > 0)
    #expect(count(image, stage, col: 1, row: 0, black) == 0)
  }

  @Test func aCursorHighlightNothingHasDefinedCountsAsNone() throws {
    // RPC-9: an attr_id with no hl_attr_define is treated as 0, the default colours
    // swapped. Taken as a plain highlight it would be white on white here, and unseen.
    let stage = try Stage(columns: 4, rows: 2)
    var undefined = try model(mode: ["cursor_shape": "block", "attr_id": 9])
    var none = try model(mode: ["cursor_shape": "block", "attr_id": 0])
    let image = try stage.render(try undefined.snapshot())
    #expect(image[stage.x(1).lowerBound, 0] == black)
    #expect(count(image, stage, col: 1, row: 0, white) > 0)
    let expected = try Stage(columns: 4, rows: 2).render(try none.snapshot())
    #expect(image == expected)

    // Once it is defined, it is used (GRID-7).
    try undefined.define(9, ["foreground": 0xff0000, "background": 0x00ff00])
    try undefined.redraw(["flush", []])
    let defined = try stage.render(try undefined.snapshot())
    #expect(defined[stage.x(1).lowerBound, 0] == Pixel(rgb: 0x00ff00))
  }

  @Test func aVerticalCursorCoversItsPercentageOfTheCellsWidth() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(mode: ["cursor_shape": "vertical", "cell_percentage": 25, "attr_id": 5])
    let image = try stage.render(try model.snapshot())
    let green = Pixel(rgb: 0x00ff00)
    let width = Int((Double(stage.metrics.cellWidth) * 0.25).rounded())
    for y in stage.y(0) {
      for (offset, x) in stage.x(1).enumerated() where offset < width {
        #expect(image[x, y] == green)
      }
    }
    #expect(count(image, stage, col: 1, row: 0, green) == width * stage.metrics.cellHeight)
  }

  @Test func aHorizontalCursorCoversItsPercentageOfTheCellsHeight() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(
      mode: ["cursor_shape": "horizontal", "cell_percentage": 20, "attr_id": 5])
    let image = try stage.render(try model.snapshot())
    let green = Pixel(rgb: 0x00ff00)
    let height = Int((Double(stage.metrics.cellHeight) * 0.2).rounded())
    #expect(count(image, stage, col: 1, row: 0, green) == height * stage.metrics.cellWidth)
    // At the bottom of the cell.
    #expect(image[stage.x(1).lowerBound, stage.metrics.cellHeight - 1] == green)
    #expect(image[stage.x(1).lowerBound, 0] == white)
  }

  @Test func aThinCursorIsNeverThinnerThanOnePixelNorWiderThanItsCell() throws {
    // RPC-9: a percentage below 1 is taken as 1, and one above 100 as 100.
    let stage = try Stage(columns: 4, rows: 2)
    let green = Pixel(rgb: 0x00ff00)
    let metrics = stage.metrics
    for percentage in [0, -40] {
      var vertical = try model(
        mode: [
          "cursor_shape": "vertical", "cell_percentage": .int(Int64(percentage)), "attr_id": 5,
        ])
      var image = try stage.render(try vertical.snapshot())
      #expect(count(image, stage, col: 1, row: 0, green) == metrics.cellHeight)
      #expect(image[stage.x(1).lowerBound, 0] == green)

      var horizontal = try model(
        mode: [
          "cursor_shape": "horizontal", "cell_percentage": .int(Int64(percentage)), "attr_id": 5,
        ])
      image = try stage.render(try horizontal.snapshot())
      #expect(count(image, stage, col: 1, row: 0, green) == metrics.cellWidth)
      #expect(image[stage.x(1).lowerBound, metrics.cellHeight - 1] == green)
    }
    var wide = try model(mode: ["cursor_shape": "vertical", "cell_percentage": 250, "attr_id": 5])
    let image = try stage.render(try wide.snapshot())
    #expect(count(image, stage, col: 1, row: 0, green) == metrics.cellWidth * metrics.cellHeight)
    // And it does not reach into the next cell.
    #expect(count(image, stage, col: 2, row: 0, green) == 0)
  }

  @Test func aBlockCoversTheWholeCellWhateverItsPercentage() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var none = try model(mode: ["cursor_shape": "block", "cell_percentage": 0, "attr_id": 5])
    var some = try model(mode: ["cursor_shape": "block", "cell_percentage": 30, "attr_id": 5])
    var unknown = try model(mode: ["cursor_shape": "triangle", "cell_percentage": 30, "attr_id": 5])
    let image = try stage.render(try none.snapshot())
    #expect(image == (try stage.render(try some.snapshot())))
    // A shape that is none of the three is a block too.
    #expect(image == (try stage.render(try unknown.snapshot())))
    #expect(image[stage.x(1).lowerBound, 0] == Pixel(rgb: 0x00ff00))
    #expect(image[stage.x(1).upperBound - 1, stage.metrics.cellHeight - 1] == Pixel(rgb: 0x00ff00))
  }

  @Test func theCursorIsAHollowBlockWhenTheWindowIsNotKey() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(mode: ["cursor_shape": "vertical", "cell_percentage": 25, "attr_id": 5])
    stage.renderer.cursorDisplay = .outline
    let image = try stage.render(try model.snapshot())
    let green = Pixel(rgb: 0x00ff00)
    let metrics = stage.metrics
    let left = stage.x(1).lowerBound
    let right = stage.x(1).upperBound - 1
    // All four edges, and nothing filled inside.
    #expect(image[left, 0] == green)
    #expect(image[right, 0] == green)
    #expect(image[left, metrics.cellHeight - 1] == green)
    #expect(image[right, metrics.cellHeight - 1] == green)
    #expect(image[left, metrics.cellHeight / 2] == green)
    #expect(image[right, metrics.cellHeight / 2] == green)
    #expect(image[left + metrics.cellWidth / 2, 0] == green)
    #expect(image[left + 4, 4] != green)
    let stroke = 2
    let perimeter = 2 * metrics.cellWidth * stroke + 2 * (metrics.cellHeight - 2 * stroke) * stroke
    #expect(count(image, stage, col: 1, row: 0, green) == perimeter)
  }

  @Test func theCursorIsNotDrawnWhenHiddenOrBusy() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(mode: ["cursor_shape": "block", "attr_id": 5])
    let shown = try stage.render(try model.snapshot())
    let green = Pixel(rgb: 0x00ff00)
    #expect(count(shown, stage, col: 1, row: 0, green) > 0)

    // The "off" phase of a blink.
    stage.renderer.cursorDisplay = .hidden
    #expect(stage.renderer.needsDisplay)
    let hidden = try stage.render(try model.snapshot())
    #expect(count(hidden, stage, col: 1, row: 0, green) == 0)
    // The character is there as usual.
    #expect(count(hidden, stage, col: 1, row: 0, black) > 0)

    // Between busy_start and busy_stop, whatever else is true (REND-11).
    stage.renderer.cursorDisplay = .solid
    try model.redraw(["busy_start", []])
    #expect(count(try stage.render(try model.snapshot()), stage, col: 1, row: 0, green) == 0)
    stage.renderer.cursorDisplay = .outline
    #expect(count(try stage.render(try model.snapshot()), stage, col: 1, row: 0, green) == 0)
    try model.redraw(["busy_stop", []])
    stage.renderer.cursorDisplay = .solid
    #expect(count(try stage.render(try model.snapshot()), stage, col: 1, row: 0, green) > 0)
  }

  @Test func aBlockCursorOnADoubleWidthCharacterCoversBothCells() throws {
    let stage = try Stage(columns: 4, rows: 2)
    var model = try model(mode: ["cursor_shape": "block", "attr_id": 5])
    try model.put(["好", ""], row: 0, col: 1)
    let image = try stage.render(try model.snapshot())
    let green = Pixel(rgb: 0x00ff00)
    #expect(image[stage.x(1).lowerBound, 0] == green)
    #expect(image[stage.x(2).upperBound - 1, 0] == green)
    #expect(image[stage.x(3).lowerBound, 0] == white)
    #expect(count(image, stage, col: 2, row: 0, Pixel(rgb: 0xff0000)) > 0)
  }

  @Test func withoutModeInformationTheCursorIsABlockInSwappedDefaultColours() throws {
    let stage = try Stage(columns: 4, rows: 1)
    var model = Model()
    try model.resize(columns: 4, rows: 1)
    try model.colors(foreground: 0x000000, background: 0xffffff)
    try model.redraw(["grid_cursor_goto", [1, 0, 2]])
    let image = try stage.render(try model.snapshot())
    #expect(
      count(image, stage, col: 2, row: 0, black)
        == stage.metrics.cellWidth * stage.metrics.cellHeight)
  }
}

// MARK: - Marked text (IME-2)

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct MarkedTextRenderTests {
  /// A 10 x 2 grid of X on white, with the cursor at row 0, column 2.
  private func snapshot() throws -> FrameSnapshot {
    var model = Model()
    try model.resize(columns: 10, rows: 2)
    try model.colors(foreground: 0x000000, background: 0xffffff)
    try model.put("XXXXXXXXXX", row: 0)
    try model.put("XXXXXXXXXX", row: 1)
    try model.redraw(["grid_cursor_goto", [1, 0, 2]])
    return try model.snapshot()
  }

  /// The rows of a cell's underline band that are solid black across the whole cell.
  private func underlineRows(_ image: Image, _ stage: Stage, col: Int) -> [Int] {
    stage.y(0).filter { y in stage.x(col).allSatisfy { image[$0, y] == black } }
  }

  @Test func markedTextIsDrawnOverTheGridFromTheCursorUnderlined() throws {
    let stage = try Stage(columns: 10, rows: 2)
    let plain = try stage.render(try snapshot())

    stage.renderer.markedText = MarkedText(text: "ab")
    #expect(stage.renderer.needsDisplay)
    let image = try stage.render(try snapshot())
    let metrics = stage.metrics

    // Two cells from the cursor are underlined at the underline position.
    for col in [2, 3] {
      #expect(underlineRows(image, stage, col: col) == [metrics.underlineTop])
    }
    // The cells before and after, and the other row, are exactly as they were.
    for y in 0..<image.height {
      for x in 0..<image.width where !(stage.x(2, span: 2).contains(x) && stage.y(0).contains(y)) {
        if image[x, y] != plain[x, y] {
          Issue.record("pixel \(x),\(y) changed outside the marked text")
          return
        }
      }
    }
    // What the grid held under it is covered: the cells show "ab", not "XX".
    var differs = false
    for y in stage.y(0) {
      for x in stage.x(2, span: 2) where image[x, y] != plain[x, y] { differs = true }
    }
    #expect(differs)

    // Removing it puts the grid back.
    stage.renderer.markedText = nil
    #expect(stage.renderer.needsDisplay)
    #expect(try stage.render(try snapshot()) == plain)
  }

  @Test func theSelectedPartHasAThickerUnderline() throws {
    let stage = try Stage(columns: 10, rows: 2)
    stage.renderer.markedText = MarkedText(text: "abc", selectedCharacters: 1..<2)
    let image = try stage.render(try snapshot())
    let metrics = stage.metrics
    #expect(underlineRows(image, stage, col: 2).count == metrics.lineThickness)
    #expect(underlineRows(image, stage, col: 3).count == 2 * metrics.lineThickness)
    #expect(underlineRows(image, stage, col: 4).count == metrics.lineThickness)
  }

  @Test func wideCharactersTakeTwoCellsAndTextStopsAtTheEndOfTheRow() throws {
    let stage = try Stage(columns: 10, rows: 2)
    stage.renderer.markedText = MarkedText(text: "한글")
    var image = try stage.render(try snapshot())
    // Two double-width characters: columns 2 to 5.
    for col in 2...5 {
      #expect(underlineRows(image, stage, col: col) == [stage.metrics.underlineTop])
    }
    #expect(underlineRows(image, stage, col: 6).isEmpty)

    // Six wide characters from column 2 would need twelve cells; only four fit.
    stage.renderer.markedText = MarkedText(text: "가나다라마바")
    image = try stage.render(try snapshot())
    for col in 2...9 {
      #expect(underlineRows(image, stage, col: col) == [stage.metrics.underlineTop])
    }
    // Nothing spills onto the next row.
    let plain = try Stage(columns: 10, rows: 2).render(try snapshot())
    for y in stage.y(1) {
      for x in 0..<image.width where image[x, y] != plain[x, y] {
        Issue.record("marked text spilled onto the next row at \(x),\(y)")
        return
      }
    }
  }

  @Test func aLineBreakOrATabInMarkedTextIsOneBlankCell() throws {
    // IME-2: one row to draw on, so a control character is a cell with nothing in it.
    let stage = try Stage(columns: 10, rows: 2)
    stage.renderer.markedText = MarkedText(text: "a b")
    let spaced = try stage.render(try snapshot())
    for text in ["a\nb", "a\tb", "a\r\nb", "a\u{1b}b"] {
      stage.renderer.markedText = MarkedText(text: text)
      let image = try stage.render(try snapshot())
      #expect(image == spaced, "\(text.debugDescription)")
    }
    for col in 2...4 {
      #expect(underlineRows(spaced, stage, col: col) == [stage.metrics.underlineTop])
    }
    #expect(underlineRows(spaced, stage, col: 5).isEmpty)
    #expect(MarkedText.cellWidth(of: "\n") == 1)
    #expect(MarkedText.cellWidth(of: "\t") == 1)
    #expect(MarkedText.isBlank("\r\n"))
    #expect(!MarkedText.isBlank("a"))
    #expect(!MarkedText.isBlank(" "))
  }

  @Test func theCursorIsNotDrawnUnderMarkedText() throws {
    let stage = try Stage(columns: 10, rows: 2)
    let withCursor = try stage.render(try snapshot())
    // The block cursor at column 2 is black with a white X.
    #expect(withCursor[stage.x(2).lowerBound, 0] == black)
    stage.renderer.markedText = MarkedText(text: "a")
    let composing = try stage.render(try snapshot())
    #expect(composing[stage.x(2).lowerBound, 0] == white)
  }
}
