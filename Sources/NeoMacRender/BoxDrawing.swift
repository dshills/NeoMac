import CoreGraphics

/// Draws box-drawing characters, block elements and Powerline separators from geometry
/// instead of from a font (SPEC.md REND-8).
///
/// A font's glyphs for these characters are designed for that font's own line height. In a
/// cell of any other size, or with `linespace` added, they leave gaps between cells. Here
/// each character is computed for the exact cell size in whole pixels, so every line reaches
/// the edge of its cell at the same place as its neighbour's.
enum BoxDrawing {
  /// U+2500 to U+259F (box drawing, block elements) and U+E0B0 to U+E0B3 (Powerline).
  static func handles(_ codePoint: UInt32) -> Bool {
    (0x2500...0x259f).contains(codePoint) || (0xe0b0...0xe0b3).contains(codePoint)
  }

  /// The stroke of a light line for a cell of this width: an eighth of it, at least 1 pixel.
  static func lightThickness(cellWidth: Int) -> Int {
    max(1, Int((Double(cellWidth) / 8).rounded()))
  }

  /// One byte of coverage per pixel, `width` x `height`, rows from the top.
  struct Canvas {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
      self.width = width
      self.height = height
      pixels = [UInt8](repeating: 0, count: width * height)
    }

    /// Sets the pixels of a rectangle, cut to the canvas.
    mutating func fill(x: Range<Int>, y: Range<Int>, _ value: UInt8 = 255) {
      let columns = x.clamped(to: 0..<width)
      for row in y.clamped(to: 0..<height) where !columns.isEmpty {
        for column in columns {
          pixels[row * width + column] = value
        }
      }
    }

    subscript(x: Int, y: Int) -> UInt8 {
      pixels[y * width + x]
    }
  }

  /// The weight of one arm of a line character.
  private enum Arm: Character {
    case none = "-"
    case light = "l"
    case heavy = "h"
    case double = "d"

    /// The width of the band the arm occupies, for a light stroke of `t` pixels.
    func width(_ t: Int) -> Int {
      switch self {
      case .none: return 0
      case .light: return t
      case .heavy: return 2 * t
      case .double: return 3 * t
      }
    }
  }

  /// The arms of U+2500 to U+257F, each as up, right, down, left. An empty entry is a
  /// character drawn another way: dashes, arcs and diagonals.
  static let arms: [String] = [
    "-l-l", "-h-h", "l-l-", "h-h-", "", "", "", "", "", "", "", "", "-ll-", "-hl-", "-lh-", "-hh-",
    "--ll", "--lh", "--hl", "--hh", "ll--", "lh--", "hl--", "hh--", "l--l", "l--h", "h--l", "h--h",
    "lll-", "lhl-", "hll-", "llh-", "hlh-", "hhl-", "lhh-", "hhh-", "l-ll", "l-lh", "h-ll", "l-hl",
    "h-hl", "h-lh", "l-hh", "h-hh", "-lll", "-llh", "-hll", "-hlh", "-lhl", "-lhh", "-hhl", "-hhh",
    "ll-l", "ll-h", "lh-l", "lh-h", "hl-l", "hl-h", "hh-l", "hh-h", "llll", "lllh", "lhll", "lhlh",
    "hlll", "llhl", "hlhl", "hllh", "hhll", "llhh", "lhhl", "hhlh", "lhhh", "hlhh", "hhhl", "hhhh",
    "", "", "", "", "-d-d", "d-d-", "-dl-", "-ld-", "-dd-", "--ld", "--dl", "--dd", "ld--", "dl--",
    "dd--", "l--d", "d--l", "d--d", "ldl-", "dld-", "ddd-", "l-ld", "d-dl", "d-dd", "-dld", "-ldl",
    "-ddd", "ld-d", "dl-l", "dd-d", "ldld", "dldl", "dddd", "", "", "", "", "", "", "", "---l",
    "l---", "-l--", "--l-", "---h", "h---", "-h--", "--h-", "-h-l", "l-h-", "-l-h", "h-l-",
  ]

  /// Draws a character for a cell of `width` x `height` pixels. Nil for a code point this
  /// type does not handle.
  static func bitmap(codePoint: UInt32, width: Int, height: Int) -> GlyphBitmap? {
    guard handles(codePoint), width > 0, height > 0 else { return nil }
    var canvas = Canvas(width: width, height: height)
    let t = lightThickness(cellWidth: width)
    switch codePoint {
    case 0x2504...0x250b, 0x254c...0x254f: drawDashes(codePoint, &canvas, t)
    case 0x256d...0x2573, 0xe0b0...0xe0b3: drawCurves(codePoint, &canvas, t)
    case 0x2500...0x257f: drawLines(arms[Int(codePoint - 0x2500)], &canvas, t)
    default: drawBlock(codePoint, &canvas)
    }
    // The bitmap is the whole cell; the renderer places it at the cell's origin.
    return GlyphBitmap(
      width: width, height: height, left: 0, top: 0, isColor: false, pixels: canvas.pixels)
  }

  // MARK: - Lines

  private static func drawLines(_ spec: String, _ canvas: inout Canvas, _ t: Int) {
    let parts = spec.map { Arm(rawValue: $0) ?? .none }
    guard parts.count == 4 else { return }
    let (up, right, down, left) = (parts[0], parts[1], parts[2], parts[3])
    let w = canvas.width
    let h = canvas.height
    // The top-left corner of the square where a light horizontal and a light vertical
    // line cross. Every band is placed around it.
    let cx = (w - t) / 2
    let cy = (h - t) / 2

    /// The pixels across the line that an arm of this weight covers, around `center`.
    func band(_ arm: Arm, _ center: Int) -> Range<Int> {
      let width = arm.width(t)
      let start = center - (width - t) / 2
      return start..<(start + width)
    }
    /// The band of the widest of two arms, or of a light line when there is neither.
    func crossing(_ a: Arm, _ b: Arm, _ center: Int) -> Range<Int> {
      let widest = a.width(t) >= b.width(t) ? a : b
      return band(widest == .none ? .light : widest, center)
    }
    let vertical = crossing(up, down, cx)  // what horizontal arms run into
    let horizontal = crossing(left, right, cy)
    let verticalIsDouble = up == .double || down == .double
    let horizontalIsDouble = left == .double || right == .double

    // Double arms first: a band three strokes wide with its middle cleared. Clearing the
    // middle of every double arm after filling them all is what makes corners and
    // junctions come out right: the outer strokes join and the channels connect.
    if left == .double { canvas.fill(x: 0..<vertical.upperBound, y: band(.double, cy)) }
    if right == .double { canvas.fill(x: vertical.lowerBound..<w, y: band(.double, cy)) }
    if up == .double { canvas.fill(x: band(.double, cx), y: 0..<horizontal.upperBound) }
    if down == .double { canvas.fill(x: band(.double, cx), y: horizontal.lowerBound..<h) }
    // A channel runs through the centre when it meets another double arm, opposite or
    // across; otherwise it stops short, leaving the strokes joined by a cap.
    if left == .double {
      let through = right == .double || verticalIsDouble
      canvas.fill(x: 0..<(through ? cx + t : cx), y: cy..<(cy + t), 0)
    }
    if right == .double {
      let through = left == .double || verticalIsDouble
      canvas.fill(x: (through ? cx : cx + t)..<w, y: cy..<(cy + t), 0)
    }
    if up == .double {
      let through = down == .double || horizontalIsDouble
      canvas.fill(x: cx..<(cx + t), y: 0..<(through ? cy + t : cy), 0)
    }
    if down == .double {
      let through = up == .double || horizontalIsDouble
      canvas.fill(x: cx..<(cx + t), y: (through ? cy : cy + t)..<h, 0)
    }

    // Light and heavy arms. One that meets a double line with no arm opposite it stops at
    // the stroke on its own side; one that has an opposite arm crosses.
    func isSingle(_ arm: Arm) -> Bool { arm == .light || arm == .heavy }
    if isSingle(left) {
      let end = verticalIsDouble && right == .none ? cx : vertical.upperBound
      canvas.fill(x: 0..<end, y: band(left, cy))
    }
    if isSingle(right) {
      let start = verticalIsDouble && left == .none ? cx + t : vertical.lowerBound
      canvas.fill(x: start..<w, y: band(right, cy))
    }
    if isSingle(up) {
      let end = horizontalIsDouble && down == .none ? cy : horizontal.upperBound
      canvas.fill(x: band(up, cx), y: 0..<end)
    }
    if isSingle(down) {
      let start = horizontalIsDouble && up == .none ? cy + t : horizontal.lowerBound
      canvas.fill(x: band(down, cx), y: start..<h)
    }
  }

  private static func drawDashes(_ codePoint: UInt32, _ canvas: inout Canvas, _ t: Int) {
    // (dashes, heavy, vertical)
    let spec: (count: Int, heavy: Bool, vertical: Bool)
    switch codePoint {
    case 0x2504: spec = (3, false, false)
    case 0x2505: spec = (3, true, false)
    case 0x2506: spec = (3, false, true)
    case 0x2507: spec = (3, true, true)
    case 0x2508: spec = (4, false, false)
    case 0x2509: spec = (4, true, false)
    case 0x250a: spec = (4, false, true)
    case 0x250b: spec = (4, true, true)
    case 0x254c: spec = (2, false, false)
    case 0x254d: spec = (2, true, false)
    case 0x254e: spec = (2, false, true)
    default: spec = (2, true, true)
    }
    let length = spec.vertical ? canvas.height : canvas.width
    let across = spec.vertical ? canvas.width : canvas.height
    let stroke = spec.heavy ? 2 * t : t
    let start = (across - t) / 2 - (stroke - t) / 2
    let gap = max(1, length / (spec.count * 3))
    for index in 0..<spec.count {
      // Half a gap at each end of every dash, so dashes in adjacent cells are evenly spaced.
      let from = index * length / spec.count + gap / 2
      let to = (index + 1) * length / spec.count - (gap - gap / 2)
      guard to > from else { continue }
      if spec.vertical {
        canvas.fill(x: start..<(start + stroke), y: from..<to)
      } else {
        canvas.fill(x: from..<to, y: start..<(start + stroke))
      }
    }
  }

  // MARK: - Curves, diagonals and Powerline

  private static func drawCurves(_ codePoint: UInt32, _ canvas: inout Canvas, _ t: Int) {
    let w = CGFloat(canvas.width)
    let h = CGFloat(canvas.height)
    let stroke = CGFloat(t)
    // The centre lines of the light bands, in Core Graphics coordinates (y upwards).
    let cx = CGFloat((canvas.width - t) / 2) + stroke / 2
    let cy = h - (CGFloat((canvas.height - t) / 2) + stroke / 2)
    let width = canvas.width
    let height = canvas.height

    canvas.pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      context.setShouldAntialias(true)
      context.setStrokeColor(gray: 1, alpha: 1)
      context.setFillColor(gray: 1, alpha: 1)
      context.setLineWidth(stroke)
      context.setLineCap(.butt)

      /// A rounded corner joining the middle of one edge to the middle of another.
      func arc(from start: CGPoint, to end: CGPoint) {
        let radius = min(w, h) / 2
        context.move(to: start)
        context.addArc(
          tangent1End: CGPoint(x: cx, y: cy), tangent2End: end, radius: radius)
        context.addLine(to: end)
        context.strokePath()
      }
      func line(_ points: [CGPoint]) {
        context.addLines(between: points)
        context.strokePath()
      }
      func triangle(_ points: [CGPoint]) {
        context.addLines(between: points)
        context.closePath()
        context.fillPath()
      }

      switch codePoint {
      case 0x256d: arc(from: CGPoint(x: cx, y: 0), to: CGPoint(x: w, y: cy))  // down and right
      case 0x256e: arc(from: CGPoint(x: cx, y: 0), to: CGPoint(x: 0, y: cy))  // down and left
      case 0x256f: arc(from: CGPoint(x: cx, y: h), to: CGPoint(x: 0, y: cy))  // up and left
      case 0x2570: arc(from: CGPoint(x: cx, y: h), to: CGPoint(x: w, y: cy))  // up and right
      case 0x2571: line([CGPoint(x: 0, y: 0), CGPoint(x: w, y: h)])
      case 0x2572: line([CGPoint(x: 0, y: h), CGPoint(x: w, y: 0)])
      case 0x2573:
        line([CGPoint(x: 0, y: 0), CGPoint(x: w, y: h)])
        line([CGPoint(x: 0, y: h), CGPoint(x: w, y: 0)])
      case 0xe0b0: triangle([CGPoint(x: 0, y: h), CGPoint(x: w, y: h / 2), CGPoint(x: 0, y: 0)])
      case 0xe0b1: line([CGPoint(x: 0, y: h), CGPoint(x: w, y: h / 2), CGPoint(x: 0, y: 0)])
      case 0xe0b2: triangle([CGPoint(x: w, y: h), CGPoint(x: 0, y: h / 2), CGPoint(x: w, y: 0)])
      default: line([CGPoint(x: w, y: h), CGPoint(x: 0, y: h / 2), CGPoint(x: w, y: 0)])
      }
    }
  }

  // MARK: - Block elements

  private static func drawBlock(_ codePoint: UInt32, _ canvas: inout Canvas) {
    let w = canvas.width
    let h = canvas.height
    /// `eighths` eighths of a length, in whole pixels, at least 1 when not zero.
    func part(_ eighths: Int, of length: Int) -> Int {
      eighths == 0 ? 0 : max(1, Int((Double(length) * Double(eighths) / 8).rounded()))
    }
    // Where the halves and quadrants meet. The lower and right halves are measured from
    // their own edges so that two halves always make exactly one whole.
    let middleX = part(4, of: w)
    let middleY = h - part(4, of: h)
    let all = 0..<w
    let rows = 0..<h

    switch codePoint {
    case 0x2580: canvas.fill(x: all, y: 0..<middleY)
    case 0x2581...0x2587: canvas.fill(x: all, y: (h - part(Int(codePoint - 0x2580), of: h))..<h)
    case 0x2588: canvas.fill(x: all, y: rows)
    case 0x2589...0x258f: canvas.fill(x: 0..<part(Int(0x2590 - codePoint), of: w), y: rows)
    case 0x2590: canvas.fill(x: middleX..<w, y: rows)
    case 0x2591: canvas.fill(x: all, y: rows, 64)
    case 0x2592: canvas.fill(x: all, y: rows, 128)
    case 0x2593: canvas.fill(x: all, y: rows, 191)
    case 0x2594: canvas.fill(x: all, y: 0..<part(1, of: h))
    case 0x2595: canvas.fill(x: (w - part(1, of: w))..<w, y: rows)
    default:
      // Quadrants: upper left, upper right, lower left, lower right.
      let quadrants: [UInt32: (Bool, Bool, Bool, Bool)] = [
        0x2596: (false, false, true, false), 0x2597: (false, false, false, true),
        0x2598: (true, false, false, false), 0x2599: (true, false, true, true),
        0x259a: (true, false, false, true), 0x259b: (true, true, true, false),
        0x259c: (true, true, false, true), 0x259d: (false, true, false, false),
        0x259e: (false, true, true, false), 0x259f: (false, true, true, true),
      ]
      guard let set = quadrants[codePoint] else { return }
      if set.0 { canvas.fill(x: 0..<middleX, y: 0..<middleY) }
      if set.1 { canvas.fill(x: middleX..<w, y: 0..<middleY) }
      if set.2 { canvas.fill(x: 0..<middleX, y: middleY..<h) }
      if set.3 { canvas.fill(x: middleX..<w, y: middleY..<h) }
    }
  }
}
