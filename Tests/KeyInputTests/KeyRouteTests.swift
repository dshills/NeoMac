import KeyInput
import Testing

// Where a key-down goes when text is being composed and when it is not
// (SPEC.md KEY-1, KEY-8, IME-3).

private func route(
  _ keyCode: UInt16, _ modifiers: KeyModifiers = [], composing: Bool,
  config: KeyConfig = KeyConfig(), mode: String = "insert", layout: FakeLayout = .us
) -> KeyRoute {
  KeyTranslator.route(
    KeyEvent(keyCode: keyCode, modifiers: modifiers), hasMarkedText: composing, config: config,
    mode: mode, layout: layout)
}

private let meta = KeyConfig(leftOption: .meta, rightOption: .meta)
private let textEntryOnly = KeyConfig(inputMethodInAllModes: false)

private let keyA: UInt16 = 0x00
private let keyReturn: UInt16 = 0x24
private let keyEscape: UInt16 = 0x35
private let keyTab: UInt16 = 0x30
private let keyLeft: UInt16 = 0x7b
/// A key the fake layout has no character for.
private let keyWithNoCharacter: UInt16 = 0x0a

// MARK: KEY-1 and KEY-8: a Command chord goes to Neovim, composing or not

@Test func aCommandChordIsSentToNeovimWhileTextIsBeingComposed() {
  #expect(route(keyA, .command, composing: true) == .send("<D-a>"))
  #expect(route(keyA, [.command, .shift], composing: true) == .send("<S-D-a>"))
  #expect(route(keyA, [.command, .control], composing: true) == .send("<C-D-a>"))
  #expect(route(keyReturn, .command, composing: true) == .send("<D-CR>"))
  #expect(route(keyEscape, .command, composing: true) == .send("<D-Esc>"))
}

@Test func aCommandChordIsNeverOfferedToTheInputMethod() {
  // Every key the layout knows and every named key, in the modes and settings that
  // decide whether other keys go to the input method.
  let keyCodes = Array(FakeLayout.us.keys.keys) + Array(KeyTranslator.namedKeys.keys)
  for keyCode in keyCodes + [keyWithNoCharacter] {
    for mode in ["insert", "normal", "cmdline_normal", "terminal"] {
      for config in [KeyConfig(), textEntryOnly, meta] {
        for modifiers: KeyModifiers in [.command, [.command, .shift], [.command, .leftOption]] {
          let composing = route(keyCode, modifiers, composing: true, config: config, mode: mode)
          let idle = route(keyCode, modifiers, composing: false, config: config, mode: mode)
          #expect(composing != .inputMethod)
          // Composing changes nothing about where a Command chord goes.
          #expect(composing == idle)
        }
      }
    }
  }
}

@Test func aCommandChordOnAKeyThatProducesNothingGoesNowhere() {
  // There is nothing to name it by, and the input method is not to have it.
  #expect(route(keyWithNoCharacter, .command, composing: false) == .drop)
  #expect(route(keyWithNoCharacter, .command, composing: true) == .drop)
}

// MARK: KEY-1 and IME-3: while composing, every other key is the input method's first

@Test func whileComposingEveryKeyWithoutCommandGoesToTheInputMethod() {
  // A letter, which would be the input method's anyway.
  #expect(route(keyA, composing: true) == .inputMethod)
  // Keys that are direct when nothing is being composed: Control chords, named keys,
  // Option acting as Meta.
  #expect(route(keyA, .control, composing: true) == .inputMethod)
  #expect(route(keyA, [.control, .shift], composing: true) == .inputMethod)
  #expect(route(keyReturn, composing: true) == .inputMethod)
  #expect(route(keyEscape, composing: true) == .inputMethod)
  #expect(route(keyTab, composing: true) == .inputMethod)
  #expect(route(keyTab, .control, composing: true) == .inputMethod)
  #expect(route(keyLeft, composing: true) == .inputMethod)
  #expect(route(keyA, .leftOption, composing: true, config: meta) == .inputMethod)
  // With the input method used in all modes, text can be composed in normal mode too.
  let allModes = KeyConfig(inputMethodInAllModes: true)
  #expect(route(keyA, composing: true, config: allModes, mode: "normal") == .inputMethod)
  #expect(route(keyEscape, composing: true, config: allModes, mode: "normal") == .inputMethod)
}

@Test func everyKeyWithoutCommandGoesToTheInputMethodWhileComposing() {
  let keyCodes = Array(FakeLayout.us.keys.keys) + Array(KeyTranslator.namedKeys.keys)
  for keyCode in keyCodes + [keyWithNoCharacter] {
    for modifiers: KeyModifiers in [[], .shift, .control, .leftOption, [.control, .shift]] {
      for config in [KeyConfig(), textEntryOnly, meta] {
        #expect(route(keyCode, modifiers, composing: true, config: config) == .inputMethod)
      }
    }
  }
}

// MARK: KEY-2: with nothing being composed, the translation decides

@Test func withNothingBeingComposedDirectKeysAreSentAndTheRestAreTextInput() {
  #expect(route(keyA, composing: false) == .inputMethod)
  #expect(route(keyA, .control, composing: false) == .send("<C-a>"))
  #expect(route(keyEscape, composing: false) == .send("<Esc>"))
  #expect(route(keyA, .leftOption, composing: false, config: meta) == .send("<M-a>"))
  // Outside text-entry modes, with the input method kept to those modes, a letter is
  // direct (KEY-2 d).
  #expect(route(keyA, composing: false, config: textEntryOnly, mode: "normal") == .send("a"))
  // A key that produces nothing is left to the system, as before.
  #expect(route(keyWithNoCharacter, .control, composing: false) == .inputMethod)
}

// MARK: KEY-2: a key that produces no character

@Test func aKeyThatProducesNothingGoesToTheInputSystemInEveryModeUnlessCommandIsHeld() {
  // It has no name and no character, so there is nothing to send it as (KEY-3, KEY-5).
  for mode in ["insert", "normal", "visual", "cmdline_normal", "terminal"] {
    for config in [KeyConfig(), textEntryOnly, meta] {
      for composing in [false, true] {
        for modifiers: KeyModifiers in [[], .shift, .control, .leftOption, [.control, .shift]] {
          let got = route(
            keyWithNoCharacter, modifiers, composing: composing, config: config, mode: mode)
          #expect(got == .inputMethod, "\(mode) \(modifiers)")
        }
        let chord = route(
          keyWithNoCharacter, .command, composing: composing, config: config, mode: mode)
        #expect(chord == .drop, "\(mode)")
      }
    }
  }
}

// MARK: IME-6: outside text-entry modes, a key with a character does not reach the input method

@Test func withTheInputMethodKeptToTextEntryModesNoKeyWithACharacterReachesItElsewhere() {
  for keyCode in FakeLayout.us.keys.keys {
    for mode in ["normal", "visual", "operator", "visual_select"] {
      for modifiers: KeyModifiers in [[], .shift, .control, .command, [.control, .shift]] {
        let got = route(keyCode, modifiers, composing: false, config: textEntryOnly, mode: mode)
        guard case .send = got else {
          Issue.record("key \(keyCode) with \(modifiers) in \(mode) went to \(got)")
          continue
        }
      }
    }
  }
}
