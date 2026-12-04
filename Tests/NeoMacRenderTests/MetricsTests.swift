import CoreText
import Testing

@testable import NeoMacRender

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

@Test func boldItalicInAFamilyWithoutThatFaceUsesTheBoldFaceSlantedBeforeTheItalicFace() {
  // REND-5. With a bold face, that face slanted: weight and slope both show.
  #expect(FontFace.boldItalicStandIn(hasBold: true, hasItalic: true) == (.bold, true))
  #expect(FontFace.boldItalicStandIn(hasBold: true, hasItalic: false) == (.bold, true))
  // With only an italic face, that face as it is: bold is not synthesized.
  #expect(FontFace.boldItalicStandIn(hasBold: false, hasItalic: true) == (.italic, false))
  // With neither, the regular face slanted, as for italic.
  #expect(FontFace.boldItalicStandIn(hasBold: false, hasItalic: false) == (.regular, true))
}

// PT Mono ships with macOS in two faces, regular and bold. Where it is not installed the
// test is skipped and says so; the rule itself is checked above.
@Test(.enabled(if: FontSet(family: "PT Mono", size: 12) != nil, "PT Mono is not installed"))
func aFamilyWithBoldAndNoItalicDrawsBoldItalicWithItsBoldFaceSlanted() throws {
  let mono = try #require(FontSet(family: "PT Mono", size: 12))
  try #require(mono.missingFaces == [.italic, .boldItalic])
  #expect(CTFontGetSymbolicTraits(mono.font(.bold)).contains(.traitBold))
  #expect(CFEqual(mono.font(.boldItalic), mono.font(.bold)))
  #expect(mono.needsSyntheticSlant(.boldItalic))
  #expect(CFEqual(mono.font(.italic), mono.font(.regular)))
  #expect(mono.needsSyntheticSlant(.italic))
  #expect(!mono.needsSyntheticSlant(.bold))
  // Asked for in italic as a whole (FONT-2), every face is slanted and bold stays bold.
  let slanted = mono.emphasized(bold: false, italic: true)
  #expect(CFEqual(slanted.font(.bold), mono.font(.bold)))
  #expect(slanted.needsSyntheticSlant(.bold) && slanted.needsSyntheticSlant(.regular))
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

// MARK: - Font selection (FONT-2 to FONT-5)

@Test func theSettingsFontIsUsedUntilGuifontOverridesIt() {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.fontSet.familyName == FontSet.systemMonospaced().familyName)
  #expect(selection.size == 13)

  #expect(selection.setGuifont("Menlo:h16") == .changed)
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 16)
  // The same value again changes nothing.
  #expect(selection.setGuifont("Menlo:h16") == .unchanged)
  // An entry with no size takes the Settings size.
  #expect(selection.setGuifont("Monaco") == .changed)
  #expect(selection.fontSet.familyName == "Monaco")
  #expect(selection.fontSet.size == 13)
  // Emptying guifont gives the Settings font back.
  #expect(selection.setGuifont("") == .changed)
  #expect(selection.fontSet.familyName == FontSet.systemMonospaced().familyName)
}

@Test func theFirstInstalledEntryOfGuifontIsUsed() {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.setGuifont("No_Such_Font:h20,Menlo:h15,Monaco:h9") == .changed)
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 15)
  #expect(FontSelection.isInstalled("Menlo"))
  #expect(FontSelection.isInstalled("menlo"))
  #expect(!FontSelection.isInstalled("No Such Font"))
}

@Test func whenNoEntryIsInstalledTheFontInUseIsKeptAndAMessageIsGiven() {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  _ = selection.setGuifont("Menlo:h16")
  let outcome = selection.setGuifont("NoSuchFont:h14,Another_Missing")
  guard case .unavailable(let message) = outcome else {
    Issue.record("expected the fonts to be reported as unavailable, got \(outcome)")
    return
  }
  #expect(message.contains("NoSuchFont"))
  #expect(message.contains("Another Missing"))
  // Still Menlo at 16.
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 16)
  // A malformed entry is unavailable too.
  #expect(selection.setGuifont("Menlo:hbig") != .changed)
  #expect(selection.fontSet.size == 16)
}

@Test func anOverrideWithNoSizeFollowsTheSettingsSizeAndOneWithASizeDoesNot() {
  // FONT-2: an override is worked out again when the Settings font or size changes.
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.setGuifont("Menlo") == .changed)
  #expect(selection.fontSet.size == 13)
  #expect(selection.setSettings(family: "Monaco", size: 16) == .changed)
  // The size follows; the family stays the override's.
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 16)

  #expect(selection.setGuifont("Menlo:h11:b") == .changed)
  #expect(selection.setSettings(family: "Monaco", size: 20) == .unchanged)
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 11)

  // With the override gone, the Settings font as it now is.
  #expect(selection.setGuifont("") == .changed)
  #expect(selection.fontSet.familyName == "Monaco")
  #expect(selection.fontSet.size == 20)
}

@Test func anUnavailableGuifontNeitherBeginsNorEndsAnOverride() {
  // FONT-3, with no override in force: the Settings font goes on applying.
  var plain = FontSelection(settingsFamily: "", settingsSize: 13)
  guard case .unavailable = plain.setGuifont("NoSuchFont:h30") else {
    Issue.record("expected the font to be reported as unavailable")
    return
  }
  #expect(plain.fontSet.size == 13)
  #expect(plain.setSettings(family: "Menlo", size: 15) == .changed)
  #expect(plain.fontSet.familyName == "Menlo")
  #expect(plain.fontSet.size == 15)

  // With an override in force: it stays, and still follows the Settings size.
  var overridden = FontSelection(settingsFamily: "", settingsSize: 13)
  _ = overridden.setGuifont("Monaco")
  guard case .unavailable = overridden.setGuifont("NoSuchFont:h30") else {
    Issue.record("expected the font to be reported as unavailable")
    return
  }
  #expect(overridden.fontSet.familyName == "Monaco")
  #expect(overridden.setSettings(family: "Menlo", size: 15) == .changed)
  #expect(overridden.fontSet.familyName == "Monaco")
  #expect(overridden.fontSet.size == 15)
  // A new window starts with no linespace.
  #expect(overridden.linespace == 0)
}

@Test func guifontCanAskForBoldOrItalic() throws {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.setGuifont("Menlo:h13:b") == .changed)
  #expect(CTFontGetSymbolicTraits(selection.fontSet.font(.regular)).contains(.traitBold))
  #expect(selection.setGuifont("Menlo:h13:i") == .changed)
  let traits = CTFontGetSymbolicTraits(selection.fontSet.font(.regular))
  #expect(traits.contains(.traitItalic) && !traits.contains(.traitBold))
  #expect(
    CTFontGetSymbolicTraits(selection.fontSet.font(.bold)).contains([.traitBold, .traitItalic]))
}

@Test func guifontFlagsAddToWhatAHighlightAsksForAndNeverTakeAway() throws {
  // FONT-2. Menlo has all four faces.
  func traits(_ selection: FontSelection, _ face: FontFace) -> CTFontSymbolicTraits {
    CTFontGetSymbolicTraits(selection.fontSet.font(face)).intersection([.traitBold, .traitItalic])
  }
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  _ = selection.setGuifont("Menlo:h13:b")
  #expect(traits(selection, .regular) == .traitBold)
  #expect(traits(selection, .bold) == .traitBold)
  #expect(traits(selection, .italic) == [.traitBold, .traitItalic])
  #expect(traits(selection, .boldItalic) == [.traitBold, .traitItalic])

  _ = selection.setGuifont("Menlo:h13:i")
  #expect(traits(selection, .regular) == .traitItalic)
  #expect(traits(selection, .bold) == [.traitBold, .traitItalic])
  #expect(traits(selection, .italic) == .traitItalic)

  _ = selection.setGuifont("Menlo:h13:i:b")
  for face in FontFace.allCases {
    #expect(traits(selection, face) == [.traitBold, .traitItalic])
  }

  // The cell is measured from the face that draws a cell with neither attribute, which
  // under :b is the bold face (REND-2).
  _ = selection.setGuifont("Menlo:h13:b")
  let bold = try #require(FontSet(family: "Menlo", size: 13)).font(.bold)
  var character: UniChar = 0x4d
  var glyph: CGGlyph = 0
  CTFontGetGlyphsForCharacters(bold, &character, &glyph, 1)
  let advance = CTFontGetAdvancesForGlyphs(bold, .horizontal, &glyph, nil, 1)
  #expect(
    CellMetrics(fontSet: selection.fontSet, scale: 2).cellWidth == Int((advance * 2).rounded()))

  // With the flags gone, the faces are the highlight's own again.
  _ = selection.setGuifont("Menlo:h13")
  #expect(traits(selection, .regular).isEmpty)
  #expect(traits(selection, .bold) == .traitBold)
}

@Test func biggerAndSmallerChangeTheSizeForTheWindowWithinTheRange() {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.adjustSize(by: 1) == .changed)
  #expect(selection.size == 14)
  #expect(selection.fontSet.size == 14)
  #expect(selection.adjustSize(by: -1) == .changed)
  #expect(selection.adjustSize(by: -1) == .changed)
  #expect(selection.size == 12)
  #expect(selection.resetSize() == .changed)
  #expect(selection.size == 13)
  #expect(selection.resetSize() == .unchanged)

  // The range is 6 to 72.
  for _ in 0..<100 { _ = selection.adjustSize(by: 1) }
  #expect(selection.size == 72)
  #expect(selection.adjustSize(by: 1) == .unchanged)
  for _ in 0..<100 { _ = selection.adjustSize(by: -1) }
  #expect(selection.size == 6)
  // From the limit, one step the other way is one point, not a jump.
  #expect(selection.adjustSize(by: 1) == .changed)
  #expect(selection.size == 7)

  // Actual Size restores the size guifont gives, when there is one.
  _ = selection.setGuifont("Menlo:h20")
  #expect(selection.resetSize() == .changed)
  #expect(selection.size == 20)
  _ = selection.adjustSize(by: 1)
  #expect(selection.size == 21)
}

@Test func theSizeAdjustmentStaysWhenTheSizeItIsAddedToChanges() {
  // FONT-4: two points bigger at 13 is 15, and 18 once the Settings size is 16.
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  _ = selection.adjustSize(by: 1)
  _ = selection.adjustSize(by: 1)
  #expect(selection.size == 15)
  #expect(selection.setSettings(family: "", size: 16) == .changed)
  #expect(selection.size == 18)
  #expect(selection.fontSet.size == 18)

  // guifont beginning to override, changing its size and ceasing to override.
  _ = selection.setGuifont("Menlo:h20")
  #expect(selection.size == 22)
  _ = selection.setGuifont("Menlo:h10")
  #expect(selection.size == 12)
  _ = selection.setGuifont("")
  #expect(selection.size == 18)

  // The sum is clamped, and the adjustment is still there when the sum is back in range.
  _ = selection.setGuifont("Menlo:h71")
  #expect(selection.size == 72)
  _ = selection.setGuifont("")
  #expect(selection.size == 18)
  // Smaller from a clamped size is one point down from the size in use.
  _ = selection.setGuifont("Menlo:h71")
  #expect(selection.adjustSize(by: -1) == .changed)
  #expect(selection.size == 71)
  _ = selection.setGuifont("")
  #expect(selection.size == 16)

  // Actual Size ends the adjustment for sizes given later too.
  _ = selection.adjustSize(by: -1)
  #expect(selection.size == 15)
  _ = selection.resetSize()
  #expect(selection.size == 16)
  _ = selection.setSettings(family: "", size: 11)
  #expect(selection.size == 11)
}

@Test func aStepThatMeetsALimitIsNoLongerThanTheLimitAllows() {
  // FONT-4: from 71.5 pt Bigger gives 72 pt, and the adjustment is the half point taken.
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  _ = selection.setGuifont("Menlo:h71.5")
  #expect(selection.adjustSize(by: 1) == .changed)
  #expect(selection.size == 72)
  _ = selection.setGuifont("Menlo:h60")
  #expect(selection.size == 60.5)
  // And from 6.5 pt Smaller gives 6 pt, half a point down.
  _ = selection.resetSize()
  _ = selection.setGuifont("Menlo:h6.5")
  #expect(selection.adjustSize(by: -1) == .changed)
  #expect(selection.size == 6)
  _ = selection.setGuifont("Menlo:h20")
  #expect(selection.size == 19.5)
  // A step back from the limit is a whole point, not the half taken to reach it.
  _ = selection.resetSize()
  _ = selection.setGuifont("Menlo:h71.5")
  _ = selection.adjustSize(by: 1)
  #expect(selection.adjustSize(by: -1) == .changed)
  #expect(selection.size == 71)
}

@Test func atTheLimitAStepTowardsItLeavesTheAdjustmentAsItIs() {
  // FONT-4: "at the limit the item does nothing". Three points bigger at 13 pt is 16 pt.
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  for _ in 0..<3 { _ = selection.adjustSize(by: 1) }
  // guifont takes the sum past the limit: 71 + 3 is shown as 72.
  _ = selection.setGuifont("Menlo:h71")
  #expect(selection.size == 72)
  // Bigger changes nothing, the adjustment included: it is 3 again when guifont ends.
  #expect(selection.adjustSize(by: 1) == .unchanged)
  #expect(selection.adjustSize(by: 1) == .unchanged)
  #expect(selection.size == 72)
  _ = selection.setGuifont("")
  #expect(selection.size == 16)

  // The same at the lower limit.
  _ = selection.resetSize()
  for _ in 0..<3 { _ = selection.adjustSize(by: -1) }
  _ = selection.setGuifont("Menlo:h7")
  #expect(selection.size == 6)
  #expect(selection.adjustSize(by: -1) == .unchanged)
  _ = selection.setGuifont("")
  #expect(selection.size == 10)

  // A step away from the limit is one point from the size in use, and what the sum had
  // beyond the limit is gone with it.
  _ = selection.setGuifont("Menlo:h7")
  #expect(selection.adjustSize(by: 1) == .changed)
  #expect(selection.size == 7)
  _ = selection.setGuifont("")
  #expect(selection.size == 13)
}

@Test func linespaceBelowZeroCountsAsZero() {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.setLinespace(-3) == .unchanged)
  #expect(selection.linespace == 0)
  #expect(selection.setLinespace(2.5) == .changed)
  #expect(selection.linespace == 2.5)
  #expect(selection.setLinespace(2.5) == .unchanged)
  #expect(selection.setLinespace(-1) == .changed)
  #expect(selection.linespace == 0)
}

@Test func aChangeToTheSettingsFontAppliesUnlessGuifontOverridesIt() {
  var selection = FontSelection(settingsFamily: "", settingsSize: 13)
  #expect(selection.setSettings(family: "Menlo", size: 15) == .changed)
  #expect(selection.fontSet.familyName == "Menlo")
  #expect(selection.fontSet.size == 15)
  _ = selection.setGuifont("Monaco:h11")
  #expect(selection.setSettings(family: "Menlo", size: 18) == .unchanged)
  #expect(selection.fontSet.familyName == "Monaco")
  // A family that is not installed falls back to the system font.
  _ = selection.setGuifont("")
  _ = selection.setSettings(family: "No Such Font", size: 12)
  #expect(selection.fontSet.familyName == FontSet.systemMonospaced().familyName)
}

// MARK: REND-9: how thick a vertical or horizontal cursor is

@Test func aCursorsThicknessIsToTheNearestPixelWithHalfAPixelRoundedUp() {
  // Exactly half a pixel goes up, whatever the cell size: 4.5, 3.5, 0.5, 12.5.
  #expect(GridRenderer.cursorThickness(cell: 18, percentage: 25) == 5)
  #expect(GridRenderer.cursorThickness(cell: 10, percentage: 35) == 4)
  #expect(GridRenderer.cursorThickness(cell: 2, percentage: 25) == 1)
  #expect(GridRenderer.cursorThickness(cell: 25, percentage: 50) == 13)
  #expect(GridRenderer.cursorThickness(cell: 30, percentage: 15) == 5)
  // Either side of half goes to the nearer pixel.
  #expect(GridRenderer.cursorThickness(cell: 17, percentage: 25) == 4)  // 4.25
  #expect(GridRenderer.cursorThickness(cell: 19, percentage: 25) == 5)  // 4.75
  #expect(GridRenderer.cursorThickness(cell: 36, percentage: 20) == 7)  // 7.2
  // Never less than a pixel, and never more than the cell.
  #expect(GridRenderer.cursorThickness(cell: 9, percentage: 1) == 1)
  #expect(GridRenderer.cursorThickness(cell: 1, percentage: 1) == 1)
  #expect(GridRenderer.cursorThickness(cell: 9, percentage: 100) == 9)
  // RPC-9: a percentage below 1 counts as 1 and one above 100 as 100.
  #expect(GridRenderer.cursorThickness(cell: 9, percentage: 0) == 1)
  #expect(GridRenderer.cursorThickness(cell: 200, percentage: -40) == 2)
  #expect(GridRenderer.cursorThickness(cell: 9, percentage: 250) == 9)
  // Every percentage of every likely cell size agrees with the rule stated in fractions.
  for cell in 1...80 {
    for percentage in 1...100 {
      let twice = cell * percentage * 2  // twice the thickness, in hundredths of a pixel
      let expected = max(1, (twice + 100) / 200)
      #expect(GridRenderer.cursorThickness(cell: cell, percentage: percentage) == expected)
      #expect(expected * 200 > twice - 100 && expected * 200 <= twice + 100 || expected == 1)
    }
  }
}
