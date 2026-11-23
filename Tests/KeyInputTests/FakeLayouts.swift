import KeyInput

/// A keyboard layout as a table, for tests. Each key lists what it produces plain, with
/// Shift, with Option, and with both.
struct FakeLayout: LayoutTranslator {
  var keys: [UInt16: [String]]

  func character(keyCode: UInt16, shift: Bool, option: Bool) -> String? {
    guard let levels = keys[keyCode] else { return nil }
    let index = (shift ? 1 : 0) + (option ? 2 : 0)
    let value = index < levels.count ? levels[index] : ""
    return value.isEmpty ? nil : value
  }

  /// The parts of the US layout the tests use. Option-E, -U, -I and -N are dead keys on a
  /// real US layout; a layout translator gives their base characters.
  static let us = FakeLayout(keys: [
    0x00: ["a", "A", "å", "Å"], 0x07: ["x", "X", "≈", "˛"], 0x23: ["p", "P", "π", "∏"],
    0x0e: ["e", "E", "´", "´"], 0x20: ["u", "U", "¨", "¨"], 0x26: ["j", "J", "∆", "Ô"],
    0x12: ["1", "!", "¡", "⁄"], 0x16: ["6", "^", "§", "ﬂ"], 0x2c: ["/", "?", "÷", "¿"],
    0x2b: [",", "<", "≤", "¯"], 0x2f: [".", ">", "≥", "˘"], 0x2a: ["\\", "|", "«", "»"],
    0x31: [" ", " ", "\u{a0}", "\u{a0}"], 0x1b: ["-", "_", "–", "—"],
    0x21: ["[", "{", "“", "”"],
  ])

  /// The same physical keys on a German layout: Y and Z swap, and punctuation moves.
  static let german = FakeLayout(keys: [
    0x00: ["a", "A", "å", "Å"], 0x10: ["z", "Z", "Ω", "ˇ"], 0x06: ["y", "Y", "¥", "‹"],
    0x12: ["1", "!", "¡", "¬"], 0x1a: ["7", "/", "|", "\\"], 0x2c: ["-", "_", "–", "—"],
    0x32: ["<", ">", "≤", "≥"], 0x21: ["ü", "Ü", "•", "°"], 0x1c: ["8", "(", "[", "{"],
    0x16: ["6", "&", "]", "^"],
  ])
}
