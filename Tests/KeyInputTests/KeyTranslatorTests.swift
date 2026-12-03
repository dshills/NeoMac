import KeyInput
import Testing

private func translate(
  _ keyCode: UInt16, _ modifiers: KeyModifiers = [], config: KeyConfig = KeyConfig(),
  mode: String = "normal", layout: FakeLayout = .us
) -> KeyAction {
  KeyTranslator.translate(
    KeyEvent(keyCode: keyCode, modifiers: modifiers), config: config, mode: mode, layout: layout)
}

private let meta = KeyConfig(leftOption: .meta, rightOption: .meta)
private let bypass = KeyConfig(inputMethodInAllModes: false)

// MARK: KEY-4

@Test func everyNamedKeyIsSentByNameWithNoModifiers() {
  let expected: [(UInt16, String)] = [
    (0x24, "CR"), (0x4c, "kEnter"), (0x30, "Tab"), (0x35, "Esc"), (0x33, "BS"), (0x75, "Del"),
    (0x7e, "Up"), (0x7d, "Down"), (0x7b, "Left"), (0x7c, "Right"), (0x73, "Home"),
    (0x77, "End"), (0x74, "PageUp"), (0x79, "PageDown"), (0x72, "Insert"),
    (0x7a, "F1"), (0x78, "F2"), (0x63, "F3"), (0x76, "F4"), (0x60, "F5"), (0x61, "F6"),
    (0x62, "F7"), (0x64, "F8"), (0x65, "F9"), (0x6d, "F10"), (0x67, "F11"), (0x6f, "F12"),
    (0x69, "F13"), (0x6b, "F14"), (0x71, "F15"), (0x6a, "F16"), (0x40, "F17"), (0x4f, "F18"),
    (0x50, "F19"), (0x5a, "F20"),
    (0x52, "k0"), (0x53, "k1"), (0x54, "k2"), (0x55, "k3"), (0x56, "k4"), (0x57, "k5"),
    (0x58, "k6"), (0x59, "k7"), (0x5b, "k8"), (0x5c, "k9"),
    (0x45, "kPlus"), (0x4e, "kMinus"), (0x43, "kMultiply"), (0x4b, "kDivide"),
    (0x41, "kPoint"), (0x51, "kEqual"),
  ]
  #expect(expected.count == 51)
  #expect(KeyTranslator.namedKeys.count == expected.count)
  for (keyCode, name) in expected {
    // Named keys are direct in every mode, whatever the input-method setting (KEY-2 c).
    for mode in ["normal", "insert", "cmdline_normal", "terminal"] {
      #expect(translate(keyCode, mode: mode) == .send("<\(name)>"))
      #expect(translate(keyCode, config: bypass, mode: mode) == .send("<\(name)>"))
    }
  }
}

@Test func everyNamedKeyTakesEachModifier() {
  for (keyCode, name) in KeyTranslator.namedKeys {
    #expect(translate(keyCode, .control) == .send("<C-\(name)>"))
    #expect(translate(keyCode, .shift) == .send("<S-\(name)>"))
    #expect(translate(keyCode, .command) == .send("<D-\(name)>"))
    #expect(translate(keyCode, .leftOption, config: meta) == .send("<M-\(name)>"))
    #expect(translate(keyCode, .rightOption, config: meta) == .send("<M-\(name)>"))
    // Option left to the layout is not a modifier Neovim is told about.
    #expect(translate(keyCode, .leftOption) == .send("<\(name)>"))
    // All together, in the order C- S- M- D-.
    #expect(
      translate(keyCode, [.control, .shift, .leftOption, .command], config: meta)
        == .send("<C-S-M-D-\(name)>"))
  }
}

// MARK: KEY-5

@Test func theExamplesInTheSpecification() {
  #expect(translate(0x00, .control) == .send("<C-a>"))
  #expect(translate(0x00, [.control, .shift]) == .send("<C-S-a>"))
  #expect(translate(0x12, [.command, .shift]) == .send("<D-!>"))
  #expect(translate(0x07, .leftOption, config: meta) == .send("<M-x>"))
  // Option acting as Compose is applied to the character and not stated.
  #expect(translate(0x23, [.command, .leftOption]) == .send("<D-π>"))
  #expect(translate(0x30, .shift) == .send("<S-Tab>"))
  #expect(translate(0x31, .control) == .send("<C-Space>"))
}

@Test func modifierPrefixesComeInAFixedOrder() {
  #expect(translate(0x00, [.command, .control]) == .send("<C-D-a>"))
  #expect(translate(0x00, [.command, .control, .shift]) == .send("<C-S-D-a>"))
  #expect(
    translate(0x00, [.command, .control, .shift, .rightOption], config: meta)
      == .send("<C-S-M-D-a>"))
  #expect(translate(0x00, [.leftOption, .shift], config: meta) == .send("<S-M-a>"))
}

@Test func shiftIsStatedOnlyForAsciiLetters() {
  // A letter: lower case, with S- when Shift is held.
  #expect(translate(0x26, [.control, .shift]) == .send("<C-S-j>"))
  #expect(translate(0x26, .control) == .send("<C-j>"))
  // Anything else: Shift has already chosen the character.
  #expect(translate(0x12, .control) == .send("<C-1>"))
  #expect(translate(0x12, [.control, .shift]) == .send("<C-!>"))
  #expect(translate(0x16, [.control, .shift]) == .send("<C-^>"))
  #expect(translate(0x1b, [.command, .shift]) == .send("<D-_>"))
  // A letter outside ASCII is not folded and Shift is not stated.
  #expect(translate(0x21, [.control, .shift], layout: .german) == .send("<C-Ü>"))
  #expect(translate(0x21, .control, layout: .german) == .send("<C-ü>"))
}

@Test func charactersWithSpecialNames() {
  #expect(translate(0x2b, [.control, .shift]) == .send("<C-lt>"))
  #expect(translate(0x2a, .control) == .send("<C-Bslash>"))
  #expect(translate(0x2a, [.control, .shift]) == .send("<C-Bar>"))
  #expect(translate(0x31, .command) == .send("<D-Space>"))
  #expect(translate(0x31, [.control, .shift]) == .send("<C-Space>"))
  #expect(translate(0x32, .command, layout: .german) == .send("<D-lt>"))
  // Named through Option on a German layout: Option-7 is "|", Option-Shift-7 is "\".
  #expect(translate(0x1a, [.command, .leftOption], layout: .german) == .send("<D-Bar>"))
  #expect(
    translate(0x1a, [.command, .leftOption, .shift], layout: .german) == .send("<D-Bslash>"))
}

@Test func theCharacterComesFromTheLayoutNotTheKeyPosition() {
  // The key that is Z on a US keyboard is Y on a German one.
  #expect(translate(0x06, .control, layout: .german) == .send("<C-y>"))
  #expect(translate(0x10, .control, layout: .german) == .send("<C-z>"))
  // Control-Shift-7 on a German layout is Control-/.
  #expect(translate(0x1a, [.control, .shift], layout: .german) == .send("<C-/>"))
}

@Test func optionActingAsMetaIsIgnoredForTheCharacter() {
  // Meta-A is <M-a>, not <M-å>.
  #expect(translate(0x00, .leftOption, config: meta) == .send("<M-a>"))
  #expect(translate(0x00, [.leftOption, .shift], config: meta) == .send("<S-M-a>"))
  #expect(translate(0x12, [.leftOption, .shift], config: meta) == .send("<M-!>"))
}

@Test func eachOptionKeyFollowsItsOwnSetting() {
  let leftMeta = KeyConfig(leftOption: .meta, rightOption: .compose)
  #expect(translate(0x07, .leftOption, config: leftMeta) == .send("<M-x>"))
  // The right Option key is left to the layout: in insert mode that is text input.
  #expect(translate(0x07, .rightOption, config: leftMeta, mode: "insert") == .textInput)
  #expect(translate(0x07, [.rightOption, .command], config: leftMeta) == .send("<D-≈>"))
  // Both held, one of them Meta: the event is Meta (KEY-6).
  #expect(translate(0x07, [.leftOption, .rightOption], config: leftMeta) == .send("<M-x>"))
}

@Test func aDeadKeyGivesItsBaseCharacter() {
  // Option-E and Option-U are dead keys on a US layout.
  #expect(translate(0x0e, [.command, .leftOption]) == .send("<D-´>"))
  #expect(translate(0x20, [.control, .leftOption]) == .send("<C-¨>"))
}

// MARK: KEY-7

@Test func chordsAppKitDoesNotDeliverAsOrdinaryKeys() {
  #expect(translate(0x30, .control) == .send("<C-Tab>"))
  #expect(translate(0x30, [.control, .shift]) == .send("<C-S-Tab>"))
  #expect(translate(0x31, .control) == .send("<C-Space>"))
  #expect(translate(0x16, .control) == .send("<C-6>"))
  #expect(translate(0x2c, .control) == .send("<C-/>"))
  #expect(translate(0x2f, .command) == .send("<D-.>"))
}

// MARK: KEY-2 and KEY-3

@Test func anOrdinaryKeyGoesToTheTextInputSystem() {
  for mode in ["normal", "insert", "cmdline_normal", "visual", "terminal"] {
    #expect(translate(0x00, mode: mode) == .textInput)
    #expect(translate(0x00, .shift, mode: mode) == .textInput)
    // Option left to the layout composes text.
    #expect(translate(0x00, .leftOption, mode: mode) == .textInput)
  }
}

@Test func outsideTextEntryModesKeysCanBypassTheInputMethod() {
  // "Use input method in: Text-entry modes only".
  for mode in ["normal", "visual", "operator", "showmatch", "some_future_mode"] {
    #expect(translate(0x00, config: bypass, mode: mode) == .send("a"))
    #expect(translate(0x00, .shift, config: bypass, mode: mode) == .send("A"))
    #expect(translate(0x12, .shift, config: bypass, mode: mode) == .send("!"))
    #expect(translate(0x31, config: bypass, mode: mode) == .send(" "))
    // "<" would start a key name, so it is spelled out.
    #expect(translate(0x2b, .shift, config: bypass, mode: mode) == .send("<lt>"))
    #expect(translate(0x2a, config: bypass, mode: mode) == .send("\\"))
    #expect(translate(0x2a, .shift, config: bypass, mode: mode) == .send("|"))
    // A dead key sends its base character at once, with no composition.
    #expect(translate(0x0e, .leftOption, config: bypass, mode: mode) == .send("´"))
    #expect(translate(0x23, .leftOption, config: bypass, mode: mode) == .send("π"))
  }
  // In every text-entry mode the same keys still go to the input system.
  for mode in KeyTranslator.textEntryModes {
    #expect(translate(0x00, config: bypass, mode: mode) == .textInput)
    #expect(translate(0x0e, .leftOption, config: bypass, mode: mode) == .textInput)
  }
  #expect(
    KeyTranslator.textEntryModes
      == ["insert", "replace", "cmdline_normal", "cmdline_insert", "cmdline_replace", "terminal"])
}

@Test func aKeyThatProducesNothingIsLeftToTheSystem() {
  // Key code 0x0a is not in the fake layout.
  #expect(translate(0x0a, .control) == .textInput)
  #expect(translate(0x0a, config: bypass) == .textInput)
}

// MARK: KEY-6

@Test func automaticOptionIsMetaOnlyOnTheTwoEnglishLayouts() {
  #expect(OptionKeySetting.automatic.behavior(inputSourceID: "com.apple.keylayout.US") == .meta)
  #expect(OptionKeySetting.automatic.behavior(inputSourceID: "com.apple.keylayout.ABC") == .meta)
  #expect(
    OptionKeySetting.automatic.behavior(inputSourceID: "com.apple.keylayout.German") == .compose)
  #expect(
    OptionKeySetting.automatic.behavior(inputSourceID: "com.apple.keylayout.USInternational-PC")
      == .compose)
  #expect(OptionKeySetting.automatic.behavior(inputSourceID: nil) == .compose)
  #expect(OptionKeySetting.meta.behavior(inputSourceID: "com.apple.keylayout.German") == .meta)
  #expect(OptionKeySetting.compose.behavior(inputSourceID: "com.apple.keylayout.US") == .compose)
  #expect(OptionKeySetting.allCases.map(\.rawValue) == ["automatic", "meta", "compose"])
}

@Test func textIsEscapedForNvimInput() {
  #expect(KeyTranslator.escapeText("a < b") == "a <lt> b")
  #expect(KeyTranslator.escapeText("<<") == "<lt><lt>")
  #expect(KeyTranslator.escapeText("<") == "<lt>")
  #expect(KeyTranslator.escapeText("no change > here") == "no change > here")
  #expect(KeyTranslator.escapeText("") == "")
  #expect(KeyTranslator.escapeText("한글 <CR>") == "한글 <lt>CR>")
}

@Test func modifierSetsCombine() {
  #expect(KeyModifiers.leftOption.hasOption)
  #expect(KeyModifiers.rightOption.hasOption)
  #expect(!KeyModifiers([.control, .shift, .command]).hasOption)
  #expect(KeyEvent(keyCode: 1) == KeyEvent(keyCode: 1, modifiers: []))
}

// MARK: KEY-3, KEY-5: Caps Lock

/// A key-down in normal mode with Caps Lock on, with keys outside text entry sent directly.
private func withCapsLock(
  _ keyCode: UInt16, _ modifiers: KeyModifiers = [], config: KeyConfig = bypass,
  layout: FakeLayout = .us
) -> KeyAction {
  KeyTranslator.translate(
    KeyEvent(keyCode: keyCode, modifiers: modifiers, capsLock: true), config: config,
    mode: "normal", layout: layout)
}

@Test func capsLockChoosesTheCharacterAsTheLayoutHasItAndIsNeverStated() {
  // A letter is the capital, as it is in insert mode, where the input system applies it.
  #expect(withCapsLock(0x00) == .send("A"))
  #expect(withCapsLock(0x00, .shift) == .send("A"))
  // A key the layout does not change under Caps Lock is what it was.
  #expect(withCapsLock(0x12) == .send("1"))
  #expect(withCapsLock(0x12, .shift) == .send("!"))
  #expect(withCapsLock(0x2b, .shift) == .send("<lt>"))
  // Option left to the layout: Caps Lock is applied with it, as the layout has it, which
  // is not always the capital of what Option alone gives.
  #expect(withCapsLock(0x00, .leftOption) == .send("Å"))
  #expect(withCapsLock(0x23, .leftOption) == .send("∏"))
  #expect(withCapsLock(0x07, .leftOption) == .send("≈"))
  // A letter of another layout.
  #expect(withCapsLock(0x21, layout: .german) == .send("Ü"))
}

@Test func capsLockDoesNotChangeAChordOnAnASCIILetter() {
  // The letter is named in lower case and S- goes by the Shift key alone.
  #expect(withCapsLock(0x00, .control) == .send("<C-a>"))
  #expect(withCapsLock(0x00, [.control, .shift]) == .send("<C-S-a>"))
  #expect(withCapsLock(0x00, .command) == .send("<D-a>"))
  #expect(withCapsLock(0x07, .leftOption, config: meta) == .send("<M-x>"))
  // Any other key is named by the character the layout gives with Caps Lock on.
  #expect(withCapsLock(0x12, .control) == .send("<C-1>"))
  #expect(withCapsLock(0x21, .control, layout: .german) == .send("<C-Ü>"))
  #expect(translate(0x21, .control, layout: .german) == .send("<C-ü>"))
  // A named key takes no notice of it.
  #expect(withCapsLock(0x24) == .send("<CR>"))
  #expect(withCapsLock(0x30, .shift) == .send("<S-Tab>"))
}

@Test func capsLockIsLeftToTheInputSystemForAKeyThatIsNotDirect() {
  #expect(
    KeyTranslator.translate(
      KeyEvent(keyCode: 0x00, capsLock: true), config: bypass, mode: "insert",
      layout: FakeLayout.us) == .textInput)
}
