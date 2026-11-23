/// A colour as Neovim sends it: `0xRRGGBB` in sRGB.
public struct RGB: Sendable, Hashable {
  public var value: UInt32

  public init(_ value: UInt32) {
    self.value = value & 0xff_ffff
  }

  public var red: UInt8 { UInt8((value >> 16) & 0xff) }
  public var green: UInt8 { UInt8((value >> 8) & 0xff) }
  public var blue: UInt8 { UInt8(value & 0xff) }
}

public enum UnderlineStyle: Sendable, Equatable {
  case none, single, double, curl, dotted, dashed
}

/// The attributes of one highlight id, from the `rgb_attr` map of `hl_attr_define`.
///
/// A nil colour means "the default colour". It is resolved against `DefaultColors` when a
/// cell is drawn, not when it is stored, so a later `default_colors_set` takes effect for
/// cells already on screen (SPEC.md GRID-6).
public struct HighlightAttributes: Sendable, Equatable {
  public var foreground: RGB?
  public var background: RGB?
  public var special: RGB?
  public var reverse = false
  public var bold = false
  public var italic = false
  public var strikethrough = false
  public var underline = UnderlineStyle.none
  /// 0 (opaque) to 100.
  public var blend = 0
  public var url: String?

  public init() {}

  /// Highlight id 0, and any id that has not been defined: default colours, no styles.
  public static let plain = HighlightAttributes()
}

/// The colours `default_colors_set` gives.
public struct DefaultColors: Sendable, Equatable {
  public var foreground: RGB
  public var background: RGB
  public var special: RGB

  public init(foreground: RGB, background: RGB, special: RGB) {
    self.foreground = foreground
    self.background = background
    self.special = special
  }

  /// Used until the server sends its own: black on white.
  public static let initial = DefaultColors(
    foreground: RGB(0x000000), background: RGB(0xffffff), special: RGB(0x000000))
}

/// Every highlight the server has defined, by id. A copy-on-write value: a snapshot's copy
/// keeps the attributes it was taken with when an id is redefined later.
public struct HighlightTable: Sendable, Equatable {
  private var entries: [Int32: HighlightAttributes] = [:]
  /// Replaced whenever any id's attributes change (SPEC.md GRID-7).
  public private(set) var version: UInt64 = 0

  public init() {}

  public var count: Int { entries.count }

  /// The attributes for `id`; plain for id 0 and for an id that was never defined.
  public subscript(id: Int32) -> HighlightAttributes {
    entries[id] ?? .plain
  }

  public func isDefined(_ id: Int32) -> Bool {
    entries[id] != nil
  }

  /// Sets the attributes of `id`. Returns whether what `id` resolves to changed.
  mutating func define(_ id: Int32, _ attributes: HighlightAttributes) -> Bool {
    let changed = self[id] != attributes
    entries[id] = attributes
    if changed { version += 1 }
    return changed
  }
}
