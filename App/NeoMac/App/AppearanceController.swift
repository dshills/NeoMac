import AppKit
import NeoMacCore

/// Applies the Appearance setting to the app and tells editor windows when the appearance
/// in effect changes, so they can keep Neovim's `background` in step
/// (SPEC.md APPR-1, APPR-2).
@MainActor
final class AppearanceController {
  private let settings: Settings
  private var observation: NSKeyValueObservation?
  private var settingsObserver: (any NSObjectProtocol)?
  private var lastIsDark: Bool
  private var lastSync: Bool

  /// Called when the app turns dark or light, or when syncing is switched on.
  var onBackgroundShouldSync: ((_ dark: Bool) -> Void)?

  init(settings: Settings) {
    self.settings = settings
    lastIsDark = Self.isDark
    lastSync = settings.syncBackground
    apply()
    lastIsDark = Self.isDark
    observation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.effectiveAppearanceChanged() }
    }
    settingsObserver = NotificationCenter.default.addObserver(
      forName: Settings.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.settingsChanged() }
    }
  }

  /// Whether the app's appearance is a dark one now.
  static var isDark: Bool {
    NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }

  /// System follows macOS; Light and Dark force that appearance for every window.
  private func apply() {
    switch settings.appearance {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
  }

  private func settingsChanged() {
    apply()
    let sync = settings.syncBackground
    // Switching the sync on brings every server in line at once.
    if sync && !lastSync { onBackgroundShouldSync?(Self.isDark) }
    lastSync = sync
  }

  private func effectiveAppearanceChanged() {
    let dark = Self.isDark
    guard dark != lastIsDark else { return }
    lastIsDark = dark
    if settings.syncBackground { onBackgroundShouldSync?(dark) }
  }
}
