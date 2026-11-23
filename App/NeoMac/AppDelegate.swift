import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private var window: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.mainMenu = makePlaceholderMenu()
    window = makePlaceholderWindow()
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  /// An empty window. Phase 4 replaces it with the editor window.
  private func makePlaceholderWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.title = "NeoMac"
    window.isReleasedWhenClosed = false
    window.center()
    return window
  }

  /// Just enough menu for the app to be quit from the keyboard. Phase 8 builds
  /// the real menu bar (SPEC.md MENU-1).
  private func makePlaceholderMenu() -> NSMenu {
    let appMenu = NSMenu()
    appMenu.addItem(
      withTitle: "Quit NeoMac",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let appItem = NSMenuItem()
    appItem.submenu = appMenu
    let mainMenu = NSMenu()
    mainMenu.addItem(appItem)
    return mainMenu
  }
}
