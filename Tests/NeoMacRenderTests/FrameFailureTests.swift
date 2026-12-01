import Metal
import MsgPack
import NvimUI
import Testing

@testable import NeoMacRender

// SPEC.md REND-17: a frame that cannot be drawn in full is not drawn at all, and is still
// wanted. The device is real; what it is asked for is refused here, in its place.

@Suite(.enabled(if: metalDevice != nil, "needs a Metal device"))
struct FrameFailureTests {
  private func pixels(_ target: MTLTexture) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: target.width * target.height * 4)
    target.getBytes(
      &bytes, bytesPerRow: target.width * 4,
      from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
    return bytes
  }

  /// One session's model: the renderer tells a row that changed from one that did not by
  /// the model's own record, so the frames of a test come from the same model.
  private func makeModel() throws -> Model {
    var model = Model()
    try model.resize(columns: 8, rows: 2)
    try model.colors(foreground: 0xffffff, background: 0x102030)
    return model
  }

  @Test func aFrameWhoseBufferCannotBeMadeIsNotDrawnAndIsStillWanted() throws {
    let stage = try Stage(columns: 8, rows: 2)
    var model = try makeModel()
    try model.put("first", row: 0)
    let before = try stage.render(try model.snapshot())
    #expect(!stage.renderer.needsDisplay)

    let device = stage.renderer.makeBuffer
    stage.renderer.makeBuffer = { _ in nil }
    try model.put("second", row: 0)
    let next = try model.snapshot()
    #expect(stage.renderer.draw(snapshot: next, into: stage.target) == nil)
    // Nothing was drawn, not even the clear colour, and the frame is owed.
    #expect(pixels(stage.target) == before.bytes)
    #expect(stage.renderer.needsDisplay)
    // It goes on failing for as long as the buffer does, and goes on being owed.
    #expect(stage.renderer.draw(into: stage.target) == nil)
    #expect(stage.renderer.needsDisplay)

    // With a buffer to be had, the frame owed is the current state, drawn whole.
    stage.renderer.makeBuffer = device
    let buffer = try #require(stage.renderer.draw(into: stage.target))
    buffer.waitUntilCompleted()
    #expect(!stage.renderer.needsDisplay)
    let fresh = try Stage(columns: 8, rows: 2)
    #expect(pixels(stage.target) == (try fresh.render(next)).bytes)
    #expect(pixels(stage.target) != before.bytes)
  }

  @Test func aFrameThatNeedsAGlyphTextureThatCannotBeMadeIsNotDrawnWithHolesInIt() throws {
    let stage = try Stage(columns: 8, rows: 2)
    // A frame with no glyphs in it needs no texture and is drawn.
    var model = try makeModel()
    let blank = try stage.render(try model.snapshot())
    #expect(stage.renderer.atlasPageCounts.coverage == 0)

    let device = stage.renderer.makeAtlasTexture
    stage.renderer.makeAtlasTexture = { _ in nil }
    try model.put("abcdefgh", row: 0)
    let text = try model.snapshot()
    #expect(stage.renderer.draw(snapshot: text, into: stage.target) == nil)
    #expect(pixels(stage.target) == blank.bytes)
    #expect(stage.renderer.needsDisplay)
    // The first glyph found there was no page; the other seven were not even rasterized.
    #expect(stage.renderer.glyphsRasterized == 1)
    // Each further attempt starts the atlas afresh and costs one glyph, not the frame's.
    #expect(stage.renderer.draw(into: stage.target) == nil)
    #expect(stage.renderer.needsDisplay)
    #expect(stage.renderer.glyphsRasterized == 2)

    // Once a texture can be made, every glyph is there: none was written off as blank.
    stage.renderer.makeAtlasTexture = device
    let buffer = try #require(stage.renderer.draw(into: stage.target))
    buffer.waitUntilCompleted()
    #expect(!stage.renderer.needsDisplay)
    let fresh = try Stage(columns: 8, rows: 2)
    #expect(pixels(stage.target) == (try fresh.render(text)).bytes)
    #expect(pixels(stage.target) != blank.bytes)
  }

  @Test func aTextureThatFailsPartWayThroughAFrameDoesNotLeaveEarlierGlyphsStale() throws {
    let stage = try Stage(columns: 8, rows: 2)
    let device = stage.renderer.makeAtlasTexture
    var allowed = 1
    stage.renderer.makeAtlasTexture = { descriptor in
      guard allowed > 0 else { return nil }
      allowed -= 1
      return device(descriptor)
    }
    var model = try makeModel()
    try model.put(["a", "\u{1F600}", ""], row: 0)
    let colour = try model.snapshot()
    // The letter's page is made; the emoji's colour page is refused.
    #expect(stage.renderer.draw(snapshot: colour, into: stage.target) == nil)
    #expect(stage.renderer.needsDisplay)

    stage.renderer.makeAtlasTexture = device
    let buffer = try #require(stage.renderer.draw(into: stage.target))
    buffer.waitUntilCompleted()
    let fresh = try Stage(columns: 8, rows: 2)
    #expect(pixels(stage.target) == (try fresh.render(colour)).bytes)
  }
}
