import AppKit

/// Files dropped on an editor window from Finder are opened in its server
/// (SPEC.md MOUSE-6).
extension EditorView {
  /// Called once, when the view is set up.
  func registerForFileDrops() {
    registerForDraggedTypes([.fileURL])
  }

  private func droppedPaths(_ sender: any NSDraggingInfo) -> [String] {
    let urls =
      sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.map(\.path)
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    droppedPaths(sender).isEmpty ? [] : .copy
  }

  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    !droppedPaths(sender).isEmpty
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let paths = droppedPaths(sender)
    guard !paths.isEmpty else { return false }
    onDrop?(paths)
    // The window the files landed in is the one the user goes on in.
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
    return true
  }
}
