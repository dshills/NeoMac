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
  /// Called with input for `nvim_input_mouse`.
  var onMouse: ((MouseInput) -> Void)?
  /// Files dropped on the view from Finder, as paths, in the order given.
  var onDrop: (([String]) -> Void)?
  /// Whether Neovim wants mouse button events (`mouse_on` / `mouse_off`).
  var mouseEnabled = false
  var mouse = MouseTracker()
  var scrollAccumulator = ScrollAccumulator()
  /// Called when the number of whole cells that fit the view changes.
  var onGridSizeChange: ((_ columns: Int, _ rows: Int) -> Void)?

  /// The current mode's name, for key translation. Changed through `modeChanged(to:)`.
  private(set) var modeName = "normal"
  var keyConfig = KeyConfig()

  /// The text an input method is composing, if any (SPEC.md IME-2).
  var marked = MarkedTextState()
  /// Collects what the text input system produces during one key-down (SPEC.md KEY-10).
  var inputBuffer = InputEventBuffer()
  /// The cursor's cell in the view, from the frame last shown, for placing input-method
  /// windows (SPEC.md IME-4).
  private(set) var cursorCell: (row: Int, col: Int)?
  /// The frame last given to the view.
  private(set) var shownSnapshot: FrameSnapshot?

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
    registerForFileDrops()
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
    if inLiveResize {
      renderer.setNeedsDisplay()
      drawForLiveResize()
    } else {
      requestFrame()
    }
  }

  /// Changes the font and linespace. The cell size changes with them; the window keeps
  /// its size, and the new number of cells that fit is reported (SPEC.md FONT-6).
  func setFont(_ fontSet: FontSet, linespace: CGFloat) {
    renderer.setFont(fontSet, linespace: linespace)
    updateBacking()
  }

  override func viewWillStartLiveResize() {
    super.viewWillStartLiveResize()
    // While the window is being dragged, each frame is committed with the resize itself,
    // so the content never lags the window's edge (SPEC.md REND-13).
    metalLayer.presentsWithTransaction = true
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    metalLayer.presentsWithTransaction = false
    requestFrame()
  }

  /// Draws now rather than at the next display refresh, as part of the current layout.
  private func drawForLiveResize() {
    guard renderer.needsDisplay, metalLayer.drawableSize.width >= 1,
      let drawable = metalLayer.nextDrawable(),
      let commandBuffer = renderer.makeCommandBuffer()
    else { return }
    renderer.encode(into: drawable.texture, commandBuffer: commandBuffer)
    commandBuffer.commit()
    commandBuffer.waitUntilScheduled()
    drawable.present()
  }

  // MARK: - Drawing

  /// Gives the view the state its next frame is to show.
  func show(_ snapshot: FrameSnapshot) {
    renderer.setSnapshot(snapshot)
    shownSnapshot = snapshot
    if let cursor = snapshot.cursor {
      let layout = snapshot.layouts[cursor.grid]
      cursorCell = (cursor.row + (layout?.row ?? 0), cursor.col + (layout?.col ?? 0))
    } else {
      cursorCell = nil
    }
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
    guard renderer.needsDisplay, metalLayer.drawableSize.width >= 1,
      let drawable = metalLayer.nextDrawable(),
      let commandBuffer = renderer.makeCommandBuffer()
    else {
      link.isPaused = true
      return
    }
    renderer.encode(into: drawable.texture, commandBuffer: commandBuffer)
    // The link sleeps again until something else changes, unless an animation is running
    // and wants the next frame too.
    link.isPaused = !renderer.needsDisplay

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

  /// The modifier keys of an event, with the two Option keys told apart.
  func modifiers(of event: NSEvent) -> KeyModifiers {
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
    return modifiers
  }

  /// Builds the plain key event the translator works on.
  private func keyEvent(from event: NSEvent) -> KeyEvent {
    KeyEvent(
      keyCode: event.keyCode, modifiers: modifiers(of: event), characters: event.characters,
      charactersIgnoringModifiers: event.charactersIgnoringModifiers,
      isRepeat: event.isARepeat)
  }

  override func keyDown(with event: NSEvent) {
    handleKeyDown(event)
  }

  /// Routes one key-down (SPEC.md KEY-2, KEY-8, IME-3). Every key-down that results in
  /// input produces exactly one `nvim_input`, in the order the events arrived (KEY-10).
  private func handleKeyDown(_ event: NSEvent) {
    let keySend = Signposts.signposter.beginInterval(Signposts.keySend)
    defer { Signposts.signposter.endInterval(Signposts.keySend, keySend) }
    let key = keyEvent(from: event)

    // A Command chord is never offered to the input method, composing or not.
    if key.modifiers.contains(.command) {
      if case .send(let text) = KeyTranslator.translate(
        key, config: keyConfig, mode: modeName, layout: layout)
      {
        send(text)
      }
      return
    }
    // While text is being composed, the input method sees every key first.
    if marked.hasMarkedText {
      offerToInputSystem(event)
      return
    }
    switch KeyTranslator.translate(key, config: keyConfig, mode: modeName, layout: layout) {
    case .send(let text): send(text)
    case .textInput: offerToInputSystem(event)
    }
  }

  /// Hands a key-down to the text input system, which calls back into `insertText`,
  /// `setMarkedText` or `doCommand(by:)`. Whatever those produce is sent as one input.
  private func offerToInputSystem(_ event: NSEvent) {
    inputBuffer.beginEvent()
    interpretKeyEvents([event])
    if let text = inputBuffer.endEvent() {
      send(text)
    }
  }

  /// Takes input from the text input system: kept until the key-down being handled ends,
  /// or sent at once when there is none (the emoji picker, dictation).
  func deliver(_ input: String) {
    if let text = inputBuffer.add(input) {
      send(text)
    }
  }

  private func send(_ text: String) {
    keysSent += 1
    pendingPresentIntervals.append(
      (Signposts.keyToPresent, Signposts.signposter.beginInterval(Signposts.keyToPresent)))
    onInput?(text)
  }

  /// The mode changed. Called for every mode change in order, so a pass through a mode
  /// that is not a text-entry mode is seen even when another change follows at once.
  func modeChanged(to mode: String) {
    modeName = mode
    if marked.isDiscarded(
      byChangeTo: mode, inputMethodInAllModes: keyConfig.inputMethodInAllModes)
    {
      // The marked text is dropped, not sent (SPEC.md IME-6).
      inputContext?.discardMarkedText()
      marked.clear()
      markedTextChanged()
    }
  }

  /// Shows the marked text as it now is.
  func markedTextChanged() {
    renderer.markedText =
      marked.hasMarkedText
      ? MarkedText(text: marked.text, selectedCharacters: marked.selectedCharacters) : nil
    requestFrame()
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
