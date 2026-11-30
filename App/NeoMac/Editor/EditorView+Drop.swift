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

  /// What the pointer shows over this window: a copy badge when the files would be opened,
  /// nothing when the window is attached to no server or the drag carries no file.
  private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
    // Asked on every move of the pointer, so the files themselves are not read here.
    let carriesFiles = sender.draggingPasteboard.canReadObject(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    return acceptsDrop() && carriesFiles ? .copy : []
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    operation(for: sender)
  }

  /// Asked again as the drag moves: the window may gain or lose its server meanwhile.
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    operation(for: sender)
  }

  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    operation(for: sender) == .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let paths = droppedPaths(sender)
    guard acceptsDrop(), !paths.isEmpty else { return false }
    onDrop?(paths)
    // The window the files landed in is the one the user goes on in.
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
    return true
  }
}
