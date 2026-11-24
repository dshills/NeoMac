import CoreText
import CryptoKit
import Foundation
import NeoMacRender
import Testing

// REND-7: ligatures, tested with a font that has them. The font is a test fixture only:
// Fira Code, SIL Open Font License, with its licence beside it. It is registered for this
// process alone and is not part of the app.

private let fixtureFont: URL = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("Fixtures/Fonts/FiraCode-Regular.ttf")

/// Registers the fixture font, once.
private let isRegistered: Bool = {
  // With the registry to itself, like every other call that goes to it.
  FontSet.withRegistry { _ = CTFontManagerRegisterFontsForURL(fixtureFont as CFURL, .process, nil) }
  return true
}()

/// The fixture font's faces.
private var firaCode: FontSet? {
  isRegistered ? FontSet(family: "Fira Code", size: 13) : nil
}

@Test func theFixtureFontIsTheFileThatWasRecorded() throws {
  let data = try Data(contentsOf: fixtureFont)
  let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  #expect(digest == "5992ab9640e2df491b2f609467b1de60e8bc39b2c28db184342a0592d98f6117")
  let licence = try String(
    contentsOf: fixtureFont.deletingLastPathComponent().appendingPathComponent("OFL.txt"),
    encoding: .utf8)
  #expect(licence.contains("SIL Open Font License"))
}

@Suite(.enabled(if: metalDevice != nil, "no Metal device"))
struct LigatureRenderTests {
  /// Renders `text` in one row. `highlights` gives the highlight id of each cell; ids 1
  /// and 2 look the same, so only their being different can change the picture.
  private func render(
    _ text: String, highlights: [Int]? = nil, fonts: FontSet, ligatures: Bool
  ) throws -> Image {
    let stage = try Stage(columns: text.count + 2, rows: 1, fontSet: fonts)
    stage.renderer.ligatures = ligatures
    var model = Model()
    try model.resize(columns: text.count + 2, rows: 1)
    try model.define(1, ["foreground": 0x202020])
    try model.define(2, ["foreground": 0x202020])
    for (col, character) in text.enumerated() {
      try model.put(String(character), row: 0, col: col + 1, hl: highlights?[col] ?? 1)
    }
    return try stage.render(try model.snapshot())
  }

  @Test func aLigatureFormsAcrossCellsWithOneHighlight() throws {
    let fonts = try #require(firaCode, "the fixture font did not register")
    for sequence in ["!=", "->", "=>", "===", ">=", "<=", "www"] {
      let joined = try render(sequence, fonts: fonts, ligatures: true)
      let apart = try render(sequence, fonts: fonts, ligatures: false)
      #expect(joined != apart, "\(sequence) did not form a ligature")
    }
  }

  @Test func noLigatureFormsAcrossDifferentHighlightIds() throws {
    let fonts = try #require(firaCode, "the fixture font did not register")
    // The two cells look the same but carry different ids: they are drawn as two glyphs,
    // exactly as with ligatures off.
    let split = try render("!=", highlights: [1, 2], fonts: fonts, ligatures: true)
    let apart = try render("!=", highlights: [1, 2], fonts: fonts, ligatures: false)
    #expect(split == apart)
    #expect(split != (try render("!=", fonts: fonts, ligatures: true)))

    // Within a longer line the ligature forms only inside one highlight.
    let mixed = try render("a!=b", highlights: [1, 1, 2, 2], fonts: fonts, ligatures: true)
    #expect(
      mixed == (try render("a!=b", highlights: [1, 1, 2, 2], fonts: fonts, ligatures: false)))
  }

  @Test func withTheSettingOffNoLigatureForms() throws {
    let fonts = try #require(firaCode, "the fixture font did not register")
    // Off, the two characters together look like each drawn in its own cell.
    let off = try render("!=", fonts: fonts, ligatures: false)
    let separate = try render("!=", highlights: [1, 2], fonts: fonts, ligatures: false)
    #expect(off == separate)
  }

  @Test func aFontWithoutLigaturesLooksTheSameEitherWay() throws {
    for fonts in [FontSet.systemMonospaced(), try #require(FontSet(family: "Menlo", size: 13))] {
      for text in ["let x != y -> z === w", "The quick brown fox", "a  b   c", "fi fl ffi"] {
        let on = try render(text, fonts: fonts, ligatures: true)
        let off = try render(text, fonts: fonts, ligatures: false)
        #expect(on == off, "\(fonts.familyName): \(text)")
      }
    }
  }

  @Test func textInAFontWithLigaturesStaysOnTheCellGrid() throws {
    let fonts = try #require(firaCode, "the fixture font did not register")
    // Text with no ligature in it is the same shaped as a run or cell by cell: a long run
    // does not drift off the cells.
    let text = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    #expect(
      try render(text, fonts: fonts, ligatures: true)
        == (try render(text, fonts: fonts, ligatures: false)))
  }

  @Test func aRunThatNeedsAFallbackFontPartWayKeepsEveryGlyphInItsCell() throws {
    // Core Text splits such a run into several of its own runs, one per font. Glyph
    // positions are measured from the line, so the glyphs after the change of font are
    // still in their own cells: shaping as a run gives the same picture as cell by cell.
    for fonts in [FontSet.systemMonospaced(), try #require(firaCode)] {
      for text in ["ab\u{13A0}cd", "x\u{2603}y\u{13A0}\u{13A1}z", "\u{13A0}abc", "abc\u{13A0}"] {
        let asRun = try render(text, fonts: fonts, ligatures: true)
        let byCell = try render(text, fonts: fonts, ligatures: false)
        #expect(asRun == byCell, "\(fonts.familyName): \(text)")
        // And there is ink in every cell, including those after the fallback glyph.
        let stage = try Stage(columns: text.count + 2, rows: 1, fontSet: fonts)
        for col in 1...text.count {
          #expect(
            asRun.inkCount(x: stage.x(col), y: 0..<asRun.height, background: white) > 0,
            "\(fonts.familyName): \(text) cell \(col)")
        }
      }
    }
  }

  @Test func changingTheSettingRedrawsWhatIsOnScreen() throws {
    let fonts = try #require(firaCode, "the fixture font did not register")
    let stage = try Stage(columns: 6, rows: 1, fontSet: fonts)
    var model = Model()
    try model.resize(columns: 6, rows: 1)
    try model.put("a != b", row: 0)
    let snapshot = try model.snapshot()
    let on = try stage.render(snapshot)
    stage.renderer.ligatures = false
    #expect(stage.renderer.needsDisplay)
    let off = try stage.render(snapshot)
    #expect(on != off)
    stage.renderer.ligatures = true
    #expect(try stage.render(snapshot) == on)
  }
}
