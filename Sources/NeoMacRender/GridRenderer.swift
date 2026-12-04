import CoreText
import Metal
import NvimUI
import QuartzCore

/// One quad, as the shaders read it. The layout must match `Instance` in `Shaders.source`.
struct QuadInstance {
  var origin: SIMD2<Float>
  var size: SIMD2<Float>
  var uvOrigin: SIMD2<Float> = .zero
  var uvSize: SIMD2<Float> = .zero
  var color: SIMD4<Float>
  var kind: UInt32
  var thickness: Float = 0

  static let solid: UInt32 = 0
  static let coverageGlyph: UInt32 = 1
  static let colorGlyph: UInt32 = 2
  static let undercurl: UInt32 = 3
  static let dotted: UInt32 = 4
  static let dashed: UInt32 = 5
}

/// The layout must match `Uniforms` in `Shaders.source`.
private struct Uniforms {
  var viewport: SIMD2<Float>
  var offset: SIMD2<Float>
  var atlasSize: SIMD2<Float>
}

/// How the cursor is drawn in a frame.
public enum CursorDisplay: Sendable, Equatable {
  /// Not drawn: the "off" phase of a blink.
  case hidden
  /// Drawn in the shape the current mode gives.
  case solid
  /// A hollow block, for a window that is not the key window (SPEC.md REND-11).
  case outline
}

public enum RendererError: Error {
  case metalUnavailable(String)
}

/// Draws `FrameSnapshot`s with Metal (SPEC.md REND-1).
///
/// The renderer keeps, for every row it has drawn, the quads that draw it and the row
/// version they were built from. A frame builds exactly the rows whose version it does
/// not have, so it does not matter how many snapshots were skipped in between (plan
/// decision A3d). A row that a scroll moved keeps its version, and its quads are kept
/// with it: they are stored relative to the row's own top and placed when the frame is
/// put together, so a scroll builds only the rows that came into view (decision D21).
/// A new session generation, a new grid incarnation, a change to the highlight table or
/// default colours, and a change of font or scale each discard what they make stale.
///
/// A frame is built in two steps: first every stale row is rebuilt, which requests every
/// glyph the frame needs from the atlas; only then are draw calls encoded. The atlas is
/// never cleared in between, so a frame is always drawn completely from its own snapshot.
///
/// Not thread-safe: create and use a renderer on one thread.
public final class GridRenderer {
  /// One row's quads, in pixels relative to the row's top-left corner.
  private struct RowCache {
    var version: UInt64
    var solid: [QuadInstance] = []
    /// Glyph quads grouped by the atlas page they sample.
    var glyphs: [Int: [QuadInstance]] = [:]
    var decorations: [QuadInstance] = []
  }

  private struct GridCache {
    var incarnation: UInt64
    var width: Int
    var rows: [RowCache?]
    /// The rows that have scrolled out of view and are drawn beside the grid while a
    /// scroll is animated, as built for the last frame: the same rows are wanted for
    /// every frame of the animation.
    var scrolledOut: [(cells: [Cell], row: RowCache)] = []
  }

  /// What every cached row was built against. Rows built against anything else are stale.
  private struct CacheBasis: Equatable {
    var generation: Int
    var highlightVersion: UInt64
    var defaultColors: DefaultColors
  }

  public static let pixelFormat = MTLPixelFormat.bgra8Unorm

  public let device: MTLDevice
  private let queue: MTLCommandQueue
  private let pipeline: MTLRenderPipelineState
  private let sampler: MTLSamplerState
  /// Bound for quads that do not sample a glyph, so a texture is always bound.
  private let placeholder: MTLTexture
  private let atlasLimits: GlyphAtlasLimits

  public private(set) var fontSet: FontSet
  public private(set) var linespace: CGFloat
  public private(set) var scale: CGFloat
  public private(set) var metrics: CellMetrics
  private var atlas: GlyphAtlas
  private var shaper: Shaper

  /// Where a frame's quads and the atlas's pages are allocated: the device. Replaced in
  /// tests of a device that has none to give (SPEC.md REND-17).
  var makeBuffer: (UnsafeRawBufferPointer) -> MTLBuffer?
  var makeAtlasTexture: (MTLTextureDescriptor) -> MTLTexture? {
    didSet { atlas.makeTexture = makeAtlasTexture }
  }

  private var snapshot: FrameSnapshot?
  private var basis: CacheBasis?
  private var gridCaches: [Int: GridCache] = [:]

  /// Whether ligatures form across adjacent cells with one highlight (SPEC.md REND-7).
  public var ligatures = true {
    didSet {
      if ligatures != oldValue {
        gridCaches.removeAll()
        needsDisplay = true
      }
    }
  }

  /// The scroll animation's length in seconds; zero turns it off (SPEC.md REND-14).
  public var scrollAnimationDuration: Double {
    get { animator.duration }
    set { animator.duration = newValue }
  }

  /// The "Reduce motion" accessibility setting: scrolls are not animated while it is on.
  public var reduceMotion: Bool {
    get { animator.reduceMotion }
    set { animator.reduceMotion = newValue }
  }

  /// True while a scroll animation is in progress, as of the last frame.
  public private(set) var isAnimating = false

  /// The time, in seconds, that animations run on. Tests replace it.
  public var clock: () -> Double = { CACurrentMediaTime() }

  private var animator = ScrollAnimator(duration: 0)

  /// How the cursor is drawn. The app sets it from blink phase and key-window state.
  public var cursorDisplay = CursorDisplay.solid {
    didSet {
      if cursorDisplay != oldValue { needsDisplay = true }
    }
  }

  /// Text an input method is composing, drawn over the grid from the cursor cell.
  public var markedText: MarkedText? {
    didSet {
      if markedText != oldValue { needsDisplay = true }
    }
  }

  /// True when something has changed that the next frame must show (SPEC.md REND-12).
  /// Set by `setSnapshot`, `setScale` and `setFont`; cleared by drawing.
  public private(set) var needsDisplay = false

  /// How many rows the last frame had to build, for tests. A row found again at another
  /// place after a scroll is not built and not counted.
  public private(set) var rowsRebuiltInLastDraw = 0

  /// How many rows that had scrolled out of view the last frame had to build for a
  /// scroll animation, for tests.
  public private(set) var scrolledOutRowsBuiltInLastDraw = 0

  public init(
    device: MTLDevice, fontSet: FontSet = .systemMonospaced(), linespace: CGFloat = 0,
    scale: CGFloat = 2, atlasLimits: GlyphAtlasLimits = .standard
  ) throws {
    precondition(MemoryLayout<QuadInstance>.stride == 64, "QuadInstance must match the shader")
    self.device = device
    self.atlasLimits = atlasLimits
    self.fontSet = fontSet
    self.linespace = linespace
    self.scale = scale

    guard let queue = device.makeCommandQueue() else {
      throw RendererError.metalUnavailable("no command queue")
    }
    self.queue = queue

    let library = try device.makeLibrary(source: Shaders.source, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "vertexMain")
    descriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
    let attachment = descriptor.colorAttachments[0]!
    attachment.pixelFormat = Self.pixelFormat
    // Premultiplied source over destination.
    attachment.isBlendingEnabled = true
    attachment.rgbBlendOperation = .add
    attachment.alphaBlendOperation = .add
    attachment.sourceRGBBlendFactor = .one
    attachment.sourceAlphaBlendFactor = .one
    attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
    attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

    // Glyphs are drawn at whole-pixel positions at their rasterized size: no filtering.
    let samplerDescriptor = MTLSamplerDescriptor()
    samplerDescriptor.minFilter = .nearest
    samplerDescriptor.magFilter = .nearest
    guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
      throw RendererError.metalUnavailable("no sampler")
    }
    self.sampler = sampler

    let placeholderDescriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
    placeholderDescriptor.usage = .shaderRead
    guard let placeholder = device.makeTexture(descriptor: placeholderDescriptor) else {
      throw RendererError.metalUnavailable("no texture")
    }
    self.placeholder = placeholder

    makeBuffer = { bytes in
      device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
    }
    let makeAtlasTexture = { (descriptor: MTLTextureDescriptor) in
      device.makeTexture(descriptor: descriptor)
    }
    self.makeAtlasTexture = makeAtlasTexture

    metrics = CellMetrics(fontSet: fontSet, linespace: linespace, scale: scale)
    atlas = GlyphAtlas(limits: atlasLimits, makeTexture: makeAtlasTexture)
    shaper = Shaper(pixelFonts: Self.pixelFonts(fontSet, scale: scale))
  }

  private static func pixelFonts(_ fontSet: FontSet, scale: CGFloat) -> [CTFont] {
    FontSet.withRegistry {
      FontFace.allCases.map {
        CTFontCreateCopyWithAttributes(fontSet.font($0), fontSet.size * scale, nil, nil)
      }
    }
  }

  // MARK: - Inputs

  /// Asks for a frame although nothing the renderer knows of changed: the target did, for
  /// example its size.
  public func setNeedsDisplay() {
    needsDisplay = true
  }

  /// Gives the renderer the state the next frame is to show.
  public func setSnapshot(_ snapshot: FrameSnapshot) {
    self.snapshot = snapshot
    needsDisplay = true
  }

  /// Changes the backing scale. Every glyph is rasterized again at the new scale before
  /// the next frame (SPEC.md REND-15).
  public func setScale(_ newScale: CGFloat) {
    scale = newScale
    rebuildFontState()
  }

  public func setFont(_ newFontSet: FontSet, linespace newLinespace: CGFloat) {
    fontSet = newFontSet
    linespace = newLinespace
    rebuildFontState()
  }

  private func rebuildFontState() {
    metrics = CellMetrics(fontSet: fontSet, linespace: linespace, scale: scale)
    atlas = GlyphAtlas(limits: atlasLimits, makeTexture: makeAtlasTexture)
    shaper = Shaper(pixelFonts: Self.pixelFonts(fontSet, scale: scale))
    gridCaches.removeAll()
    needsDisplay = true
  }

  // MARK: - Test and diagnostic figures

  /// Atlas pages in use: those within the limits, and overflow pages beyond them.
  public var atlasPageCounts: (coverage: Int, color: Int, overflow: Int) { atlas.pageCounts }
  public var atlasResetCount: Int { atlas.resetCount }
  public var glyphsRasterized: Int { atlas.rasterizeCount }
  public var shapedRunCacheCount: Int { shaper.entryCount }
  public var runsShaped: Int { shaper.shapeCount }

  // MARK: - Drawing

  /// Makes a texture this renderer can draw into and whose pixels can be read back.
  public func makeTarget(width: Int, height: Int) -> MTLTexture? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    return device.makeTexture(descriptor: descriptor)
  }

  /// A command buffer on the renderer's queue, for a caller that presents a drawable.
  public func makeCommandBuffer() -> MTLCommandBuffer? {
    queue.makeCommandBuffer()
  }

  /// Draws `snapshot` into `target` and returns the committed command buffer.
  @discardableResult
  public func draw(snapshot: FrameSnapshot, into target: MTLTexture) -> MTLCommandBuffer? {
    setSnapshot(snapshot)
    return draw(into: target)
  }

  /// Draws the current snapshot into `target` and returns the committed command buffer,
  /// or nil when the frame could not be drawn, in which case `target` is left as it was.
  @discardableResult
  public func draw(into target: MTLTexture) -> MTLCommandBuffer? {
    guard let commandBuffer = queue.makeCommandBuffer() else {
      needsDisplay = true
      return nil
    }
    guard encode(into: target, commandBuffer: commandBuffer) else { return nil }
    commandBuffer.commit()
    return commandBuffer
  }

  /// Encodes the frame for the current snapshot. The caller presents and commits.
  ///
  /// Returns false when the frame could not be encoded in full, because a glyph texture,
  /// the frame's buffer or its render pass could not be made. Nothing has then been drawn
  /// into `target`, the caller must not present it, and the frame is still wanted:
  /// `needsDisplay` stays true (SPEC.md REND-17).
  public func encode(into target: MTLTexture, commandBuffer: MTLCommandBuffer) -> Bool {
    needsDisplay = false
    rowsRebuiltInLastDraw = 0
    scrolledOutRowsBuiltInLastDraw = 0

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let background = snapshot?.defaultColors.background ?? RGB(0)
    pass.colorAttachments[0].clearColor = MTLClearColor(
      red: Double(background.red) / 255, green: Double(background.green) / 255,
      blue: Double(background.blue) / 255, alpha: 1)

    // Step one: bring every row up to date. This is where glyphs are requested.
    let grids = snapshot.map(prepare) ?? []
    // A page the atlas could not make leaves glyphs out. Rather than show a frame with
    // holes in its text, the frame is given up; the next one starts the atlas afresh.
    if atlas.takeTextureFailure() { return frameFailed() }

    // Step two: one buffer of quads, then the draw calls.
    struct Batch {
      var offset: Int
      var count: Int
      var texture: MTLTexture
      var gridOffset: SIMD2<Float>
      var scissor: MTLScissorRect
    }
    let whole = MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height)
    var quads: [QuadInstance] = []
    var batches: [Batch] = []
    for grid in grids {
      // A layer is clipped to its area; one that lies wholly outside the target is skipped.
      var scissor = whole
      if let clip = grid.clip {
        let left = min(max(0, Int(clip.x)), target.width)
        let top = min(max(0, Int(clip.y)), target.height)
        let right = min(max(left, Int(clip.x + clip.width)), target.width)
        let bottom = min(max(top, Int(clip.y + clip.height)), target.height)
        guard right > left, bottom > top else { continue }
        scissor = MTLScissorRect(x: left, y: top, width: right - left, height: bottom - top)
      }
      func add(_ instances: [QuadInstance], texture: MTLTexture) {
        guard !instances.isEmpty else { return }
        batches.append(
          Batch(
            offset: quads.count, count: instances.count, texture: texture,
            gridOffset: grid.offset, scissor: scissor))
        quads.append(contentsOf: instances)
      }
      add(grid.solid, texture: placeholder)
      // Colour glyphs first, so that where an emoji reaches into the next cell that
      // cell's own text is drawn over it and stays whole (SPEC.md REND-6).
      let pages = grid.glyphs.keys.sorted {
        let (first, second) = (atlas.pages[$0].isColor, atlas.pages[$1].isColor)
        return first == second ? $0 < $1 : first
      }
      for page in pages {
        add(grid.glyphs[page] ?? [], texture: atlas.pages[page].texture)
      }
      add(grid.decorations, texture: placeholder)
    }
    // While a scroll is being animated the next frame is wanted too (SPEC.md REND-12).
    if isAnimating { needsDisplay = true }

    // The buffer comes before the pass: once the pass exists the target is cleared.
    var buffer: MTLBuffer?
    if !quads.isEmpty {
      buffer = quads.withUnsafeBytes(makeBuffer)
      if buffer == nil { return frameFailed() }
    }
    guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
      return frameFailed()
    }
    defer { encoder.endEncoding() }
    // With no quads the frame is the clear colour alone.
    guard let buffer else { return true }

    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentSamplerState(sampler, index: 0)
    let stride = MemoryLayout<QuadInstance>.stride
    for batch in batches {
      var uniforms = Uniforms(
        viewport: SIMD2(Float(target.width), Float(target.height)),
        offset: batch.gridOffset,
        atlasSize: SIMD2(Float(atlasLimits.pageSize), Float(atlasLimits.pageSize)))
      encoder.setScissorRect(batch.scissor)
      encoder.setVertexBuffer(buffer, offset: batch.offset * stride, index: 0)
      encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.setFragmentTexture(batch.texture, index: 0)
      encoder.drawPrimitives(
        type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.count)
    }
    return true
  }

  /// A frame that could not be encoded is still owed.
  private func frameFailed() -> Bool {
    needsDisplay = true
    return false
  }

  // MARK: - Building

  /// The quads of one grid, ready to draw at `offset`.
  private struct PreparedGrid {
    var offset: SIMD2<Float>
    /// The area this layer may draw in, in pixels: x, y, width, height. Nil for no limit.
    var clip: (x: Float, y: Float, width: Float, height: Float)?
    var solid: [QuadInstance] = []
    var glyphs: [Int: [QuadInstance]] = [:]
    var decorations: [QuadInstance] = []

    /// Narrows the area this layer may draw in to what lies within `width` x `height`
    /// pixels from the top-left corner. A layer wholly outside is left with an empty area,
    /// which is not drawn.
    mutating func limit(toWidth width: Float, height: Float) {
      guard let area = clip else {
        clip = (0, 0, width, height)
        return
      }
      let left = min(max(0, area.x), width)
      let top = min(max(0, area.y), height)
      let right = min(max(left, area.x + area.width), width)
      let bottom = min(max(top, area.y + area.height), height)
      clip = (left, top, right - left, bottom - top)
    }

    /// Adds a row's quads, placed with the row's top at `top`.
    mutating func append(_ row: RowCache, top: Float) {
      Self.append(row.solid, to: &solid, top: top)
      for (page, instances) in row.glyphs {
        Self.append(instances, to: &glyphs[page, default: []], top: top)
      }
      Self.append(row.decorations, to: &decorations, top: top)
    }

    private static func append(
      _ quads: [QuadInstance], to target: inout [QuadInstance], top: Float
    ) {
      guard !quads.isEmpty else { return }
      let start = target.count
      target.append(contentsOf: quads)
      guard top != 0 else { return }
      target.withUnsafeMutableBufferPointer { placed in
        for index in start..<placed.count { placed[index].origin.y += top }
      }
    }
  }

  /// Rebuilds whatever is stale and returns every visible grid's quads, in drawing order.
  private func prepare(_ snapshot: FrameSnapshot) -> [PreparedGrid] {
    // The atlas is cleared here, at the start of a frame, and nowhere else.
    if atlas.resetIfNeeded() {
      shaper.clear()
      gridCaches.removeAll()
    }
    let newBasis = CacheBasis(
      generation: snapshot.generation, highlightVersion: snapshot.highlights.version,
      defaultColors: snapshot.defaultColors)
    if basis != newBasis {
      // Nothing built for another session, or with other colours, can be reused.
      gridCaches.removeAll()
      if basis?.generation != newBasis.generation { animator.reset() }
      basis = newBasis
    }
    // Forget grids that no longer exist.
    let live = Set(snapshot.grids.map(\.id))
    for id in gridCaches.keys where !live.contains(id) {
      gridCaches[id] = nil
    }
    animator.keep(only: live)
    let now = clock()
    isAnimating = false

    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    var prepared: [PreparedGrid] = []
    for positioned in Compositor.order(snapshot) {
      let grid = positioned.grid
      var cache =
        gridCaches[grid.id]
        ?? GridCache(incarnation: grid.incarnation, width: grid.width, rows: [])
      if cache.incarnation != grid.incarnation || cache.width != grid.width {
        cache = GridCache(incarnation: grid.incarnation, width: grid.width, rows: [])
      }
      if cache.rows.count != grid.height {
        cache.rows = Array(cache.rows.prefix(grid.height))
        cache.rows.append(
          contentsOf: repeatElement(nil, count: grid.height - cache.rows.count))
      }

      let origin = SIMD2(Float(positioned.col) * cellWidth, Float(positioned.row) * cellHeight)
      let gridSize = SIMD2(Float(grid.width) * cellWidth, Float(grid.height) * cellHeight)
      var result = PreparedGrid(
        offset: origin, clip: (origin.x, origin.y, gridSize.x, gridSize.y))
      // The grid's own area in the default background, so a grid drawn over another one
      // (a float, the message grid) covers it.
      result.solid.append(
        QuadInstance(
          origin: .zero,
          size: SIMD2(Float(grid.width) * cellWidth, Float(grid.height) * cellHeight),
          color: Self.color(snapshot.defaultColors.background), kind: QuadInstance.solid))

      // The rows as they were before this frame, and those built in it, by version:
      // where a row that a scroll moved is found again. Made only when some row is not
      // where it was.
      var earlier: [UInt64: RowCache]?
      for row in 0..<grid.height {
        let version = grid.rowVersions[row]
        if cache.rows[row]?.version != version {
          if earlier == nil {
            earlier = Dictionary(
              cache.rows.lazy.compactMap { $0 }.map { ($0.version, $0) },
              uniquingKeysWith: { first, _ in first })
          }
          if let moved = earlier?[version] {
            cache.rows[row] = moved
          } else {
            let built = buildRow(grid.rows[row], version: version, snapshot)
            cache.rows[row] = built
            // Two rows of one frame can hold the same new cells: built once.
            earlier?[version] = built
            rowsRebuiltInLastDraw += 1
          }
        }
        if let built = cache.rows[row] {
          result.append(built, top: Float(row) * cellHeight)
        }
      }
      prepared.append(result)

      // A grid that has just scrolled is drawn once more over itself: its scrolling region
      // displaced, with the rows that scrolled out beside it, clipped to the region so the
      // margins stay still (SPEC.md REND-14).
      if grid.id != 1 {
        animator.observe(
          grid: grid.id, scrollback: snapshot.scrollback[grid.id] ?? ScrollbackBuffer(),
          gridHeight: grid.height, now: now)
        let rows = animator.offset(grid: grid.id, at: now)
        if rows != 0 {
          isAnimating = true
          prepared.append(
            scrollLayer(
              grid, cache: &cache, layout: positioned.layout, origin: origin, offsetRows: rows,
              snapshot))
        } else {
          cache.scrolledOut.removeAll()
        }
      }
      gridCaches[grid.id] = cache
    }
    // Text being composed covers the cursor cell, so the cursor is not drawn under it.
    if let marked = markedTextLayer(snapshot) {
      prepared.append(marked)
    } else if let cursor = cursorLayer(snapshot) {
      prepared.append(cursor)
    }
    // Nothing is drawn outside the screen, which is grid 1's area (SPEC.md GRID-8). The
    // message grid is as tall as the screen and placed at the command line's row, so most
    // of it lies below the screen; a float can be placed partly off it. Without this, the
    // part of such a grid that falls in the padding beside the screen would show.
    if let screen = Compositor.screenSize(snapshot) {
      let width = Float(screen.columns) * cellWidth
      let height = Float(screen.rows) * cellHeight
      for index in prepared.indices { prepared[index].limit(toWidth: width, height: height) }
    }
    return prepared
  }

  /// Adds the quads for several adjacent cells shaped as one run. Each glyph is placed
  /// from its own cell's left edge, so a long run stays on the cell grid; a ligature's
  /// glyph reaches over its neighbouring cells by its own drawing.
  private func appendRun(
    _ cells: ArraySlice<Cell>, attributes: HighlightAttributes, left: Float, top: Float,
    color: SIMD4<Float>, to glyphs: inout [Int: [QuadInstance]]
  ) {
    let face = FontFace(bold: attributes.bold, italic: attributes.italic)
    let slant = fontSet.needsSyntheticSlant(face)
    let cellWidth = Float(metrics.cellWidth)
    for glyph in shaper.run(cells.map(\.text), face: face, ligatures: true).glyphs {
      let key = GlyphKey(fontID: glyph.fontID, glyph: glyph.glyph, slant: slant)
      let entry = atlas.entry(for: key) {
        Rasterizer.rasterize(glyph: glyph.glyph, font: shaper.font(glyph.fontID), slant: slant)
      }
      guard let entry else { continue }
      let x =
        left + Float(glyph.cell) * cellWidth + Float(glyph.x.rounded()) + Float(entry.left)
      let y = top + Float(metrics.baseline) - Float(glyph.y.rounded()) - Float(entry.top)
      glyphs[entry.page, default: []].append(
        QuadInstance(
          origin: SIMD2(x, y), size: SIMD2(Float(entry.width), Float(entry.height)),
          uvOrigin: SIMD2(Float(entry.x), Float(entry.y)),
          uvSize: SIMD2(Float(entry.width), Float(entry.height)), color: color,
          kind: entry.isColor ? QuadInstance.colorGlyph : QuadInstance.coverageGlyph))
    }
  }

  /// The scrolling region of a grid, drawn `offsetRows` rows away from its place.
  private func scrollLayer(
    _ grid: Grid, cache: inout GridCache, layout: WindowLayout?, origin: SIMD2<Float>,
    offsetRows: Double, _ snapshot: FrameSnapshot
  ) -> PreparedGrid {
    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    let margins = layout?.margins ?? WindowLayout.Margins()
    let top = min(max(0, margins.top), grid.height)
    let bottom = max(top, grid.height - max(0, margins.bottom))
    let left = min(max(0, margins.left), grid.width)
    let right = max(left, grid.width - max(0, margins.right))

    // Whole pixels, so text stays sharp while it moves.
    let shift = Float((offsetRows * Double(metrics.cellHeight)).rounded())
    var layer = PreparedGrid(
      offset: SIMD2(origin.x, origin.y + shift),
      clip: (
        origin.x + Float(left) * cellWidth, origin.y + Float(top) * cellHeight,
        Float(right - left) * cellWidth, Float(bottom - top) * cellHeight
      ))

    // The rows that scrolled out, as many as the displacement uncovers.
    let extra = Int(abs(offsetRows).rounded(.up))
    var borrowed: [(row: Int, cells: [Cell])] = []
    if let scrollback = snapshot.scrollback[grid.id] {
      if offsetRows > 0 {
        // The content sits lower than its place: the gap above it shows the rows that
        // went out at the top, the nearest of them last.
        for (index, cells) in scrollback.above.suffix(extra).reversed().enumerated() {
          borrowed.append((top - 1 - index, cells))
        }
      } else {
        for (index, cells) in scrollback.below.prefix(extra).enumerated() {
          borrowed.append((bottom + index, cells))
        }
      }
    }

    // Cover what the grid drew in the region, then draw the region's rows displaced.
    layer.solid.append(
      QuadInstance(
        origin: SIMD2(0, Float(top - extra) * cellHeight),
        size: SIMD2(Float(grid.width) * cellWidth, Float(bottom - top + 2 * extra) * cellHeight),
        color: Self.color(snapshot.defaultColors.background), kind: QuadInstance.solid))
    for row in top..<bottom {
      if let built = cache.rows[row] { layer.append(built, top: Float(row) * cellHeight) }
    }
    // The rows that scrolled out are the same from one frame of the animation to the
    // next, so each is built once. Comparing cells is cheap: a snapshot shares its
    // rows with the one before, and equal arrays that share storage compare at once.
    var kept: [(cells: [Cell], row: RowCache)] = []
    for (row, cells) in borrowed where cells.count == grid.width {
      let built: RowCache
      if let known = cache.scrolledOut.first(where: { $0.cells == cells }) {
        built = known.row
      } else {
        built = buildRow(cells, version: 0, snapshot)
        scrolledOutRowsBuiltInLastDraw += 1
      }
      kept.append((cells, built))
      layer.append(built, top: Float(row) * cellHeight)
    }
    cache.scrolledOut = kept
    return layer
  }

  /// Adds the quads that draw one cell's text, requesting its glyphs from the atlas.
  private func appendGlyphs(
    of cell: Cell, attributes: HighlightAttributes, left: Float, top: Float,
    color: SIMD4<Float>, to glyphs: inout [Int: [QuadInstance]]
  ) {
    guard !cell.text.isEmpty && cell.text != " " else { return }
    // Box drawing, block elements and Powerline separators are drawn from geometry that
    // fills the cell exactly, never from the font (SPEC.md REND-8).
    let scalars = cell.text.unicodeScalars
    if scalars.count == 1, let scalar = scalars.first, BoxDrawing.handles(scalar.value) {
      let key = GlyphKey(
        fontID: -1, glyph: CGGlyph(truncatingIfNeeded: scalar.value), slant: false)
      let entry = atlas.entry(for: key) {
        BoxDrawing.bitmap(
          codePoint: scalar.value, width: metrics.cellWidth, height: metrics.cellHeight)
      }
      if let entry {
        glyphs[entry.page, default: []].append(
          QuadInstance(
            origin: SIMD2(left, top), size: SIMD2(Float(entry.width), Float(entry.height)),
            uvOrigin: SIMD2(Float(entry.x), Float(entry.y)),
            uvSize: SIMD2(Float(entry.width), Float(entry.height)), color: color,
            kind: QuadInstance.coverageGlyph))
      }
      return
    }
    let face = FontFace(bold: attributes.bold, italic: attributes.italic)
    let slant = fontSet.needsSyntheticSlant(face)
    for glyph in shaper.shape(cell.text, face: face) {
      let key = GlyphKey(fontID: glyph.fontID, glyph: glyph.glyph, slant: slant)
      let entry = atlas.entry(for: key) {
        Rasterizer.rasterize(glyph: glyph.glyph, font: shaper.font(glyph.fontID), slant: slant)
      }
      guard let entry else { continue }
      let x = left + Float(glyph.x.rounded()) + Float(entry.left)
      let y = top + Float(metrics.baseline) - Float(glyph.y.rounded()) - Float(entry.top)
      glyphs[entry.page, default: []].append(
        QuadInstance(
          origin: SIMD2(x, y), size: SIMD2(Float(entry.width), Float(entry.height)),
          uvOrigin: SIMD2(Float(entry.x), Float(entry.y)),
          uvSize: SIMD2(Float(entry.width), Float(entry.height)), color: color,
          kind: entry.isColor ? QuadInstance.colorGlyph : QuadInstance.coverageGlyph))
    }
  }

  /// The quads that draw the text being composed (SPEC.md IME-2): each character on the
  /// default background, underlined, from the cursor cell rightwards to the end of the row.
  /// The part the input method has selected has a thicker underline.
  private func markedTextLayer(_ snapshot: FrameSnapshot) -> PreparedGrid? {
    // With no place for the cursor there is none for the text either (SPEC.md REND-11).
    guard let markedText, !markedText.text.isEmpty,
      let cursor = Compositor.cursorPlace(snapshot)
    else { return nil }
    let grid = cursor.grid

    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    var layer = PreparedGrid(
      offset: SIMD2(Float(cursor.gridCol) * cellWidth, Float(cursor.gridRow) * cellHeight))
    let foreground = Self.color(snapshot.defaultColors.foreground)
    let background = Self.color(snapshot.defaultColors.background)
    let top = Float(cursor.row) * cellHeight
    let thickness = Float(metrics.lineThickness)

    var col = cursor.col
    for (index, character) in markedText.text.enumerated() {
      // A line break, a tab or any other control character is a blank cell: there is one
      // row to draw on, and no glyph to draw for it.
      let text = MarkedText.isBlank(character) ? " " : String(character)
      let cells = MarkedText.cellWidth(of: character)
      guard col + cells <= grid.width else { break }
      let left = Float(col) * cellWidth
      let width = Float(cells) * cellWidth
      layer.solid.append(
        QuadInstance(
          origin: SIMD2(left, top), size: SIMD2(width, cellHeight), color: background,
          kind: QuadInstance.solid))
      appendGlyphs(
        of: Cell(text: text, hl: 0), attributes: .plain, left: left, top: top,
        color: foreground, to: &layer.glyphs)
      let isSelected = markedText.selectedCharacters?.contains(index) == true
      let height = isSelected ? thickness * 2 : thickness
      let lineTop = min(Float(metrics.underlineTop), cellHeight - height)
      layer.decorations.append(
        QuadInstance(
          origin: SIMD2(left, top + lineTop), size: SIMD2(width, height), color: foreground,
          kind: QuadInstance.solid))
      col += cells
    }
    return layer
  }

  /// The quads that draw the cursor, as a layer over its grid (SPEC.md REND-9, REND-11).
  private func cursorLayer(_ snapshot: FrameSnapshot) -> PreparedGrid? {
    // Only a cursor whose grid is shown, at a cell on the screen, is drawn.
    guard cursorDisplay != .hidden, !snapshot.isBusy,
      let cursor = Compositor.cursorPlace(snapshot)
    else { return nil }
    let grid = cursor.grid

    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    var layer = PreparedGrid(
      offset: SIMD2(Float(cursor.gridCol) * cellWidth, Float(cursor.gridRow) * cellHeight))

    // The cursor's colours: a highlight id, or with id 0 the default colours swapped. An
    // id nothing has defined counts as 0 (SPEC.md RPC-9): taken as a plain highlight it
    // would paint the cursor in the background colour, where it could not be seen.
    let mode = snapshot.cursorStyleEnabled ? snapshot.mode : nil
    let defaults = snapshot.defaultColors
    var cursorForeground = defaults.background
    var cursorBackground = defaults.foreground
    if let id = mode?.attrID, id != 0, snapshot.highlights.isDefined(id) {
      let attributes = snapshot.highlights[id]
      let foreground = attributes.foreground ?? defaults.foreground
      let background = attributes.background ?? defaults.background
      (cursorForeground, cursorBackground) =
        attributes.reverse ? (background, foreground) : (foreground, background)
    }
    let fill = Self.color(cursorBackground)

    let cells = grid.rows[cursor.row]
    let cell = cells[cursor.col]
    // On a double-width character the cursor covers both of its cells.
    let isWide =
      !cell.text.isEmpty && cursor.col + 1 < grid.width && cells[cursor.col + 1].text.isEmpty
    let left = Float(cursor.col) * cellWidth
    let top = Float(cursor.row) * cellHeight
    let width = isWide ? cellWidth * 2 : cellWidth
    func quad(_ x: Float, _ y: Float, _ width: Float, _ height: Float) {
      layer.solid.append(
        QuadInstance(
          origin: SIMD2(x, y), size: SIMD2(width, height), color: fill, kind: QuadInstance.solid))
    }

    if cursorDisplay == .outline {
      // The window is not the key window: a hollow block, whatever the mode's shape.
      let stroke = max(1, Float(scale.rounded()))
      quad(left, top, width, stroke)
      quad(left, top + cellHeight - stroke, width, stroke)
      quad(left, top, stroke, cellHeight)
      quad(left + width - stroke, top, stroke, cellHeight)
      return layer
    }

    let percentage = mode?.cellPercentage ?? 100
    switch mode?.cursorShape ?? .block {
    case .block:
      quad(left, top, width, cellHeight)
      // The character under a block cursor is drawn again in the cursor's foreground.
      appendGlyphs(
        of: cell, attributes: snapshot.highlights[cell.hl], left: left, top: top,
        color: Self.color(cursorForeground), to: &layer.glyphs)
    case .vertical:
      let thickness = Self.cursorThickness(cell: metrics.cellWidth, percentage: percentage)
      quad(left, top, Float(thickness), cellHeight)
    case .horizontal:
      let height = Float(Self.cursorThickness(cell: metrics.cellHeight, percentage: percentage))
      quad(left, top + cellHeight - height, width, height)
    }
    return layer
  }

  /// How many pixels of a cell's width or height a vertical or horizontal cursor covers
  /// (SPEC.md REND-9): `percentage` percent of `cell` pixels, to the nearest whole pixel
  /// with exactly half a pixel rounded up, and at least 1. A percentage below 1 counts as
  /// 1 and one above 100 as 100 (RPC-9). Worked out in whole numbers, so that a tie is a
  /// tie whatever the cell size.
  static func cursorThickness(cell: Int, percentage: Int) -> Int {
    let percent = min(100, max(1, percentage))
    return max(1, (max(0, cell) * percent * 2 + 100) / 200)
  }

  private static func color(_ rgb: RGB) -> SIMD4<Float> {
    SIMD4(Float(rgb.red) / 255, Float(rgb.green) / 255, Float(rgb.blue) / 255, 1)
  }

  /// Builds the quads for one row, in pixels relative to the row's top-left corner, so
  /// that they serve wherever in its grid the row is.
  private func buildRow(_ cells: [Cell], version: UInt64, _ snapshot: FrameSnapshot) -> RowCache {
    var built = RowCache(version: version)
    let defaults = snapshot.defaultColors
    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    let thickness = Float(metrics.lineThickness)

    /// The colours a cell is drawn with, after `reverse` (SPEC.md REND-3).
    func resolve(_ attributes: HighlightAttributes) -> (foreground: RGB, background: RGB) {
      let foreground = attributes.foreground ?? defaults.foreground
      let background = attributes.background ?? defaults.background
      return attributes.reverse ? (background, foreground) : (foreground, background)
    }

    // Backgrounds: one quad per run of cells with the same colour. Runs in the default
    // background are already covered by the grid's own quad.
    var runStart = 0
    var runColor: RGB?
    func endRun(at end: Int) {
      if let runColor, runColor != defaults.background {
        built.solid.append(
          QuadInstance(
            origin: SIMD2(Float(runStart) * cellWidth, 0),
            size: SIMD2(Float(end - runStart) * cellWidth, cellHeight),
            color: Self.color(runColor), kind: QuadInstance.solid))
      }
    }
    var lastHL: Int32?
    var attributes = HighlightAttributes.plain
    for (col, cell) in cells.enumerated() {
      if cell.hl != lastHL {
        lastHL = cell.hl
        attributes = snapshot.highlights[cell.hl]
      }
      let background = resolve(attributes).background
      if background != runColor {
        endRun(at: col)
        runStart = col
        runColor = background
      }
    }
    endRun(at: cells.count)

    /// Whether a cell can be shaped together with its neighbours: it holds a character of
    /// one cell's width that is drawn from the font. A space ends a run (no font in use
    /// forms a ligature across one, and words are what recur, so runs without spaces are
    /// found again in the cache far more often); so does a double-width character, whose
    /// glyph is placed by its own cell.
    func isRunnable(_ col: Int) -> Bool {
      let text = cells[col].text
      guard !text.isEmpty, text != " " else { return false }
      if col + 1 < cells.count && cells[col + 1].text.isEmpty { return false }
      if text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first,
        BoxDrawing.handles(scalar.value)
      {
        return false
      }
      return true
    }

    // Glyphs and decorations, cell by cell.
    lastHL = nil
    /// Cells before this column already have their glyphs, as part of a run.
    var glyphsDoneUntil = 0
    for (col, cell) in cells.enumerated() {
      if cell.hl != lastHL {
        lastHL = cell.hl
        attributes = snapshot.highlights[cell.hl]
      }
      let cellLeft = Float(col) * cellWidth
      let foreground = Self.color(resolve(attributes).foreground)

      if col >= glyphsDoneUntil {
        // With ligatures on, adjacent cells with the same highlight id are shaped
        // together, so the font can form a ligature across them; cells with different
        // ids never are (SPEC.md REND-7).
        var end = col + 1
        if ligatures && isRunnable(col) {
          while end < cells.count && cells[end].hl == cell.hl && isRunnable(end) { end += 1 }
        }
        if end - col >= 2 {
          appendRun(
            cells[col..<end], attributes: attributes, left: cellLeft, top: 0,
            color: foreground, to: &built.glyphs)
        } else {
          // An empty cell is the right half of a double-width character: the glyph of
          // the cell before it already covers it (SPEC.md GRID-4).
          appendGlyphs(
            of: cell, attributes: attributes, left: cellLeft, top: 0, color: foreground,
            to: &built.glyphs)
        }
        glyphsDoneUntil = end
      }

      // Underlines take the special colour, or the foreground when there is none.
      if attributes.underline != .none {
        let color = attributes.special.map(Self.color) ?? foreground
        let top = Float(metrics.underlineTop)
        func line(_ kind: UInt32, top: Float, height: Float, period: Float = 0) {
          built.decorations.append(
            QuadInstance(
              origin: SIMD2(cellLeft, top), size: SIMD2(cellWidth, height),
              uvOrigin: SIMD2(period, 0), color: color, kind: kind, thickness: thickness))
        }
        switch attributes.underline {
        case .none: break
        case .single: line(QuadInstance.solid, top: top, height: thickness)
        case .double:
          // The second line sits a line's thickness below the first, or above it when
          // there is no room below.
          let gap = thickness * 2
          let fits = Float(metrics.underlineTop) + gap + thickness <= cellHeight
          line(QuadInstance.solid, top: top, height: thickness)
          line(QuadInstance.solid, top: fits ? top + gap : top - gap, height: thickness)
        case .curl:
          // A band three strokes high, kept inside the cell.
          let height = min(thickness * 3 + 1, cellHeight)
          let bandTop = min(top - thickness, cellHeight - height)
          line(QuadInstance.undercurl, top: bandTop, height: height, period: cellWidth)
        case .dotted:
          line(QuadInstance.dotted, top: top, height: thickness, period: thickness * 2)
        case .dashed:
          line(QuadInstance.dashed, top: top, height: thickness, period: cellWidth)
        }
      }
      if attributes.strikethrough {
        built.decorations.append(
          QuadInstance(
            origin: SIMD2(cellLeft, Float(metrics.strikethroughTop)),
            size: SIMD2(cellWidth, thickness), color: foreground, kind: QuadInstance.solid))
      }
    }
    return built
  }
}
