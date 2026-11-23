import CoreText

/// The size of a cell and where text sits in it, in whole device pixels.
///
/// Both dimensions are whole pixels at every backing scale, so adjacent cell backgrounds
/// meet with no gap and no overlap (SPEC.md REND-2).
public struct CellMetrics: Sendable, Equatable {
  /// The advance of `M` in the regular face, rounded to the nearest pixel, at least 1.
  public let cellWidth: Int
  /// Ascent, descent, leading and `linespace` together, rounded up to a whole pixel.
  public let cellHeight: Int
  /// Pixels from the top of the cell to the text baseline.
  public let baseline: Int
  /// Pixels from the top of the cell to the top of a single underline.
  public let underlineTop: Int
  /// The thickness of an underline or strikethrough, at least 1 pixel.
  public let lineThickness: Int
  /// Pixels from the top of the cell to the top of a strikethrough.
  public let strikethroughTop: Int

  /// - Parameters:
  ///   - linespace: extra points added to the cell height. A value below 0 counts as 0
  ///     (SPEC.md FONT-5).
  ///   - scale: device pixels per point.
  public init(fontSet: FontSet, linespace: CGFloat = 0, scale: CGFloat) {
    let font = fontSet.font(.regular)
    let ascent = CTFontGetAscent(font)
    let descent = CTFontGetDescent(font)
    let leading = CTFontGetLeading(font)
    let extra = max(0, linespace)

    var character: UniChar = 0x4d  // "M"
    var glyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
    let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)

    cellWidth = max(1, Int((advance * scale).rounded()))
    cellHeight = max(1, Int(((ascent + descent + leading + extra) * scale).rounded(.up)))

    // The glyph box (ascent plus descent) is centred in the cell, so leading and linespace
    // are shared between the space above and the space below.
    let glyphBox = (ascent + descent) * scale
    let top = (CGFloat(cellHeight) - glyphBox) / 2
    baseline = min(cellHeight, max(0, Int((top + ascent * scale).rounded())))

    lineThickness = max(1, Int((CTFontGetUnderlineThickness(font) * scale).rounded()))
    // Core Text gives the underline position as a negative offset from the baseline.
    let below = max(1, Int((-CTFontGetUnderlinePosition(font) * scale).rounded()))
    underlineTop = min(max(0, cellHeight - lineThickness), baseline + below)
    let halfXHeight = Int((CTFontGetXHeight(font) * scale / 2).rounded())
    strikethroughTop = max(0, baseline - halfXHeight - lineThickness / 2)
  }
}
