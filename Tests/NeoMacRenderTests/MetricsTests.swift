import CoreText
import NeoMacRender
import Testing

@Test func theDefaultFontIsTheSystemMonospacedFontAtThirteenPoints() {
  let fonts = FontSet.systemMonospaced()
  #expect(fonts.size == 13)
  #expect(FontSet.defaultSize == 13)
  // The system font has every face.
  #expect(fonts.missingFaces.isEmpty)
  for face in FontFace.allCases {
    #expect(!fonts.needsSyntheticSlant(face))
    #expect(CTFontGetSize(fonts.font(face)) == 13)
  }
  #expect(CTFontGetSymbolicTraits(fonts.font(.bold)).contains(.traitBold))
  #expect(CTFontGetSymbolicTraits(fonts.font(.italic)).contains(.traitItalic))
  #expect(CTFontGetSymbolicTraits(fonts.font(.boldItalic)).contains([.traitBold, .traitItalic]))
  #expect(CTFontGetSymbolicTraits(fonts.font(.regular)).contains(.traitMonoSpace))
}

@Test func aFamilyWithoutBoldOrItalicFallsBack() throws {
  // Monaco ships with macOS and has only a regular face.
  let monaco = try #require(FontSet(family: "Monaco", size: 12))
  #expect(monaco.familyName == "Monaco")
  #expect(monaco.missingFaces == [.bold, .italic, .boldItalic])
  // Bold is drawn with the regular face; italic with the regular face, slanted (REND-5).
  #expect(CFEqual(monaco.font(.bold), monaco.font(.regular)))
  #expect(!monaco.needsSyntheticSlant(.bold))
  #expect(CFEqual(monaco.font(.italic), monaco.font(.regular)))
  #expect(monaco.needsSyntheticSlant(.italic))
  #expect(monaco.needsSyntheticSlant(.boldItalic))
  #expect(!monaco.needsSyntheticSlant(.regular))

  // Menlo has all four.
  let menlo = try #require(FontSet(family: "Menlo", size: 12))
  #expect(menlo.missingFaces.isEmpty)
  #expect(FontSet(family: "menlo", size: 12) != nil)
}

@Test func aFamilyThatIsNotInstalledIsNotFound() {
  #expect(FontSet(family: "No Such Font Family 12345", size: 12) == nil)
}

@Test func changingTheSizeKeepsTheFamilyAndItsFaces() throws {
  let larger = FontSet.systemMonospaced().withSize(20)
  #expect(larger.size == 20)
  #expect(larger.missingFaces.isEmpty)
  #expect(CTFontGetSymbolicTraits(larger.font(.bold)).contains(.traitBold))
  let monaco = try #require(FontSet(family: "Monaco", size: 12)).withSize(9)
  #expect(monaco.size == 9)
  #expect(monaco.missingFaces == [.bold, .italic, .boldItalic])
}

@Test func cellsAreWholePixelsAtEverySizeScaleAndLinespace() {
  for scale in [1.0, 2.0] as [CGFloat] {
    for size in stride(from: 6.0, through: 72.0, by: 0.5) {
      let fonts = FontSet.systemMonospaced(size: size)
      let font = fonts.font(.regular)
      let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
      var previousHeight = 0
      for linespace in [0, 0.5, 3] as [CGFloat] {
        let metrics = CellMetrics(fontSet: fonts, linespace: linespace, scale: scale)
        #expect(metrics.cellWidth >= 1)
        // Exactly the rounded-up sum, in pixels (REND-2, FONT-5).
        #expect(metrics.cellHeight == Int(((natural + linespace) * scale).rounded(.up)))
        #expect(metrics.cellHeight >= previousHeight)
        previousHeight = metrics.cellHeight
        #expect(metrics.baseline > 0 && metrics.baseline <= metrics.cellHeight)
        #expect(metrics.lineThickness >= 1)
        #expect(metrics.underlineTop >= metrics.baseline)
        #expect(metrics.underlineTop + metrics.lineThickness <= metrics.cellHeight)
        #expect(metrics.strikethroughTop >= 0 && metrics.strikethroughTop < metrics.baseline)
      }
    }
  }
}

@Test func theCellWidthIsTheRoundedAdvanceOfM() {
  let fonts = FontSet.systemMonospaced(size: 13)
  var character: UniChar = 0x4d
  var glyph: CGGlyph = 0
  CTFontGetGlyphsForCharacters(fonts.font(.regular), &character, &glyph, 1)
  let advance = CTFontGetAdvancesForGlyphs(fonts.font(.regular), .horizontal, &glyph, nil, 1)
  #expect(CellMetrics(fontSet: fonts, scale: 1).cellWidth == Int(advance.rounded()))
  #expect(CellMetrics(fontSet: fonts, scale: 2).cellWidth == Int((advance * 2).rounded()))
  // A font too small for one pixel still gets a cell.
  #expect(CellMetrics(fontSet: FontSet.systemMonospaced(size: 0.5), scale: 1).cellWidth == 1)
}

@Test func aNegativeLinespaceCountsAsZero() {
  let fonts = FontSet.systemMonospaced()
  #expect(
    CellMetrics(fontSet: fonts, linespace: -5, scale: 2)
      == CellMetrics(fontSet: fonts, linespace: 0, scale: 2))
  #expect(
    CellMetrics(fontSet: fonts, linespace: 3, scale: 2).cellHeight
      > CellMetrics(fontSet: fonts, linespace: 0, scale: 2).cellHeight)
}

@Test func charactersBeingComposedTakeTheCellsNeovimWillGiveThem() {
  for character in "aé1 -~Ωж" {
    #expect(MarkedText.cellWidth(of: character) == 1, "\(character)")
  }
  for character in "한글日本語あア中文，！😀👍🇯🇵" {
    #expect(MarkedText.cellWidth(of: character) == 2, "\(character)")
  }
  // A text-presentation symbol is narrow until the emoji variation selector follows it.
  #expect(MarkedText.cellWidth(of: "\u{2764}") == 1)
  #expect(MarkedText.cellWidth(of: "\u{2764}\u{fe0f}") == 2)
  // A base letter with combining marks is one cell.
  #expect(MarkedText.cellWidth(of: "e\u{0301}") == 1)
}
