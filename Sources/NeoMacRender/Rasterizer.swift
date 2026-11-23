import CoreGraphics
import CoreText

/// One glyph drawn at device scale.
struct GlyphBitmap {
  var width: Int
  var height: Int
  /// Pixels from the pen position right to the bitmap's left edge (may be negative).
  var left: Int
  /// Pixels from the baseline up to the bitmap's top edge.
  var top: Int
  /// False: one coverage byte per pixel. True: four bytes per pixel, BGRA premultiplied.
  var isColor: Bool
  /// Rows from top to bottom.
  var pixels: [UInt8]

  var bytesPerRow: Int { isColor ? width * 4 : width }
}

/// Draws glyphs with Core Text into bitmaps (SPEC.md REND-1).
enum Rasterizer {
  /// The slant applied to the upright face when a family has no italic (SPEC.md REND-5).
  static let syntheticSlant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)

  /// - Parameters:
  ///   - font: the font at its size in device pixels, so every measure is in pixels.
  ///   - slant: draw with the synthetic slant.
  /// - Returns: nil for a glyph with nothing to draw, such as a space.
  static func rasterize(glyph: CGGlyph, font: CTFont, slant: Bool) -> GlyphBitmap? {
    var glyph = glyph
    let isColor = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
    // Colour glyphs are pictures; they are not slanted.
    let slant = slant && !isColor
    var box = CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, nil, 1)
    if slant { box = box.applying(syntheticSlant) }
    guard box.width > 0, box.height > 0, box.width < 16384, box.height < 16384 else {
      return nil
    }
    // One pixel of margin all round keeps antialiased edges inside the bitmap.
    let left = Int(box.minX.rounded(.down)) - 1
    let bottom = Int(box.minY.rounded(.down)) - 1
    let width = Int(box.maxX.rounded(.up)) + 1 - left
    let height = Int(box.maxY.rounded(.up)) + 1 - bottom

    var pixels = [UInt8](repeating: 0, count: width * height * (isColor ? 4 : 1))
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      let context: CGContext?
      if isColor {
        context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
      } else {
        // White on black in a grey bitmap: each byte is the pixel's coverage.
        context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      }
      guard let context else { return false }
      context.setAllowsAntialiasing(true)
      context.setShouldAntialias(true)
      // Greyscale antialiasing, whole-pixel positions: the result does not depend on what
      // the glyph is later drawn over.
      context.setAllowsFontSmoothing(false)
      context.setShouldSmoothFonts(false)
      context.setAllowsFontSubpixelPositioning(false)
      context.setShouldSubpixelPositionFonts(false)
      context.setFillColor(gray: 1, alpha: 1)
      context.textMatrix = slant ? syntheticSlant : .identity
      var position = CGPoint(x: -left, y: -bottom)
      CTFontDrawGlyphs(font, &glyph, &position, 1, context)
      return true
    }
    guard drawn else { return nil }
    return GlyphBitmap(
      width: width, height: height, left: left, top: bottom + height, isColor: isColor,
      pixels: pixels)
  }
}
