import AppKit
import KeyInput
import Metal
import NeoMacCore
import NeoMacRender
import NvimUI
import QuartzCore
import os

/// The view that shows one Neovim screen: a Metal layer drawn by `GridRenderer`, and the
/// source of keyboard input.
///
/// It draws only when something changed. A display link belonging to the view is started
/// when a frame is wanted and paused as soon as one has been drawn with nothing further
/// pending, so an idle window presents no frames (SPEC.md REND-12, plan decision A6).
@MainActor
final class EditorView: NSView {
  let renderer: GridRenderer

  /// Called with text for `nvim_input`.
  var onInput: ((String) -> Void)?
  /// Called when the number of whole cells that fit the view changes.
  var onGridSizeChange: ((_ columns: Int, _ rows: Int) -> Void)?

  /// The current mode's name, for key translation.
  var modeName = "normal"
  var keyConfig = KeyConfig()

  private let metalLayer = CAMetalLayer()
  private var displayLink: CADisplayLink?
  private var gridSize: (columns: Int, rows: Int) = (0, 0)
  private let layout = UCKeyLayoutTranslator()

  /// Signpost intervals waiting for the next presented frame.
  private var pendingPresentIntervals: [(name: StaticString, state: OSSignpostIntervalState)] = []

  /// How many key-down events have resulted in input, for checking KEY-10 by hand.
  private(set) var keysSent = 0

  init(frame: NSRect, device: MTLDevice, fontSet: FontSet) throws {
    renderer = try GridRenderer(device: device, fontSet: fontSet, scale: 2)
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    metalLayer.device = device
    metalLayer.pixelFormat = GridRenderer.pixelFormat
    metalLayer.framebufferOnly = true
    metalLayer.isOpaque = true
    // While the window is being resized the last frame stays where it is, at its own
    // size, anchored to the top-left corner; it is never stretched.
    metalLayer.contentsGravity = .topLeft
    metalLayer.backgroundColor = NSColor.textBackgroundColor.cgColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("EditorView is created in code")
  }

  override func makeBackingLayer() -> CALayer {
    metalLayer
  }

  override var isOpaque: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  // MARK: - Size

  /// The size of one cell in points.
  var cellSize: NSSize {
    NSSize(
      width: CGFloat(renderer.metrics.cellWidth) / renderer.scale,
      height: CGFloat(renderer.metrics.cellHeight) / renderer.scale)
  }

  /// The whole columns and rows that fit the view now (SPEC.md WIN-4).
  var fittingGridSize: (columns: Int, rows: Int) {
    let scale = renderer.scale
    return GridSize.fitting(
      contentWidth: Int((bounds.width * scale).rounded(.down)),
      contentHeight: Int((bounds.height * scale).rounded(.down)),
      cellWidth: renderer.metrics.cellWidth, cellHeight: renderer.metrics.cellHeight)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    displayLink?.invalidate()
    displayLink = nil
    guard window != nil else { return }
    let link = displayLink(target: self, selector: #selector(displayLinkFired(_:)))
    link.add(to: .main, forMode: .common)
    link.isPaused = true
    displayLink = link
    updateBacking()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateBacking()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    updateBacking()
  }

  /// Brings the layer and renderer in line with the view's size and its screen's scale.
  private func updateBacking() {
    let scale = window?.backingScaleFactor ?? renderer.scale
    if scale != renderer.scale {
      // Glyphs are rasterized again at the new scale before the next frame (REND-15).
      renderer.setScale(scale)
    }
    metalLayer.contentsScale = scale
    let size = CGSize(
      width: max(1, (bounds.width * scale).rounded(.down)),
      height: max(1, (bounds.height * scale).rounded(.down)))
    if metalLayer.drawableSize != size {
      metalLayer.drawableSize = size
    }
    let fitting = fittingGridSize
    if fitting != gridSize {
      gridSize = fitting
      onGridSizeChange?(fitting.columns, fitting.rows)
    }
    requestFrame()
  }

  // MARK: - Drawing

  /// Gives the view the state its next frame is to show.
  func show(_ snapshot: FrameSnapshot) {
    renderer.setSnapshot(snapshot)
    let background = snapshot.defaultColors.background
    metalLayer.backgroundColor = CGColor(
      srgbRed: CGFloat(background.red) / 255, green: CGFloat(background.green) / 255,
      blue: CGFloat(background.blue) / 255, alpha: 1)
    pendingPresentIntervals.append(
      (Signposts.flushToPresent, Signposts.signposter.beginInterval(Signposts.flushToPresent)))
    requestFrame()
  }

  func setCursorDisplay(_ display: CursorDisplay) {
    renderer.cursorDisplay = display
    requestFrame()
  }

  /// Asks for a frame at the next display refresh, if there is anything to draw.
  func requestFrame() {
    guard renderer.needsDisplay else { return }
    displayLink?.isPaused = false
  }

  @objc private func displayLinkFired(_ link: CADisplayLink) {
    // One frame per request: the link sleeps again until something else changes.
    link.isPaused = true
    guard renderer.needsDisplay, metalLayer.drawableSize.width >= 1,
      let drawable = metalLayer.nextDrawable(),
      let commandBuffer = renderer.makeCommandBuffer()
    else { return }
    renderer.encode(into: drawable.texture, commandBuffer: commandBuffer)

    let intervals = pendingPresentIntervals
    pendingPresentIntervals.removeAll()
    if !intervals.isEmpty {
      drawable.addPresentedHandler { _ in
        for interval in intervals {
          Signposts.signposter.endInterval(interval.name, interval.state)
        }
      }
    }
    commandBuffer.present(drawable)
    commandBuffer.commit()
  }

  // MARK: - Keyboard

  /// Builds the plain key event the translator works on.
  private func keyEvent(from event: NSEvent) -> KeyEvent {
    let flags = event.modifierFlags
    var modifiers: KeyModifiers = []
    if flags.contains(.control) { modifiers.insert(.control) }
    if flags.contains(.shift) { modifiers.insert(.shift) }
    if flags.contains(.command) { modifiers.insert(.command) }
    if flags.contains(.option) {
      // The device-dependent bits say which Option key it is
      // (NX_DEVICELALTKEYMASK and NX_DEVICERALTKEYMASK).
      let left = flags.rawValue & 0x20 != 0
      let right = flags.rawValue & 0x40 != 0
      if left || !right { modifiers.insert(.leftOption) }
      if right { modifiers.insert(.rightOption) }
    }
    return KeyEvent(
      keyCode: event.keyCode, modifiers: modifiers, characters: event.characters,
      charactersIgnoringModifiers: event.charactersIgnoringModifiers,
      isRepeat: event.isARepeat)
  }

  override func keyDown(with event: NSEvent) {
    handleKeyDown(event)
  }

  /// Every key-down that results in input produces exactly one `nvim_input`, in the order
  /// the events arrived (SPEC.md KEY-10).
  private func handleKeyDown(_ event: NSEvent) {
    let keySend = Signposts.signposter.beginInterval(Signposts.keySend)
    let action = KeyTranslator.translate(
      keyEvent(from: event), config: keyConfig, mode: modeName, layout: layout)
    switch action {
    case .send(let text):
      send(text)
      Signposts.signposter.endInterval(Signposts.keySend, keySend)
    case .textInput:
      Signposts.signposter.endInterval(Signposts.keySend, keySend)
      // The text input system calls back into `insertText` or `doCommand(by:)`.
      interpretKeyEvents([event])
    }
  }

  private func send(_ text: String) {
    keysSent += 1
    pendingPresentIntervals.append(
      (Signposts.keyToPresent, Signposts.signposter.beginInterval(Signposts.keyToPresent)))
    onInput?(text)
  }

  override func insertText(_ insertString: Any) {
    let text = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
    guard !text.isEmpty else { return }
    send(KeyTranslator.escapeText(text))
  }

  override func doCommand(by selector: Selector) {
    // Keys with a name are sent directly and never get here. Anything else the text
    // system turns into a command has no meaning for Neovim.
  }

  /// Chords AppKit would otherwise keep: Command chords, which belong to a menu item when
  /// one claims them and to Neovim otherwise, and Control-Tab, which AppKit uses to move
  /// between views (SPEC.md KEY-7, KEY-8).
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }
    let flags = event.modifierFlags
    if flags.contains(.command) {
      if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
      handleKeyDown(event)
      return true
    }
    if flags.contains(.control) && event.keyCode == 0x30 {
      handleKeyDown(event)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}
