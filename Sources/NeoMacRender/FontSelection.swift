import CoreGraphics
import KeyInput

/// Works out the font one editor window draws with (SPEC.md section 9).
///
/// The Settings font applies unless Neovim reports a `guifont`, which overrides it for that
/// window (FONT-2). View ▸ Bigger and Smaller adjust the size by a whole number of points
/// for the window only (FONT-4). `linespace` adds to the cell height (FONT-5).
public struct FontSelection {
  /// What a change did.
  public enum Outcome: Equatable {
    /// Nothing the window draws with is different.
    case unchanged
    /// The font, its size or the linespace changed: cells have a new size.
    case changed
    /// `guifont` named no installed family. The font in use is kept, and this message is
    /// to be shown once (FONT-3).
    case unavailable(message: String)
  }

  /// The font to draw with now.
  public private(set) var fontSet: FontSet
  /// The linespace to draw with now, in points, never below zero.
  public private(set) var linespace: CGFloat = 0

  private var settingsFamily: String
  private var settingsSize: Double
  private var guifont: GuiFontChoice?
  /// Points added by View ▸ Bigger and Smaller.
  private var sizeAdjustment = 0.0

  /// - Parameters:
  ///   - settingsFamily: the Settings font family; empty for the system monospaced font.
  ///   - settingsSize: the Settings font size in points.
  public init(settingsFamily: String, settingsSize: Double) {
    self.settingsFamily = settingsFamily
    self.settingsSize = settingsSize
    fontSet = FontSet.systemMonospaced(size: CGFloat(settingsSize))
    _ = apply()
  }

  /// Whether a font family of this name is installed.
  public static func isInstalled(_ family: String) -> Bool {
    FontSet(family: family, size: 12) != nil
  }

  /// The size before View ▸ Bigger and Smaller: `guifont`'s, or the Settings size.
  private var baseSize: Double { guifont?.size ?? settingsSize }

  /// The size in use, in points.
  public var size: Double {
    min(max(baseSize + sizeAdjustment, GuiFont.sizeRange.lowerBound), GuiFont.sizeRange.upperBound)
  }

  /// Rebuilds `fontSet` from the current choices.
  private mutating func apply() -> Outcome {
    let family = guifont?.family ?? settingsFamily
    let pointSize = CGFloat(size)
    var new =
      family.isEmpty
      ? FontSet.systemMonospaced(size: pointSize)
      : FontSet(family: family, size: pointSize) ?? FontSet.systemMonospaced(size: pointSize)
    if let guifont {
      new = new.emphasized(bold: guifont.bold, italic: guifont.italic)
    }
    let old = fontSet
    fontSet = new
    let same =
      old.familyName == new.familyName && old.size == new.size
      && FontFace.allCases.allSatisfy {
        CFEqual(old.font($0), new.font($0))
          && old.needsSyntheticSlant($0) == new.needsSyntheticSlant($0)
      }
    return same ? .unchanged : .changed
  }

  /// Takes a new `guifont` value. Empty means "no override": the Settings font again.
  public mutating func setGuifont(_ value: String) -> Outcome {
    let entries = GuiFont.parse(value)
    guard !entries.isEmpty else {
      guifont = nil
      return apply()
    }
    switch GuiFont.choose(from: entries, defaultSize: settingsSize, isInstalled: Self.isInstalled) {
    case .success(let choice):
      guifont = choice
      return apply()
    case .failure(let unavailable):
      return .unavailable(message: unavailable.message)
    }
  }

  /// Takes a new `linespace` value, in points. A value below zero counts as zero.
  public mutating func setLinespace(_ value: Double) -> Outcome {
    let new = CGFloat(max(0, value))
    guard new != linespace else { return .unchanged }
    linespace = new
    return .changed
  }

  /// Takes a change to the Settings font.
  public mutating func setSettings(family: String, size: Double) -> Outcome {
    settingsFamily = family
    settingsSize = size
    return apply()
  }

  /// View ▸ Bigger or Smaller: one point at a time, within 6 to 72.
  public mutating func adjustSize(by points: Double) -> Outcome {
    let target = min(
      max(size + points, GuiFont.sizeRange.lowerBound), GuiFont.sizeRange.upperBound)
    sizeAdjustment = target - baseSize
    return apply()
  }

  /// View ▸ Actual Size: back to the size the Settings or `guifont` give.
  public mutating func resetSize() -> Outcome {
    sizeAdjustment = 0
    return apply()
  }
}
