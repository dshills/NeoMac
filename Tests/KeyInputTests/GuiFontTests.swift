import Foundation
import KeyInput
import Testing

// FONT-2: `guifont` is a comma-separated list of `Name[:hSIZE][:b][:i]`.

@Test func aSingleEntryWithEveryPart() {
  #expect(GuiFont.parse("Menlo") == [GuiFontEntry(name: "Menlo")])
  #expect(GuiFont.parse("Menlo:h14") == [GuiFontEntry(name: "Menlo", size: 14)])
  #expect(GuiFont.parse("Menlo:h13.5") == [GuiFontEntry(name: "Menlo", size: 13.5)])
  #expect(GuiFont.parse("Menlo:b") == [GuiFontEntry(name: "Menlo", bold: true)])
  #expect(GuiFont.parse("Menlo:i") == [GuiFontEntry(name: "Menlo", italic: true)])
  #expect(
    GuiFont.parse("Menlo:h12:b:i") == [
      GuiFontEntry(name: "Menlo", size: 12, bold: true, italic: true)
    ])
  // The parts after the name come in any order.
  #expect(
    GuiFont.parse("Menlo:i:h12:b") == [
      GuiFontEntry(name: "Menlo", size: 12, bold: true, italic: true)
    ])
}

@Test func underscoresInANameStandForSpaces() {
  #expect(GuiFont.parse("Fira_Code:h14") == [GuiFontEntry(name: "Fira Code", size: 14)])
  #expect(GuiFont.parse("JetBrains_Mono_NL") == [GuiFontEntry(name: "JetBrains Mono NL")])
  // A name written with spaces is taken as it is.
  #expect(GuiFont.parse("SF Mono:h13") == [GuiFontEntry(name: "SF Mono", size: 13)])
}

@Test func severalEntriesAreKeptInOrder() {
  #expect(
    GuiFont.parse("Fira_Code:h14,Menlo:h13, Monaco") == [
      GuiFontEntry(name: "Fira Code", size: 14), GuiFontEntry(name: "Menlo", size: 13),
      GuiFontEntry(name: "Monaco"),
    ])
}

@Test func anEmptyValueHasNoEntries() {
  #expect(GuiFont.parse("").isEmpty)
  #expect(GuiFont.parse("   ").isEmpty)
}

@Test func aSizeOutsideTheRangeIsClamped() {
  #expect(GuiFont.parse("Menlo:h2") == [GuiFontEntry(name: "Menlo", size: 6)])
  #expect(GuiFont.parse("Menlo:h5.99") == [GuiFontEntry(name: "Menlo", size: 6)])
  #expect(GuiFont.parse("Menlo:h6") == [GuiFontEntry(name: "Menlo", size: 6)])
  #expect(GuiFont.parse("Menlo:h72") == [GuiFontEntry(name: "Menlo", size: 72)])
  #expect(GuiFont.parse("Menlo:h200") == [GuiFontEntry(name: "Menlo", size: 72)])
  #expect(GuiFont.parse("Menlo:h0") == [GuiFontEntry(name: "Menlo", size: 6)])
}

@Test func aSizeIsDigitsWithAtMostOnePointBetweenThem() {
  // Leading zeros and any number of digits are allowed; the value is then clamped.
  #expect(GuiFont.parse("Menlo:h012") == [GuiFontEntry(name: "Menlo", size: 12)])
  #expect(GuiFont.parse("Menlo:h0012.50") == [GuiFontEntry(name: "Menlo", size: 12.5)])
  #expect(GuiFont.parse("Menlo:h0.0") == [GuiFontEntry(name: "Menlo", size: 6)])
  #expect(GuiFont.parse("Menlo:h13.999") == [GuiFontEntry(name: "Menlo", size: 13.999)])
  let many = String(repeating: "9", count: 400)
  #expect(GuiFont.parse("Menlo:h\(many)") == [GuiFontEntry(name: "Menlo", size: 72)])
  #expect(GuiFont.parse("Menlo:h\(many).\(many)") == [GuiFontEntry(name: "Menlo", size: 72)])
  #expect(GuiFont.parse("Menlo:h0.\(many)") == [GuiFontEntry(name: "Menlo", size: 6)])
  // Spaces around an entry are dropped; one inside it belongs to the name.
  #expect(GuiFont.parse("  Menlo:h12  ") == [GuiFontEntry(name: "Menlo", size: 12)])
  #expect(GuiFont.parse("Menlo :h12") == [GuiFontEntry(name: "Menlo ", size: 12)])
}

@Test func anEntryThatDoesNotMatchTheFormIsNotValid() {
  let malformed = [
    ":h14",  // no name
    "Menlo:h",  // no size after h
    "Menlo:hbig",  // size is not a number
    "Menlo:h12pt",
    "Menlo:h-3",  // a sign is not part of a decimal number
    "Menlo:h1e2",
    "Menlo:h12.",
    "Menlo:h.5",
    "Menlo:h1.2.3",
    "Menlo:h+12",
    "Menlo:h 12",  // a space is not part of a size
    "Menlo:h１２",  // digits other than 0 to 9
    "Menlo:h12٫5",  // a decimal mark other than the full stop
    "Menlo:h0x10",
    "Menlo:hinf",
    "Menlo:H12",  // the letters are lower case only
    "Menlo:h12: b",
    "Menlo:w10",  // a field that is none of h, b, i
    "Menlo:14",
    "Menlo:",
    "Menlo::b",
    "Menlo:B",
  ]
  for text in malformed {
    let entries = GuiFont.parse(text)
    #expect(entries.count == 1, "\(text)")
    #expect(entries.first?.isValid == false, "\(text)")
    // Its text is kept, to name it in the message.
    #expect(entries.first?.name == text, "\(text)")
  }
  // An empty entry between commas is one too.
  let withGap = GuiFont.parse("Menlo,,Monaco")
  #expect(withGap.map(\.isValid) == [true, false, true])
  #expect(GuiFont.parse(",").map(\.isValid) == [false, false])
}

@Test func theFirstInstalledFamilyIsChosen() {
  let installed: Set = ["Menlo", "Monaco"]
  let entries = GuiFont.parse("Fira_Code:h14,Menlo:h15:b,Monaco")
  #expect(
    GuiFont.choose(from: entries, defaultSize: 13, isInstalled: installed.contains)
      == .success(GuiFontChoice(family: "Menlo", size: 15, bold: true, italic: false)))
  // An entry with no size takes the Settings size.
  #expect(
    GuiFont.choose(
      from: GuiFont.parse("Monaco"), defaultSize: 11.5, isInstalled: installed.contains)
      == .success(GuiFontChoice(family: "Monaco", size: 11.5, bold: false, italic: false)))
}

@Test func whenNoEntryIsInstalledTheNamesAreReported() {
  let entries = GuiFont.parse("NoSuchFont:h14,Other_Font,Menlo:hbig")
  let result = GuiFont.choose(from: entries, defaultSize: 13) { _ in false }
  let expected = GuiFont.UnavailableFonts(names: ["NoSuchFont", "Other Font", "Menlo:hbig"])
  #expect(result == .failure(expected))
  #expect(expected.message.contains("NoSuchFont"))
  #expect(expected.message.contains("Other Font"))
  // A malformed entry is unavailable even if its family is installed.
  #expect(
    GuiFont.choose(from: GuiFont.parse("Menlo:hbig"), defaultSize: 13) { _ in true }
      == .failure(GuiFont.UnavailableFonts(names: ["Menlo:hbig"])))
}

// REND-16

@Test func onlyWebAndMailLinksMayBeOpened() {
  #expect(ClickableURL.permittedScheme(of: "https://example.com/a?b=c") == "https")
  #expect(ClickableURL.permittedScheme(of: "http://example.com") == "http")
  #expect(ClickableURL.permittedScheme(of: "mailto:someone@example.com") == "mailto")
  #expect(ClickableURL.permittedScheme(of: "HTTPS://EXAMPLE.COM") == "https")
  #expect(ClickableURL.permittedScheme(of: "MailTo:someone@example.com") == "mailto")
  for other in [
    "file:///etc/passwd", "ftp://example.com", "javascript:alert(1)", "x-apple.systempreferences:",
    "tel:5551234", "example.com", "", ":http", "ssh://host", "httpsx://example.com",
  ] {
    #expect(ClickableURL.permittedScheme(of: other) == nil, "\(other)")
  }
}

@Test func aCommandClickOpensAWebOrMailLinkAndLeavesEveryOtherCellToNeovim() {
  #expect(
    ClickableURL.click(on: "https://example.com/a?b=c")
      == .open(URL(string: "https://example.com/a?b=c")!))
  #expect(
    ClickableURL.click(on: "MailTo:someone@example.com")
      == .open(URL(string: "MailTo:someone@example.com")!))
  // No URL, or a scheme that is not opened: an ordinary click.
  #expect(ClickableURL.click(on: nil) == .sendToNeovim)
  #expect(ClickableURL.click(on: "") == .sendToNeovim)
  #expect(ClickableURL.click(on: "file:///etc/passwd") == .sendToNeovim)
  #expect(ClickableURL.click(on: "example.com") == .sendToNeovim)
}

@Test func aLinkThatIsNotAValidURLIsNotOpenedAndIsNotNeovimsClickEither() {
  for text in ["https://ex ample.com", "http://exa mple.com/a b", "https://[::1", "https://%"] {
    #expect(ClickableURL.click(on: text) == .cannotOpen, "\(text)")
  }
  // The same text under a scheme that is never opened is an ordinary click.
  #expect(ClickableURL.click(on: "ftp://ex ample.com") == .sendToNeovim)
}

@Test func theFieldsAfterTheNameMayComeInAnyOrder() {
  // FONT-2: flags before the size, a flag twice, a size twice (the last one counts).
  let expected = GuiFontEntry(name: "Menlo", size: 12, bold: true, italic: true)
  for text in ["Menlo:h12:b:i", "Menlo:i:b:h12", "Menlo:b:h12:i:b", "Menlo:h9:i:b:h12"] {
    #expect(GuiFont.parse(text) == [expected], "\(text)")
  }
  #expect(GuiFont.parse("Menlo:i") == [GuiFontEntry(name: "Menlo", italic: true)])
}
