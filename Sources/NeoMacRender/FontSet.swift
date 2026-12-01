import AppKit
import CoreText

/// The four faces text can be drawn in.
public enum FontFace: Int, Sendable, CaseIterable {
  case regular, bold, italic, boldItalic

  public init(bold: Bool, italic: Bool) {
    switch (bold, italic) {
    case (false, false): self = .regular
    case (true, false): self = .bold
    case (false, true): self = .italic
    case (true, true): self = .boldItalic
    }
  }

  var isBold: Bool { self == .bold || self == .boldItalic }
  var isItalic: Bool { self == .italic || self == .boldItalic }

  /// What bold italic text is drawn with in a family that has no bold italic face
  /// (SPEC.md REND-5): the bold face with a synthetic slant when the family has one, so
  /// that both the weight and the slope show; otherwise the italic face as it is; and
  /// with neither, the regular face with a synthetic slant.
  static func boldItalicStandIn(hasBold: Bool, hasItalic: Bool) -> (face: FontFace, slanted: Bool) {
    if hasBold { return (.bold, true) }
    if hasItalic { return (.italic, false) }
    return (.regular, true)
  }
}

/// The fonts for one family at one size: a font for each face, and a record of which faces
/// the family does not have.
///
/// When the family has no bold face, bold text uses the regular face. When it has no italic
/// face, italic text uses the upright face drawn with a synthetic slant (SPEC.md REND-5).
public struct FontSet {
  /// The default size, in points (SPEC.md FONT-1).
  public static let defaultSize: CGFloat = 13

  public let familyName: String
  /// The size in points.
  public let size: CGFloat
  /// Faces the family lacks, for which another face stands in.
  public let missingFaces: Set<FontFace>

  private let fonts: [CTFont]
  private let slanted: [Bool]

  /// Held while Core Text is asked to find or derive a font, and while it shapes text,
  /// which finds a fallback font when the face lacks a glyph. Those calls go to the
  /// system's font registry and wait for its answer; several at once from one process
  /// have been seen to leave every one of them waiting for good (the test suite, which
  /// creates fonts on many threads, hung this way about one run in ten). One at a time
  /// costs the app nothing: it only ever asks from the main thread.
  private static let registryLock = NSRecursiveLock()

  /// Runs `body` with the font registry to itself. For callers that make registry calls
  /// of their own, such as registering a font file.
  public static func withRegistry<Result>(_ body: () throws -> Result) rethrows -> Result {
    registryLock.lock()
    defer { registryLock.unlock() }
    return try body()
  }

  /// The system monospaced font (SPEC.md FONT-1).
  public static func systemMonospaced(size: CGFloat = defaultSize) -> FontSet {
    withRegistry {
      FontSet(
        regular: NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont,
        bold: NSFont.monospacedSystemFont(ofSize: size, weight: .bold) as CTFont)
    }
  }

  /// The fonts of an installed family. Returns nil when no family of that name is installed.
  public init?(family: String, size: CGFloat) {
    Self.registryLock.lock()
    defer { Self.registryLock.unlock() }
    let attributes = [kCTFontFamilyNameAttribute: family] as CFDictionary
    let descriptor = CTFontDescriptorCreateWithAttributes(attributes)
    let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
    // Core Text substitutes another font for a family it does not have.
    let found = CTFontCopyFamilyName(font) as String
    guard found.caseInsensitiveCompare(family) == .orderedSame else { return nil }
    self.init(regular: font, bold: nil)
  }

  /// Builds the set from a regular face, deriving the others from it. `bold` supplies the
  /// bold face for a font whose family Core Text cannot search by trait.
  private init(regular: CTFont, bold explicitBold: CTFont?) {
    Self.registryLock.lock()
    defer { Self.registryLock.unlock() }
    func variant(of font: CTFont, _ traits: CTFontSymbolicTraits) -> CTFont? {
      guard let copy = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits),
        CTFontGetSymbolicTraits(copy).isSuperset(of: traits)
      else { return nil }
      return copy
    }

    let bold = explicitBold ?? variant(of: regular, .traitBold)
    let italic = variant(of: regular, .traitItalic)
    let boldItalic = bold.flatMap { variant(of: $0, .traitItalic) }

    var missing: Set<FontFace> = []
    if bold == nil { missing.insert(.bold) }
    if italic == nil { missing.insert(.italic) }
    if boldItalic == nil { missing.insert(.boldItalic) }

    familyName = CTFontCopyFamilyName(regular) as String
    size = CTFontGetSize(regular)
    missingFaces = missing
    var all = [regular, bold ?? regular, italic ?? regular]
    var slants = [false, false, italic == nil]
    if let boldItalic {
      all.append(boldItalic)
      slants.append(false)
    } else {
      let standIn = FontFace.boldItalicStandIn(hasBold: bold != nil, hasItalic: italic != nil)
      all.append(all[standIn.face.rawValue])
      slants.append(standIn.slanted)
    }
    fonts = all
    slanted = slants
  }

  /// The font to draw `face` with, at the set's size in points.
  public func font(_ face: FontFace) -> CTFont {
    fonts[face.rawValue]
  }

  /// Whether `face` must be drawn with a synthetic slant because the family has no italic.
  public func needsSyntheticSlant(_ face: FontFace) -> Bool {
    slanted[face.rawValue]
  }

  /// The set as a `guifont` entry with `:b` or `:i` asks for it: every face made bold, or
  /// italic, or both, as far as the family has such faces.
  public func emphasized(bold: Bool, italic: Bool) -> FontSet {
    guard bold || italic else { return self }
    let faces = FontFace.allCases.map { face -> FontFace in
      FontFace(bold: face.isBold || bold, italic: face.isItalic || italic)
    }
    return FontSet(
      familyName: familyName, size: size, missingFaces: missingFaces,
      fonts: faces.map { fonts[$0.rawValue] }, slanted: faces.map { slanted[$0.rawValue] })
  }

  private init(
    familyName: String, size: CGFloat, missingFaces: Set<FontFace>, fonts: [CTFont],
    slanted: [Bool]
  ) {
    self.familyName = familyName
    self.size = size
    self.missingFaces = missingFaces
    self.fonts = fonts
    self.slanted = slanted
  }

  /// The same family at another size.
  public func withSize(_ newSize: CGFloat) -> FontSet {
    Self.withRegistry {
      FontSet(
        regular: CTFontCreateCopyWithAttributes(fonts[0], newSize, nil, nil),
        bold: missingFaces.contains(.bold)
          ? nil : CTFontCreateCopyWithAttributes(fonts[1], newSize, nil, nil))
    }
  }
}
