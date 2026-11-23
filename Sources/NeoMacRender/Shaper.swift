import CoreText
import Foundation

/// One glyph of a shaped run: which font Core Text chose for it, and where it goes.
struct ShapedGlyph {
  /// The `Shaper`'s id for the font, which may be a fallback font (SPEC.md REND-6).
  var fontID: Int
  var glyph: CGGlyph
  /// The pen position in pixels, relative to the start of the run on the baseline.
  var x: CGFloat
  var y: CGFloat
}

/// A shaped run: its glyphs, and the width Core Text gives it.
struct ShapedRun {
  var glyphs: [ShapedGlyph]
  var advance: CGFloat
}

/// Turns the text of a run of cells into positioned glyphs with Core Text, and remembers
/// the results. In this phase a run is the text of one cell.
///
/// The cache holds at most `capacity` runs. It is kept as two generations: a run used in
/// the current generation is kept; when the current generation is half the capacity, the
/// older one is dropped. So the runs dropped are those not used for the longest time.
final class Shaper {
  private struct Key: Hashable {
    var text: String
    var face: FontFace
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

  func shape(_ text: String, face: FontFace) -> [ShapedGlyph] {
    run(text, face: face).glyphs
  }

  /// The glyphs of a run and how far it advances the pen, in pixels.
  func run(_ text: String, face: FontFace) -> ShapedRun {
    let key = Key(text: text, face: face)
    if let known = current[key] { return known }
    if current.count >= capacity / 2 {
      previous = current
      current.removeAll(keepingCapacity: true)
    }
    let shaped = previous.removeValue(forKey: key) ?? shapeWithCoreText(text, face: face)
    current[key] = shaped
    return shaped
  }

  private func shapeWithCoreText(_ text: String, face: FontFace) -> ShapedRun {
    shapeCount += 1
    let attributes: [CFString: Any] = [
      kCTFontAttributeName: faces[face.rawValue],
      kCTLigatureAttributeName: 0,
    ]
    guard
      let string = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
    else { return ShapedRun(glyphs: [], advance: 0) }
    let line = CTLineCreateWithAttributedString(string)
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
      CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
      CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
      for index in 0..<count {
        shaped.append(
          ShapedGlyph(
            fontID: id, glyph: glyphs[index], x: positions[index].x, y: positions[index].y))
      }
    }
    let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
    return ShapedRun(glyphs: shaped, advance: CGFloat(advance))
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
