import AppKit

/// The license texts bundled with the app: Neovim's and those of the components built
/// into it (SPEC.md LIC-1).
struct BundledLicense: Equatable {
  /// The component's name, as shown: the file's name without its extension.
  var name: String
  var text: String

  /// Every license text in the bundle's `Licenses` directory, Neovim's first and the
  /// rest by name. The manifest, which lists where each came from, is not one of them.
  static func all(in bundle: Bundle = .main) -> [BundledLicense] {
    guard let directory = bundle.resourceURL?.appendingPathComponent("Licenses"),
      let files = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil)
    else { return [] }
    return
      files
      .filter { $0.pathExtension == "txt" && $0.lastPathComponent != manifestName }
      .compactMap { url -> BundledLicense? in
        guard let data = try? Data(contentsOf: url) else { return nil }
        return BundledLicense(
          name: url.deletingPathExtension().lastPathComponent,
          text: String(decoding: data, as: UTF8.self))
      }
      .sorted { first, second in
        if (first.name == "neovim") != (second.name == "neovim") { return first.name == "neovim" }
        return first.name.localizedStandardCompare(second.name) == .orderedAscending
      }
  }

  static let manifestName = "MANIFEST.txt"
}

/// NeoMac ▸ Acknowledgements: a window that shows the bundled license texts, one
/// component at a time (SPEC.md LIC-2).
@MainActor
final class AcknowledgementsWindowController: NSObject, NSTableViewDataSource,
  NSTableViewDelegate
{
  static let shared = AcknowledgementsWindowController()

  private(set) var licenses: [BundledLicense] = []
  private var window: NSWindow?
  private let table = NSTableView()
  private let text = NSTextView()

  func show() {
    if window == nil { build() }
    licenses = BundledLicense.all()
    table.reloadData()
    if !licenses.isEmpty {
      table.selectRowIndexes([0], byExtendingSelection: false)
    }
    showSelection()
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  /// The text on show, for the self-test.
  var shownText: String { text.string }

  /// Shows the license at `row`, for the self-test.
  func select(row: Int) {
    table.selectRowIndexes([row], byExtendingSelection: false)
    showSelection()
  }

  private func build() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
      defer: false)
    window.title = "Acknowledgements"
    window.isReleasedWhenClosed = false
    window.center()

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("component"))
    column.title = "Component"
    table.addTableColumn(column)
    table.headerView = nil
    table.dataSource = self
    table.delegate = self
    table.allowsMultipleSelection = false
    table.allowsEmptySelection = false
    table.style = .sourceList
    let list = NSScrollView()
    list.documentView = table
    list.hasVerticalScroller = true

    text.isEditable = false
    text.isSelectable = true
    text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    text.textContainerInset = NSSize(width: 8, height: 8)
    text.autoresizingMask = [.width]
    text.isVerticallyResizable = true
    let reading = NSScrollView()
    reading.documentView = text
    reading.hasVerticalScroller = true

    let split = NSSplitView()
    split.isVertical = true
    split.dividerStyle = .thin
    split.addArrangedSubview(list)
    split.addArrangedSubview(reading)
    split.frame = window.contentLayoutRect
    split.autoresizingMask = [.width, .height]
    window.contentView = split
    split.setPosition(190, ofDividerAt: 0)
    self.window = window
  }

  private func showSelection() {
    let row = table.selectedRow
    guard licenses.indices.contains(row) else {
      text.string = "No license texts were found in this copy of NeoMac."
      return
    }
    text.string = licenses[row].text
    text.scrollToBeginningOfDocument(nil)
  }

  func numberOfRows(in tableView: NSTableView) -> Int {
    licenses.count
  }

  func tableView(
    _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
  ) -> NSView? {
    let field = NSTextField(labelWithString: licenses[row].name)
    field.lineBreakMode = .byTruncatingTail
    return field
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    showSelection()
  }
}
