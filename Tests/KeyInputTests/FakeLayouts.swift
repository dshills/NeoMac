import KeyInput

/// A keyboard layout as a table, for tests. Each key lists what it produces plain, with
/// Shift, with Option, and with both. `capsLock` lists the same four for the keys that
/// Caps Lock changes; a key not listed there is the same with Caps Lock on. The Caps Lock
/// levels are what the real layouts give (read with `UCKeyTranslate`): not simply the
/// capital of each level, as Option-P on the US layout shows.
struct FakeLayout: LayoutTranslator {
  var keys: [UInt16: [String]]
  var capsLock: [UInt16: [String]] = [:]

  func character(keyCode: UInt16, shift: Bool, capsLock: Bool, option: Bool) -> String? {
    guard let plain = keys[keyCode] else { return nil }
    let levels = capsLock ? (self.capsLock[keyCode] ?? plain) : plain
    let index = (shift ? 1 : 0) + (option ? 2 : 0)
    let value = index < levels.count ? levels[index] : ""
    return value.isEmpty ? nil : value
  }

  /// The parts of the US layout the tests use. Option-E, -U, -I and -N are dead keys on a
  /// real US layout; a layout translator gives their base characters.
  static let us = FakeLayout(
    keys: [
      0x00: ["a", "A", "å", "Å"], 0x07: ["x", "X", "≈", "˛"], 0x23: ["p", "P", "π", "∏"],
      0x0e: ["e", "E", "´", "´"], 0x20: ["u", "U", "¨", "¨"], 0x26: ["j", "J", "∆", "Ô"],
      0x12: ["1", "!", "¡", "⁄"], 0x16: ["6", "^", "§", "ﬂ"], 0x2c: ["/", "?", "÷", "¿"],
      0x2b: [",", "<", "≤", "¯"], 0x2f: [".", ">", "≥", "˘"], 0x2a: ["\\", "|", "«", "»"],
      0x31: [" ", " ", "\u{a0}", "\u{a0}"], 0x1b: ["-", "_", "–", "—"],
      0x21: ["[", "{", "“", "”"],
    ],
    capsLock: [
      0x00: ["A", "A", "Å", "Å"], 0x07: ["X", "X", "≈", "˛"], 0x23: ["P", "P", "∏", "∏"],
      0x0e: ["E", "E", "´", "´"], 0x20: ["U", "U", "¨", "¨"], 0x26: ["J", "J", "Ô", "Ô"],
    ])

  /// The same physical keys on a German layout: Y and Z swap, and punctuation moves.
  static let german = FakeLayout(
    keys: [
      0x00: ["a", "A", "å", "Å"], 0x10: ["z", "Z", "Ω", "ˇ"], 0x06: ["y", "Y", "¥", "‹"],
      0x12: ["1", "!", "¡", "¬"], 0x1a: ["7", "/", "|", "\\"], 0x2c: ["-", "_", "–", "—"],
      0x32: ["<", ">", "≤", "≥"], 0x21: ["ü", "Ü", "•", "°"], 0x1c: ["8", "(", "[", "{"],
      0x16: ["6", "&", "]", "^"],
    ],
    capsLock: [
      0x00: ["A", "A", "Å", "Å"], 0x10: ["Z", "Z", "Ω", "ˇ"], 0x06: ["Y", "Y", "¥", "‹"],
      0x21: ["Ü", "Ü", "•", "°"],
    ])
}
