/// The commands the text input system hands back through `doCommand(by:)`, as Neovim keys.
///
/// While text is being composed every key goes to the input method first (SPEC.md IME-3).
/// A key it does not use comes back as one of these commands and is then sent to Neovim.
/// A command with no entry here sends nothing.
public enum DoCommandMap {
  /// Every command with an input, by selector name (the table in SPEC.md IME-3).
  public static let keys: [String: String] = [
    "insertNewline:": "<CR>",
    "insertLineBreak:": "<CR>",
    "insertNewlineIgnoringFieldEditor:": "<CR>",
    "insertTab:": "<Tab>",
    "insertTabIgnoringFieldEditor:": "<Tab>",
    "insertBacktab:": "<S-Tab>",
    "deleteBackward:": "<BS>",
    "deleteForward:": "<Del>",
    "cancelOperation:": "<Esc>",
    "complete:": "<Esc>",
    "moveLeft:": "<Left>",
    "moveRight:": "<Right>",
    "moveUp:": "<Up>",
    "moveDown:": "<Down>",
    "moveBackward:": "<Left>",
    "moveForward:": "<Right>",
    "moveToBeginningOfLine:": "<Home>",
    "moveToEndOfLine:": "<End>",
    "moveToLeftEndOfLine:": "<Home>",
    "moveToRightEndOfLine:": "<End>",
    "scrollToBeginningOfDocument:": "<Home>",
    "scrollToEndOfDocument:": "<End>",
    "pageUp:": "<PageUp>",
    "pageDown:": "<PageDown>",
    "scrollPageUp:": "<PageUp>",
    "scrollPageDown:": "<PageDown>",
  ]

  /// The Neovim key for a command selector's name, such as `insertNewline:`.
  public static func key(forSelectorNamed name: String) -> String? {
    keys[name]
  }
}
