import AppKit
import NeoMacCore
import SwiftUI

/// The Menu Shortcuts pane: every item of the menu bar with its key equivalent, which can
/// be changed or removed, except for Quit NeoMac and Settings… (SPEC.md MENU-2).
struct ShortcutsPane: View {
  @ObservedObject var model: SettingsModel
  /// The item whose next key press becomes its shortcut.
  @State private var recording: MenuCommand?
  /// The message shown under an item whose last attempt was rejected.
  @State private var rejected: (command: MenuCommand, message: String)?

  var body: some View {
    List(MenuCommand.allCases, id: \.self) { command in
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text("\(command.menu) ▸ \(command.title)")
          Spacer()
          if recording == command {
            Text("Press a shortcut…").foregroundStyle(.secondary)
            KeyCapture { event in record(event, for: command) }
              .frame(width: 1, height: 1)
            Button("Cancel") { recording = nil }
          } else {
            Text(model.settings.menuShortcuts.shortcut(for: command)?.display ?? "none")
              .monospaced()
              .foregroundStyle(.secondary)
            if command.isShortcutEditable {
              Button("Change") {
                rejected = nil
                recording = command
              }
              Button("Remove") { assign(nil, to: command) }
                .disabled(model.settings.menuShortcuts.shortcut(for: command) == nil)
            }
          }
        }
        if let rejected, rejected.command == command {
          Text(rejected.message).font(.footnote).foregroundStyle(.red)
        }
      }
    }
  }

  private func record(_ event: NSEvent, for command: MenuCommand) {
    recording = nil
    // Escape on its own cancels; it could not be a shortcut anyway, having no Command.
    if event.keyCode == 0x35 && !event.modifierFlags.contains(.command) { return }
    assign(ShortcutCapture.shortcut(from: event), to: command)
  }

  /// Applies a change, or shows why it was rejected and leaves everything as it was.
  private func assign(_ shortcut: Shortcut?, to command: MenuCommand) {
    var shortcuts = model.settings.menuShortcuts
    // A chord one of macOS's own menu items has is taken too (SPEC.md MENU-2).
    if let shortcut, let taken = MainMenu.systemItems().first(where: { $0.shortcut == shortcut }) {
      rejected = (command, "Already used by \(taken.name), which macOS provides.")
      return
    }
    do {
      try shortcuts.assign(shortcut, to: command)
      rejected = nil
      model.objectWillChange.send()
      model.settings.menuShortcuts = shortcuts
    } catch let error as MenuShortcuts.AssignError {
      rejected = (command, error.message)
    } catch {
      rejected = (command, "\(error)")
    }
  }
}

/// Turns a key-down event into the shortcut it would be.
@MainActor
enum ShortcutCapture {
  static func shortcut(from event: NSEvent) -> Shortcut? {
    // The key as the layout gives it without Shift, so Shift is stated as a modifier.
    let key =
      UCKeyLayoutTranslator().character(
        keyCode: event.keyCode, shift: false, capsLock: false, option: false)
      ?? event.charactersIgnoringModifiers?.lowercased()
    guard let key, !key.isEmpty else { return nil }
    let flags = event.modifierFlags
    return Shortcut(
      key, command: flags.contains(.command), shift: flags.contains(.shift),
      option: flags.contains(.option), control: flags.contains(.control))
  }
}

/// A view that takes the keyboard and reports the next key-down, including one with
/// Command held, which AppKit would otherwise treat as a menu key equivalent.
private struct KeyCapture: NSViewRepresentable {
  let onKey: (NSEvent) -> Void

  func makeNSView(context: Context) -> CaptureView {
    let view = CaptureView()
    view.onKey = onKey
    DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    return view
  }

  func updateNSView(_ view: CaptureView, context: Context) {
    view.onKey = onKey
  }

  final class CaptureView: NSView {
    var onKey: ((NSEvent) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
      onKey?(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.type == .keyDown, window?.firstResponder === self else { return false }
      onKey?(event)
      return true
    }
  }
}
