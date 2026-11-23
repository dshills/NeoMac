import Foundation

/// The app's settings: typed access to the user defaults that back them, with the defaults
/// SPEC.md SET-1 gives (plan decision A9). AppKit code and the Settings window both go
/// through this type.
///
/// Setting a value posts `Settings.didChangeNotification` with the `UserDefaults` object.
public struct Settings: Sendable {
  public static let didChangeNotification = Notification.Name("NeoMacSettingsDidChange")

  /// The user defaults keys. They are part of the app's interface: `defaults write` uses them.
  public enum Key {
    public static let fontFamily = "FontFamily"
    public static let fontSize = "FontSize"
    public static let ligatures = "Ligatures"
    public static let leftOptionKey = "LeftOptionKey"
    public static let rightOptionKey = "RightOptionKey"
    public static let inputMethodMode = "InputMethodMode"
    public static let scrollAnimationDuration = "ScrollAnimationDuration"
    public static let multigrid = "Multigrid"
    public static let nvimPath = "NvimPath"
    public static let nvimExtraArguments = "NvimExtraArguments"
    public static let openFilesIn = "OpenFilesIn"
    public static let appearance = "Appearance"
    public static let syncBackground = "SyncBackground"
    public static let automaticallyCheckForUpdates = "AutomaticallyCheckForUpdates"
    public static let menuKeyEquivalents = "MenuKeyEquivalents"
    public static let lastGridColumns = "LastGridColumns"
    public static let lastGridRows = "LastGridRows"
  }

  /// The size a new window has until one has been resized (SPEC.md WIN-3).
  public static let defaultGridSize = (columns: 120, rows: 40)

  public enum OptionKey: String, Sendable, CaseIterable {
    case automatic, meta, compose
  }

  public enum InputMethodMode: String, Sendable, CaseIterable {
    case textEntryModes, allModes
  }

  public enum OpenFilesIn: String, Sendable, CaseIterable {
    case newWindow, frontmostWindow
  }

  public enum Appearance: String, Sendable, CaseIterable {
    case system, light, dark
  }

  public static let fontSizeRange = 6.0...72.0
  public static let scrollAnimationRange = 0...300

  /// The values a setting has until the user changes it (SPEC.md SET-1).
  public static let registeredDefaults: [String: any Sendable] = [
    Key.fontFamily: "",
    Key.fontSize: 13.0,
    Key.ligatures: true,
    Key.leftOptionKey: OptionKey.automatic.rawValue,
    Key.rightOptionKey: OptionKey.automatic.rawValue,
    Key.inputMethodMode: InputMethodMode.textEntryModes.rawValue,
    Key.scrollAnimationDuration: 80,
    Key.multigrid: true,
    Key.nvimPath: "",
    Key.nvimExtraArguments: "",
    Key.openFilesIn: OpenFilesIn.newWindow.rawValue,
    Key.appearance: Appearance.system.rawValue,
    Key.syncBackground: true,
    Key.automaticallyCheckForUpdates: true,
  ]

  // UserDefaults is documented as thread-safe.
  private nonisolated(unsafe) let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    defaults.register(defaults: Self.registeredDefaults)
  }

  private func set(_ value: Any, for key: String) {
    defaults.set(value, forKey: key)
    NotificationCenter.default.post(name: Self.didChangeNotification, object: defaults)
  }

  private func choice<Value: RawRepresentable>(_ key: String, default fallback: Value) -> Value
  where Value.RawValue == String {
    defaults.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback
  }

  /// The font family. Empty means the system monospaced font (SPEC.md FONT-1).
  public var fontFamily: String {
    get { defaults.string(forKey: Key.fontFamily) ?? "" }
    nonmutating set { set(newValue, for: Key.fontFamily) }
  }

  /// The font size in points, kept within 6 to 72.
  public var fontSize: Double {
    get {
      let stored = defaults.double(forKey: Key.fontSize)
      return min(max(stored, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
    }
    nonmutating set {
      set(
        min(max(newValue, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound),
        for: Key.fontSize)
    }
  }

  public var ligatures: Bool {
    get { defaults.bool(forKey: Key.ligatures) }
    nonmutating set { set(newValue, for: Key.ligatures) }
  }

  public var leftOptionKey: OptionKey {
    get { choice(Key.leftOptionKey, default: .automatic) }
    nonmutating set { set(newValue.rawValue, for: Key.leftOptionKey) }
  }

  public var rightOptionKey: OptionKey {
    get { choice(Key.rightOptionKey, default: .automatic) }
    nonmutating set { set(newValue.rawValue, for: Key.rightOptionKey) }
  }

  public var inputMethodMode: InputMethodMode {
    get { choice(Key.inputMethodMode, default: .textEntryModes) }
    nonmutating set { set(newValue.rawValue, for: Key.inputMethodMode) }
  }

  /// Milliseconds, 0 to 300. 0 turns scroll animation off.
  public var scrollAnimationDuration: Int {
    get {
      let stored = defaults.integer(forKey: Key.scrollAnimationDuration)
      return min(
        max(stored, Self.scrollAnimationRange.lowerBound), Self.scrollAnimationRange.upperBound)
    }
    nonmutating set {
      set(
        min(
          max(newValue, Self.scrollAnimationRange.lowerBound), Self.scrollAnimationRange.upperBound),
        for: Key.scrollAnimationDuration)
    }
  }

  public var multigrid: Bool {
    get { defaults.bool(forKey: Key.multigrid) }
    nonmutating set { set(newValue, for: Key.multigrid) }
  }

  /// The Neovim binary for spawned servers. Empty means the bundled one (SPEC.md BUND-3).
  public var nvimPath: String {
    get { defaults.string(forKey: Key.nvimPath) ?? "" }
    nonmutating set { set(newValue, for: Key.nvimPath) }
  }

  /// Extra arguments for spawned servers, split on whitespace when used (SPEC.md PROC-2).
  public var nvimExtraArguments: String {
    get { defaults.string(forKey: Key.nvimExtraArguments) ?? "" }
    nonmutating set { set(newValue, for: Key.nvimExtraArguments) }
  }

  public var openFilesIn: OpenFilesIn {
    get { choice(Key.openFilesIn, default: .newWindow) }
    nonmutating set { set(newValue.rawValue, for: Key.openFilesIn) }
  }

  public var appearance: Appearance {
    get { choice(Key.appearance, default: .system) }
    nonmutating set { set(newValue.rawValue, for: Key.appearance) }
  }

  public var syncBackground: Bool {
    get { defaults.bool(forKey: Key.syncBackground) }
    nonmutating set { set(newValue, for: Key.syncBackground) }
  }

  public var automaticallyCheckForUpdates: Bool {
    get { defaults.bool(forKey: Key.automaticallyCheckForUpdates) }
    nonmutating set { set(newValue, for: Key.automaticallyCheckForUpdates) }
  }

  /// The menu key equivalents: the defaults with the user's changes (SPEC.md MENU-2).
  public var menuShortcuts: MenuShortcuts {
    get {
      MenuShortcuts(
        overrides: defaults.dictionary(forKey: Key.menuKeyEquivalents) as? [String: String] ?? [:])
    }
    nonmutating set { set(newValue.overrides, for: Key.menuKeyEquivalents) }
  }

  /// The grid size new windows start at: that of the editor window most recently resized,
  /// or 120 by 40 when none has been (SPEC.md WIN-3).
  public var newWindowGridSize: (columns: Int, rows: Int) {
    get {
      let columns = defaults.integer(forKey: Key.lastGridColumns)
      let rows = defaults.integer(forKey: Key.lastGridRows)
      guard columns >= GridSize.minimumColumns, rows >= GridSize.minimumRows else {
        return Self.defaultGridSize
      }
      return (columns, rows)
    }
    nonmutating set {
      defaults.set(newValue.columns, forKey: Key.lastGridColumns)
      defaults.set(newValue.rows, forKey: Key.lastGridRows)
    }
  }
}
