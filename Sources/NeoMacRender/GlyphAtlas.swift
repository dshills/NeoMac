import CoreGraphics
import Metal

/// How much texture memory the glyph atlas may hold.
public struct GlyphAtlasLimits: Sendable, Equatable {
  /// The width and height of one page, in pixels.
  public var pageSize: Int
  /// Pages of one byte per pixel, for ordinary glyphs.
  public var maxCoveragePages: Int
  /// Pages of four bytes per pixel, for colour glyphs such as emoji.
  public var maxColorPages: Int

  public init(pageSize: Int = 2048, maxCoveragePages: Int = 8, maxColorPages: Int = 2) {
    self.pageSize = pageSize
    self.maxCoveragePages = maxCoveragePages
    self.maxColorPages = maxColorPages
  }

  /// At most 32 MB of coverage pages and 32 MB of colour pages.
  public static let standard = GlyphAtlasLimits()
}

/// Identifies one rasterized glyph. Font ids are assigned by the `Shaper` and are valid for
/// one font size and scale; the atlas is cleared when either changes.
struct GlyphKey: Hashable {
  var fontID: Int
  var glyph: CGGlyph
  var slant: Bool
}

/// Where a glyph is in the atlas and where it goes relative to the pen position.
struct AtlasEntry {
  /// Index into `GlyphAtlas.pages`.
  var page: Int
  var x: Int
  var y: Int
  var width: Int
  var height: Int
  var left: Int
  var top: Int
  var isColor: Bool
}

/// Glyph bitmaps packed into textures, so text is drawn by sampling.
///
/// Pages fill by shelf packing. When a format has reached its page limit and a glyph still
/// does not fit, the atlas places it on an overflow page beyond the limit, so the frame
/// being built can always be drawn completely, and sets `needsReset`. The renderer calls
/// `resetIfNeeded()` at the start of the next frame, never during one. A reset drops every
/// page and starts with fresh textures; the old ones stay alive until the command buffers
/// that sample them have completed, because those hold references to them.
final class GlyphAtlas {
  final class Page {
    let texture: MTLTexture
    let isColor: Bool
    let isOverflow: Bool
    var cursorX = 0
    var cursorY = 0
    var shelfHeight = 0

    init(texture: MTLTexture, isColor: Bool, isOverflow: Bool) {
      self.texture = texture
      self.isColor = isColor
      self.isOverflow = isOverflow
    }

    /// Reserves a `width` x `height` rectangle, or returns nil when the page is full.
    func allocate(width: Int, height: Int, pageSize: Int) -> (x: Int, y: Int)? {
      if cursorX + width > pageSize {
        cursorX = 0
        cursorY += shelfHeight
        shelfHeight = 0
      }
      guard width <= pageSize, cursorY + height <= pageSize else { return nil }
      let origin = (cursorX, cursorY)
      cursorX += width
      shelfHeight = max(shelfHeight, height)
      return origin
    }
  }

  let limits: GlyphAtlasLimits
  /// Where a page's texture comes from: the device, except in tests of a device that has
  /// none to give.
  var makeTexture: (MTLTextureDescriptor) -> MTLTexture?
  /// Set when a page could not be made. The frame being built cannot be drawn in full,
  /// so nothing more is asked of the atlas until the renderer has taken note
  /// (SPEC.md REND-17).
  private var textureFailed = false
  private(set) var pages: [Page] = []
  /// A nil value records a glyph with nothing to draw.
  private var entries: [GlyphKey: AtlasEntry?] = [:]
  private(set) var needsReset = false

  /// How many glyphs have been rasterized, and how many resets have happened, for tests.
  private(set) var rasterizeCount = 0
  private(set) var resetCount = 0

  init(limits: GlyphAtlasLimits, makeTexture: @escaping (MTLTextureDescriptor) -> MTLTexture?) {
    self.limits = limits
    self.makeTexture = makeTexture
  }

  /// Whether a page could not be made since this was last asked. When it could not, the
  /// atlas starts again from nothing at the next frame, which also gives back what it
  /// held.
  func takeTextureFailure() -> Bool {
    defer { textureFailed = false }
    return textureFailed
  }

  /// The number of pages of each kind that count against the limits.
  var pageCounts: (coverage: Int, color: Int, overflow: Int) {
    var counts = (coverage: 0, color: 0, overflow: 0)
    for page in pages {
      if page.isOverflow {
        counts.overflow += 1
      } else if page.isColor {
        counts.color += 1
      } else {
        counts.coverage += 1
      }
    }
    return counts
  }

  /// Returns where `key`'s glyph is, rasterizing and storing it on first use.
  func entry(for key: GlyphKey, rasterize: () -> GlyphBitmap?) -> AtlasEntry? {
    if let known = entries[key] { return known }
    // The frame is not going to be drawn: no work for it.
    if textureFailed { return nil }
    rasterizeCount += 1
    guard let bitmap = rasterize(), let entry = store(bitmap) else {
      // A glyph with nothing to draw is remembered as such. One that found no page is
      // not: it is wanted again when the frame is.
      if !textureFailed { entries[key] = .some(nil) }
      return nil
    }
    entries[key] = entry
    return entry
  }

  /// Clears the atlas if the last frame overflowed it. Returns whether it did, in which
  /// case everything drawn from it must be rebuilt.
  func resetIfNeeded() -> Bool {
    guard needsReset else { return false }
    reset()
    return true
  }

  /// Forgets every glyph, for a change of font or scale (SPEC.md REND-15).
  func reset() {
    pages.removeAll()
    entries.removeAll()
    needsReset = false
    resetCount += 1
  }

  private func store(_ bitmap: GlyphBitmap) -> AtlasEntry? {
    // A pixel of padding keeps neighbouring glyphs out of each other's samples.
    let width = bitmap.width + 1
    let height = bitmap.height + 1
    guard width <= limits.pageSize, height <= limits.pageSize else { return nil }

    var placed: (page: Int, x: Int, y: Int)?
    // Only the newest page of a format has room: earlier ones filled up.
    if let index = pages.lastIndex(where: { $0.isColor == bitmap.isColor }),
      let origin = pages[index].allocate(width: width, height: height, pageSize: limits.pageSize)
    {
      placed = (index, origin.x, origin.y)
    }
    if placed == nil {
      let used = pages.filter { $0.isColor == bitmap.isColor && !$0.isOverflow }.count
      let allowed = bitmap.isColor ? limits.maxColorPages : limits.maxCoveragePages
      let isOverflow = used >= allowed
      if isOverflow { needsReset = true }
      guard let page = makePage(isColor: bitmap.isColor, isOverflow: isOverflow) else {
        textureFailed = true
        needsReset = true
        return nil
      }
      guard
        let origin = page.allocate(width: width, height: height, pageSize: limits.pageSize)
      else { return nil }
      pages.append(page)
      placed = (pages.count - 1, origin.x, origin.y)
    }
    guard let placed else { return nil }

    bitmap.pixels.withUnsafeBytes { bytes in
      pages[placed.page].texture.replace(
        region: MTLRegionMake2D(placed.x, placed.y, bitmap.width, bitmap.height),
        mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: bitmap.bytesPerRow)
    }
    return AtlasEntry(
      page: placed.page, x: placed.x, y: placed.y, width: bitmap.width, height: bitmap.height,
      left: bitmap.left, top: bitmap.top, isColor: bitmap.isColor)
  }

  private func makePage(isColor: Bool, isOverflow: Bool) -> Page? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: isColor ? .bgra8Unorm : .r8Unorm, width: limits.pageSize,
      height: limits.pageSize, mipmapped: false)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = makeTexture(descriptor) else { return nil }
    // New textures are not guaranteed to be zeroed, and the padding between glyphs must be.
    let bytesPerRow = limits.pageSize * (isColor ? 4 : 1)
    let zeros = [UInt8](repeating: 0, count: bytesPerRow * limits.pageSize)
    zeros.withUnsafeBytes { bytes in
      texture.replace(
        region: MTLRegionMake2D(0, 0, limits.pageSize, limits.pageSize), mipmapLevel: 0,
        withBytes: bytes.baseAddress!, bytesPerRow: bytesPerRow)
    }
    return Page(texture: texture, isColor: isColor, isOverflow: isOverflow)
  }
}
