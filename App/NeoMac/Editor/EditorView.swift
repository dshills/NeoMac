import AppKit
import KeyInput
import Metal
import NeoMacCore
import NeoMacRender
import NvimRPC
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

  /// Called with text for `nvim_input`, and the timing of the key-down it came from when
  /// it came from one.
  var onInput: ((String, KeySample?) -> Void)?
  /// Called with input for `nvim_input_mouse`.
  var onMouse: ((MouseInput) -> Void)?
  /// Files dropped on the view from Finder, as paths, in the order given.
  var onDrop: (([String]) -> Void)?
  /// Whether files may be dropped here now: only on a window attached to a server
  /// (SPEC.md MOUSE-6). A drag over any other window is refused, not taken and dropped.
  var acceptsDrop: () -> Bool = { false }
  /// Whether Neovim wants mouse button events (`mouse_on` / `mouse_off`).
  var mouseEnabled = false
  var mouse = MouseTracker()
  var scrollAccumulator = ScrollAccumulator()
  /// Opens a link in the application that handles it and says whether that worked
  /// (SPEC.md REND-16). The self-test replaces it, so that no browser is opened.
  var openLink: (URL) -> Bool = { NSWorkspace.shared.open($0) }
  /// Called when a link could not be opened. The self-test replaces it too.
  var linkFailed: () -> Void = { NSSound.beep() }
  /// Called when the number of whole cells that fit the view changes.
  var onGridSizeChange: ((_ columns: Int, _ rows: Int) -> Void)?
  /// Called when the view has taken up a new backing scale, and with it a new cell size.
  var onScaleChange: (() -> Void)?

  /// The current mode's name, for key translation. Changed through `modeChanged(to:)`.
  private(set) var modeName = "normal"
  var keyConfig = KeyConfig() {
    // "Use input method in" may have become "Text-entry modes only" with text being
    // composed outside those modes (SPEC.md IME-6).
    didSet { discardMarkedTextIfModeForbidsIt() }
  }

  /// The text an input method is composing, if any (SPEC.md IME-2).
  var marked = MarkedTextState()
  /// Whether the input method has offered text to compose while the window had no
  /// server and has not yet been told to drop it (SPEC.md PROC-1).
  var refusedComposition = false
  /// Collects what the text input system produces during one key-down (SPEC.md KEY-10).
  var inputBuffer = InputEventBuffer()
  /// The cursor's cell in the view, from the frame last shown, for placing input-method
  /// windows (SPEC.md IME-4).
  private(set) var cursorCell: (row: Int, col: Int)?
  /// The frame last given to the view.
  private(set) var shownSnapshot: FrameSnapshot?
  /// The state that says what lies at a point: `shownSnapshot`, unless it is a previous
  /// server's. After a handover the old picture stays up until the new server's first
  /// flush, but its grids are no longer anyone's: a click there is over nothing
  /// (SPEC.md MOUSE-3, PROC-1).
  var stateShown: FrameSnapshot? { shownIsPreviousServers ? nil : shownSnapshot }
  private var shownIsPreviousServers = false

  private let metalLayer = CAMetalLayer()
  private var displayLink: CADisplayLink?
  private static let log = Logger(subsystem: "com.dshills.neomac", category: "view")
  private var lastFrameFailureLogged: CFTimeInterval = -.infinity
  private var gridSize: (columns: Int, rows: Int) = (0, 0)
  private let layout = UCKeyLayoutTranslator()

  /// Signpost intervals waiting for the next presented frame.
  private var pendingPresentIntervals: [(name: StaticString, state: OSSignpostIntervalState)] = []
  /// What the next presented frame closes the timing of.
  private var pendingTimings = PresentTimings()
  /// The key-down being handled, until its input is sent.
  private var currentKey: KeySample?
  /// How many frames have been handed to the display (SPEC.md PERF-1).
  private(set) var framesPresented = 0
  /// When the last frame was drawn, on the display's clock.
  private var lastDrawTime: CFTimeInterval = 0
  /// True while a draw is waiting for its moment.
  private var drawIsScheduled = false
  private var scheduledDraw = FramePacer.Decision(time: 0, refresh: nil)
  /// The refresh the last frame was drawn ahead of, when it was paced.
  private var lastDrawRefresh: CFTimeInterval?
  /// Decides when each frame is drawn.
  private(set) var pacer = FramePacer(
    period: 1.0 / 60, margin: EditorView.fixedMargin ?? FramePacer.minimumMargin,
    isSteady: false)
  /// Fires at the moment the pacer chose. Strict, with no leeway: a millisecond late is
  /// a refresh missed.
  private let drawTimer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
  private var screenObserver: (any NSObjectProtocol)?

  /// Whether frames are drawn late in each refresh interval, just ahead of the refresh
  /// (`FramePacer`), rather than as soon as they are wanted. Off unless
  /// `NEOMAC_DRAW_LATE=1` is in the environment: it was measured (docs/perf-results.md)
  /// to cut the worst of the time from flush to screen while typing by a quarter when
  /// the machine is quiet, and to make it worse than drawing at once when it is not,
  /// so it is here to be tried, not to be relied on.
  static let drawsLate = ProcessInfo.processInfo.environment["NEOMAC_DRAW_LATE"] == "1"

  /// A measurement run can fix the margin, to see what a value does; otherwise the
  /// pacer sets it from how long frames take to draw.
  static let fixedMargin: CFTimeInterval? = {
    guard PerfRun.isRequested,
      let text = ProcessInfo.processInfo.environment["NEOMAC_PERF_MARGIN_MS"],
      let milliseconds = Double(text), milliseconds > 0
    else { return nil }
    return milliseconds / 1000
  }()
  static var hasFixedMargin: Bool { fixedMargin != nil }

  /// Called at the start of every key-down, with the time it arrived. For measurement.
  var onKeyDown: ((UInt64) -> Void)?
  /// Called with each state about to be shown. For measurement: what it returns is timed
  /// to the presentation of the frame that shows this state.
  var timingsForState: ((FrameSnapshot) -> PresentTimings)?

  /// How many key-down events have resulted in input, for checking KEY-10 by hand.
  private(set) var keysSent = 0

  init(frame: NSRect, device: MTLDevice, fontSet: FontSet) throws {
    renderer = try GridRenderer(device: device, fontSet: fontSet, scale: 2)
    super.init(frame: frame)
    wantsLayer = true
    registerForFileDrops()
    drawTimer.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.drawScheduledFrame() }
    }
    drawTimer.activate()
    layerContentsRedrawPolicy = .never
    metalLayer.device = device
    metalLayer.pixelFormat = GridRenderer.pixelFormat
    metalLayer.framebufferOnly = true
    metalLayer.isOpaque = true
    // Neovim's colours are sRGB (SPEC.md REND-4), and the layer has to be told so: a
    // layer with no colour space has its values sent to the display as they are, and on
    // a wide-gamut display every colour then comes out more saturated than it should.
    metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    // While the window is being resized the last frame stays where it is, at its own
    // size, anchored to the top-left corner; it is never stretched.
    metalLayer.contentsGravity = .topLeft
    showSystemBackground(in: NSApp.effectiveAppearance)
  }

  /// Until the first state arrives nothing is drawn, and the layer's own background is
  /// what shows: the system's text background, light or dark as the appearance is
  /// (SPEC.md REND-13). A layer keeps the colour it was given, so it is given again when
  /// the appearance changes.
  private func showSystemBackground(in appearance: NSAppearance) {
    appearance.performAsCurrentDrawingAppearance {
      metalLayer.backgroundColor = NSColor.textBackgroundColor.cgColor
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // Once the server's colours are shown, the appearance has no say in them.
    if shownSnapshot == nil { showSystemBackground(in: effectiveAppearance) }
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
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = nil
    guard window != nil else { return }
    let link = displayLink(target: self, selector: #selector(displayLinkFired(_:)))
    link.add(to: .main, forMode: .common)
    link.isPaused = true
    displayLink = link
    updateBacking()
    updatePacerForScreen()
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.updatePacerForScreen() }
    }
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
      // The window may now be too small for 20 by 4 cells, which is its controller's
      // to put right.
      onScaleChange?()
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
    guard hasFrameToDraw, metalLayer.drawableSize.width >= 1,
      let drawable = metalLayer.nextDrawable(),
      let commandBuffer = renderer.makeCommandBuffer(),
      renderer.encode(into: drawable.texture, commandBuffer: commandBuffer)
    else {
      // SPEC.md REND-17: nothing is presented, and the display link tries again.
      displayLink?.isPaused = false
      return
    }
    watchForFailure(of: commandBuffer)
    commandBuffer.commit()
    commandBuffer.waitUntilScheduled()
    drawable.present()
    framesPresented += 1
  }

  // MARK: - Drawing

  /// Whether there is a frame to present. Before the first state arrives there is not,
  /// whatever has changed in the renderer: with no grids and no colours a frame would be
  /// a black rectangle, so the layer's own background is left showing (SPEC.md REND-13).
  private var hasFrameToDraw: Bool { renderer.needsDisplay && shownSnapshot != nil }

  /// Gives the view the state its next frame is to show.
  /// - Parameter flushTimes: when the flushes this state covers were read; the frame that
  ///   shows it closes their timing (SPEC.md PERF-3).
  func show(_ snapshot: FrameSnapshot, flushTimes: [FlushTime] = []) {
    renderer.setSnapshot(snapshot)
    shownSnapshot = snapshot
    shownIsPreviousServers = false
    pendingTimings.flushes.append(contentsOf: flushTimes)
    if let more = timingsForState?(snapshot) { pendingTimings.add(more) }
    // A cursor that is not shown has no cell: an input method's window then stands at
    // the view's top-left cell (SPEC.md IME-4, REND-11).
    cursorCell = Compositor.cursorPlace(snapshot).map { ($0.screenRow, $0.screenCol) }
    let background = snapshot.defaultColors.background
    metalLayer.backgroundColor = CGColor(
      srgbRed: CGFloat(background.red) / 255, green: CGFloat(background.green) / 255,
      blue: CGFloat(background.blue) / 255, alpha: 1)
    requestFrame()
  }

  func setCursorDisplay(_ display: CursorDisplay) {
    renderer.cursorDisplay = display
    requestFrame()
  }

  /// Asks for a frame, if there is anything to draw.
  ///
  /// It is drawn at once, unless one was drawn within the last refresh interval, in
  /// which case as soon as that interval is over. The choices were measured
  /// (docs/perf-results.md):
  ///
  /// - Waiting for the display link's next callback costs up to a whole refresh interval
  ///   before drawing even starts: the median from flush to screen was 44 ms at 60 Hz,
  ///   against 28 ms this way.
  /// - Drawing more than once in a refresh interval is worse: the layer shows one frame
  ///   per refresh, so the extra ones queue up behind it.
  /// - Drawing late in the interval (`drawsLate`) is better when it works and worse when
  ///   it does not, and is off by default.
  ///
  /// The display link is used only to pace animations, which want a frame every refresh.
  func requestFrame() {
    guard hasFrameToDraw, !drawIsScheduled else { return }
    let now = CACurrentMediaTime()
    let decision = pacer.decide(now: now, lastDraw: lastDrawTime, lastRefresh: lastDrawRefresh)
    if decision.time <= now {
      drawFrame(aimedAt: decision.refresh)
    } else {
      drawIsScheduled = true
      scheduledDraw = decision
      drawTimer.schedule(
        deadline: .now() + (decision.time - now), repeating: .never, leeway: .nanoseconds(0))
    }
  }

  /// The timer has fired: the moment the pacer chose.
  private func drawScheduledFrame() {
    guard drawIsScheduled else { return }
    drawIsScheduled = false
    if PerfLog.shared != nil {
      let late = CACurrentMediaTime() - scheduledDraw.time
      PerfLog.shared?.record("DrawTimerLate", UptimeClock.nanoseconds(fromSeconds: max(late, 0)))
    }
    drawFrame(aimedAt: scheduledDraw.refresh)
  }

  /// Tells the pacer about the display the window is on now.
  private func updatePacerForScreen() {
    guard let screen = window?.screen else { return }
    let shortest = screen.minimumRefreshInterval
    let longest = screen.maximumRefreshInterval
    let period = shortest > 0 ? shortest : 1 / Double(max(screen.maximumFramesPerSecond, 1))
    // A display that varies its rate cannot be drawn for in advance.
    let steady = shortest > 0 && abs(longest - shortest) < 1e-6
    pacer.reset(period: period, isSteady: Self.drawsLate && steady)
  }

  @objc private func displayLinkFired(_ link: CADisplayLink) {
    // Only an animation keeps the link running; anything else is drawn when asked for.
    if hasFrameToDraw {
      requestFrame()
    } else {
      link.isPaused = true
    }
  }

  /// Draws what the renderer has and hands it to the display.
  /// - Parameter refresh: the refresh a paced frame is drawn just ahead of; nil for a
  ///   frame drawn at once.
  private func drawFrame(aimedAt refresh: CFTimeInterval?) {
    guard hasFrameToDraw, metalLayer.drawableSize.width >= 1 else { return }
    let began = CACurrentMediaTime()
    guard let drawable = metalLayer.nextDrawable(),
      let commandBuffer = renderer.makeCommandBuffer()
    else {
      // Nothing to draw into just now. The display link tries again at each refresh
      // until there is, so what is waiting to be shown is not left waiting.
      PerfLog.shared?.record("FrameFailed", 1)
      displayLink?.isPaused = false
      return
    }
    let drawn = UptimeClock.now()
    // How long the layer took to give a drawable: when a frame is drawn for every
    // refresh this, not the drawing, is where the time goes.
    PerfLog.shared?.record(
      "DrawableWait", UptimeClock.nanoseconds(fromSeconds: CACurrentMediaTime() - began))
    guard renderer.encode(into: drawable.texture, commandBuffer: commandBuffer) else {
      // The frame could not be made. Nothing is presented, so the window keeps what it
      // shows, and the display link tries again (SPEC.md REND-17).
      PerfLog.shared?.record("FrameFailed", 1)
      displayLink?.isPaused = false
      return
    }
    watchForFailure(of: commandBuffer)
    // A paced frame counts from when it began; one drawn at once from now, so that the
    // next keeps a whole refresh interval's distance from the end of this one.
    lastDrawTime = refresh == nil ? CACurrentMediaTime() : began
    lastDrawRefresh = refresh
    // An animation in progress wants the next frame too, and the display link paces it;
    // otherwise nothing more is drawn until something changes (SPEC.md REND-12).
    displayLink?.isPaused = !renderer.needsDisplay

    let intervals = pendingPresentIntervals.map { PendingInterval(name: $0.name, state: $0.state) }
    pendingPresentIntervals.removeAll()
    var drawnTimings = pendingTimings
    drawnTimings.drawnAt = drawn
    drawnTimings.aimedAt = refresh ?? 0
    drawnTimings.period = pacer.period
    if PerfLog.shared != nil {
      PerfLog.shared?.record("DrawMargin", UptimeClock.nanoseconds(fromSeconds: pacer.margin))
      PerfLog.shared?.record(refresh == nil ? "DrawnAtOnce" : "DrawnPaced", 1)
    }
    let timings = drawnTimings
    pendingTimings = PresentTimings()
    drawable.addPresentedHandler { [weak self] drawable in
      for interval in intervals {
        Signposts.signposter.endInterval(interval.name, interval.state)
      }
      // The time the frame reached the screen, which is not the time this is called.
      let shown = drawable.presentedTime
      let presented = UptimeClock.nanoseconds(fromSeconds: shown)
      if presented != 0 {
        timings.close(presentedAt: presented)
      } else if !timings.isEmpty {
        PerfLog.shared?.record("FrameNotShown", 1)
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          if shown > 0 {
            // A refresh happened then: what the pacer goes by. It is also told which
            // refresh the frame was meant for, and stops drawing late for a while if
            // the frame did not make it.
            let before = self.pacer.pausedUntil
            self.pacer.shown(at: shown, aimedAt: timings.aimedAt > 0 ? timings.aimedAt : nil)
            if self.pacer.pausedUntil > before { PerfLog.shared?.record("PacingPaused", 1) }
          } else if !timings.isEmpty {
            // The system says this frame was never shown. What it would have shown is
            // shown by the next frame that is, and timed to that one.
            self.pendingTimings.add(timings)
          }
        }
      }
    }
    if metalLayer.presentsWithTransaction {
      commandBuffer.commit()
      commandBuffer.waitUntilScheduled()
      drawable.present()
    } else {
      commandBuffer.present(drawable)
      commandBuffer.commit()
    }
    framesPresented += 1
    // How long that took sets how early the next one has to start.
    let cost = CACurrentMediaTime() - began
    if !Self.hasFixedMargin { pacer.drew(taking: cost) }
    PerfLog.shared?.record("DrawDuration", UptimeClock.nanoseconds(fromSeconds: cost))
  }

  /// Has a frame the system reports it could not carry out drawn again: what reached
  /// the window may not be what was meant (SPEC.md REND-17).
  private func watchForFailure(of commandBuffer: MTLCommandBuffer) {
    commandBuffer.addCompletedHandler { [weak self] buffer in
      guard buffer.status == .error else { return }
      let reason = buffer.error.map { "\($0)" } ?? "no reason given"
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          PerfLog.shared?.record("FrameFailed", 1)
          // A failure that lasts comes round at every refresh; the log hears of it once
          // a second.
          let now = CACurrentMediaTime()
          if now - self.lastFrameFailureLogged >= 1 {
            self.lastFrameFailureLogged = now
            Self.log.error("A frame failed and is drawn again: \(reason, privacy: .public)")
          }
          self.renderer.setNeedsDisplay()
          self.displayLink?.isPaused = false
        }
      }
    }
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
      isRepeat: event.isARepeat, capsLock: event.modifierFlags.contains(.capsLock))
  }

  override func keyDown(with event: NSEvent) {
    // First, the time: the key's timing starts where AppKit hands it over (PERF-2).
    let arrived = UptimeClock.now()
    handleKeyDown(event, arrived: arrived)
  }

  /// Routes one key-down (SPEC.md KEY-1, KEY-2, KEY-8, IME-3). Every key-down that results
  /// in input produces exactly one `nvim_input`, in the order the events arrived (KEY-10).
  private func handleKeyDown(_ event: NSEvent, arrived: UInt64) {
    // The interval ends when the input has been written, on the write queue; or here, if
    // the key turns out to produce no input (a dead key, a step of a composition).
    currentKey = KeySample(
      start: arrived, signpost: Signposts.signposter.beginInterval(Signposts.keySend))
    defer {
      if let unsent = currentKey {
        Signposts.signposter.endInterval(Signposts.keySend, unsent.signpost, "no input")
        currentKey = nil
      }
    }
    onKeyDown?(arrived)
    // With no server the key is dropped here, before the input method could make
    // anything of it (PROC-1).
    guard marked.takesText else { return }
    let key = keyEvent(from: event)

    // A Command chord goes to Neovim, composing or not, and leaves the composition alone;
    // while text is being composed the input method sees every other key first.
    switch KeyTranslator.route(
      key, hasMarkedText: marked.hasMarkedText, config: keyConfig, mode: modeName,
      layout: layout)
    {
    case .send(let text): send(text)
    case .inputMethod: offerToInputSystem(event, key)
    case .drop: break
    }
  }

  /// Hands a key-down to the text input system, which calls back into `insertText`,
  /// `setMarkedText` or `doCommand(by:)`. Whatever those produce is sent as one input.
  private func offerToInputSystem(_ event: NSEvent, _ key: KeyEvent) {
    inputBuffer.beginEvent(key)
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

  /// Takes a command the text input system handed back: kept or sent as `deliver` does.
  func deliverCommand(selectorNamed selector: String) {
    if let text = inputBuffer.addCommand(
      selectorNamed: selector, config: keyConfig, layout: layout)
    {
      send(text)
    }
  }

  private func send(_ text: String) {
    keysSent += 1
    pendingPresentIntervals.append(
      (Signposts.keyToPresent, Signposts.signposter.beginInterval(Signposts.keyToPresent)))
    let key = currentKey
    currentKey = nil
    onInput?(text, key)
  }

  /// The mode changed. Called for every mode change in order, so a pass through a mode
  /// that is not a text-entry mode is seen even when another change follows at once.
  func modeChanged(to mode: String) {
    modeName = mode
    discardMarkedTextIfModeForbidsIt()
  }

  /// Drops marked text that the mode and the "Use input method in" setting do not allow
  /// together (SPEC.md IME-6).
  private func discardMarkedTextIfModeForbidsIt() {
    if marked.isDiscarded(
      byChangeTo: modeName, inputMethodInAllModes: keyConfig.inputMethodInAllModes)
    {
      discardMarkedText()
    }
  }

  /// The window is leaving its server for another (SPEC.md PROC-1). What the old server
  /// said about the mode and the mouse does not hold for the new one, which says its own
  /// when it attaches; a press, a scroll or a composition in progress was for the old
  /// server and is dropped. The picture stays until the new server's first flush.
  func resetForNewServer() {
    modeName = "normal"
    mouseEnabled = false
    shownIsPreviousServers = true
    cursorCell = nil
    mouse = MouseTracker()
    scrollAccumulator.reset()
    serverLost()
  }

  /// The window is attached to no server from here on (SPEC.md PROC-1): what was being
  /// composed is dropped unsent, and until `serverAttached` no key is offered to the
  /// input method and nothing it offers or commits is taken.
  func serverLost() {
    discardMarkedText()
    marked.takesText = false
  }

  /// The window has a server again: keys and the input method's text are for it. What
  /// the input method began to compose meanwhile is not: it is told to drop that first.
  func serverAttached() {
    discardRefusedComposition()
    marked.takesText = true
  }

  /// Tells the input method to drop a composition it offered while the window had no
  /// server. Once for each such composition, so that one begun later is left alone.
  func discardRefusedComposition() {
    guard refusedComposition else { return }
    refusedComposition = false
    inputContext?.discardMarkedText()
  }

  /// Drops the text being composed, if any, without sending it: the mode no longer takes
  /// it (IME-6), or the window is leaving its server (PROC-1).
  func discardMarkedText() {
    guard marked.hasMarkedText else { return }
    inputContext?.discardMarkedText()
    marked.clear()
    markedTextChanged()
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
    let arrived = UptimeClock.now()
    guard event.type == .keyDown, window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }
    let flags = event.modifierFlags
    if flags.contains(.command) {
      if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
      handleKeyDown(event, arrived: arrived)
      return true
    }
    if flags.contains(.control) && event.keyCode == 0x30 {
      handleKeyDown(event, arrived: arrived)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

/// A signpost interval that the next presented frame ends.
private struct PendingInterval: @unchecked Sendable {
  let name: StaticString
  let state: OSSignpostIntervalState
}

/// What the presentation of one frame closes the timing of (SPEC.md PERF-3, PERF-4,
/// PERF-7). Handed to Metal's presentation callback, which runs on a thread of its own.
struct PresentTimings: Sendable {
  /// The flushes the frame shows, with when each was read.
  var flushes: [FlushTime] = []
  /// When the key-downs arrived whose characters the frame is the first to show.
  var echoedKeys: [UInt64] = []
  /// When the `neomac` commands started whose file the frame is the first to show.
  var openedFiles: [UInt64] = []
  /// When the frame was drawn, for telling time spent before drawing from time after.
  var drawnAt: UInt64 = 0
  /// The refresh a paced frame was drawn just ahead of, in seconds; 0 for one drawn at
  /// once. With `period`, it says how many refreshes after that one the frame was shown.
  var aimedAt: Double = 0
  var period: Double = 0

  var isEmpty: Bool { flushes.isEmpty && echoedKeys.isEmpty && openedFiles.isEmpty }

  /// Takes on what another frame was to close. When that frame was drawn is kept if
  /// this one has no time of its own yet.
  mutating func add(_ other: PresentTimings) {
    if drawnAt == 0 { drawnAt = other.drawnAt }
    flushes.append(contentsOf: other.flushes)
    echoedKeys.append(contentsOf: other.echoedKeys)
    openedFiles.append(contentsOf: other.openedFiles)
  }

  /// Ends everything at the frame's presentation time.
  func close(presentedAt presented: UInt64) {
    let log = PerfLog.shared
    if !flushes.isEmpty, presented > drawnAt {
      log?.record("DrawToPresent", presented - drawnAt)
    }
    if let log, aimedAt > 0, period > 0 {
      // A frame drawn just ahead of a refresh is expected one refresh after it.
      let refreshes = (Double(presented) / 1e9 - aimedAt) / period
      log.record("RefreshesAfterAim", UInt64(max(0, refreshes.rounded())))
      let off = abs(refreshes - refreshes.rounded()) * period
      log.record("RefreshPredictionError", UptimeClock.nanoseconds(fromSeconds: off))
    }
    for flush in flushes {
      UISession.endSignpost(for: flush, presentedAt: presented)
      log?.record("FlushToPresent", presented > flush.readTime ? presented - flush.readTime : 0)
      log?.record("FlushToDraw", drawnAt > flush.readTime ? drawnAt - flush.readTime : 0)
    }
    for arrived in echoedKeys {
      log?.record("KeyToPresent", presented > arrived ? presented - arrived : 0)
    }
    for started in openedFiles {
      let elapsed = presented > started ? presented - started : 0
      Signposts.signposter.emitEvent(Signposts.firstFileFrame, "\(elapsed) ns from start")
      log?.record("FirstFileFrame", elapsed)
    }
  }
}
