import AppKit
import KeyInput
import Metal
import MsgPack
import NeoMacCore
import NeoMacRender
import NvimRPC
import NvimUI
import Synchronization
import os

/// Lets the reader thread ask for one pass of the main thread, however many times it asks
/// before that pass runs.
private final class UpdateSignal: Sendable {
  private let raised = Atomic<Bool>(false)

  /// Returns true when this call is the one that must schedule the pass.
  func raise() -> Bool {
    raised.compareExchange(expected: false, desired: true, ordering: .sequentiallyConsistent)
      .exchanged
  }

  func lower() {
    raised.store(false, ordering: .sequentiallyConsistent)
  }
}

/// One editor window and the server it shows.
///
/// The window is closed only by this controller's state machine, never directly by the
/// close button: closing asks Neovim to quit, and the window goes when the server's
/// channel does (SPEC.md PROC-11).
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
  enum State {
    /// Connected and attaching. Input is already accepted (SPEC.md PROC-5).
    case starting
    case attached
    /// Asked to close: `confirm qall` has been sent and neither answered nor followed by
    /// the channel closing, or the UI is being detached from a server that is not owned.
    case closing
    /// Between servers after `:restart` or `:connect`: connecting to the new one. The
    /// window is attached to no server (SPEC.md PROC-1, PROC-6, PROC-7).
    case handingOver
    /// Showing the failure sheet.
    case failed
    case closed
  }

  /// What a new window starts on.
  enum Origin {
    /// A server NeoMac started for this window.
    case spawned(ServerLauncher.Server)
    /// A server that was already running, reached at an address (SPEC.md PROC-14).
    case external(transport: FDTransport, address: ServerAddress)
  }

  private(set) var state = State.starting
  let window: NSWindow
  let view: EditorView

  /// Called once, when the window has closed.
  var onClosed: ((EditorWindowController) -> Void)?
  /// Called when a close that was requested did not happen: the user cancelled the prompt.
  var onCloseCancelled: (() -> Void)?
  /// Called each time the window has attached to a server.
  var onAttached: (() -> Void)?
  /// Called once, when the window has closed, with the status `neomac --wait` exits
  /// with (SPEC.md CLI-5).
  private var closeObservers: [(Int32) -> Void] = []

  /// Asks whether another editor window is attached to an address (SPEC.md PROC-17).
  var isAddressInUse: ((ServerAddress, EditorWindowController) -> Bool)?

  /// NeoMac's child process, while the window is on the server it spawned. After a
  /// handover the process is left alone and this is nil; `ChildReaper` still reaps it.
  private var child: ChildProcess?
  private let command: ServerCommand?
  /// Which server the window is on, and whether a restart has been announced.
  private var tracker: HandoverTracker
  /// How the window's attachment to its last server ended, for `neomac --wait`
  /// (SPEC.md CLI-5).
  private(set) var attachmentEnd = AttachmentEnd.other
  /// False when the server was already running before the window came to it: one opened
  /// by address, or reached through `:connect`. True for a server started for the window,
  /// by NeoMac or by Neovim on `:restart`, which has shown nothing to any UI yet.
  private var serverIsFresh: Bool
  /// The connection the first session uses, until `start` takes it.
  private var initialTransport: FDTransport?
  /// The session generation: one more for each server the window attaches to, so that
  /// nothing from an earlier server is taken for the current one's (plan decision A3e).
  private var generation = 0
  private var appVersion = ""
  private var session: UISession?
  /// The connection attempt of a handover in progress.
  private var connecting: Task<Void, Never>?
  private static let log = Logger(subsystem: "com.dshills.neomac", category: "window")
  private let signal = UpdateSignal()
  private let cursor = CursorController()
  private var lastCursor: CursorPosition?
  /// What the server has been told about the size, and whether it can be told yet.
  private var gridSize = GridSizeReporter()
  /// The channel closed while the attach was still in progress. The attach's own failure
  /// reports it; if the attach turns out to have succeeded, it is dealt with then.
  private var closeDuringStart: CloseReason?
  private let settings: Settings
  private let inputSource = InputSourceMonitor()
  private var settingsObserver: (any NSObjectProtocol)?
  private var motionObserver: (any NSObjectProtocol)?
  /// Whether this window attached with multigrid on. Fixed for the session: the setting
  /// applies to new windows (SPEC.md SET-1).
  private let isMultigrid: Bool
  /// The font this window draws with: the Settings font unless `guifont` overrides it.
  private var fonts: FontSelection

  init(origin: Origin, settings: Settings, device: MTLDevice) throws {
    switch origin {
    case .spawned(let server):
      child = server.child
      command = server.command
      initialTransport = server.transport
      tracker = HandoverTracker(endpoint: .spawned, relativeTo: server.workingDirectory)
      serverIsFresh = true
    case .external(let transport, let address):
      child = nil
      command = nil
      initialTransport = transport
      // Nothing was started for this window, so a relative address it is sent to later
      // is taken from the home directory, as the one it was opened with was (PROC-7).
      tracker = HandoverTracker(
        endpoint: .external(address.normalized()), relativeTo: NSHomeDirectory())
      serverIsFresh = false
    }
    self.settings = settings
    isMultigrid = settings.multigrid
    fonts = FontSelection(settingsFamily: settings.fontFamily, settingsSize: settings.fontSize)
    view = try EditorView(
      frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: device,
      fontSet: fonts.fontSet)
    view.renderer.ligatures = settings.ligatures
    window = NSWindow(
      contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: true)
    super.init()

    window.isReleasedWhenClosed = false
    window.title = "NeoMac"  // until Neovim sets one (SPEC.md GRID-10)
    window.contentView = view
    window.delegate = self
    // New windows start at 120 by 40 cells, or at the size of the editor window most
    // recently resized (SPEC.md WIN-3).
    let cell = view.cellSize
    // A size remembered from a larger display is cut down to what fits the display the
    // window is on, which is the one `center()` below places it on.
    let available = (window.screen ?? NSScreen.main).map {
      NSWindow.contentRect(forFrameRect: $0.visibleFrame, styleMask: window.styleMask).size
    }
    let grid = GridSize.opening(
      settings.newWindowGridSize, cellWidth: Double(cell.width), cellHeight: Double(cell.height),
      available: available.map { (Double($0.width), Double($0.height)) })
    window.setContentSize(
      NSSize(
        width: (cell.width * CGFloat(grid.columns)).rounded(.up),
        height: (cell.height * CGFloat(grid.rows)).rounded(.up)))
    window.center()
    // Native tabs and full screen; each tab stays a window with its own server (WIN-5).
    window.tabbingIdentifier = "NeoMacEditor"
    window.collectionBehavior.insert(.fullScreenPrimary)
    // The title bar takes the editor's background colour (SPEC.md REND-13). Until the
    // server has sent its colours, that is the same system colour the editor view shows.
    window.titlebarAppearsTransparent = true
    window.backgroundColor = .textBackgroundColor
    updateMinimumSize()

    view.onInput = { [weak self] text, key in self?.sendInput(text, key: key) }
    view.onGridSizeChange = { [weak self] columns, rows in
      self?.gridSizeChanged(columns: columns, rows: rows)
    }
    // On a display with another scale a cell is a whole number of that display's pixels,
    // so its size in points may have changed (SPEC.md REND-2).
    // The view says so while AppKit is still moving the window between displays: the
    // window is resized, if it has to be, once that is over.
    view.onScaleChange = { [weak self] in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.cellSizeChanged() } }
    }
    view.onMouse = { [weak self] input in self?.sendMouse(input) }
    view.onDrop = { [weak self] paths in self?.dropFiles(paths) }
    view.acceptsDrop = { [weak self] in self?.state == .attached }
    cursor.onChange = { [weak self] display in self?.view.setCursorDisplay(display) }

    // Key handling and animation follow the settings, the keyboard layout and the
    // accessibility options as they change.
    updateKeyConfig()
    updateAnimation()
    inputSource.onChange = { [weak self] in self?.updateKeyConfig() }
    settingsObserver = NotificationCenter.default.addObserver(
      forName: Settings.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.updateKeyConfig()
        self?.updateAnimation()
        self?.settingsFontChanged()
      }
    }
    motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.updateAnimation() }
    }
  }

  /// The window cannot be made smaller than 20 by 4 cells (SPEC.md WIN-4).
  private func updateMinimumSize() {
    let cell = view.cellSize
    let minimum = GridSize.minimumContentSize(
      cellWidth: Double(cell.width), cellHeight: Double(cell.height))
    window.contentMinSize = NSSize(width: minimum.width, height: minimum.height)
  }

  /// The cells have changed size (a font, a size, `linespace`, or the display's scale).
  /// The window keeps its size, unless 20 by 4 cells no longer fit it: then it is made
  /// larger, as little as will do, with its top-left corner where it was (SPEC.md
  /// FONT-6, WIN-4). AppKit applies a minimum size only when the user next resizes.
  private func cellSizeChanged() {
    updateMinimumSize()
    // A window in full screen has the size of its screen and is left at it.
    guard !window.styleMask.contains(.fullScreen) else { return }
    let cell = view.cellSize
    let current = window.contentRect(forFrameRect: window.frame).size
    let wanted = GridSize.contentSize(
      keeping: (Double(current.width), Double(current.height)),
      cellWidth: Double(cell.width), cellHeight: Double(cell.height))
    let size = NSSize(width: wanted.width, height: wanted.height)
    guard size != current else { return }
    var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
    frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
    window.setFrame(frame, display: true)
  }

  // MARK: - Fonts

  /// Acts on what a font change did (SPEC.md FONT-3, FONT-6).
  private func apply(_ outcome: FontSelection.Outcome) {
    switch outcome {
    case .unchanged:
      break
    case .changed:
      // The window keeps its size in points; the view reports the new number of cells
      // that fit, which goes to Neovim as a resize.
      view.setFont(fonts.fontSet, linespace: fonts.linespace)
      cellSizeChanged()
    case .unavailable(let message):
      // One Neovim message naming the fonts; the font in use stays.
      session?.rpc.send("nvim_echo", [[[.string(message), "WarningMsg"]], true, [:]])
    }
  }

  private func settingsFontChanged() {
    view.renderer.ligatures = settings.ligatures
    view.requestFrame()
    apply(fonts.setSettings(family: settings.fontFamily, size: settings.fontSize))
  }

  /// View ▸ Bigger, Smaller and Actual Size, for this window only (SPEC.md FONT-4).
  func makeFontBigger() {
    apply(fonts.adjustSize(by: 1))
  }

  func makeFontSmaller() {
    apply(fonts.adjustSize(by: -1))
  }

  func resetFontSize() {
    apply(fonts.resetSize())
  }

  /// The scroll animation's length, and whether motion is reduced (SPEC.md REND-14).
  private func updateAnimation() {
    view.renderer.scrollAnimationDuration = Double(settings.scrollAnimationDuration) / 1000
    view.renderer.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  /// What each Option key does now, and whether keys outside text-entry modes go to the
  /// input method (SPEC.md KEY-6, IME-6).
  private func updateKeyConfig() {
    func behavior(_ setting: Settings.OptionKey) -> OptionKeyBehavior {
      (OptionKeySetting(rawValue: setting.rawValue) ?? .automatic)
        .behavior(inputSourceID: inputSource.inputSourceID)
    }
    view.keyConfig = KeyConfig(
      leftOption: behavior(settings.leftOptionKey), rightOption: behavior(settings.rightOptionKey),
      inputMethodInAllModes: settings.inputMethodMode == .allModes)
  }

  // MARK: - Starting

  /// Attaches to the server. The window appears just before `nvim_ui_attach` is sent.
  func start(appVersion: String) {
    self.appVersion = appVersion
    guard let transport = initialTransport else { return }
    initialTransport = nil
    beginSession(on: transport)
  }

  /// Starts a session on a connected server and attaches to it: the server the window
  /// opened on, or the one that replaces it in a handover.
  ///
  /// The order matters for a replacement: the new generation and the new session, with
  /// its own screen model, exist before anything is read from the new connection, so
  /// nothing the new server sends can be applied to the old model or taken for the old
  /// server's.
  private func beginSession(on transport: FDTransport) {
    generation += 1
    let generation = generation
    state = .starting
    closeDuringStart = nil
    lastCursor = nil
    let signal = signal
    let session = UISession(
      transport: transport, generation: generation,
      onUpdate: { [weak self] in
        guard signal.raise() else { return }
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self?.consume() }
        }
      })
    self.session = session
    // From here input has somewhere to go: `sendInput` sends on this session while it
    // starts, which is how a startup prompt is answered (SPEC.md PROC-5). A start that
    // fails ends in `fail`, which takes this back.
    view.serverAttached()
    session.start()

    // Nothing about the size has been sent on this connection. The size given here is a
    // fallback: the attach asks for the size again when it is about to be sent, since the
    // calls before it take time and the window may be resized meanwhile.
    gridSize.connected()
    let size = view.fittingGridSize
    var options = UISession.AttachOptions(
      columns: size.columns, rows: size.rows, multigrid: isMultigrid, appVersion: appVersion)
    // A spawned server has not loaded the user's configuration yet. Setting `background`
    // now lets a configuration that sets it itself have the last word (SPEC.md APPR-2 a,
    // PROC-3 c). That step is for a spawned server only: the server Neovim starts on
    // `:restart`, and one that was already running, are left as they are until the
    // appearance next changes (plan decision D11).
    if settings.syncBackground && child != nil {
      let dark = AppearanceController.isDark
      let timeout = options.callTimeout
      options.preAttach = { rpc in
        _ = try await rpc.request(
          "nvim_set_option_value", ServerScripts.setBackground(dark: dark), timeout: timeout)
      }
    } else if isMultigrid && !serverIsFresh {
      // A server an earlier multigrid UI was on would send its windows empty and
      // unplaced. If this cannot be done, the attach goes ahead all the same.
      let timeout = options.callTimeout
      options.preAttach = { rpc in
        _ = try? await rpc.request(
          "nvim_exec_lua", ServerScripts.prepareForMultigridAttach(), timeout: timeout)
      }
    }
    options.sizeAtAttach = { [weak self] in
      // Runs on whichever thread the attach is on. The window must be up and taking
      // keys before nvim_ui_attach is written, because the user's configuration may
      // ask something as it loads (SPEC.md PROC-5). The size the attach asks for is what
      // fits once the window is up (SPEC.md PROC-4).
      if Thread.isMainThread {
        return MainActor.assumeIsolated { self?.showWindowForAttach(generation: generation) }
      } else {
        return DispatchQueue.main.sync {
          MainActor.assumeIsolated { self?.showWindowForAttach(generation: generation) }
        }
      }
    }
    Task { [weak self] in
      do {
        let info = try await session.attach(options)
        self?.didAttach(info, generation: generation)
      } catch {
        self?.attachFailed(error, generation: generation)
      }
    }
  }

  /// Brings the window up, if it is not up already, and says what size the attach that is
  /// about to be sent asks for: the columns and rows that fit now. From here on a change
  /// of that size is sent to the server as it happens.
  ///
  /// Nil for an attach that is no longer the window's: a handover has begun a new session
  /// since, and what the window has been told about sizes is that session's.
  private func showWindowForAttach(generation: Int) -> (columns: Int, rows: Int)? {
    guard generation == self.generation, state == .starting else { return nil }
    // After a handover the window is already up, and is left where it is.
    if !window.isVisible {
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(view)
      NSApp.activate()
    }
    let size = view.fittingGridSize
    gridSize.willAttach(with: GridSizeReporter.Size(columns: size.columns, rows: size.rows))
    return size
  }

  private func didAttach(_ info: APIInfo, generation: Int) {
    guard generation == self.generation, state == .starting else { return }
    state = .attached
    // The size the attach asked for may be out of date by now, and a request made while
    // the attach was on its way may have overtaken it and been refused.
    let fitting = view.fittingGridSize
    if let size = gridSize.didAttach(
      fitting: GridSizeReporter.Size(columns: fitting.columns, rows: fitting.rows))
    {
      requestResize(size)
    }
    if isMultigrid && !serverIsFresh {
      // The other half of preparing a server that was already running: its floating
      // windows are placed only when asked for again.
      session?.rpc.send("nvim_exec_lua", ServerScripts.resendFloatPositions())
    }
    onAttached?()
    // The autocommands that report the current buffer, for the proxy icon (WIN-6). The
    // first report comes at once, for whatever buffer is current now.
    session?.rpc.send(
      "nvim_exec_lua", ServerScripts.installBufferReports(channel: info.channel))
    if let reason = closeDuringStart {
      closeDuringStart = nil
      channelClosed(reason)
    }
  }

  /// Any failure before the UI is attached ends here (SPEC.md PROC-16, PLAT-5).
  private func attachFailed(_ error: any Error, generation: Int) {
    guard generation == self.generation, state == .starting else { return }
    state = .failed
    attachmentEnd = .failure
    session?.close()
    terminateServer()
    // Where the server was, for the messages below, before the window lets go of it.
    let place = command?.executable ?? tracker.endpoint.address?.text ?? "the server"
    tracker.detached()

    switch error {
    case AttachError.unsupportedVersion(let version):
      // No editor window is left open; an alert says why (PLAT-5).
      finishClosing()
      let alert = NSAlert()
      alert.alertStyle = .critical
      alert.messageText = "This Neovim is too old for NeoMac"
      alert.informativeText =
        "Neovim \(version) was found at \(place). "
        + "NeoMac needs Neovim \(NvimVersion.minimumVersionText) or later."
      alert.runModal()
    case AttachError.callFailed(let name, let reason):
      presentStartFailure("Neovim did not start: \(name) failed", reason)
    default:
      presentStartFailure("Neovim did not start", "\(error)")
    }
  }

  /// Shows why the server never came up. If its process has ended, how it ended and what
  /// it last wrote to standard error are the most useful things to show, so this waits a
  /// moment for them.
  private func presentStartFailure(_ description: String, _ reason: String) {
    let child = child
    Task { [weak self] in
      if let child {
        for _ in 0..<20 where child.exitStatus == nil {
          try? await Task.sleep(for: .milliseconds(25))
        }
      }
      guard let self, self.state == .failed else { return }
      var detail = reason
      switch child?.exitStatus {
      case .exited(let code): detail += "\nNeovim exited with status \(code)."
      case .signaled(let signal): detail += "\nNeovim was terminated by signal \(signal)."
      case nil: break
      }
      // The window may not be on screen yet if the failure came before the attach call.
      self.window.makeKeyAndOrderFront(nil)
      FailureSheet.present(
        on: self.window, description: description, detail: detail,
        standardError: child?.stderrTail ?? []
      ) { [weak self] in self?.finishClosing() }
    }
  }

  /// Ends a spawned server that is no longer wanted: SIGTERM, then SIGKILL if it is still
  /// there two seconds later. A server that is not NeoMac's child is never signalled.
  private func terminateServer() {
    guard let child, child.exitStatus == nil else { return }
    child.terminate()
    Task {
      try? await Task.sleep(for: .seconds(2))
      if child.exitStatus == nil { child.forceKill() }
    }
  }

  // MARK: - From the server

  /// Takes everything the reader thread has produced since the last pass.
  private func consume() {
    signal.lower()
    guard let session, state != .closed else { return }
    for queued in session.events.drain() where queued.generation == generation {
      handle(queued.event)
    }
    if let snapshot = session.takeSnapshot(), snapshot.generation == generation {
      show(snapshot)
    }
  }

  private func show(_ snapshot: FrameSnapshot) {
    // The window's own background, seen around the grid and under the title bar, is the
    // editor's default background (SPEC.md REND-13).
    let background = snapshot.defaultColors.background
    window.backgroundColor = NSColor(
      srgbRed: CGFloat(background.red) / 255, green: CGFloat(background.green) / 255,
      blue: CGFloat(background.blue) / 255, alpha: 1)
    cursor.setMode(snapshot.cursorStyleEnabled ? snapshot.mode : nil)
    if snapshot.cursor != lastCursor {
      lastCursor = snapshot.cursor
      cursor.restartBlink()
    }
    view.show(snapshot, flushTimes: session?.takeFlushTimes(through: snapshot.sequence) ?? [])
  }

  private func handle(_ event: UIEvent) {
    switch event {
    case .titleChanged(let title):
      window.title = title
    case .bell:
      NSSound.beep()
    case .modeChanged(let name, _):
      view.modeChanged(to: name)
    case .channelClosed(let reason):
      channelClosed(reason)
    case .mouseEnabledChanged(let enabled):
      view.mouseEnabled = enabled
    case .optionChanged(.guifont(let value)):
      apply(fonts.setGuifont(value))
    case .optionChanged(.linespace(let value)):
      apply(fonts.setLinespace(Double(value)))
    case .bufferInfo(let info):
      showBuffer(info)
    case .restart(let address):
      restartAnnounced(address)
    case .connect(let address):
      connectRequested(address)
    }
  }

  // MARK: - Handover

  /// `:restart`: Neovim has started a new server and says where it listens. The window
  /// moves to it only when the current channel closes (SPEC.md PROC-6), and only if it
  /// does: Neovim sends this event before it tries to quit, and quitting can be refused
  /// or cancelled. Until then nothing changes for the user.
  private func restartAnnounced(_ address: String) {
    guard let session else { return }
    let serial = tracker.restartAnnounced(address: address)
    let rpc = session.rpc
    Task { [weak self] in
      if await rpc.exitWasCancelled() {
        self?.tracker.exitCancelled(serial: serial)
      }
    }
  }

  /// `:connect`: Neovim has detached this UI and names the server to attach to instead.
  /// The old connection is closed first, and its server is left running (SPEC.md PROC-7).
  private func connectRequested(_ address: String) {
    guard state == .starting || state == .attached || state == .closing else { return }
    handOver(to: tracker.connectRequested(address: address), fresh: false)
  }

  /// Leaves the current server and connects to `address`, in the same window.
  /// - Parameter fresh: whether the server there was started just now, for this window.
  private func handOver(to address: ServerAddress, fresh: Bool) {
    // A close that was waiting on the old server's answer is not going to happen: the
    // window stays, on the new server. Whoever asked (the app quitting) is told.
    let closeWasPending = state == .closing
    defer { if closeWasPending { onCloseCancelled?() } }
    serverIsFresh = fresh
    session?.events.shutDown()
    session?.close()
    session = nil
    // Nothing of the old server's goes with the window to the new one: not the mode,
    // not whether the mouse is on, not a press or a composition in progress
    // (SPEC.md PROC-1).
    view.resetForNewServer()
    // Whatever the old session has still queued is not for the window any more.
    generation += 1
    // The old server's process is not NeoMac's business any more: it is not signalled,
    // and how it ends changes nothing here.
    child = nil
    attachmentEnd = .other
    state = .handingOver
    closeDuringStart = nil
    // The title and the file shown in the title bar were the old server's.
    window.title = "NeoMac"
    window.representedURL = nil
    window.isDocumentEdited = false

    if isAddressInUse?(address, self) == true {
      fail(
        description: "This Neovim server is already open in another NeoMac window",
        detail: address.text)
      return
    }
    // One deadline for every attempt: the new server's socket may not exist yet.
    connecting = Task { [weak self] in
      do {
        let transport = try await NvimRPC.connect(
          to: address, timeout: .seconds(5), retryInterval: .milliseconds(50))
        guard let self, self.state == .handingOver else {
          transport.close()
          return
        }
        self.connecting = nil
        self.beginSession(on: transport)
      } catch {
        guard let self, self.state == .handingOver else { return }
        self.connecting = nil
        self.fail(
          description: "NeoMac could not connect to Neovim at \(address.text)",
          detail: ConnectError.text(for: error))
      }
    }
  }

  /// Shows which file the window is on, and whether it has unsaved changes, in the title
  /// bar (SPEC.md WIN-6).
  private func showBuffer(_ info: BufferInfo) {
    if info.representsFile {
      let path = info.nameBytes.map { CChar(bitPattern: $0) } + [0]
      window.representedURL = URL(
        fileURLWithFileSystemRepresentation: path, isDirectory: false, relativeTo: nil)
    } else {
      window.representedURL = nil
    }
    window.isDocumentEdited = info.isModified
    #if DEBUG
      // For checking the 100 ms bound: how long after Neovim's event this was applied.
      if info.eventTime > 0 {
        let delay = (Date().timeIntervalSince1970 - info.eventTime) * 1000
        Self.log.debug(
          "neomac_buf applied \(delay, format: .fixed(precision: 1)) ms after the event")
      }
    #endif
  }

  // MARK: - To the server

  /// Runs an Ex command for a menu action. An error is shown by Neovim in its own message
  /// area; NeoMac shows nothing (SPEC.md MENU-3).
  func runCommand(_ command: String) {
    guard state == .attached else { return }
    session?.rpc.send("nvim_exec_lua", ServerScripts.runCommand(command))
  }

  /// True while the window is attached to a server that takes commands: menu items that
  /// run a command are enabled, and opened files can go to it (SPEC.md OPEN-3).
  var acceptsCommands: Bool { state == .attached }

  /// Opens files in this window's server with `:drop`, in order (SPEC.md OPEN-3,
  /// MOUSE-6). Neovim reports a file it will not open in its own message area.
  func dropFiles(_ paths: [String]) {
    guard state == .attached, let session else { return }
    for path in paths {
      // Sent in order on one channel, so they are carried out in order.
      session.rpc.send("nvim_exec_lua", ServerScripts.dropFile(path))
    }
  }

  /// Shows a warning in Neovim's message area and history (SPEC.md ENV-3).
  func echoWarning(_ text: String) {
    guard state == .attached else { return }
    session?.rpc.send("nvim_echo", [[[.string(text), "WarningMsg"]], true, [:]])
  }

  /// Has `observer` called when the window has closed, with the status a waiting
  /// `neomac` exits with. Called at once if the window has closed already.
  func whenClosed(_ observer: @escaping (Int32) -> Void) {
    if state == .closed {
      observer(attachmentEnd.cliStatus)
    } else {
      closeObservers.append(observer)
    }
  }

  /// Edit ▸ Copy: yanks the selection to the system clipboard.
  func copySelection() {
    sendInput("\"+y")
  }

  /// Edit ▸ Paste: gives Neovim the text as a paste, not as typed keys.
  func paste(_ text: String) {
    guard state == .attached else { return }
    session?.rpc.send("nvim_paste", [.string(text), true, -1])
  }

  /// Sets Neovim's `background` to match the app's appearance (SPEC.md APPR-2 b).
  func syncBackground(dark: Bool) {
    guard state == .attached else { return }
    session?.rpc.send("nvim_set_option_value", ServerScripts.setBackground(dark: dark))
  }

  /// The current mode's name, for enabling menu items.
  var modeName: String { view.modeName }

  private func sendInput(_ text: String, key: KeySample? = nil) {
    guard state == .starting || state == .attached || state == .closing, let session else {
      if let key { Signposts.signposter.endInterval(Signposts.keySend, key.signpost, "not sent") }
      return
    }
    // Not awaited and never resent (SPEC.md RPC-4, KEY-10).
    if let key {
      session.rpc.send("nvim_input", [.string(text)]) {
        // On the write queue, the bytes having gone: the end of what PERF-2 limits.
        let written = UptimeClock.now()
        Signposts.signposter.endInterval(Signposts.keySend, key.signpost)
        PerfLog.shared?.record("KeySend", written > key.start ? written - key.start : 0)
      }
    } else {
      session.rpc.send("nvim_input", [.string(text)])
    }
    cursor.restartBlink()
  }

  private func sendMouse(_ input: MouseInput) {
    guard state == .starting || state == .attached || state == .closing else { return }
    // Without multigrid there is one grid, which Neovim calls 0 here.
    session?.rpc.send(
      "nvim_input_mouse",
      [
        .string(input.button), .string(input.action), .string(input.modifier),
        .int(Int64(isMultigrid ? input.grid : 0)), .int(Int64(input.row)), .int(Int64(input.col)),
      ])
  }

  private func gridSizeChanged(columns: Int, rows: Int) {
    guard state == .starting || state == .attached || state == .closing else { return }
    // Before the window is shown its view has no real size yet.
    guard window.isVisible else { return }
    // Nil before nvim_ui_attach has been sent on this connection: the server has no UI to
    // resize yet, and the attach will carry the size as it is then (SPEC.md WIN-4).
    guard let size = gridSize.fits(GridSizeReporter.Size(columns: columns, rows: rows)) else {
      return
    }
    requestResize(size)
  }

  private func requestResize(_ size: GridSizeReporter.Size) {
    // An error here is logged by the session and nothing else happens (SPEC.md RPC-7).
    session?.rpc.send(
      "nvim_ui_try_resize", [.int(Int64(size.columns)), .int(Int64(size.rows))])
  }

  // MARK: - Closing

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    requestClose()
    return false
  }

  /// Closes the window the way its server calls for, as the close button, File ▸ Close
  /// Window and quitting the app all do: an owned server is asked to quit, and the window
  /// goes when its channel does (SPEC.md PROC-11); any other server is detached from and
  /// left running (PROC-12).
  func requestClose() {
    switch state {
    case .attached:
      guard let session else {
        finishClosing()
        return
      }
      state = .closing
      switch tracker.endpoint.closeAction {
      case .quitServer:
        Task { [weak self] in
          do {
            _ = try await session.rpc.request(
              "nvim_exec_lua", ServerScripts.runCommand("confirm qall"))
            // An answer means Neovim is still running: the user cancelled its prompt, or
            // Neovim refused and has said why on its own screen.
            self?.closeWasCancelled()
          } catch is RPCError {
            self?.closeWasCancelled()
          } catch {
            // The channel closed: `channelClosed` deals with it.
          }
        }
      case .detach:
        Task { [weak self] in
          // Neovim would notice the connection going anyway; detaching first is the
          // orderly way. A server too busy to answer within a second is not waited for.
          _ = try? await session.rpc.request("nvim_ui_detach", [], timeout: .seconds(1))
          guard let self, self.state == .closing, self.session === session else { return }
          self.finishClosing()
        }
      }
    case .starting:
      // Nothing can be unsaved yet. Stop waiting for the server.
      state = .failed
      if child == nil && tracker.endpoint.owned {
        // The replacement Neovim started on `:restart` is waiting for a UI and is
        // NeoMac's to quit: left alone, it would wait for ever.
        session?.rpc.send("nvim_command", ["qall!"])
      }
      session?.close()
      terminateServer()
      finishClosing()
    case .handingOver:
      // Attached to no server: the window closes at once (SPEC.md PROC-13). The server
      // Neovim started on `:restart` for this window is still NeoMac's to stop when the
      // one it replaced was, and nothing else ever would: it is told to quit once it can
      // be reached. A server that is not owned is left running.
      if serverIsFresh, tracker.endpoint.owned, let address = serverAddress {
        Task.detached { await quitServer(at: address) }
      }
      finishClosing()
    case .failed:
      // The failure sheet is up. Dismissing it is its Close button: the window closes.
      if let sheet = window.attachedSheet {
        window.endSheet(sheet)
      } else {
        finishClosing()
      }
    case .closing, .closed:
      break
    }
  }

  private func closeWasCancelled() {
    guard state == .closing else { return }
    state = .attached
    onCloseCancelled?()
  }

  private func channelClosed(_ reason: CloseReason) {
    guard state != .closed, state != .failed, state != .handingOver else { return }
    // A server that restarts while the attach is still in progress is followed like any
    // other; the attach's own failure is then for a session that is no longer current.
    let restarting = reason == .eof && tracker.announcedRestart != nil
    if state == .starting && !restarting {
      // The attach in progress fails because of this and reports it with more to say.
      closeDuringStart = reason
      return
    }
    switch reason {
    case .invalidData:
      fail(
        description: "Invalid data received from Neovim",
        detail: tracker.endpoint.leftRunningNote)
    case .limitExceeded(let name):
      fail(
        description: "Neovim exceeded a NeoMac limit: \(name)",
        detail: tracker.endpoint.leftRunningNote)
    case .localClose:
      finishClosing()
    case .eof:
      switch tracker.channelClosedByServer() {
      case .restart(let address):
        handOver(to: address, fresh: true)
      case .childEnded:
        serverWentAway()
      case .externalEnded, .nothing:
        // Not NeoMac's child, so how it ended cannot be seen: the window just closes
        // (SPEC.md PROC-8).
        finishClosing()
      }
    }
  }

  /// The spawned server's channel closed without NeoMac having closed it, and with no
  /// restart announced (SPEC.md PROC-8, PROC-9).
  private func serverWentAway() {
    guard let child else {
      finishClosing()
      return
    }
    state = .closing
    Task { [weak self] in
      // Up to two seconds for the process to end.
      let status = await withTaskGroup(of: ExitStatus?.self) { group in
        group.addTask { await child.waitForExit() }
        group.addTask {
          try? await Task.sleep(for: .seconds(2))
          return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
      }
      guard let self, self.state == .closing else { return }
      switch status {
      case .signaled(let signal):
        self.fail(
          description: "Neovim quit unexpectedly",
          detail: "It was terminated by signal \(signal).",
          end: .childEnded(.signaled(signal: signal)))
      case .exited(let code):
        // It exited normally, with whatever code.
        self.attachmentEnd = .childEnded(.exited(code: code))
        self.finishClosing()
      case nil:
        // Still running after two seconds, as after `:detach`: it is left alone.
        self.finishClosing()
      }
    }
  }

  /// Shows the failure sheet. The window stays until its Close button is pressed, attached
  /// to no server.
  private func fail(
    description: String, detail: String? = nil, end: AttachmentEnd = .failure
  ) {
    state = .failed
    attachmentEnd = end
    cursor.stop()
    view.serverLost()
    // NeoMac closes the connection on an error (SPEC.md RPC-5, RPC-8).
    session?.close()
    tracker.detached()
    window.makeKeyAndOrderFront(nil)
    FailureSheet.present(
      on: window, description: description, detail: detail,
      standardError: child?.stderrTail ?? []
    ) { [weak self] in
      // A spawned server that has not ended by itself is ended now (SPEC.md PROC-9). One
      // that is not NeoMac's child is never signalled.
      self?.terminateServer()
      self?.finishClosing()
    }
  }

  private func finishClosing() {
    guard state != .closed else { return }
    state = .closed
    cursor.stop()
    if let settingsObserver {
      NotificationCenter.default.removeObserver(settingsObserver)
    }
    settingsObserver = nil
    if let motionObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(motionObserver)
    }
    motionObserver = nil
    connecting?.cancel()
    connecting = nil
    tracker.detached()
    session?.events.shutDown()
    session?.close()
    window.delegate = nil
    window.close()
    onClosed?(self)
    let observers = closeObservers
    closeObservers = []
    for observer in observers { observer(attachmentEnd.cliStatus) }
  }

  // MARK: - Key window

  func windowDidBecomeKey(_ notification: Notification) {
    cursor.isKeyWindow = true
  }

  func windowDidResignKey(_ notification: Notification) {
    cursor.isKeyWindow = false
  }

  /// The size new windows take is that of the window most recently resized (WIN-3).
  func windowDidEndLiveResize(_ notification: Notification) {
    settings.newWindowGridSize = view.fittingGridSize
  }

  // MARK: - Checks

  /// The address of the server the window is attached to or connecting to, when it is
  /// one reached by address. Nil for a spawned server, and once the window has let go.
  var serverAddress: ServerAddress? { tracker.endpoint.address }
  /// Whether closing the window asks the server to quit.
  var ownsServer: Bool { tracker.endpoint.owned }

  /// The spawned server's process id, for the self-test. Nil after a handover.
  var serverPID: pid_t? { child?.pid }
  var serverCommand: ServerCommand? { command }
  var hasSession: Bool { session != nil }
  /// How many flush times the session discarded untaken; a measurement run with any is
  /// not to be trusted.
  var droppedFlushTimes: Int { session?.droppedFlushTimes ?? 0 }

  /// The text of one row of the screen as last drawn, for the self-test.
  func sendForSelfTest(_ text: String) {
    sendInput(text)
  }
}
