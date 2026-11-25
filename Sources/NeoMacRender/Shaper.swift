import CoreText
import Foundation

/// One glyph of a shaped run: which font Core Text chose for it, and where it goes.
struct ShapedGlyph {
  /// The `Shaper`'s id for the font, which may be a fallback font (SPEC.md REND-6).
  var fontID: Int
  var glyph: CGGlyph
  /// The cell of the run the glyph belongs to: the cell whose text it comes from.
  var cell: Int
  /// The pen position in pixels, relative to where Core Text puts the start of that cell's
  /// text, on the baseline. For most glyphs this is zero. The second glyph of a two-cell
  /// ligature also has zero here, with its drawing reaching back over the first cell.
  var x: CGFloat
  var y: CGFloat
}

/// A shaped run: its glyphs.
struct ShapedRun {
  var glyphs: [ShapedGlyph]
}

/// Turns the text of a run of cells into positioned glyphs with Core Text, and remembers
/// the results.
///
/// A run is one cell, or, when ligatures are wanted, several adjacent cells with one
/// highlight shaped together so that the font can substitute glyphs across them
/// (SPEC.md REND-7). Glyph positions are kept relative to each glyph's own cell rather than
/// to the start of the run: cells are whole pixels wide and the font's advance usually is
/// not, so positions measured from the start of a long run would drift off the grid.
///
/// The cache holds at most `capacity` runs. It is kept as two generations: a run used in
/// the current generation is kept; when the current generation is half the capacity, the
/// older one is dropped. So the runs dropped are those not used for the longest time.
final class Shaper {
  private struct Key: Hashable {
    var text: String
    var cellCount: Int
    var face: FontFace
    var ligatures: Bool
  }

  let capacity: Int
  /// One font per face, at its size in device pixels.
  private let faces: [CTFont]
  private var fonts: [CTFont] = []
  private var fontIDs: [String: Int] = [:]
  private var current: [Key: ShapedRun] = [:]
  private var previous: [Key: ShapedRun] = [:]

  /// How many runs Core Text has shaped, for tests.
  private(set) var shapeCount = 0

  /// - Parameter pixelFonts: the fonts for the four faces, in `FontFace` order, sized in
  ///   device pixels.
  init(pixelFonts: [CTFont], capacity: Int = 20_000) {
    faces = pixelFonts
    self.capacity = capacity
  }

  /// The number of runs remembered.
  var entryCount: Int { current.count + previous.count }

  /// The font an id from a `ShapedGlyph` stands for.
  func font(_ id: Int) -> CTFont {
    fonts[id]
  }

  func clear() {
    current.removeAll()
    previous.removeAll()
  }

  /// Shapes one cell's text on its own. No ligature can form.
  func shape(_ text: String, face: FontFace) -> [ShapedGlyph] {
    run([text], face: face, ligatures: false).glyphs
  }

  /// Shapes the texts of adjacent cells together.
  func run(_ cells: [String], face: FontFace, ligatures: Bool) -> ShapedRun {
    let text = cells.count == 1 ? cells[0] : cells.joined()
    let key = Key(text: text, cellCount: cells.count, face: face, ligatures: ligatures)
    if let known = current[key] { return known }
    if current.count >= capacity / 2 {
      previous = current
      current.removeAll(keepingCapacity: true)
    }
    let shaped =
      previous.removeValue(forKey: key)
      ?? shapeWithCoreText(text, cells: cells, face: face, ligatures: ligatures)
    current[key] = shaped
    return shaped
  }

  /// Shapes a run that is in neither cache. Core Text looks for a fallback font when the
  /// face has no glyph for the text, and that is a call to the font registry like any
  /// other (see `FontSet.withRegistry`): a test that shaped such text while another
  /// thread was creating a font hung for good. So shaping has the registry to itself.
  private func shapeWithCoreText(
    _ text: String, cells: [String], face: FontFace, ligatures: Bool
  ) -> ShapedRun {
    FontSet.withRegistry {
      shapeHoldingRegistry(text, cells: cells, face: face, ligatures: ligatures)
    }
  }

  private func shapeHoldingRegistry(
    _ text: String, cells: [String], face: FontFace, ligatures: Bool
  ) -> ShapedRun {
    shapeCount += 1
    let attributes: [CFString: Any] = [
      kCTFontAttributeName: faces[face.rawValue],
      kCTLigatureAttributeName: ligatures ? 1 : 0,
    ]
    guard
      let string = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
    else { return ShapedRun(glyphs: []) }
    let line = CTLineCreateWithAttributedString(string)

    // Where each cell's text starts, in UTF-16 units, and where Core Text draws it.
    var cellStarts: [Int] = []
    var offset = 0
    for cell in cells {
      cellStarts.append(offset)
      offset += cell.utf16.count
    }
    let cellOrigins = cellStarts.map { CTLineGetOffsetForStringIndex(line, $0, nil) }
    /// The cell whose text contains the UTF-16 offset `index`.
    func cell(containing index: Int) -> Int {
      var found = 0
      for (cell, start) in cellStarts.enumerated() where start <= index { found = cell }
      return found
    }

    var shaped: [ShapedGlyph] = []
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
      let count = CTRunGetGlyphCount(run)
      guard count > 0 else { continue }
      // The run's font is the one Core Text settled on: the requested face, or a font
      // from its cascade list when that face has no glyph for the text.
      let runAttributes = CTRunGetAttributes(run) as NSDictionary
      guard let value = runAttributes[kCTFontAttributeName] else { continue }
      let font = value as! CTFont
      let id = fontID(for: font)
      var glyphs = [CGGlyph](repeating: 0, count: count)
      var positions = [CGPoint](repeating: .zero, count: count)
      var indices = [CFIndex](repeating: 0, count: count)
      CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
      CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
      CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
      for index in 0..<count {
        let owner = cell(containing: indices[index])
        shaped.append(
          ShapedGlyph(
            fontID: id, glyph: glyphs[index], cell: owner,
            x: positions[index].x - cellOrigins[owner], y: positions[index].y))
      }
    }
    return ShapedRun(glyphs: shaped)
  }

  private func fontID(for font: CTFont) -> Int {
    // Two fonts with one PostScript name and size draw the same glyphs.
    let name = CTFontCopyPostScriptName(font) as String
    if let id = fontIDs[name] { return id }
    fonts.append(font)
    fontIDs[name] = fonts.count - 1
    return fonts.count - 1
  }
}
