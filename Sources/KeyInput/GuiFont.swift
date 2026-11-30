import Foundation

/// One entry of a `guifont` value: `Name[:hSIZE][:b][:i]` (SPEC.md FONT-2).
public struct GuiFontEntry: Sendable, Equatable {
  /// The family name, with underscores read as spaces. For an entry that is not valid,
  /// the entry's text as written, for naming it in a message.
  public var name: String
  /// The size in points, already kept within 6 to 72. Nil when the entry gives none.
  public var size: Double?
  public var bold: Bool
  public var italic: Bool
  /// False for an entry that does not have the form above. Such an entry is treated as
  /// naming a family that is not installed.
  public var isValid: Bool

  public init(
    name: String, size: Double? = nil, bold: Bool = false, italic: Bool = false,
    isValid: Bool = true
  ) {
    self.name = name
    self.size = size
    self.bold = bold
    self.italic = italic
    self.isValid = isValid
  }
}

/// The font a `guifont` value selects.
public struct GuiFontChoice: Sendable, Equatable {
  public var family: String
  public var size: Double
  public var bold: Bool
  public var italic: Bool

  public init(family: String, size: Double, bold: Bool, italic: Bool) {
    self.family = family
    self.size = size
    self.bold = bold
    self.italic = italic
  }
}

public enum GuiFont {
  public static let sizeRange = 6.0...72.0

  /// Splits a `guifont` value into its entries. An empty value has none.
  public static func parse(_ value: String) -> [GuiFontEntry] {
    guard !value.allSatisfy(\.isWhitespace) else { return [] }
    return value.split(separator: ",", omittingEmptySubsequences: false).map { part in
      parseEntry(String(part).trimmingLeadingAndTrailingSpaces())
    }
  }

  private static func parseEntry(_ text: String) -> GuiFontEntry {
    let invalid = GuiFontEntry(name: text, isValid: false)
    let fields = text.split(separator: ":", omittingEmptySubsequences: false)
    guard let first = fields.first, !first.isEmpty else { return invalid }
    var entry = GuiFontEntry(name: String(first.replacing("_", with: " ")))
    for field in fields.dropFirst() {
      if field == "b" {
        entry.bold = true
      } else if field == "i" {
        entry.italic = true
      } else if field.first == "h", let size = decimal(field.dropFirst()) {
        entry.size = min(max(size, sizeRange.lowerBound), sizeRange.upperBound)
      } else {
        return invalid
      }
    }
    return entry
  }

  /// A decimal number: digits, optionally a point and more digits. Nothing else, so that
  /// forms `Double` would accept (signs, exponents, "inf") are not sizes.
  private static func decimal(_ text: Substring) -> Double? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count <= 2, let whole = parts.first, !whole.isEmpty,
      parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
    else { return nil }
    return Double(text)
  }

  /// Picks the first entry whose family is installed. When there is none, returns the
  /// names that could not be used, for the message FONT-3 requires.
  ///
  /// - Parameters:
  ///   - defaultSize: the size for an entry that gives none: the Settings font size.
  ///   - isInstalled: whether a family of that name is installed.
  public static func choose(
    from entries: [GuiFontEntry], defaultSize: Double, isInstalled: (String) -> Bool
  ) -> Result<GuiFontChoice, UnavailableFonts> {
    for entry in entries where entry.isValid && isInstalled(entry.name) {
      return .success(
        GuiFontChoice(
          family: entry.name, size: entry.size ?? defaultSize, bold: entry.bold,
          italic: entry.italic))
    }
    return .failure(UnavailableFonts(names: entries.map(\.name)))
  }

  public struct UnavailableFonts: Error, Sendable, Equatable {
    public var names: [String]

    public init(names: [String]) {
      self.names = names
    }

    /// The text of the one message shown when no entry can be used (SPEC.md FONT-3).
    public var message: String {
      "NeoMac: no font in 'guifont' is installed: " + names.joined(separator: ", ")
    }
  }
}

extension String {
  fileprivate func trimmingLeadingAndTrailingSpaces() -> String {
    var slice = self[...]
    while slice.first == " " { slice = slice.dropFirst() }
    while slice.last == " " { slice = slice.dropLast() }
    return String(slice)
  }
}

/// Decides whether a URL from a highlight may be opened by a Command-click
/// (SPEC.md REND-16): only `http`, `https` and `mailto`, whatever the case of the scheme.
public enum ClickableURL {
  public static let schemes: Set<String> = ["http", "https", "mailto"]

  /// The scheme of `text`, lower-cased, when it has one of the permitted schemes.
  public static func permittedScheme(of text: String) -> String? {
    guard let colon = text.firstIndex(of: ":") else { return nil }
    let scheme = text[..<colon].lowercased()
    return schemes.contains(scheme) ? scheme : nil
  }

  /// What a Command-click does on a cell.
  public enum Click: Sendable, Equatable {
    /// The cell has no URL, or one with a scheme that is not opened: the click is
    /// Neovim's, like any other.
    case sendToNeovim
    /// Open this. The click is not Neovim's, whether or not opening works.
    case open(URL)
    /// A web or mail link whose text is not a valid URL. There is nothing to open, and the
    /// click is still not Neovim's.
    case cannotOpen
  }

  /// Decides a Command-click from the URL of the highlight of the cell clicked, if it has
  /// one.
  public static func click(on text: String?) -> Click {
    guard let text, permittedScheme(of: text) != nil else { return .sendToNeovim }
    guard let url = URL(string: text) else { return .cannotOpen }
    return .open(url)
  }
}
