/// The modifier keys held during a key event. The two Option keys are told apart, because
/// each has its own setting (SPEC.md KEY-6).
public struct KeyModifiers: OptionSet, Sendable, Hashable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let control = KeyModifiers(rawValue: 1 << 0)
  public static let shift = KeyModifiers(rawValue: 1 << 1)
  public static let leftOption = KeyModifiers(rawValue: 1 << 2)
  public static let rightOption = KeyModifiers(rawValue: 1 << 3)
  public static let command = KeyModifiers(rawValue: 1 << 4)

  /// Whether either Option key is held.
  public var hasOption: Bool { contains(.leftOption) || contains(.rightOption) }
}

/// A key-down event, as a plain value with nothing of AppKit in it.
public struct KeyEvent: Sendable, Equatable {
  /// The hardware-independent virtual key code.
  public var keyCode: UInt16
  public var modifiers: KeyModifiers
  /// What AppKit reports the key produced. Not used for direct keys: it is altered by
  /// Control and unreliable across layouts.
  public var characters: String?
  public var charactersIgnoringModifiers: String?
  public var isRepeat: Bool
  /// Whether Caps Lock is on. It is not a modifier in Neovim's notation: it only takes
  /// part in which character the key produces (SPEC.md KEY-3).
  public var capsLock: Bool

  public init(
    keyCode: UInt16, modifiers: KeyModifiers = [], characters: String? = nil,
    charactersIgnoringModifiers: String? = nil, isRepeat: Bool = false, capsLock: Bool = false
  ) {
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.characters = characters
    self.charactersIgnoringModifiers = charactersIgnoringModifiers
    self.isRepeat = isRepeat
    self.capsLock = capsLock
  }
}

/// Answers what a key produces in the current keyboard layout.
public protocol LayoutTranslator {
  /// The character for a key with the given modifiers applied, with Control and Command
  /// never applied. Caps Lock, when on, has the effect the layout gives it: on most
  /// layouts it capitalizes letters and leaves every other key alone. A dead key gives its
  /// base character instead of starting a composition.
  /// Returns nil for a key that produces no character.
  func character(keyCode: UInt16, shift: Bool, capsLock: Bool, option: Bool) -> String?
}

/// What an Option key does (SPEC.md KEY-6).
public enum OptionKeyBehavior: Sendable, Equatable {
  /// A modifier, sent to Neovim as `M-`.
  case meta
  /// Left to the keyboard layout, for example Option-U as a dead key.
  case compose
}

/// The setting for one Option key.
public enum OptionKeySetting: String, Sendable, CaseIterable {
  case automatic, meta, compose

  /// The layouts on which Option produces little that a programmer types, so Automatic
  /// makes it Meta.
  public static let metaLayouts: Set<String> = [
    "com.apple.keylayout.US", "com.apple.keylayout.ABC",
  ]

  /// What the setting means with the given keyboard layout input source in use.
  public func behavior(inputSourceID: String?) -> OptionKeyBehavior {
    switch self {
    case .meta: return .meta
    case .compose: return .compose
    case .automatic:
      return inputSourceID.map(Self.metaLayouts.contains) == true ? .meta : .compose
    }
  }
}

/// The settings key translation depends on, already resolved for the current layout.
public struct KeyConfig: Sendable, Equatable {
  public var leftOption: OptionKeyBehavior
  public var rightOption: OptionKeyBehavior
  /// "Use input method in: All modes". When false, keys outside text-entry modes bypass
  /// the input method (SPEC.md KEY-2 d).
  public var inputMethodInAllModes: Bool

  public init(
    leftOption: OptionKeyBehavior = .compose, rightOption: OptionKeyBehavior = .compose,
    inputMethodInAllModes: Bool = true
  ) {
    self.leftOption = leftOption
    self.rightOption = rightOption
    self.inputMethodInAllModes = inputMethodInAllModes
  }
}
