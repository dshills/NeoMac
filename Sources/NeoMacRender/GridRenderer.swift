import CoreText
import Metal
import NvimUI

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
/// version they were built from. A frame rebuilds exactly the rows whose version differs
/// from the snapshot in hand, so it does not matter how many snapshots were skipped in
/// between (plan decision A3d). A new session generation, a new grid incarnation, a change
/// to the highlight table or default colours, and a change of font or scale each discard
/// what they make stale.
///
/// A frame is built in two steps: first every stale row is rebuilt, which requests every
/// glyph the frame needs from the atlas; only then are draw calls encoded. The atlas is
/// never cleared in between, so a frame is always drawn completely from its own snapshot.
///
/// Not thread-safe: create and use a renderer on one thread.
public final class GridRenderer {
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

  private var snapshot: FrameSnapshot?
  private var basis: CacheBasis?
  private var gridCaches: [Int: GridCache] = [:]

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

  /// How many rows the last frame had to rebuild, for tests.
  public private(set) var rowsRebuiltInLastDraw = 0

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

    metrics = CellMetrics(fontSet: fontSet, linespace: linespace, scale: scale)
    atlas = GlyphAtlas(device: device, limits: atlasLimits)
    shaper = Shaper(pixelFonts: Self.pixelFonts(fontSet, scale: scale))
  }

  private static func pixelFonts(_ fontSet: FontSet, scale: CGFloat) -> [CTFont] {
    FontFace.allCases.map {
      CTFontCreateCopyWithAttributes(fontSet.font($0), fontSet.size * scale, nil, nil)
    }
  }

  // MARK: - Inputs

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
    atlas = GlyphAtlas(device: device, limits: atlasLimits)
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

  /// Draws the current snapshot into `target` and returns the committed command buffer.
  @discardableResult
  public func draw(into target: MTLTexture) -> MTLCommandBuffer? {
    guard let commandBuffer = queue.makeCommandBuffer() else { return nil }
    encode(into: target, commandBuffer: commandBuffer)
    commandBuffer.commit()
    return commandBuffer
  }

  /// Encodes the frame for the current snapshot. The caller presents and commits.
  public func encode(into target: MTLTexture, commandBuffer: MTLCommandBuffer) {
    needsDisplay = false
    rowsRebuiltInLastDraw = 0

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

    // Step two: one buffer of quads, then the draw calls.
    struct Batch {
      var offset: Int
      var count: Int
      var texture: MTLTexture
      var gridOffset: SIMD2<Float>
    }
    var quads: [QuadInstance] = []
    var batches: [Batch] = []
    func add(_ instances: [QuadInstance], texture: MTLTexture, gridOffset: SIMD2<Float>) {
      guard !instances.isEmpty else { return }
      batches.append(
        Batch(
          offset: quads.count, count: instances.count, texture: texture,
          gridOffset: gridOffset))
      quads.append(contentsOf: instances)
    }
    for grid in grids {
      add(grid.solid, texture: placeholder, gridOffset: grid.offset)
      for (page, instances) in grid.glyphs.sorted(by: { $0.key < $1.key }) {
        add(instances, texture: atlas.pages[page].texture, gridOffset: grid.offset)
      }
      add(grid.decorations, texture: placeholder, gridOffset: grid.offset)
    }

    guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
    defer { encoder.endEncoding() }
    guard !quads.isEmpty,
      let buffer = quads.withUnsafeBytes({ bytes in
        device.makeBuffer(
          bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
      })
    else { return }

    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentSamplerState(sampler, index: 0)
    let stride = MemoryLayout<QuadInstance>.stride
    for batch in batches {
      var uniforms = Uniforms(
        viewport: SIMD2(Float(target.width), Float(target.height)),
        offset: batch.gridOffset,
        atlasSize: SIMD2(Float(atlasLimits.pageSize), Float(atlasLimits.pageSize)))
      encoder.setVertexBuffer(buffer, offset: batch.offset * stride, index: 0)
      encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.setFragmentTexture(batch.texture, index: 0)
      encoder.drawPrimitives(
        type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.count)
    }
  }

  // MARK: - Building

  /// The quads of one grid, ready to draw at `offset`.
  private struct PreparedGrid {
    var offset: SIMD2<Float>
    var solid: [QuadInstance] = []
    var glyphs: [Int: [QuadInstance]] = [:]
    var decorations: [QuadInstance] = []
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
      basis = newBasis
    }
    // Forget grids that no longer exist.
    let live = Set(snapshot.grids.map(\.id))
    for id in gridCaches.keys where !live.contains(id) {
      gridCaches[id] = nil
    }

    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    var prepared: [PreparedGrid] = []
    for grid in drawingOrder(snapshot) {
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

      let layout = snapshot.layouts[grid.id]
      var result = PreparedGrid(
        offset: SIMD2(Float(layout?.col ?? 0) * cellWidth, Float(layout?.row ?? 0) * cellHeight))
      // The grid's own area in the default background, so a grid drawn over another one
      // (a float, the message grid) covers it.
      result.solid.append(
        QuadInstance(
          origin: .zero,
          size: SIMD2(Float(grid.width) * cellWidth, Float(grid.height) * cellHeight),
          color: Self.color(snapshot.defaultColors.background), kind: QuadInstance.solid))

      for row in 0..<grid.height {
        if cache.rows[row]?.version != grid.rowVersions[row] {
          cache.rows[row] = buildRow(
            grid.rows[row], row: row, version: grid.rowVersions[row], snapshot)
          rowsRebuiltInLastDraw += 1
        }
        guard let built = cache.rows[row] else { continue }
        result.solid.append(contentsOf: built.solid)
        for (page, instances) in built.glyphs {
          result.glyphs[page, default: []].append(contentsOf: instances)
        }
        result.decorations.append(contentsOf: built.decorations)
      }
      gridCaches[grid.id] = cache
      prepared.append(result)
    }
    // Text being composed covers the cursor cell, so the cursor is not drawn under it.
    if let marked = markedTextLayer(snapshot) {
      prepared.append(marked)
    } else if let cursor = cursorLayer(snapshot) {
      prepared.append(cursor)
    }
    return prepared
  }

  /// Window grids first, then floats and the message grid in ascending `compindex`
  /// (SPEC.md GRID-8). Hidden grids are left out (GRID-9).
  private func drawingOrder(_ snapshot: FrameSnapshot) -> [Grid] {
    var windows: [Grid] = []
    var overlays: [(compindex: Int, grid: Grid)] = []
    for grid in snapshot.grids {
      let layout = snapshot.layouts[grid.id]
      if layout?.isHidden == true { continue }
      if let layout, layout.kind != .window {
        overlays.append((layout.compindex, grid))
      } else {
        windows.append(grid)
      }
    }
    // Grid 1 is the screen itself when multigrid is on, drawn beneath every window.
    windows.sort { $0.id < $1.id }
    overlays.sort { ($0.compindex, $0.grid.id) < ($1.compindex, $1.grid.id) }
    return windows + overlays.map(\.grid)
  }

  /// Adds the quads that draw one cell's text, requesting its glyphs from the atlas.
  private func appendGlyphs(
    of cell: Cell, attributes: HighlightAttributes, left: Float, top: Float,
    color: SIMD4<Float>, to glyphs: inout [Int: [QuadInstance]]
  ) {
    guard !cell.text.isEmpty && cell.text != " " else { return }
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
    guard let markedText, !markedText.text.isEmpty, let cursor = snapshot.cursor,
      let grid = snapshot.grid(cursor.grid), cursor.row < grid.height, cursor.col < grid.width
    else { return nil }
    let layout = snapshot.layouts[grid.id]
    guard layout?.isHidden != true else { return nil }

    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    var layer = PreparedGrid(
      offset: SIMD2(Float(layout?.col ?? 0) * cellWidth, Float(layout?.row ?? 0) * cellHeight))
    let foreground = Self.color(snapshot.defaultColors.foreground)
    let background = Self.color(snapshot.defaultColors.background)
    let top = Float(cursor.row) * cellHeight
    let thickness = Float(metrics.lineThickness)

    var col = cursor.col
    for (index, character) in markedText.text.enumerated() {
      let text = String(character)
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
    guard cursorDisplay != .hidden, !snapshot.isBusy, let cursor = snapshot.cursor,
      let grid = snapshot.grid(cursor.grid), cursor.row < grid.height, cursor.col < grid.width
    else { return nil }
    let layout = snapshot.layouts[grid.id]
    guard layout?.isHidden != true else { return nil }

    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    var layer = PreparedGrid(
      offset: SIMD2(Float(layout?.col ?? 0) * cellWidth, Float(layout?.row ?? 0) * cellHeight))

    // The cursor's colours: a highlight id, or with id 0 the default colours swapped.
    let mode = snapshot.cursorStyleEnabled ? snapshot.mode : nil
    let defaults = snapshot.defaultColors
    var cursorForeground = defaults.background
    var cursorBackground = defaults.foreground
    if let id = mode?.attrID, id != 0 {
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

    let percentage = Float(min(100, max(1, mode?.cellPercentage ?? 100))) / 100
    switch mode?.cursorShape ?? .block {
    case .block:
      quad(left, top, width, cellHeight)
      // The character under a block cursor is drawn again in the cursor's foreground.
      appendGlyphs(
        of: cell, attributes: snapshot.highlights[cell.hl], left: left, top: top,
        color: Self.color(cursorForeground), to: &layer.glyphs)
    case .vertical:
      quad(left, top, max(1, (cellWidth * percentage).rounded()), cellHeight)
    case .horizontal:
      let height = max(1, (cellHeight * percentage).rounded())
      quad(left, top + cellHeight - height, width, height)
    }
    return layer
  }

  private static func color(_ rgb: RGB) -> SIMD4<Float> {
    SIMD4(Float(rgb.red) / 255, Float(rgb.green) / 255, Float(rgb.blue) / 255, 1)
  }

  /// Builds the quads for one row, in pixels relative to the grid's top-left corner.
  private func buildRow(
    _ cells: [Cell], row: Int, version: UInt64, _ snapshot: FrameSnapshot
  ) -> RowCache {
    var built = RowCache(version: version)
    let defaults = snapshot.defaultColors
    let cellWidth = Float(metrics.cellWidth)
    let cellHeight = Float(metrics.cellHeight)
    let rowTop = Float(row) * cellHeight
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
            origin: SIMD2(Float(runStart) * cellWidth, rowTop),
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

    // Glyphs and decorations, cell by cell.
    lastHL = nil
    for (col, cell) in cells.enumerated() {
      if cell.hl != lastHL {
        lastHL = cell.hl
        attributes = snapshot.highlights[cell.hl]
      }
      let cellLeft = Float(col) * cellWidth
      let foreground = Self.color(resolve(attributes).foreground)

      // An empty cell is the right half of a double-width character: the glyph of the cell
      // before it already covers it (SPEC.md GRID-4).
      appendGlyphs(
        of: cell, attributes: attributes, left: cellLeft, top: rowTop, color: foreground,
        to: &built.glyphs)

      // Underlines take the special colour, or the foreground when there is none.
      if attributes.underline != .none {
        let color = attributes.special.map(Self.color) ?? foreground
        let top = rowTop + Float(metrics.underlineTop)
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
          let bandTop = min(top - thickness, rowTop + cellHeight - height)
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
            origin: SIMD2(cellLeft, rowTop + Float(metrics.strikethroughTop)),
            size: SIMD2(cellWidth, thickness), color: foreground, kind: QuadInstance.solid))
      }
    }
    return built
  }
}
