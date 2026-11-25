import AppKit
import CLIProtocol
import NeoMacCore
import NvimRPC
import NvimUI

/// A measurement run: the app drives itself through the scenarios of SPEC.md PERF-1 to
/// PERF-8 and writes what it measured to a directory (`scripts/perf/collect.sh`).
///
/// Started with `NEOMAC_PERF=<directory>` in the environment, in any build; the limits
/// are meant for release builds. It writes `<directory>/samples.csv` (one sample a line)
/// and `<directory>/info.txt` (the machine, the display, how the run went), and exits.
///
/// Keys are real key-down events put on the app's own event queue, so they take the path
/// a key from the keyboard takes from AppKit onwards, need no permission, and cannot
/// reach another app. The run needs its window in front for as long as it lasts: if the
/// window stops being the key window, the run says so and its numbers are not to be used.
///
/// Like the self-test, it never meets the user's own setup: every Neovim is started with
/// `--clean -n`, the login shell is not run, the settings are a set of its own with the
/// reference configuration (200 by 60, the default font at 13 pt), and the command-line
/// socket is inside the directory.
@MainActor
enum PerfRun {
  static var directory: String? {
    let value = ProcessInfo.processInfo.environment["NEOMAC_PERF"] ?? ""
    return value.isEmpty ? nil : value
  }

  nonisolated static var isRequested: Bool {
    !(ProcessInfo.processInfo.environment["NEOMAC_PERF"] ?? "").isEmpty
  }

  /// The settings of a measurement run: the defaults, and a 200 by 60 window.
  static func makeSettings() -> NeoMacCore.Settings {
    let name = "com.dshills.neomac.perf"
    // Never the user's own store: a run that cannot have its own does not run.
    guard let defaults = UserDefaults(suiteName: name) else {
      fatalError("no settings store named \(name)")
    }
    defaults.removePersistentDomain(forName: name)
    let settings = NeoMacCore.Settings(defaults: defaults)
    settings.newWindowGridSize = (200, 60)
    return settings
  }

  static func makeWindowManager(settings: NeoMacCore.Settings) -> WindowManager {
    let own = ProcessInfo.processInfo.environment
    return WindowManager(
      settings: settings,
      loginEnvironment: LoginEnvironmentSource { .init(environment: own, succeeded: true) },
      argumentsForEveryServer: ["--clean", "-n"], showsAlerts: false)
  }

  static var socketPath: String { (directory ?? NSTemporaryDirectory()) + "/cli.sock" }

  /// The environment variable through which a `neomac` started by the run says when it
  /// started (`UptimeClock` nanoseconds), for PERF-7.
  static let startVariable = "NEOMAC_PERF_START"

  // MARK: - The run

  static func run(delegate: AppDelegate) {
    guard let directory, let log = PerfLog.shared else { return }
    Task { @MainActor in
      var info: [String] = []
      let status = await scenarios(delegate: delegate, directory: directory, log: log, &info)
      try? log.write(to: directory + "/samples.csv")
      try? Data((info.joined(separator: "\n") + "\n").utf8)
        .write(to: URL(fileURLWithPath: directory + "/info.txt"))
      exit(status)
    }
  }

  private static func pause(_ milliseconds: Int) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
  }

  private static func wait(seconds: Double = 8, until condition: @MainActor () -> Bool) async {
    for _ in 0..<Int(seconds * 100) where !condition() {
      await pause(10)
    }
  }

  private static func rowText(_ controller: EditorWindowController, row: Int) -> String {
    guard let snapshot = controller.view.shownSnapshot,
      let size = Compositor.screenSize(snapshot), row < size.rows
    else { return "" }
    return (0..<size.columns).map { Compositor.composedText(snapshot, row: row, col: $0) ?? "" }
      .joined()
  }

  /// Has Neovim put the value of an expression in the window's title, and reads it.
  private static func evaluate(
    _ expression: String, in controller: EditorWindowController
  ) async -> String {
    controller.sendForSelfTest(
      "<Cmd>set title | let &titlestring = 'v=' . \(expression)<CR>")
    await wait { controller.window.title.hasPrefix("v=") }
    let value = String(controller.window.title.dropFirst(2))
    controller.sendForSelfTest("<Cmd>let &titlestring = '' | set notitle<CR>")
    await wait { !controller.window.title.hasPrefix("v=") }
    return value
  }

  private static func scenarios(
    delegate: AppDelegate, directory: String, log: PerfLog, _ info: inout [String]
  ) async -> Int32 {
    let windows = delegate.windows
    guard case .opened(let controller) = await windows.open(WindowRequest()) else {
      info.append("error: no window")
      return 2
    }
    await wait { controller.state == .attached }
    await wait { controller.view.shownSnapshot != nil }
    guard controller.state == .attached else {
      info.append("error: the window did not attach")
      return 2
    }
    let view = controller.view
    let keys = KeyPoster(window: controller.window)

    // Nothing here means anything unless the window is in front and on the screen: a
    // window behind another is sent keys by nobody and its frames are not shown. An app
    // cannot put itself in front of the one the user is working in, so if it is not
    // there after a few seconds the run stops rather than measure for four minutes.
    func inFront() -> Bool {
      NSApp.isActive && controller.window.isKeyWindow
        && controller.window.occlusionState.contains(.visible)
    }
    NSApp.activate()
    controller.window.makeKeyAndOrderFront(nil)
    await wait(seconds: 5) { inFront() }
    guard inFront() else {
      info.append(
        "error: the NeoMac window is not in front; start the run and leave it in front")
      info.append("valid: false")
      controller.sendForSelfTest("<Cmd>qa!<CR>")
      await wait { controller.state == .closed }
      return 4
    }

    // What the numbers were measured on.
    let refresh = controller.window.screen?.maximumFramesPerSecond ?? 0
    #if DEBUG
      info.append("build: debug")
    #else
      info.append("build: release")
    #endif
    info.append("refresh_hz: \(refresh)")
    info.append("macos: \(ProcessInfo.processInfo.operatingSystemVersionString)")
    info.append("model: \(sysctl("hw.model"))")
    info.append("cpu: \(sysctl("machdep.cpu.brand_string"))")
    info.append("grid: \(view.fittingGridSize.columns)x\(view.fittingGridSize.rows)")
    info.append("font: \(view.renderer.fontSet.familyName) \(view.renderer.fontSet.size)")
    info.append("multigrid: \(windows.settingsMultigrid)")
    info.append(
      "draw_margin: \(EditorView.fixedMargin.map { "fixed at \($0 * 1000) ms" } ?? "adaptive")")
    info.append("drawing: \(view.pacer.isSteady ? "late in the interval" : "at once")")

    // The clocks agree: the display's clock and the one everything else is timed with.
    let media = UptimeClock.nanoseconds(fromSeconds: CACurrentMediaTime())
    let uptime = UptimeClock.now()
    let skew = uptime > media ? uptime - media : media - uptime
    info.append("clock_skew_ns: \(skew)")
    // And a known delay measures as itself across the two: 20 ms counted off on one
    // clock is 20 ms on the other. Counted by watching the clock rather than by sleeping:
    // a sleep runs a millisecond or two long, which would say nothing about the clocks.
    let before = UptimeClock.now()
    let beforeMedia = UptimeClock.nanoseconds(fromSeconds: CACurrentMediaTime())
    while UptimeClock.now() - before < 20_000_000 {}
    let measured = UptimeClock.nanoseconds(fromSeconds: CACurrentMediaTime()) - beforeMedia
    info.append("clock_20ms_check_ns: \(measured)")
    let valid = skew < 1_000_000 && measured > 18_000_000 && measured < 22_000_000

    /// Whether the window is still in front. If it is not, the reason is noted and the
    /// run is over: what it measured from here on would be of a window nobody can see.
    func stillInFront(_ phase: String) -> Bool {
      if inFront() { return true }
      info.append(
        "error: the NeoMac window stopped being in front during \(phase) "
          + "(app active: \(NSApp.isActive), key window: \(controller.window.isKeyWindow), "
          + "visible: \(controller.window.occlusionState.contains(.visible)))")
      info.append("valid: false")
      return false
    }
    func abandon() async -> Int32 {
      controller.sendForSelfTest("<Esc><Cmd>qa!<CR>")
      await wait { controller.state == .closed }
      return 4
    }

    /// A tuning run can leave scenarios out: `NEOMAC_PERF_ONLY=keys,scroll`. A run that
    /// does is not a full measurement, and says so.
    let only = (ProcessInfo.processInfo.environment["NEOMAC_PERF_ONLY"] ?? "")
      .split(separator: ",").map(String.init)
    func wanted(_ scenario: String) -> Bool { only.isEmpty || only.contains(scenario) }
    if !only.isEmpty { info.append("partial: \(only.joined(separator: ","))") }

    // PERF-1: idle. No blinking cursor, no input, nothing from the server.
    if wanted("idle") {
      log.begin("idle")
      controller.sendForSelfTest("<Cmd>set guicursor=a:block<CR>")
      await pause(3000)
      let framesBefore = view.framesPresented
      let cpuBefore = cpuTimeMicroseconds()
      await pause(10_000)
      log.record("IdleFrames", UInt64(view.framesPresented - framesBefore))
      log.record("IdleCPUMicroseconds", cpuTimeMicroseconds() - cpuBefore)
      controller.sendForSelfTest("<Cmd>set guicursor&<CR>")
      await pause(300)
      guard stillInFront("the idle measurement") else { return await abandon() }
    }

    // PERF-2, PERF-3, PERF-4: a thousand characters typed in insert mode, ten lines of a
    // hundred, a key every 100 ms. Each character's timing ends at the frame that first
    // shows it in its cell.
    log.begin("keys")
    var tracker = EchoTracker()
    var typing: (character: String, column: Int)?
    var unmatched = 0
    view.onKeyDown = { arrived in
      if let key = typing {
        tracker.typed(key.character, column: key.column, at: arrived)
        typing = nil
      }
    }
    view.timingsForState = { snapshot in
      var timings = PresentTimings()
      timings.echoedKeys = tracker.echoed { Compositor.composedText(snapshot, row: 0, col: $0) }
      return timings
    }
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    var posted = 0
    let sentBefore = view.keysSent
    controller.sendForSelfTest("i")
    await wait { view.modeName == "insert" }
    for batch in 0..<10 {
      guard stillInFront("typing") else { return await abandon() }
      for column in 0..<100 {
        let character = alphabet[(batch * 7 + column) % alphabet.count]
        typing = (String(character), column)
        keys.post(character: character)
        posted += 1
        await pause(100)
      }
      await wait(seconds: 2) { tracker.waitingCount == 0 }
      unmatched += tracker.reset()
      // Empty the line and stay in insert mode at its start. Not typed, so not timed.
      controller.sendForSelfTest("<Esc>cc")
      await pause(200)
    }
    controller.sendForSelfTest("<Esc>")
    await wait { view.modeName == "normal" }
    // Chords that AppKit delivers as key equivalents, which reach Neovim as <D-j>.
    for _ in 0..<100 {
      keys.post(character: "j", modifiers: .command)
      posted += 1
      await pause(20)
    }
    await pause(300)
    view.onKeyDown = nil
    view.timingsForState = nil
    log.record("KeysPosted", UInt64(posted))
    log.record("KeysSent", UInt64(view.keysSent - sentBefore))
    log.record("KeysNeverEchoed", UInt64(unmatched))

    // PERF-6: <C-e> held at the fastest key-repeat rate in the reference file, for twenty
    // seconds. PERF-3 must hold meanwhile, and every key must arrive once (KEY-10).
    let reference = directory + "/reference.txt"
    controller.sendForSelfTest(
      "<Cmd>edit \(reference.replacingOccurrences(of: " ", with: "\\ "))<CR>")
    await wait { rowText(controller, row: 0).hasPrefix("000001 ") }
    guard rowText(controller, row: 0).hasPrefix("000001 ") else {
      info.append("error: the reference file did not open (\(reference))")
      return 2
    }
    await pause(500)
    guard stillInFront("typing") else { return await abandon() }
    log.begin("scroll")
    let scrollSentBefore = view.keysSent
    let repeats = 1333
    let interval = Duration.milliseconds(15)  // the fastest setting of Key Repeat
    var next = ContinuousClock.now
    for index in 0..<repeats {
      keys.post(character: "e", modifiers: .control, isRepeat: index > 0)
      next += interval
      try? await Task.sleep(until: next, clock: .continuous)
    }
    await pause(1000)
    log.begin("scroll-check")
    log.record("ScrollKeysPosted", UInt64(repeats))
    log.record("ScrollKeysSent", UInt64(view.keysSent - scrollSentBefore))
    // Each <C-e> scrolls one line, so the top line says how many Neovim received.
    let top = Int(await evaluate("line('w0')", in: controller)) ?? 0
    log.record("ScrollLinesScrolled", UInt64(max(0, top - 1)))

    if wanted("memory") {
      // PERF-8: from the first line to the last with <C-f>, then the app's own footprint.
      log.begin("memory")
      controller.sendForSelfTest("gg")
      await wait { rowText(controller, row: 0).hasPrefix("000001 ") }
      guard stillInFront("scrolling") else { return await abandon() }
      var pages = 0
      while pages < 400 {
        let last = await bottomLineShown(controller)
        if last { break }
        keys.post(character: "f", modifiers: .control)
        pages += 1
        await pause(50)
      }
      await pause(5000)
      log.record("PagesToEnd", UInt64(pages))
      log.record("FootprintBytes", physicalFootprint())
      guard stillInFront("paging") else { return await abandon() }

    }

    if wanted("open") {
      // PERF-7: neomac on the reference file, twenty times, each timed from the command
      // starting to the first frame that shows the file's first line.
      log.begin("open")
      let tool = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
        .appendingPathComponent("bin/neomac")
      var opened = 0
      windows.onWindowOpened = { window, request in
        guard case .commandLine(let environment) = request.origin,
          let text = environment[startVariable], let started = UInt64(text)
        else { return }
        var reported = false
        window.view.timingsForState = { snapshot in
          var timings = PresentTimings()
          let first = (0..<7).map { Compositor.composedText(snapshot, row: 0, col: $0) ?? "" }
            .joined()
          if !reported && first == "000001 " {
            reported = true
            timings.openedFiles = [started]
            opened += 1
          }
          return timings
        }
      }
      for _ in 0..<20 {
        let known = windows.controllers
        let expected = opened + 1
        let process = Process()
        process.executableURL = tool
        process.arguments = [reference]
        var environment = ProcessInfo.processInfo.environment
        environment["NEOMAC_CLI_SOCKET"] = socketPath
        environment[startVariable] = String(UptimeClock.now())
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
          try process.run()
        } catch {
          info.append("error: neomac could not be run: \(error)")
          break
        }
        await wait { opened >= expected }
        await pause(200)
        for window in windows.controllers where !known.contains(where: { $0 === window }) {
          window.sendForSelfTest("<Cmd>qa!<CR>")
          await wait { window.state == .closed }
        }
        await pause(200)
      }
      windows.onWindowOpened = nil
      log.record("WindowsOpened", UInt64(opened))

    }

    log.begin("end")
    log.record("FlushTimesDropped", UInt64(controller.droppedFlushTimes))
    info.append("valid: \(valid)")

    controller.sendForSelfTest("<Cmd>qa!<CR>")
    await wait { controller.state == .closed }
    return valid ? 0 : 3
  }

  /// Whether the file's last line is on the screen.
  private static func bottomLineShown(_ controller: EditorWindowController) async -> Bool {
    guard let snapshot = controller.view.shownSnapshot,
      let size = Compositor.screenSize(snapshot)
    else { return false }
    return (0..<size.rows).contains { rowText(controller, row: $0).hasPrefix("010000 ") }
  }

  // MARK: - Readings

  /// The CPU time this process has used, user and system together.
  private static func cpuTimeMicroseconds() -> UInt64 {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func microseconds(_ time: timeval) -> UInt64 {
      UInt64(time.tv_sec) * 1_000_000 + UInt64(time.tv_usec)
    }
    return microseconds(usage.ru_utime) + microseconds(usage.ru_stime)
  }

  /// The process's physical memory footprint, the figure the `footprint` tool and
  /// Activity Monitor report.
  private static func physicalFootprint() -> UInt64 {
    var information = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &information) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? UInt64(information.phys_footprint) : 0
  }

  private static func sysctl(_ name: String) -> String {
    var size = 0
    sysctlbyname(name, nil, &size, nil, 0)
    guard size > 0 else { return "unknown" }
    var buffer = [UInt8](repeating: 0, count: size)
    sysctlbyname(name, &buffer, &size, nil, 0)
    return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
  }
}

/// Puts key-down events on the app's own event queue.
@MainActor
private struct KeyPoster {
  let window: NSWindow

  /// The virtual key codes of the US layout for the characters a run types.
  private static let keyCodes: [Character: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
    "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35,
    "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
  ]

  func post(
    character: Character, modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false
  ) {
    let plain = String(character)
    var characters = plain
    if modifiers.contains(.control), let ascii = character.asciiValue {
      // What the keyboard produces with Control held: the control character.
      characters = String(UnicodeScalar(ascii & 0x1F))
    }
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: plain,
        isARepeat: isRepeat, keyCode: Self.keyCodes[character] ?? 0)
    else { return }
    NSApp.postEvent(event, atStart: false)
  }
}
