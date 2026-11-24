// Draws NeoMac's app icon and writes it at every size the asset catalog wants.
//
//   swift scripts/make-icon.swift [directory]
//
// The directory defaults to the app's AppIcon.appiconset. The icon is a dark rounded
// tile with an N and, beside it, a block cursor: an editor waiting for a key. It is
// drawn from shapes here, with no artwork taken from anywhere else.
import AppKit
import CoreGraphics
import Foundation

let directory =
  CommandLine.arguments.count > 1
  ? CommandLine.arguments[1]
  : "App/NeoMac/Resources/Assets.xcassets/AppIcon.appiconset"

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
    blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// The tile's outline: a superellipse, the rounded square macOS icons use, centred in a
/// 1024-point canvas with the margin the system's own icons leave around it.
func tilePath() -> CGPath {
  let half: CGFloat = 412
  let exponent: CGFloat = 5
  let path = CGMutablePath()
  let steps = 720
  for step in 0...steps {
    let angle = CGFloat(step) / CGFloat(steps) * 2 * .pi
    let cosine = cos(angle)
    let sine = sin(angle)
    let x = 512 + half * (cosine < 0 ? -1 : 1) * pow(abs(cosine), 2 / exponent)
    let y = 512 + half * (sine < 0 ? -1 : 1) * pow(abs(sine), 2 / exponent)
    if step == 0 {
      path.move(to: CGPoint(x: x, y: y))
    } else {
      path.addLine(to: CGPoint(x: x, y: y))
    }
  }
  path.closeSubpath()
  return path
}

/// The letter N as one outline: two stems and the stroke between them.
func letterPath() -> CGPath {
  let left: CGFloat = 230
  let right: CGFloat = 590
  let bottom: CGFloat = 300
  let top: CGFloat = 724
  let stem: CGFloat = 98
  /// How much wider than a stem the diagonal is where it meets the top and the bottom.
  let spread: CGFloat = 14
  let height = top - bottom
  // Where the diagonal's upper edge meets the right stem, and its lower edge the left.
  let upperStart = left + stem + spread
  let upperMeet = top - height * (right - stem - upperStart) / (right - upperStart)
  let lowerEnd = right - stem - spread
  let lowerMeet = top - height * stem / (lowerEnd - left)

  let path = CGMutablePath()
  path.move(to: CGPoint(x: left, y: bottom))
  path.addLine(to: CGPoint(x: left, y: top))
  path.addLine(to: CGPoint(x: upperStart, y: top))
  path.addLine(to: CGPoint(x: right - stem, y: upperMeet))
  path.addLine(to: CGPoint(x: right - stem, y: top))
  path.addLine(to: CGPoint(x: right, y: top))
  path.addLine(to: CGPoint(x: right, y: bottom))
  path.addLine(to: CGPoint(x: lowerEnd, y: bottom))
  path.addLine(to: CGPoint(x: left + stem, y: lowerMeet))
  path.addLine(to: CGPoint(x: left + stem, y: bottom))
  path.closeSubpath()
  return path
}

/// Draws the icon into a 1024 x 1024 coordinate space.
func draw(in context: CGContext) {
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let tile = tilePath()

  // The tile, with the soft shadow the system's icons stand on.
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, alpha: 0.35))
  context.addPath(tile)
  context.setFillColor(color(0x151c27))
  context.fillPath()
  context.restoreGState()

  context.saveGState()
  context.addPath(tile)
  context.clip()
  let background = CGGradient(
    colorsSpace: space, colors: [color(0x263449), color(0x101722)] as CFArray,
    locations: [0, 1])!
  context.drawLinearGradient(
    background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
  // Light from the upper left.
  let glow = CGGradient(
    colorsSpace: space,
    colors: [color(0x6c8cff, alpha: 0.20), color(0x6c8cff, alpha: 0)] as CFArray,
    locations: [0, 1])!
  context.drawRadialGradient(
    glow, startCenter: CGPoint(x: 300, y: 820), startRadius: 0,
    endCenter: CGPoint(x: 300, y: 820), endRadius: 620, options: [])
  context.restoreGState()

  // A thin lighter edge, so the tile does not sink into a dark Dock.
  context.saveGState()
  context.addPath(tile)
  context.setStrokeColor(color(0xffffff, alpha: 0.10))
  context.setLineWidth(4)
  context.strokePath()
  context.restoreGState()

  // The N.
  let letter = letterPath()
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x000000, alpha: 0.35))
  context.addPath(letter)
  context.setFillColor(color(0x4fd69c))
  context.fillPath()
  context.restoreGState()
  context.saveGState()
  context.addPath(letter)
  context.clip()
  let green = CGGradient(
    colorsSpace: space, colors: [color(0x9af0a8), color(0x2fc4a6)] as CFArray,
    locations: [0, 1])!
  context.drawLinearGradient(
    green, start: CGPoint(x: 230, y: 724), end: CGPoint(x: 590, y: 300), options: [])
  context.restoreGState()

  // The cursor.
  let cursor = CGPath(
    roundedRect: CGRect(x: 650, y: 300, width: 144, height: 424), cornerWidth: 16,
    cornerHeight: 16, transform: nil)
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x000000, alpha: 0.35))
  context.addPath(cursor)
  context.setFillColor(color(0xf7b84a))
  context.fillPath()
  context.restoreGState()
  context.saveGState()
  context.addPath(cursor)
  context.clip()
  let amber = CGGradient(
    colorsSpace: space, colors: [color(0xffdc7a), color(0xf39a34)] as CFArray,
    locations: [0, 1])!
  context.drawLinearGradient(
    amber, start: CGPoint(x: 722, y: 724), end: CGPoint(x: 722, y: 300), options: [])
  context.restoreGState()
}

func render(size: Int) -> Data? {
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  guard
    let context = CGContext(
      data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return nil }
  context.interpolationQuality = .high
  context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
  draw(in: context)
  guard let image = context.makeImage() else { return nil }
  return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
  guard let data = render(size: size) else {
    FileHandle.standardError.write(Data("could not draw the icon at \(size)\n".utf8))
    exit(1)
  }
  let path = "\(directory)/icon_\(size).png"
  do {
    try data.write(to: URL(fileURLWithPath: path))
  } catch {
    FileHandle.standardError.write(Data("could not write \(path): \(error)\n".utf8))
    exit(1)
  }
}
print("Wrote the icon at 7 sizes to \(directory).")
