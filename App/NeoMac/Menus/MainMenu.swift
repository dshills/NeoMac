import AppKit
import NeoMacCore

/// Builds the menu bar of SPEC.md MENU-1 in code, with the key equivalents the user has
/// chosen (MENU-2). Because these are real menu key equivalents, AppKit gives a chord to
/// its menu item when it has one; a chord no item claims reaches the editor view and is
/// sent to Neovim (KEY-8).
@MainActor
enum MainMenu {
  /// The selector each item sends. Items with a nil target go up the responder chain, which
  /// ends at the app delegate.
  private static func action(for command: MenuCommand) -> Selector {
    switch command {
    case .about: return #selector(AppDelegate.showAbout(_:))
    case .acknowledgements: return #selector(AppDelegate.showAcknowledgements(_:))
    case .checkForUpdates: return #selector(AppDelegate.checkForUpdates(_:))
    case .settings: return #selector(AppDelegate.showSettings(_:))
    case .hide: return #selector(NSApplication.hide(_:))
    case .hideOthers: return #selector(NSApplication.hideOtherApplications(_:))
    case .showAll: return #selector(NSApplication.unhideAllApplications(_:))
    case .quit: return #selector(NSApplication.terminate(_:))
    case .newWindow: return #selector(AppDelegate.newWindow(_:))
    case .open: return #selector(AppDelegate.openDocument(_:))
    case .connectToServer: return #selector(AppDelegate.connectToServer(_:))
    case .save: return #selector(AppDelegate.saveBuffer(_:))
    case .close: return #selector(AppDelegate.closeBuffer(_:))
    case .closeWindow: return #selector(AppDelegate.closeWindow(_:))
    case .copy: return #selector(AppDelegate.copySelection(_:))
    case .paste: return #selector(AppDelegate.pasteText(_:))
    case .bigger: return #selector(AppDelegate.makeFontBigger(_:))
    case .smaller: return #selector(AppDelegate.makeFontSmaller(_:))
    case .actualSize: return #selector(AppDelegate.resetFontSize(_:))
    case .enterFullScreen: return #selector(NSWindow.toggleFullScreen(_:))
    case .minimize: return #selector(NSWindow.performMiniaturize(_:))
    case .zoom: return #selector(NSWindow.performZoom(_:))
    }
  }

  /// The menu command an item stands for, if it is one of MENU-1's.
  static func command(of item: NSMenuItem) -> MenuCommand? {
    (item.representedObject as? String).flatMap(MenuCommand.init(rawValue:))
  }

  /// The key equivalent of a menu item, as a shortcut. Nil when it has none.
  static func shortcut(of item: NSMenuItem) -> Shortcut? {
    let key = item.keyEquivalent
    guard !key.isEmpty else { return nil }
    let mask = item.keyEquivalentModifierMask
    // A chord with the Fn (globe) key, as macOS gives Start Dictation… and Emoji &
    // Symbols, is not one a shortcut here can be: it is no key equivalent to clash with.
    guard !mask.contains(.function) else { return nil }
    // An upper-case key equivalent means Shift without saying so in the mask.
    let impliesShift = key != key.lowercased() && key == key.uppercased()
    return Shortcut(
      key, command: mask.contains(.command), shift: mask.contains(.shift) || impliesShift,
      option: mask.contains(.option), control: mask.contains(.control))
  }

  /// The items macOS has put in the menu bar itself (the window-tabbing items, the list
  /// of windows) that have a key equivalent, each as "Menu ▸ Item" (SPEC.md MENU-2).
  static func systemItems(in menu: NSMenu? = NSApp.mainMenu, under path: String = "")
    -> [(name: String, shortcut: Shortcut)]
  {
    var found: [(name: String, shortcut: Shortcut)] = []
    for item in menu?.items ?? [] where !item.isSeparatorItem {
      let name = path.isEmpty ? item.title : "\(path) ▸ \(item.title)"
      if let submenu = item.submenu {
        found += systemItems(in: submenu, under: name)
      } else if command(of: item) == nil, let shortcut = shortcut(of: item) {
        found.append((name, shortcut))
      }
    }
    return found
  }

  private static func item(_ command: MenuCommand, _ shortcuts: MenuShortcuts) -> NSMenuItem {
    let item = NSMenuItem(title: command.title, action: action(for: command), keyEquivalent: "")
    item.representedObject = command.rawValue
    if let shortcut = shortcuts.shortcut(for: command) {
      item.keyEquivalent = shortcut.key
      var mask: NSEvent.ModifierFlags = []
      if shortcut.command { mask.insert(.command) }
      if shortcut.shift { mask.insert(.shift) }
      if shortcut.option { mask.insert(.option) }
      if shortcut.control { mask.insert(.control) }
      item.keyEquivalentModifierMask = mask
    }
    return item
  }

  static func make(shortcuts: MenuShortcuts) -> NSMenu {
    let main = NSMenu()
    func submenu(_ title: String, _ items: [NSMenuItem?]) -> NSMenu {
      let menu = NSMenu(title: title)
      for item in items {
        menu.addItem(item ?? .separator())
      }
      let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      holder.submenu = menu
      main.addItem(holder)
      return menu
    }
    func entry(_ command: MenuCommand) -> NSMenuItem { item(command, shortcuts) }

    _ = submenu(
      "NeoMac",
      [
        entry(.about), entry(.acknowledgements), entry(.checkForUpdates), nil,
        entry(.settings), nil, entry(.hide), entry(.hideOthers), entry(.showAll), nil,
        entry(.quit),
      ])
    _ = submenu(
      "File",
      [
        entry(.newWindow), entry(.open), entry(.connectToServer), nil, entry(.save),
        entry(.close), entry(.closeWindow),
      ])
    _ = submenu("Edit", [entry(.copy), entry(.paste)])
    _ = submenu(
      "View", [entry(.bigger), entry(.smaller), entry(.actualSize), nil, entry(.enterFullScreen)])
    // AppKit adds the tabbing items and the list of windows to the Window menu itself.
    let window = submenu("Window", [entry(.minimize), entry(.zoom), nil])
    NSApp.windowsMenu = window
    return main
  }
}
