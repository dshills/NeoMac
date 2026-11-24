import AppKit

/// The prompt File ▸ Connect to Server… shows for a server's address (SPEC.md PROC-14).
@MainActor
enum ConnectPanel {
  /// What was typed last time, offered again while the app runs.
  private static var lastAddress = ""

  /// Asks for the address of a running Neovim server.
  /// - Returns: the text entered, or nil when the user cancelled or entered nothing.
  static func ask() -> String? {
    let alert = NSAlert()
    alert.messageText = "Connect to a Neovim server"
    alert.informativeText =
      "Enter a Unix socket path, or a host and port such as localhost:6666. "
      + "A relative socket path is taken from your home directory."
    alert.addButton(withTitle: "Connect")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
    field.placeholderString = "Socket path or host:port"
    field.stringValue = lastAddress
    field.lineBreakMode = .byTruncatingHead
    alert.accessoryView = field
    alert.window.initialFirstResponder = field

    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    lastAddress = text
    return text
  }
}
