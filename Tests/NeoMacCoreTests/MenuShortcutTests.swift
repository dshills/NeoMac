import Foundation
import NeoMacCore
import Testing

// MENU-1 and MENU-2.

@Test func theDefaultKeyEquivalentsAreThoseOfTheSpecification() {
  let expected: [MenuCommand: String] = [
    .settings: "⌘,", .hide: "⌘H", .hideOthers: "⌥⌘H", .quit: "⌘Q", .newWindow: "⌘N", .open: "⌘O",
    .save: "⌘S", .close: "⌘W", .closeWindow: "⇧⌘W", .copy: "⌘C", .paste: "⌘V", .bigger: "⌘=",
    .smaller: "⌘-", .actualSize: "⌘0", .enterFullScreen: "⌃⌘F", .minimize: "⌘M",
  ]
  let shortcuts = MenuShortcuts()
  for command in MenuCommand.allCases {
    #expect(shortcuts.shortcut(for: command)?.display == expected[command], "\(command)")
  }
  #expect(MenuCommand.allCases.count == 22)
  // No two items share a default.
  let defaults = MenuCommand.allCases.compactMap(\.defaultShortcut)
  #expect(Set(defaults).count == defaults.count)
  #expect(MenuCommand.save.menu == "File" && MenuCommand.save.title == "Save")
  #expect(MenuCommand.quit.menu == "NeoMac")
}

@Test func aShortcutCanBeChangedOrRemoved() throws {
  var shortcuts = MenuShortcuts()
  try shortcuts.assign(Shortcut("s", shift: true), to: .save)
  #expect(shortcuts.shortcut(for: .save)?.display == "⇧⌘S")
  #expect(shortcuts.overrides == ["save": "shift+cmd+s"])

  // Removed: the item has no key equivalent, so the chord goes to Neovim.
  try shortcuts.assign(nil, to: .copy)
  #expect(shortcuts.shortcut(for: .copy) == nil)
  #expect(shortcuts.overrides["copy"] == "")

  // The chord an item gave up can be taken by another.
  try shortcuts.assign(Shortcut("s"), to: .paste)
  #expect(shortcuts.shortcut(for: .paste)?.display == "⌘S")

  // Setting an item back to its default stores nothing for it.
  try shortcuts.assign(Shortcut("c"), to: .copy)
  #expect(shortcuts.overrides["copy"] == nil)
  #expect(shortcuts.shortcut(for: .copy)?.display == "⌘C")
}

@Test func aShortcutMustIncludeCommand() {
  var shortcuts = MenuShortcuts()
  #expect(throws: MenuShortcuts.AssignError.missingCommand) {
    try shortcuts.assign(Shortcut("s", command: false, control: true), to: .save)
  }
  #expect(throws: MenuShortcuts.AssignError.missingCommand) {
    try shortcuts.assign(Shortcut("s", command: false), to: .save)
  }
  #expect(shortcuts == MenuShortcuts())
  #expect(MenuShortcuts.AssignError.missingCommand.message.contains("Command"))
}

@Test func aShortcutAnotherItemHasIsRejectedAndNeitherChanges() {
  var shortcuts = MenuShortcuts()
  #expect(throws: MenuShortcuts.AssignError.conflict(with: .open)) {
    try shortcuts.assign(Shortcut("o"), to: .save)
  }
  // Including the two that cannot themselves be changed.
  #expect(throws: MenuShortcuts.AssignError.conflict(with: .quit)) {
    try shortcuts.assign(Shortcut("q"), to: .save)
  }
  #expect(throws: MenuShortcuts.AssignError.conflict(with: .settings)) {
    try shortcuts.assign(Shortcut(","), to: .save)
  }
  #expect(shortcuts == MenuShortcuts())
  #expect(shortcuts.shortcut(for: .save)?.display == "⌘S")
  #expect(shortcuts.shortcut(for: .open)?.display == "⌘O")
  // The message names the other item.
  #expect(MenuShortcuts.AssignError.conflict(with: .open).message.contains("File ▸ Open…"))
  // Assigning an item the shortcut it already has is not a conflict.
  #expect(throws: Never.self) { try shortcuts.assign(Shortcut("s"), to: .save) }
}

@Test func quitAndSettingsCannotBeChanged() {
  var shortcuts = MenuShortcuts()
  for command in [MenuCommand.quit, .settings] {
    #expect(!command.isShortcutEditable)
    #expect(throws: MenuShortcuts.AssignError.notEditable) {
      try shortcuts.assign(Shortcut("j"), to: command)
    }
    #expect(throws: MenuShortcuts.AssignError.notEditable) {
      try shortcuts.assign(nil, to: command)
    }
  }
  #expect(MenuCommand.allCases.filter { !$0.isShortcutEditable } == [.settings, .quit])
  // Something stored for them by hand is ignored.
  let tampered = MenuShortcuts(overrides: ["quit": "cmd+j", "settings": "", "nonsense": "cmd+k"])
  #expect(tampered.shortcut(for: .quit)?.display == "⌘Q")
  #expect(tampered.shortcut(for: .settings)?.display == "⌘,")
  #expect(tampered.overrides.isEmpty)
}

@Test func storedValuesThatCannotBeReadOrLackCommandFallBackToTheDefault() {
  let shortcuts = MenuShortcuts(overrides: [
    "save": "ctrl+s", "open": "garbage+o", "copy": "cmd+", "paste": "cmd+shift+v",
  ])
  #expect(shortcuts.shortcut(for: .save)?.display == "⌘S")
  #expect(shortcuts.shortcut(for: .open)?.display == "⌘O")
  #expect(shortcuts.shortcut(for: .paste)?.display == "⇧⌘V")
}

@Test func shortcutsRoundTripThroughTheirStoredForm() {
  for shortcut in [
    Shortcut("s"), Shortcut("W", shift: true), Shortcut("f", control: true),
    Shortcut("h", option: true), Shortcut("=", shift: true, option: true, control: true),
    Shortcut("+"), Shortcut("+", shift: true), Shortcut(","), Shortcut("-"), Shortcut(" "),
  ] {
    #expect(Shortcut(encoded: shortcut.encoded) == shortcut, "\(shortcut.encoded)")
  }
  #expect(Shortcut("W", shift: true).key == "w")
  #expect(Shortcut("w", shift: true, option: true, control: true).display == "⌃⌥⇧⌘W")
  #expect(Shortcut(encoded: "") == nil)
  #expect(Shortcut(encoded: "hyper+s") == nil)
  #expect(Shortcut(" ").display == "⌘Space")
}

@Test func menuShortcutsAndWindowSizeAreKeptInSettings() throws {
  let name = "com.dshills.neomac.tests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let settings = Settings(defaults: defaults)

  var shortcuts = settings.menuShortcuts
  #expect(shortcuts == MenuShortcuts())
  try shortcuts.assign(nil, to: .save)
  try shortcuts.assign(Shortcut("k", shift: true), to: .open)
  settings.menuShortcuts = shortcuts
  #expect(Settings(defaults: defaults).menuShortcuts == shortcuts)
  #expect(
    defaults.dictionary(forKey: "MenuKeyEquivalents") as? [String: String] == [
      "save": "", "open": "shift+cmd+k",
    ])

  // WIN-3: 120 by 40 until a window has been resized.
  #expect(settings.newWindowGridSize == (120, 40))
  settings.newWindowGridSize = (100, 30)
  #expect(Settings(defaults: defaults).newWindowGridSize == (100, 30))
  // A recorded size too small to be real is not used.
  settings.newWindowGridSize = (3, 1)
  #expect(settings.newWindowGridSize == (120, 40))
}
