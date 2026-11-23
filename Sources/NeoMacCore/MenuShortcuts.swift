import Foundation

/// A menu key equivalent: a key and the modifiers held with it.
public struct Shortcut: Hashable, Sendable {
  /// The key, as the character it produces without Shift, in lower case: `s`, `=`, `,`.
  public var key: String
  public var command: Bool
  public var shift: Bool
  public var option: Bool
  public var control: Bool

  public init(
    _ key: String, command: Bool = true, shift: Bool = false, option: Bool = false,
    control: Bool = false
  ) {
    self.key = key.lowercased()
    self.command = command
    self.shift = shift
    self.option = option
    self.control = control
  }

  /// How the shortcut is stored in user defaults, for example `cmd+shift+w`.
  public var encoded: String {
    ([control ? "ctrl" : nil, option ? "opt" : nil, shift ? "shift" : nil, command ? "cmd" : nil]
      .compactMap { $0 } + [key]).joined(separator: "+")
  }

  /// Reads a stored shortcut. The key is whatever follows the last `+`, which may itself
  /// be `+`.
  public init?(encoded: String) {
    guard !encoded.isEmpty else { return nil }
    var parts = encoded.components(separatedBy: "+")
    var key = parts.removeLast()
    if key.isEmpty {
      // "cmd++": the key is "+", and splitting left an extra empty part before it.
      key = "+"
      if parts.last == "" { parts.removeLast() }
    }
    guard !key.isEmpty, parts.allSatisfy({ ["ctrl", "opt", "shift", "cmd"].contains($0) }) else {
      return nil
    }
    self.init(
      key, command: parts.contains("cmd"), shift: parts.contains("shift"),
      option: parts.contains("opt"), control: parts.contains("ctrl"))
  }

  /// How the shortcut is shown, in the order menus use: `⌃⌥⇧⌘W`.
  public var display: String {
    let names = ["\r": "↩", "\t": "⇥", " ": "Space", "\u{1b}": "⎋", "\u{7f}": "⌫"]
    return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "")
      + (command ? "⌘" : "") + (names[key] ?? key.uppercased())
  }
}

/// The menu items of SPEC.md MENU-1.
public enum MenuCommand: String, CaseIterable, Sendable {
  case about, acknowledgements, checkForUpdates, settings, hide, hideOthers, showAll, quit
  case newWindow, open, connectToServer, save, close, closeWindow
  case copy, paste
  case bigger, smaller, actualSize, enterFullScreen
  case minimize, zoom

  public var title: String {
    switch self {
    case .about: return "About NeoMac"
    case .acknowledgements: return "Acknowledgements"
    case .checkForUpdates: return "Check for Updates…"
    case .settings: return "Settings…"
    case .hide: return "Hide NeoMac"
    case .hideOthers: return "Hide Others"
    case .showAll: return "Show All"
    case .quit: return "Quit NeoMac"
    case .newWindow: return "New Window"
    case .open: return "Open…"
    case .connectToServer: return "Connect to Server…"
    case .save: return "Save"
    case .close: return "Close"
    case .closeWindow: return "Close Window"
    case .copy: return "Copy"
    case .paste: return "Paste"
    case .bigger: return "Bigger"
    case .smaller: return "Smaller"
    case .actualSize: return "Actual Size"
    case .enterFullScreen: return "Enter Full Screen"
    case .minimize: return "Minimize"
    case .zoom: return "Zoom"
    }
  }

  /// The menu the item is in.
  public var menu: String {
    switch self {
    case .about, .acknowledgements, .checkForUpdates, .settings, .hide, .hideOthers, .showAll,
      .quit:
      return "NeoMac"
    case .newWindow, .open, .connectToServer, .save, .close, .closeWindow: return "File"
    case .copy, .paste: return "Edit"
    case .bigger, .smaller, .actualSize, .enterFullScreen: return "View"
    case .minimize, .zoom: return "Window"
    }
  }

  /// The key equivalent the item has until the user changes it.
  public var defaultShortcut: Shortcut? {
    switch self {
    case .settings: return Shortcut(",")
    case .hide: return Shortcut("h")
    case .hideOthers: return Shortcut("h", option: true)
    case .quit: return Shortcut("q")
    case .newWindow: return Shortcut("n")
    case .open: return Shortcut("o")
    case .save: return Shortcut("s")
    case .close: return Shortcut("w")
    case .closeWindow: return Shortcut("w", shift: true)
    case .copy: return Shortcut("c")
    case .paste: return Shortcut("v")
    case .bigger: return Shortcut("=")
    case .smaller: return Shortcut("-")
    case .actualSize: return Shortcut("0")
    case .enterFullScreen: return Shortcut("f", control: true)
    case .minimize: return Shortcut("m")
    case .about, .acknowledgements, .checkForUpdates, .showAll, .connectToServer, .zoom:
      return nil
    }
  }

  /// Quit and Settings keep their key equivalents (SPEC.md MENU-2).
  public var isShortcutEditable: Bool {
    self != .quit && self != .settings
  }
}

/// The key equivalents of the menu items: the defaults with the user's changes applied
/// (SPEC.md MENU-2).
public struct MenuShortcuts: Sendable, Equatable {
  public enum AssignError: Error, Equatable, Sendable {
    /// Quit NeoMac and Settings… cannot be changed.
    case notEditable
    /// A key equivalent must include the Command key.
    case missingCommand
    /// Another item already has this key equivalent.
    case conflict(with: MenuCommand)

    /// The inline message the Settings window shows.
    public var message: String {
      switch self {
      case .notEditable: return "This shortcut cannot be changed."
      case .missingCommand: return "A shortcut must include the Command key."
      case .conflict(let other): return "Already used by \(other.menu) ▸ \(other.title)."
      }
    }
  }

  /// What is stored: for each changed item, its shortcut encoded, or an empty string when
  /// the item has had its shortcut removed.
  public private(set) var overrides: [String: String]

  public init(overrides: [String: String] = [:]) {
    // Anything stored for an item that cannot be changed, or that cannot be read, is
    // dropped rather than trusted.
    self.overrides = overrides.filter { name, value in
      guard let command = MenuCommand(rawValue: name), command.isShortcutEditable else {
        return false
      }
      return value.isEmpty || Shortcut(encoded: value)?.command == true
    }
  }

  /// The key equivalent of an item now. Nil when it has none.
  public func shortcut(for command: MenuCommand) -> Shortcut? {
    guard let stored = overrides[command.rawValue] else { return command.defaultShortcut }
    return Shortcut(encoded: stored)
  }

  /// Gives an item a key equivalent, or with nil removes the one it has. A removed chord
  /// is no longer a menu key equivalent, so it reaches Neovim (SPEC.md KEY-8).
  public mutating func assign(_ shortcut: Shortcut?, to command: MenuCommand) throws {
    guard command.isShortcutEditable else { throw AssignError.notEditable }
    guard let shortcut else {
      overrides[command.rawValue] = ""
      return
    }
    guard shortcut.command else { throw AssignError.missingCommand }
    if let other = MenuCommand.allCases.first(where: {
      $0 != command && self.shortcut(for: $0) == shortcut
    }) {
      throw AssignError.conflict(with: other)
    }
    if shortcut == command.defaultShortcut {
      overrides[command.rawValue] = nil
    } else {
      overrides[command.rawValue] = shortcut.encoded
    }
  }

  /// Puts an item's key equivalent back to its default, if no other item has taken it.
  public mutating func reset(_ command: MenuCommand) throws {
    try assign(command.defaultShortcut, to: command)
  }
}
