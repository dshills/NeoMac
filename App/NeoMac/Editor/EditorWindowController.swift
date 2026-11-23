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
    /// Spawned and attaching. Input is already accepted (SPEC.md PROC-5).
    case starting
    case attached
    /// `confirm qall` has been sent and neither answered nor followed by the channel closing.
    case closing
    /// Showing the failure sheet.
    case failed
    case closed
  }

  private(set) var state = State.starting
  let window: NSWindow
  let view: EditorView

  /// Called once, when the window has closed.
  var onClosed: ((EditorWindowController) -> Void)?
  /// Called when a close that was requested did not happen: the user cancelled the prompt.
  var onCloseCancelled: (() -> Void)?

  private let server: ServerLauncher.Server
  private let generation = 1
  private var session: UISession?
  private static let log = Logger(subsystem: "com.dshills.neomac", category: "window")
  private let signal = UpdateSignal()
  private let cursor = CursorController()
  private var lastCursor: CursorPosition?
  private var sentGridSize: (columns: Int, rows: Int)?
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

  init(server: ServerLauncher.Server, settings: Settings, device: MTLDevice) throws {
    self.server = server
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
    let grid = settings.newWindowGridSize
    let cell = view.cellSize
    window.setContentSize(
      NSSize(
        width: (cell.width * CGFloat(grid.columns)).rounded(.up),
        height: (cell.height * CGFloat(grid.rows)).rounded(.up)))
    window.center()
    // Native tabs and full screen; each tab stays a window with its own server (WIN-5).
    window.tabbingIdentifier = "NeoMacEditor"
    window.collectionBehavior.insert(.fullScreenPrimary)
    // The title bar takes the editor's background colour (SPEC.md REND-13).
    window.titlebarAppearsTransparent = true
    updateMinimumSize()

    view.onInput = { [weak self] text in self?.sendInput(text) }
    view.onGridSizeChange = { [weak self] columns, rows in
      self?.gridSizeChanged(columns: columns, rows: rows)
    }
    view.onMouse = { [weak self] input in self?.sendMouse(input) }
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
    window.contentMinSize = NSSize(
      width: (cell.width * CGFloat(GridSize.minimumColumns)).rounded(.up),
      height: (cell.height * CGFloat(GridSize.minimumRows)).rounded(.up))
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
      updateMinimumSize()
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
    let signal = signal
    let session = UISession(
      transport: server.transport, generation: generation,
      onUpdate: { [weak self] in
        guard signal.raise() else { return }
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self?.consume() }
        }
      })
    self.session = session
    session.start()

    let size = view.fittingGridSize
    sentGridSize = size
    var options = UISession.AttachOptions(
      columns: size.columns, rows: size.rows, multigrid: isMultigrid, appVersion: appVersion)
    if settings.syncBackground {
      // Before the user's configuration loads, so a configuration that sets
      // `background` itself has the last word (SPEC.md APPR-2 a).
      let dark = AppearanceController.isDark
      let timeout = options.callTimeout
      options.preAttach = { rpc in
        _ = try await rpc.request(
          "nvim_set_option_value", ServerScripts.setBackground(dark: dark), timeout: timeout)
      }
    }
    options.willSendAttach = { [weak self] in
      // Runs on whichever thread the attach is on. The window must be up and taking
      // keys before nvim_ui_attach is written, because the user's configuration may
      // ask something as it loads (SPEC.md PROC-5).
      if Thread.isMainThread {
        MainActor.assumeIsolated { self?.showWindow() }
      } else {
        DispatchQueue.main.sync {
          MainActor.assumeIsolated { self?.showWindow() }
        }
      }
    }
    Task { [weak self] in
      do {
        let info = try await session.attach(options)
        self?.didAttach(info)
      } catch {
        self?.attachFailed(error)
      }
    }
  }

  private func showWindow() {
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
    NSApp.activate()
    // Whatever arrived while the window was hidden.
    gridSizeChanged(columns: view.fittingGridSize.columns, rows: view.fittingGridSize.rows)
  }

  private func didAttach(_ info: APIInfo) {
    guard state == .starting else { return }
    state = .attached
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
  private func attachFailed(_ error: any Error) {
    guard state == .starting else { return }
    state = .failed
    session?.close()
    terminateServer()

    switch error {
    case AttachError.unsupportedVersion(let version):
      // No editor window is left open; an alert says why (PLAT-5).
      finishClosing()
      let alert = NSAlert()
      alert.alertStyle = .critical
      alert.messageText = "This Neovim is too old for NeoMac"
      alert.informativeText =
        "Neovim \(version) was found at \(server.command.executable). "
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
    let child = server.child
    Task { [weak self] in
      for _ in 0..<20 where child.exitStatus == nil {
        try? await Task.sleep(for: .milliseconds(25))
      }
      guard let self, self.state == .failed else { return }
      var detail = reason
      switch child.exitStatus {
      case .exited(let code): detail += "\nNeovim exited with status \(code)."
      case .signaled(let signal): detail += "\nNeovim was terminated by signal \(signal)."
      case nil: break
      }
      // The window may not be on screen yet if the failure came before the attach call.
      self.window.makeKeyAndOrderFront(nil)
      FailureSheet.present(
        on: self.window, description: description, detail: detail,
        standardError: child.stderrTail
      ) { [weak self] in self?.finishClosing() }
    }
  }

  /// Ends a spawned server that is no longer wanted: SIGTERM, then SIGKILL if it is still
  /// there two seconds later.
  private func terminateServer() {
    let child = server.child
    guard child.exitStatus == nil else { return }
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
    view.show(snapshot)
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
    case .restart, .connect:
      break  // handled from a later phase on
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

  private func sendInput(_ text: String) {
    guard state == .starting || state == .attached || state == .closing else { return }
    // Not awaited and never resent (SPEC.md RPC-4, KEY-10).
    session?.rpc.send("nvim_input", [.string(text)])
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
    if let sentGridSize, sentGridSize == (columns, rows) { return }
    sentGridSize = (columns, rows)
    // An error here is logged by the session and nothing else happens (SPEC.md RPC-7).
    session?.rpc.send("nvim_ui_try_resize", [.int(Int64(columns)), .int(Int64(rows))])
  }

  // MARK: - Closing

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    requestClose()
    return false
  }

  /// Asks the server to quit, as closing the window, File ▸ Close Window and quitting the
  /// app all do (SPEC.md PROC-11).
  func requestClose() {
    switch state {
    case .attached:
      guard let session else {
        finishClosing()
        return
      }
      state = .closing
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
    case .starting:
      // Nothing can be unsaved yet. Stop waiting for the server.
      state = .failed
      session?.close()
      terminateServer()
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
    guard state != .closed, state != .failed else { return }
    if state == .starting {
      // The attach in progress fails because of this and reports it with more to say.
      closeDuringStart = reason
      return
    }
    switch reason {
    case .invalidData:
      fail(description: "Invalid data received from Neovim")
    case .limitExceeded(let name):
      fail(description: "Neovim exceeded a NeoMac limit: \(name)")
    case .localClose:
      finishClosing()
    case .eof:
      serverWentAway()
    }
  }

  /// The channel closed without NeoMac having closed it (SPEC.md PROC-8, PROC-9).
  private func serverWentAway() {
    state = .closing
    let child = server.child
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
          detail: "It was terminated by signal \(signal).")
      case .exited, nil:
        // It exited normally, with whatever code; or it is still running after two
        // seconds, as after `:detach`, and is left alone.
        self.finishClosing()
      }
    }
  }

  /// Shows the failure sheet. The window stays until its Close button is pressed.
  private func fail(description: String, detail: String? = nil) {
    state = .failed
    cursor.stop()
    window.makeKeyAndOrderFront(nil)
    FailureSheet.present(
      on: window, description: description, detail: detail,
      standardError: server.child.stderrTail
    ) { [weak self] in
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
    session?.events.shutDown()
    session?.close()
    window.delegate = nil
    window.close()
    onClosed?(self)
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

  /// The server's process id, for the self-test.
  var serverPID: pid_t { server.child.pid }
  var serverCommand: ServerCommand { server.command }
  var hasSession: Bool { session != nil }

  /// The text of one row of the screen as last drawn, for the self-test.
  func sendForSelfTest(_ text: String) {
    sendInput(text)
  }
}
