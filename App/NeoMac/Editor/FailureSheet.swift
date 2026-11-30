import AppKit
import NvimRPC

/// The sheet an editor window shows when its server failed (SPEC.md PROC-10): one line
/// saying what happened, the exit code or signal when a process ended, and the end of the
/// server's standard error when there is any. Its one button closes the window.
@MainActor
enum FailureSheet {
  static func present(
    on window: NSWindow, description: String, detail: String? = nil, standardError: [UInt8] = [],
    completion: @escaping @MainActor () -> Void
  ) {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = description
    alert.informativeText = detail ?? ""
    alert.addButton(withTitle: "Close")

    let output = ChildProcess.stderrText(standardError)
    if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 160))
      scroll.hasVerticalScroller = true
      scroll.borderType = .bezelBorder
      let text = NSTextView(frame: scroll.bounds)
      text.isEditable = false
      text.isSelectable = true
      text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      text.string = output
      text.autoresizingMask = [.width]
      scroll.documentView = text
      text.scrollToEndOfDocument(nil)
      alert.accessoryView = scroll
    }
    alert.beginSheetModal(for: window) { _ in completion() }
  }
}
