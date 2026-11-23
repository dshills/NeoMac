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
