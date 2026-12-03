/// What to do with a key-down event.
public enum KeyAction: Sendable, Equatable {
  /// A direct key: send this text to Neovim with `nvim_input`.
  case send(String)
  /// Pass the event to the macOS text input system.
  case textInput
}

/// Where a key-down event goes.
public enum KeyRoute: Sendable, Equatable {
  /// To Neovim, as this text, with `nvim_input`.
  case send(String)
  /// To the macOS text input system, which may hand it back as text or as a command.
  case inputMethod
  /// Nowhere: a Command chord on a key that produces nothing to name it by.
  case drop
}

/// Decides whether a key-down event goes straight to Neovim and, if so, in what notation
/// (SPEC.md KEY-2 to KEY-5, KEY-7).
public enum KeyTranslator {
  /// The modes in which the user is typing text (SPEC.md, definitions).
  public static let textEntryModes: Set<String> = [
    "insert", "replace", "cmdline_normal", "cmdline_insert", "cmdline_replace", "terminal",
  ]

  /// Named keys by virtual key code (SPEC.md KEY-4).
  public static let namedKeys: [UInt16: String] = [
    0x24: "CR", 0x4c: "kEnter", 0x30: "Tab", 0x35: "Esc", 0x33: "BS", 0x75: "Del",
    0x7e: "Up", 0x7d: "Down", 0x7b: "Left", 0x7c: "Right",
    0x73: "Home", 0x77: "End", 0x74: "PageUp", 0x79: "PageDown", 0x72: "Insert",
    0x7a: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7",
    0x64: "F8", 0x65: "F9", 0x6d: "F10", 0x67: "F11", 0x6f: "F12", 0x69: "F13", 0x6b: "F14",
    0x71: "F15", 0x6a: "F16", 0x40: "F17", 0x4f: "F18", 0x50: "F19", 0x5a: "F20",
    0x52: "k0", 0x53: "k1", 0x54: "k2", 0x55: "k3", 0x56: "k4", 0x57: "k5", 0x58: "k6",
    0x59: "k7", 0x5b: "k8", 0x5c: "k9",
    0x45: "kPlus", 0x4e: "kMinus", 0x43: "kMultiply", 0x4b: "kDivide", 0x41: "kPoint",
    0x51: "kEqual",
  ]

  /// Routes a key-down event that no menu item has claimed (SPEC.md KEY-1, KEY-8, IME-3).
  ///
  /// A Command chord goes to Neovim and is never offered to the input method, whether or
  /// not text is being composed; the composition is left as it is. While text is being
  /// composed, every other key goes to the input method first, including those that
  /// would otherwise be direct. With no composition, `translate` decides.
  ///
  /// - Parameter hasMarkedText: whether the input method has uncommitted text.
  public static func route(
    _ event: KeyEvent, hasMarkedText: Bool, config: KeyConfig = KeyConfig(), mode: String,
    layout: any LayoutTranslator
  ) -> KeyRoute {
    let command = event.modifiers.contains(.command)
    if hasMarkedText && !command { return .inputMethod }
    switch translate(event, config: config, mode: mode, layout: layout) {
    case .send(let text): return .send(text)
    // A Command chord with nothing to name it by is not the input method's either.
    case .textInput: return command ? .drop : .inputMethod
    }
  }

  /// The notation of a key-down that the input system handed back as a command, when the
  /// key has one of its own: a named key, or a chord with Control or with Option acting as
  /// Meta (SPEC.md IME-3). Nil for any other key, which is known only by the command.
  ///
  /// What the key is does not depend on the mode here: the input system has already had
  /// the key, so KEY-2 (d) has nothing to decide.
  public static func handedBackNotation(
    _ event: KeyEvent, config: KeyConfig = KeyConfig(), layout: any LayoutTranslator
  ) -> String? {
    var config = config
    config.inputMethodInAllModes = true
    guard case .send(let text) = translate(event, config: config, mode: "insert", layout: layout)
    else { return nil }
    return text
  }

  /// - Parameters:
  ///   - mode: the current mode's name, from `mode_change`.
  ///   - layout: the current keyboard layout.
  public static func translate(
    _ event: KeyEvent, config: KeyConfig = KeyConfig(), mode: String,
    layout: any LayoutTranslator
  ) -> KeyAction {
    let modifiers = event.modifiers
    let control = modifiers.contains(.control)
    let command = modifiers.contains(.command)
    let shift = modifiers.contains(.shift)
    // When both Option keys are held and either acts as Meta, the event is Meta (KEY-6).
    let meta =
      (modifiers.contains(.leftOption) && config.leftOption == .meta)
      || (modifiers.contains(.rightOption) && config.rightOption == .meta)
    /// Option left to the layout: it changes which character the key produces.
    let composing = modifiers.hasOption && !meta

    func prefixes(shift includeShift: Bool) -> String {
      (control ? "C-" : "") + (includeShift ? "S-" : "") + (meta ? "M-" : "")
        + (command ? "D-" : "")
    }

    if let name = namedKeys[event.keyCode] {
      // KEY-2 (c): always direct. KEY-5: `S-` whenever Shift is held.
      return .send("<\(prefixes(shift: shift))\(name)>")
    }

    let bypassesInputMethod = !config.inputMethodInAllModes && !textEntryModes.contains(mode)
    guard control || command || meta || bypassesInputMethod else {
      return .textInput
    }
    guard
      let character = layout.character(
        keyCode: event.keyCode, shift: shift, capsLock: event.capsLock, option: composing),
      !character.isEmpty
    else {
      // A key that produces nothing in this layout: nothing to name it by.
      return .textInput
    }

    if !control && !command && !meta {
      // KEY-3: the character itself, as text. Nothing to wrap in angle brackets, since
      // there is no modifier to state; this also covers Option left to the layout.
      return .send(escapeText(character))
    }

    // KEY-5. An ASCII letter is named in lower case with Shift stated; for any other
    // character Shift has already chosen the character and is not stated.
    if character.utf8.count == 1, let ascii = character.utf8.first,
      (0x41...0x5a).contains(ascii) || (0x61...0x7a).contains(ascii)
    {
      return .send("<\(prefixes(shift: shift))\(character.lowercased())>")
    }
    let name: String
    switch character {
    case "<": name = "lt"
    case "\\": name = "Bslash"
    case "|": name = "Bar"
    case " ": name = "Space"
    default: name = character
    }
    return .send("<\(prefixes(shift: false))\(name)>")
  }

  /// Text from the input system, as `nvim_input` takes it: `<` would start a key name, so
  /// it is sent as `<lt>` (SPEC.md KEY-3, IME-1).
  public static func escapeText(_ text: String) -> String {
    text.split(separator: "<", omittingEmptySubsequences: false).joined(separator: "<lt>")
  }
}
