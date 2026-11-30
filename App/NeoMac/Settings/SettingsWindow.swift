import AppKit
import NeoMacCore
import NeoMacRender
import SwiftUI

/// The Settings window: SwiftUI panes in an AppKit window (SPEC.md SET-1, PLAT-3).
@MainActor
final class SettingsWindowController {
  static let shared = SettingsWindowController()
  private var window: NSWindow?

  func show(settings: NeoMacCore.Settings) {
    if window == nil {
      let hosting = NSHostingController(rootView: SettingsView(model: SettingsModel(settings)))
      let window = NSWindow(contentViewController: hosting)
      window.title = "Settings"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.center()
      self.window = window
    }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  /// The window's content, for drawing it without showing it (the self-test).
  var contentView: NSView? { window?.contentView }

  /// The window's number, for reading it back as the window server shows it (the
  /// self-test).
  var windowNumber: Int? { window?.windowNumber }
}

/// The settings as SwiftUI sees them. Every change is written straight to user defaults,
/// which is what makes each setting apply at once.
@MainActor
final class SettingsModel: ObservableObject {
  let settings: NeoMacCore.Settings

  init(_ settings: NeoMacCore.Settings) {
    self.settings = settings
  }

  /// A binding to one setting.
  func binding<Value>(
    _ get: @escaping (NeoMacCore.Settings) -> Value,
    _ set: @escaping (NeoMacCore.Settings, Value) -> Void
  ) -> Binding<Value> {
    Binding(
      get: { get(self.settings) },
      set: { newValue in
        self.objectWillChange.send()
        set(self.settings, newValue)
      })
  }

  /// The saved font family, when it is not one the picker lists: one that has been
  /// removed, or one set outside the Settings window that is not fixed-pitch.
  var unlistedFontFamily: (name: String, isInstalled: Bool)? {
    let saved = settings.fontFamily
    guard !saved.isEmpty, !fontFamilies.contains(saved) else { return nil }
    return (saved, FontSelection.isInstalled(saved))
  }

  /// The installed fixed-pitch font families.
  let fontFamilies: [String] = {
    NSFontManager.shared.availableFontFamilies.filter { family in
      guard
        let font = NSFont(name: family, size: 12)
          ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 12)
      else { return false }
      return font.isFixedPitch
    }.sorted()
  }()
}

struct SettingsView: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    TabView {
      GeneralPane(model: model).tabItem { Label("General", systemImage: "gearshape") }
      TextPane(model: model).tabItem { Label("Text", systemImage: "textformat") }
      KeyboardPane(model: model).tabItem { Label("Keyboard", systemImage: "keyboard") }
      ShortcutsPane(model: model).tabItem { Label("Menu Shortcuts", systemImage: "command") }
      NeovimPane(model: model).tabItem { Label("Neovim", systemImage: "terminal") }
      UpdatesPane(model: model).tabItem {
        Label("Updates", systemImage: "arrow.triangle.2.circlepath")
      }
    }
    .frame(width: 560, height: 420)
    .padding()
  }
}

private struct GeneralPane: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    Form {
      Picker(
        "Open files from Finder in:",
        selection: model.binding({ $0.openFilesIn }, { $0.openFilesIn = $1 })
      ) {
        Text("New window").tag(NeoMacCore.Settings.OpenFilesIn.newWindow)
        Text("Frontmost window").tag(NeoMacCore.Settings.OpenFilesIn.frontmostWindow)
      }
      Picker(
        "Appearance:", selection: model.binding({ $0.appearance }, { $0.appearance = $1 })
      ) {
        Text("System").tag(NeoMacCore.Settings.Appearance.system)
        Text("Light").tag(NeoMacCore.Settings.Appearance.light)
        Text("Dark").tag(NeoMacCore.Settings.Appearance.dark)
      }
      Toggle(
        "Sync Neovim's 'background' with the appearance",
        isOn: model.binding({ $0.syncBackground }, { $0.syncBackground = $1 }))
    }
    .formStyle(.grouped)
  }
}

private struct TextPane: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    Form {
      Picker(
        "Font:", selection: model.binding({ $0.fontFamily }, { $0.fontFamily = $1 })
      ) {
        Text("System Monospaced").tag("")
        // A saved family that has since been removed stays the selection, and is shown
        // for what it is; windows use the system font meanwhile (SPEC.md FONT-1).
        if let unlisted = model.unlistedFontFamily {
          Text(unlisted.isInstalled ? unlisted.name : "\(unlisted.name) (not installed)")
            .tag(unlisted.name)
        }
        ForEach(model.fontFamilies, id: \.self) { Text($0).tag($0) }
      }
      Stepper(
        value: model.binding({ $0.fontSize }, { $0.fontSize = $1 }),
        in: NeoMacCore.Settings.fontSizeRange, step: 1
      ) {
        Text("Size: \(model.settings.fontSize.formatted()) pt")
      }
      Toggle("Ligatures", isOn: model.binding({ $0.ligatures }, { $0.ligatures = $1 }))
      VStack(alignment: .leading) {
        Text(
          model.settings.scrollAnimationDuration == 0
            ? "Scroll animation: off"
            : "Scroll animation: \(model.settings.scrollAnimationDuration) ms")
        Slider(
          value: model.binding(
            { Double($0.scrollAnimationDuration) }, { $0.scrollAnimationDuration = Int($1) }),
          in: 0...300, step: 10)
      }
      Text("A font set with 'guifont' in Neovim overrides the font for that window.")
        .font(.footnote).foregroundStyle(.secondary)
    }
    .formStyle(.grouped)
  }
}

private struct KeyboardPane: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    Form {
      optionPicker(
        "Left Option key:", model.binding({ $0.leftOptionKey }, { $0.leftOptionKey = $1 }))
      optionPicker(
        "Right Option key:", model.binding({ $0.rightOptionKey }, { $0.rightOptionKey = $1 }))
      Text(
        "Meta sends Option as a modifier to Neovim. Compose leaves it to the keyboard "
          + "layout. Automatic is Meta on the US and ABC layouts and Compose on others."
      )
      .font(.footnote).foregroundStyle(.secondary)
      Picker(
        "Use input method in:",
        selection: model.binding({ $0.inputMethodMode }, { $0.inputMethodMode = $1 })
      ) {
        Text("Text-entry modes only").tag(NeoMacCore.Settings.InputMethodMode.textEntryModes)
        Text("All modes").tag(NeoMacCore.Settings.InputMethodMode.allModes)
      }
    }
    .formStyle(.grouped)
  }

  private func optionPicker(_ title: String, _ selection: Binding<NeoMacCore.Settings.OptionKey>)
    -> some View
  {
    Picker(title, selection: selection) {
      Text("Automatic").tag(NeoMacCore.Settings.OptionKey.automatic)
      Text("Meta").tag(NeoMacCore.Settings.OptionKey.meta)
      Text("Compose").tag(NeoMacCore.Settings.OptionKey.compose)
    }
  }
}

private struct NeovimPane: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    Form {
      HStack {
        TextField(
          "Neovim binary:", text: model.binding({ $0.nvimPath }, { $0.nvimPath = $1 }),
          prompt: Text("Bundled Neovim"))
        Button("Choose…") { choose() }
      }
      TextField(
        "Extra arguments:",
        text: model.binding({ $0.nvimExtraArguments }, { $0.nvimExtraArguments = $1 }))
      Toggle("Multigrid", isOn: model.binding({ $0.multigrid }, { $0.multigrid = $1 }))
      Text("These apply to windows opened from now on.")
        .font(.footnote).foregroundStyle(.secondary)
    }
    .formStyle(.grouped)
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.message = "Choose a Neovim binary"
    if panel.runModal() == .OK, let url = panel.url {
      model.objectWillChange.send()
      model.settings.nvimPath = url.path
    }
  }
}

private struct UpdatesPane: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    Form {
      Toggle(
        "Automatically check for updates",
        isOn: model.binding(
          { $0.automaticallyCheckForUpdates }, { $0.automaticallyCheckForUpdates = $1 }))
    }
    .formStyle(.grouped)
  }
}
