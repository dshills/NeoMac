import Foundation
import KeyInput
import Testing

private func range(_ location: Int, _ length: Int) -> NSRange {
  NSRange(location: location, length: length)
}

private let notFound = NSRange(location: NSNotFound, length: 0)

// MARK: - Marked text (IME-5)

@Test func withNothingMarkedTheDocumentIsEmpty() {
  let state = MarkedTextState()
  #expect(!state.hasMarkedText)
  #expect(state.markedRange == notFound)
  #expect(state.selectedRange == range(0, 0))
  #expect(state.substring(in: range(0, 5)) == nil)
  #expect(state.selectedCharacters == nil)
}

@Test func markedTextIsTheWholeDocument() {
  var state = MarkedTextState()
  state.setMarkedText("にほん", selectedRange: range(3, 0))
  #expect(state.hasMarkedText)
  #expect(state.markedRange == range(0, 3))
  #expect(state.selectedRange == range(3, 0))
  #expect(state.substring(in: range(0, 3))?.text == "にほん")
  #expect(state.substring(in: range(1, 1))?.text == "ほ")
  #expect(state.substring(in: range(1, 1))?.actualRange == range(1, 1))
  // A request that runs past the end gives what there is.
  #expect(state.substring(in: range(2, 10))?.text == "ん")
  #expect(state.substring(in: range(2, 10))?.actualRange == range(2, 1))
  // A request wholly outside gives nothing.
  #expect(state.substring(in: range(3, 2)) == nil)
  #expect(state.substring(in: range(1, 0)) == nil)
  #expect(state.substring(in: notFound) == nil)
}

@Test func theSelectionIsKeptInsideTheMarkedText() {
  var state = MarkedTextState()
  state.setMarkedText("abc", selectedRange: range(1, 1))
  #expect(state.selectedRange == range(1, 1))
  state.setMarkedText("abc", selectedRange: range(2, 10))
  #expect(state.selectedRange == range(2, 1))
  state.setMarkedText("abc", selectedRange: range(9, 2))
  #expect(state.selectedRange == range(3, 0))
  // "Not found" puts the insertion point at the end.
  state.setMarkedText("abc", selectedRange: notFound)
  #expect(state.selectedRange == range(3, 0))
  state.setMarkedText("abc", selectedRange: range(-4, 2))
  #expect(state.selectedRange == range(0, 2))
}

@Test func anEmptyStringOrClearingEndsTheComposition() {
  var state = MarkedTextState()
  state.setMarkedText("한", selectedRange: range(1, 0))
  state.setMarkedText("", selectedRange: range(0, 0))
  #expect(!state.hasMarkedText)
  #expect(state.markedRange == notFound)
  #expect(state.selectedRange == range(0, 0))

  state.setMarkedText("한글", selectedRange: range(2, 0))
  state.clear()
  #expect(state == MarkedTextState())
}

@Test func rangesNeverSplitACharacter() {
  var state = MarkedTextState()
  // "a", an emoji that is a surrogate pair, "e" with a combining acute, "z":
  // UTF-16 offsets a 0, 😀 1-2, e 3, ́ 4, z 5.
  let text = "a😀e\u{0301}z"
  #expect(text.utf16.count == 6)
  #expect(text.count == 4)
  state.setMarkedText(text, selectedRange: range(1, 2))
  #expect(state.markedRange == range(0, 6))
  #expect(state.selectedCharacters == 1..<2)

  // Asking for half of the surrogate pair gives the whole character.
  #expect(state.substring(in: range(1, 1))?.text == "😀")
  #expect(state.substring(in: range(1, 1))?.actualRange == range(1, 2))
  #expect(state.substring(in: range(2, 1))?.actualRange == range(1, 2))
  // Asking for the combining mark alone gives it with its base character.
  #expect(state.substring(in: range(4, 1))?.text == "e\u{0301}")
  #expect(state.substring(in: range(4, 1))?.actualRange == range(3, 2))
  #expect(state.substring(in: range(0, 6))?.text == text)

  // A selection that starts or ends inside a character covers that character.
  state.setMarkedText(text, selectedRange: range(2, 2))
  #expect(state.selectedCharacters == 1..<3)
  state.setMarkedText(text, selectedRange: range(4, 2))
  #expect(state.selectedCharacters == 2..<4)
  state.setMarkedText(text, selectedRange: range(0, 6))
  #expect(state.selectedCharacters == 0..<4)
  state.setMarkedText(text, selectedRange: range(6, 0))
  #expect(state.selectedCharacters == nil)
}

// MARK: - PROC-1

@Test func withNoServerWhatWasComposedIsForgottenAndNothingOfferedIsTaken() {
  var state = MarkedTextState()
  let first = state.setMarkedText("ㅎ", selectedRange: range(1, 0))
  #expect(first)
  state.takesText = false
  #expect(!state.hasMarkedText && state.markedRange.location == NSNotFound)
  // What the input method offers meanwhile is refused and leaves nothing behind.
  let refused = state.setMarkedText("하", selectedRange: range(1, 0))
  #expect(!refused)
  #expect(!state.hasMarkedText && state.text.isEmpty)
  #expect(state.substring(in: range(0, 1)) == nil)
  // With a server again, the next text offered is taken, and not what was refused.
  state.takesText = true
  #expect(!state.hasMarkedText)
  let taken = state.setMarkedText("한", selectedRange: range(1, 0))
  #expect(taken && state.text == "한")
}

// MARK: - IME-6

@Test func aModeChangeDiscardsMarkedTextOnlyWhenTheInputMethodIsConfinedToTextEntry() {
  var state = MarkedTextState()
  state.setMarkedText("ㅎ", selectedRange: range(1, 0))
  // "Text-entry modes only".
  #expect(state.isDiscarded(byChangeTo: "normal", inputMethodInAllModes: false))
  #expect(state.isDiscarded(byChangeTo: "visual", inputMethodInAllModes: false))
  for mode in KeyTranslator.textEntryModes {
    #expect(!state.isDiscarded(byChangeTo: mode, inputMethodInAllModes: false))
  }
  // "All modes": a mode change never discards.
  #expect(!state.isDiscarded(byChangeTo: "normal", inputMethodInAllModes: true))
  // With nothing marked there is nothing to discard.
  #expect(!MarkedTextState().isDiscarded(byChangeTo: "normal", inputMethodInAllModes: false))
}

@Test func aPassThroughNormalModeInsideOneFlushStillDiscards() {
  // The view acts on every drained mode event in order, not only on the last mode.
  var state = MarkedTextState()
  state.setMarkedText("か", selectedRange: range(1, 0))
  for mode in ["normal", "insert"]
  where state.isDiscarded(byChangeTo: mode, inputMethodInAllModes: false) {
    state.clear()
  }
  #expect(!state.hasMarkedText)

  // Had only the final mode been looked at, the text would wrongly have survived.
  var wrong = MarkedTextState()
  wrong.setMarkedText("か", selectedRange: range(1, 0))
  #expect(!wrong.isDiscarded(byChangeTo: "insert", inputMethodInAllModes: false))
}

// MARK: - KEY-10

@Test func oneKeyDownGivesOneInputHoweverManyCallbacksItCauses() {
  var buffer = InputEventBuffer()
  // During one key-down the input method commits text twice and passes one command back.
  buffer.beginEvent()
  #expect(buffer.isHandlingEvent)
  #expect(buffer.add("한") == nil)
  #expect(buffer.add("<CR>") == nil)
  #expect(buffer.add("글") == nil)
  #expect(buffer.endEvent() == "한<CR>글")
  #expect(!buffer.isHandlingEvent)
}

@Test func aKeyDownThatOnlyContinuesTheCompositionSendsNothing() {
  var buffer = InputEventBuffer()
  buffer.beginEvent()
  #expect(buffer.endEvent() == nil)
  buffer.beginEvent()
  #expect(buffer.add("") == nil)
  #expect(buffer.endEvent() == nil)
}

@Test func textThatArrivesOutsideAKeyDownIsSentAtOnce() {
  // The emoji picker and dictation insert text with no key event in progress.
  var buffer = InputEventBuffer()
  #expect(buffer.add("😀") == "😀")
  #expect(buffer.add("dictated words") == "dictated words")
  #expect(buffer.add("") == nil)
  // Nothing is left over for the next key-down.
  buffer.beginEvent()
  #expect(buffer.endEvent() == nil)
  // And a key-down's leftovers never leak into a later one.
  buffer.beginEvent()
  _ = buffer.add("a")
  buffer.beginEvent()
  #expect(buffer.endEvent() == nil)
}

// MARK: - doCommand(by:)

@Test func commandsFromTheInputSystemMapToNeovimKeys() {
  let expected = [
    "insertNewline:": "<CR>", "insertTab:": "<Tab>", "insertBacktab:": "<S-Tab>",
    "deleteBackward:": "<BS>", "deleteForward:": "<Del>", "cancelOperation:": "<Esc>",
    "moveLeft:": "<Left>", "moveRight:": "<Right>", "moveUp:": "<Up>", "moveDown:": "<Down>",
    "moveToBeginningOfLine:": "<Home>", "moveToEndOfLine:": "<End>", "pageUp:": "<PageUp>",
    "pageDown:": "<PageDown>",
  ]
  for (selector, key) in expected {
    #expect(DoCommandMap.key(forSelectorNamed: selector) == key)
  }
}

@Test func aCommandWithNoMappingSendsNothing() {
  #expect(DoCommandMap.key(forSelectorNamed: "noop:") == nil)
  #expect(DoCommandMap.key(forSelectorNamed: "transpose:") == nil)
  #expect(DoCommandMap.key(forSelectorNamed: "insertNewline") == nil)
  #expect(DoCommandMap.key(forSelectorNamed: "") == nil)
}

@Test func theTableOfCommandsIsTheOneInTheSpec() {
  // SPEC.md IME-3, row for row.
  #expect(
    DoCommandMap.keys == [
      "insertNewline:": "<CR>", "insertLineBreak:": "<CR>",
      "insertNewlineIgnoringFieldEditor:": "<CR>",
      "insertTab:": "<Tab>", "insertTabIgnoringFieldEditor:": "<Tab>",
      "insertBacktab:": "<S-Tab>",
      "deleteBackward:": "<BS>", "deleteForward:": "<Del>",
      "cancelOperation:": "<Esc>", "complete:": "<Esc>",
      "moveLeft:": "<Left>", "moveBackward:": "<Left>",
      "moveRight:": "<Right>", "moveForward:": "<Right>",
      "moveUp:": "<Up>", "moveDown:": "<Down>",
      "moveToBeginningOfLine:": "<Home>", "moveToLeftEndOfLine:": "<Home>",
      "scrollToBeginningOfDocument:": "<Home>",
      "moveToEndOfLine:": "<End>", "moveToRightEndOfLine:": "<End>",
      "scrollToEndOfDocument:": "<End>",
      "pageUp:": "<PageUp>", "scrollPageUp:": "<PageUp>",
      "pageDown:": "<PageDown>", "scrollPageDown:": "<PageDown>",
    ])
}

// MARK: - IME-3: a key the input method hands back is sent as the key it is

private let controlN = KeyEvent(keyCode: 0x2d, modifiers: .control)
private let layoutWithN = FakeLayout(keys: [
  0x2d: ["n", "N"], 0x0d: ["w", "W"], 0x00: ["a", "A"],
])

@Test func aControlChordHandedBackIsSentAsTheChordNotAsTheCommandItWasNamed() {
  // The system's key bindings call Control-N `moveDown:`; Neovim is to have <C-n>.
  var buffer = InputEventBuffer()
  buffer.beginEvent(controlN)
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<C-n>")

  // A chord whose command has no entry is not lost.
  buffer.beginEvent(KeyEvent(keyCode: 0x0d, modifiers: .control))
  #expect(buffer.addCommand(selectorNamed: "deleteWordBackward:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<C-w>")
  buffer.beginEvent(KeyEvent(keyCode: 0x0d, modifiers: [.control, .shift]))
  #expect(buffer.addCommand(selectorNamed: "noop:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<C-S-w>")

  // Option acting as Meta is part of the chord too.
  let meta = KeyConfig(leftOption: .meta, rightOption: .meta)
  buffer.beginEvent(KeyEvent(keyCode: 0x00, modifiers: .leftOption))
  #expect(
    buffer.addCommand(selectorNamed: "noop:", config: meta, layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<M-a>")
}

@Test func aNamedKeyHandedBackKeepsItsNameAndItsModifiers() {
  var buffer = InputEventBuffer()
  // Shift-Return comes back as insertNewline: or insertLineBreak:.
  buffer.beginEvent(KeyEvent(keyCode: 0x24, modifiers: .shift))
  #expect(buffer.addCommand(selectorNamed: "insertNewline:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<S-CR>")
  // F5 comes back as complete:.
  buffer.beginEvent(KeyEvent(keyCode: 0x60))
  #expect(buffer.addCommand(selectorNamed: "complete:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<F5>")
  // Shift-Left comes back as a command with no entry.
  buffer.beginEvent(KeyEvent(keyCode: 0x7b, modifiers: .shift))
  #expect(
    buffer.addCommand(selectorNamed: "moveLeftAndModifySelection:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<S-Left>")
  // With no modifier the two readings agree.
  buffer.beginEvent(KeyEvent(keyCode: 0x35))
  #expect(buffer.addCommand(selectorNamed: "cancelOperation:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<Esc>")
}

@Test func textCommittedAndTheKeyHandedBackGoAsOneInputInThatOrder() {
  // Korean 2-Set: a syllable is being composed and Control-N is pressed. The input method
  // commits the syllable and hands the key back.
  var buffer = InputEventBuffer()
  buffer.beginEvent(controlN)
  #expect(buffer.add("한") == nil)
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "한<C-n>")
}

@Test func oneKeyDownIsSentAsItselfOnceHoweverManyCommandsComeBack() {
  var buffer = InputEventBuffer()
  buffer.beginEvent(controlN)
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == nil)
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == nil)
  #expect(buffer.addCommand(selectorNamed: "insertNewline:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<C-n>")
  // The next key-down starts afresh.
  buffer.beginEvent(controlN)
  #expect(buffer.addCommand(selectorNamed: "noop:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<C-n>")
}

@Test func aKeyWithNoNotationOfItsOwnIsSentAsTheCommandOrNotAtAll() {
  var buffer = InputEventBuffer()
  // A letter with no modifier, or with Option left to the layout, is text when it is
  // anything: handed back as a command, only the command says what it was.
  buffer.beginEvent(KeyEvent(keyCode: 0x00))
  #expect(buffer.addCommand(selectorNamed: "insertNewline:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<CR>")
  buffer.beginEvent(KeyEvent(keyCode: 0x00, modifiers: .shift))
  #expect(buffer.addCommand(selectorNamed: "noop:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == nil)
  buffer.beginEvent(KeyEvent(keyCode: 0x00, modifiers: .leftOption))
  #expect(buffer.addCommand(selectorNamed: "transpose:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == nil)
  // A Control chord on a key the layout has no character for has no notation (KEY-2).
  buffer.beginEvent(KeyEvent(keyCode: 0x0a, modifiers: .control))
  #expect(buffer.addCommand(selectorNamed: "noop:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == nil)
  buffer.beginEvent(KeyEvent(keyCode: 0x0a, modifiers: .control))
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<Down>")
  // Without a key-down being handled, or without being told the key, the command is all
  // there is, and each one is its own input.
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == "<Down>")
  #expect(buffer.addCommand(selectorNamed: "noop:", layout: layoutWithN) == nil)
  buffer.beginEvent()
  #expect(buffer.addCommand(selectorNamed: "moveDown:", layout: layoutWithN) == nil)
  #expect(buffer.addCommand(selectorNamed: "insertNewline:", layout: layoutWithN) == nil)
  #expect(buffer.endEvent() == "<Down><CR>")
}

@Test func theModeAndTheInputMethodSettingDoNotChangeWhatAHandedBackKeyIs() {
  // Outside text-entry modes with "Text-entry modes only", a letter is a direct key when
  // it is typed (KEY-2 d). Handed back as a command it is still only a command.
  let textEntryOnly = KeyConfig(inputMethodInAllModes: false)
  let letter = KeyEvent(keyCode: 0x00)
  #expect(
    KeyTranslator.handedBackNotation(letter, config: textEntryOnly, layout: layoutWithN) == nil)
  #expect(KeyTranslator.handedBackNotation(letter, layout: layoutWithN) == nil)
  #expect(
    KeyTranslator.handedBackNotation(controlN, config: textEntryOnly, layout: layoutWithN)
      == "<C-n>")
}
