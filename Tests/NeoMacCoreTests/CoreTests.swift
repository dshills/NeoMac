import Foundation
import NeoMacCore
import Testing

/// A private defaults domain, removed afterwards.
private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
  let name = "com.dshills.neomac.tests.\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  try body(defaults)
}

@Test func settingsStartWithTheSpecifiedDefaults() {
  withDefaults { defaults in
    let settings = Settings(defaults: defaults)
    #expect(settings.fontFamily == "")
    #expect(settings.fontSize == 13)
    #expect(settings.ligatures == true)
    #expect(settings.leftOptionKey == .automatic)
    #expect(settings.rightOptionKey == .automatic)
    #expect(settings.inputMethodMode == .textEntryModes)
    #expect(settings.scrollAnimationDuration == 80)
    #expect(settings.multigrid == true)
    #expect(settings.nvimPath == "")
    #expect(settings.nvimExtraArguments == "")
    #expect(settings.openFilesIn == .newWindow)
    #expect(settings.appearance == .system)
    #expect(settings.syncBackground == true)
    #expect(settings.automaticallyCheckForUpdates == true)
    #expect(Settings.registeredDefaults.count == 14)
  }
}

@Test func settingsRoundTripThroughUserDefaults() {
  withDefaults { defaults in
    let settings = Settings(defaults: defaults)
    settings.fontFamily = "Menlo"
    settings.fontSize = 15.5
    settings.ligatures = false
    settings.leftOptionKey = .meta
    settings.rightOptionKey = .compose
    settings.inputMethodMode = .allModes
    settings.scrollAnimationDuration = 120
    settings.multigrid = false
    settings.nvimPath = "/opt/homebrew/bin/nvim"
    settings.nvimExtraArguments = "--cmd 'set rtp+=x'"
    settings.openFilesIn = .frontmostWindow
    settings.appearance = .dark
    settings.syncBackground = false
    settings.automaticallyCheckForUpdates = false

    // A second view of the same defaults sees every change.
    let reread = Settings(defaults: defaults)
    #expect(reread.fontFamily == "Menlo")
    #expect(reread.fontSize == 15.5)
    #expect(reread.ligatures == false)
    #expect(reread.leftOptionKey == .meta)
    #expect(reread.rightOptionKey == .compose)
    #expect(reread.inputMethodMode == .allModes)
    #expect(reread.scrollAnimationDuration == 120)
    #expect(reread.multigrid == false)
    #expect(reread.nvimPath == "/opt/homebrew/bin/nvim")
    #expect(reread.nvimExtraArguments == "--cmd 'set rtp+=x'")
    #expect(reread.openFilesIn == .frontmostWindow)
    #expect(reread.appearance == .dark)
    #expect(reread.syncBackground == false)
    #expect(reread.automaticallyCheckForUpdates == false)
    // The keys are what `defaults write` uses.
    #expect(defaults.string(forKey: "NvimPath") == "/opt/homebrew/bin/nvim")
    #expect(defaults.string(forKey: "LeftOptionKey") == "meta")
  }
}

@Test func settingsKeepValuesInRangeAndIgnoreUnknownChoices() {
  withDefaults { defaults in
    let settings = Settings(defaults: defaults)
    settings.fontSize = 200
    #expect(settings.fontSize == 72)
    settings.fontSize = 1
    #expect(settings.fontSize == 6)
    settings.scrollAnimationDuration = 5000
    #expect(settings.scrollAnimationDuration == 300)
    settings.scrollAnimationDuration = -4
    #expect(settings.scrollAnimationDuration == 0)

    // Values written by hand that mean nothing fall back to the default.
    defaults.set("sideways", forKey: Settings.Key.leftOptionKey)
    defaults.set("purple", forKey: Settings.Key.appearance)
    defaults.set(500.0, forKey: Settings.Key.fontSize)
    #expect(settings.leftOptionKey == .automatic)
    #expect(settings.appearance == .system)
    #expect(settings.fontSize == 72)
  }
}

@Test func changingASettingPostsANotification() {
  withDefaults { defaults in
    let settings = Settings(defaults: defaults)
    let count = Counter()
    let observer = NotificationCenter.default.addObserver(
      forName: Settings.didChangeNotification, object: defaults, queue: nil
    ) { _ in count.increment() }
    defer { NotificationCenter.default.removeObserver(observer) }
    settings.ligatures = false
    settings.fontSize = 14
    #expect(count.value == 2)
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func increment() { lock.withLock { count += 1 } }
  var value: Int { lock.withLock { count } }
}

// MARK: - Server command (PROC-2, BUND-3)

@Test func theBundledBinaryIsUsedWhenNoneIsConfigured() throws {
  let command = try ServerCommand.make(
    configuredPath: "", bundledPath: "/App/nvim/bin/nvim", isExecutableFile: { _ in true })
  #expect(command == ServerCommand(executable: "/App/nvim/bin/nvim", arguments: ["--embed"]))
  #expect(
    try ServerCommand.make(
      configuredPath: "   ", bundledPath: "/App/nvim/bin/nvim", isExecutableFile: { _ in true }
    ).executable == "/App/nvim/bin/nvim")
}

@Test func argumentsComeInTheSpecifiedOrder() throws {
  let command = try ServerCommand.make(
    configuredPath: "/usr/local/bin/nvim", bundledPath: "/App/nvim/bin/nvim",
    extraArguments: "  --cmd   set\tnoswapfile \n", cliArguments: ["-u", "NONE"],
    files: ["a.txt", "b c.txt"], isExecutableFile: { _ in true })
  #expect(command.executable == "/usr/local/bin/nvim")
  #expect(
    command.arguments
      == ["--embed", "--cmd", "set", "noswapfile", "-u", "NONE", "a.txt", "b c.txt"])
}

@Test func theConfiguredBinaryIsTrimmedExpandedAndHasToBeAnAbsolutePath() throws {
  // BUND-3. Whitespace around it is not part of the path, and only whitespace is empty.
  #expect(
    try ServerCommand.make(configuredPath: "  /bin/ls \n", bundledPath: "/bin/cat").executable
      == "/bin/ls")
  #expect(
    try ServerCommand.make(configuredPath: "  \t ", bundledPath: "/bin/cat").executable
      == "/bin/cat")
  // A leading ~ is the home directory.
  let home = NSHomeDirectory()
  let seen = try ServerCommand.make(
    configuredPath: "~/bin/nvim", bundledPath: "/bin/cat", isExecutableFile: { _ in true })
  #expect(seen.executable == home + "/bin/nvim")
  // A relative path is refused as it was entered, whether or not a file of that name
  // could be found somewhere.
  for relative in ["nvim", "bin/nvim", "./nvim", "../nvim", "~no-such-user-neomac/nvim"] {
    #expect(throws: ServerCommand.Failure.notAbsolute(path: relative)) {
      try ServerCommand.make(
        configuredPath: " \(relative) ", bundledPath: "/bin/cat", isExecutableFile: { _ in true })
    }
  }
}

@Test func aConfiguredBinaryThatCannotRunIsAnErrorNotAFallback() {
  #expect(throws: ServerCommand.Failure.notExecutable(path: "/nonexistent")) {
    try ServerCommand.make(
      configuredPath: "/nonexistent", bundledPath: "/bin/ls",
      isExecutableFile: ServerCommand.isExecutableFile)
  }
  // A directory is not an executable file, though it has the execute bit.
  #expect(throws: ServerCommand.Failure.notExecutable(path: "/usr/bin")) {
    try ServerCommand.make(configuredPath: "/usr/bin", bundledPath: "/bin/ls")
  }
  #expect(throws: ServerCommand.Failure.notExecutable(path: "/etc/hosts")) {
    try ServerCommand.make(configuredPath: "/etc/hosts", bundledPath: "/bin/ls")
  }
  #expect(throws: ServerCommand.Failure.notExecutable(path: "/missing/bundled")) {
    try ServerCommand.make(configuredPath: "", bundledPath: "/missing/bundled")
  }
  #expect(ServerCommand.isExecutableFile("/bin/ls"))
}

@Test func aTildeInTheConfiguredPathIsExpanded() throws {
  let command = try ServerCommand.make(
    configuredPath: "~/bin/nvim", bundledPath: "/bundled", isExecutableFile: { _ in true })
  #expect(command.executable == NSHomeDirectory() + "/bin/nvim")
}

// MARK: - Grid size (WIN-4)

@Test func theGridIsTheWholeCellsThatFitWithAMinimum() {
  #expect(
    GridSize.fitting(contentWidth: 1600, contentHeight: 1200, cellWidth: 16, cellHeight: 31)
      == (100, 38))
  // A partial cell at the edge does not count.
  #expect(
    GridSize.fitting(contentWidth: 1615, contentHeight: 1239, cellWidth: 16, cellHeight: 31)
      == (100, 39))
  #expect(
    GridSize.fitting(contentWidth: 100, contentHeight: 50, cellWidth: 16, cellHeight: 31)
      == (20, 4))
  #expect(
    GridSize.fitting(contentWidth: 0, contentHeight: 0, cellWidth: 0, cellHeight: 0) == (20, 4))
}

// MARK: - Cursor blink (REND-10)

@Test func theCursorBlinksOnlyWhenAllThreeTimingsAreSet() {
  #expect(
    CursorBlink(waitMilliseconds: 700, onMilliseconds: 400, offMilliseconds: 250, now: 0).isBlinking
  )
  for (wait, on, off) in [(0, 400, 250), (700, 0, 250), (700, 400, 0), (0, 0, 0)] {
    let blink = CursorBlink(
      waitMilliseconds: wait, onMilliseconds: on, offMilliseconds: off, now: 0)
    #expect(!blink.isBlinking)
    #expect(blink.isOn(at: 0) && blink.isOn(at: 100))
    #expect(blink.nextChange(after: 5) == nil)
  }
}

@Test func theBlinkCycleIsWaitThenOffThenOn() {
  // wait 700 ms, on 400 ms, off 250 ms, started at t = 10.
  var blink = CursorBlink(waitMilliseconds: 700, onMilliseconds: 400, offMilliseconds: 250, now: 10)
  #expect(blink.isOn(at: 10))
  #expect(blink.isOn(at: 10.69))
  #expect(!blink.isOn(at: 10.71))  // off for 250 ms
  #expect(!blink.isOn(at: 10.94))
  #expect(blink.isOn(at: 10.96))  // on for 400 ms
  #expect(blink.isOn(at: 11.34))
  #expect(!blink.isOn(at: 11.36))  // and round again
  #expect(blink.isOn(at: 11.61))

  func close(_ value: Double?, _ expected: Double) -> Bool {
    value.map { abs($0 - expected) < 1e-9 } ?? false
  }
  #expect(close(blink.nextChange(after: 10), 10.7))
  #expect(close(blink.nextChange(after: 10.8), 10.95))
  #expect(close(blink.nextChange(after: 11), 11.35))
  #expect(close(blink.nextChange(after: 11.4), 11.6))

  // Moving the cursor or sending a key starts again from the wait phase.
  blink.restart(now: 10.8)
  #expect(blink.isOn(at: 10.8))
  #expect(blink.isOn(at: 11.49))
  #expect(!blink.isOn(at: 11.51))
  #expect(close(blink.nextChange(after: 10.8), 11.5))
}

// MARK: - Open requests (SPEC.md OPEN-2, OPEN-3)

@Test func theWorkingDirectoryOfAnOpenRequestComesFromItsFirstItem() {
  let folders: Set<String> = ["/work/project", "/"]
  func directory(_ paths: [String]) -> String? {
    OpenRequest.workingDirectory(for: paths) { folders.contains($0) }
  }
  // A file: the folder that contains it.
  #expect(directory(["/work/project/src/main.swift", "/elsewhere/b.txt"]) == "/work/project/src")
  // A folder: the folder itself, whatever follows.
  #expect(directory(["/work/project", "/elsewhere/b.txt"]) == "/work/project")
  // Only the first item counts.
  #expect(directory(["/elsewhere/b.txt", "/work/project"]) == "/elsewhere")
  #expect(directory(["/top.txt"]) == "/")
  #expect(directory(["/"]) == "/")
  #expect(directory([]) == nil)
  // Asking the file system: a directory that exists, and a file in it.
  let temporary = NSTemporaryDirectory()
  let resolved = (temporary as NSString).standardizingPath
  #expect(OpenRequest.workingDirectory(for: [resolved]) == resolved)
  #expect(OpenRequest.workingDirectory(for: [resolved + "/no-such-file.txt"]) == resolved)
}

@Test func filesGoToTheFrontmostWindowOnlyWhenTheSettingSaysSoAndThereIsOne() {
  #expect(
    OpenRequest.destination(setting: .newWindow, frontmostIsAttached: true) == .newWindow)
  #expect(
    OpenRequest.destination(setting: .newWindow, frontmostIsAttached: false) == .newWindow)
  #expect(
    OpenRequest.destination(setting: .frontmostWindow, frontmostIsAttached: true)
      == .frontmostWindow)
  // No editor window, or one attached to no server: a new window after all.
  #expect(
    OpenRequest.destination(setting: .frontmostWindow, frontmostIsAttached: false) == .newWindow)
}

// MARK: - Performance samples (SPEC.md PERF-4)

@Test func aKeyIsEchoedByTheFirstStateThatShowsItsCharacterInItsCell() {
  var tracker = EchoTracker()
  tracker.typed("a", column: 0, at: 100)
  tracker.typed("b", column: 1, at: 200)
  #expect(tracker.waitingCount == 2)

  // A state that changed something else: neither character is there yet.
  var row = ["", ""]
  #expect(tracker.echoed { row[$0] } == [])
  // The first character arrives; the second has not.
  row = ["a", ""]
  #expect(tracker.echoed { row[$0] } == [100])
  #expect(tracker.echoed { row[$0] } == [])
  row = ["a", "b"]
  #expect(tracker.echoed { row[$0] } == [200])
  #expect(tracker.waitingCount == 0)
}

@Test func oneStateCanEchoSeveralKeysAndKeysAreMatchedInOrder() {
  var tracker = EchoTracker()
  tracker.typed("x", column: 0, at: 1)
  tracker.typed("y", column: 1, at: 2)
  tracker.typed("z", column: 2, at: 3)
  // A frame that skipped a state shows two at once.
  #expect(tracker.echoed { ["x", "y", ""][$0] } == [1, 2])
  // A later key's cell is not looked at while an earlier one is missing.
  var other = EchoTracker()
  other.typed("x", column: 0, at: 1)
  other.typed("y", column: 1, at: 2)
  #expect(other.echoed { ["", "y"][$0] } == [])
  // A column the state does not have matches nothing.
  #expect(other.echoed { _ in nil } == [])
  #expect(other.reset() == 2)
  #expect(other.waitingCount == 0)
  #expect(tracker.reset() == 1)
}

@Test func percentilesAreByNearestRank() {
  let hundred = (1...100).map { $0 }
  #expect(Percentile.value(0.95, of: hundred) == 95)
  #expect(Percentile.value(0.99, of: hundred) == 99)
  #expect(Percentile.value(0.5, of: hundred) == 50)
  #expect(Percentile.value(1.0, of: hundred) == 100)
  // Twenty samples, as PERF-7 has: the 95th percentile is the nineteenth.
  #expect(Percentile.value(0.95, of: (1...20).map { $0 * 10 }.shuffled()) == 190)
  #expect(Percentile.value(0.95, of: [7]) == 7)
  #expect(Percentile.value(0.95, of: [Int]()) == nil)
  #expect(Percentile.value(0.0, of: [3, 1, 2]) == 1)
}

@Test func aWindowTooSmallForTheMinimumGridIsMadeJustLargeEnough() {
  // FONT-6, WIN-4: the size is kept, except where 20 by 4 cells no longer fit it.
  #expect(GridSize.minimumContentSize(cellWidth: 8, cellHeight: 16) == (160, 64))
  #expect(GridSize.minimumContentSize(cellWidth: 7.5, cellHeight: 15.5) == (150, 62))
  #expect(GridSize.minimumContentSize(cellWidth: 8.02, cellHeight: 16.26) == (161, 66))

  // Large enough already: unchanged.
  #expect(GridSize.contentSize(keeping: (960, 640), cellWidth: 8, cellHeight: 16) == (960, 640))
  #expect(GridSize.contentSize(keeping: (160, 64), cellWidth: 8, cellHeight: 16) == (160, 64))
  // Too narrow only, too short only, and both: each dimension on its own.
  #expect(GridSize.contentSize(keeping: (160, 640), cellWidth: 20, cellHeight: 40) == (400, 640))
  #expect(GridSize.contentSize(keeping: (960, 64), cellWidth: 20, cellHeight: 40) == (960, 160))
  #expect(GridSize.contentSize(keeping: (160, 64), cellWidth: 20, cellHeight: 40) == (400, 160))
  // What is then asked of Neovim fits exactly.
  let grown = GridSize.contentSize(keeping: (160, 64), cellWidth: 20, cellHeight: 40)
  #expect(
    GridSize.fitting(
      contentWidth: Int(grown.width), contentHeight: Int(grown.height), cellWidth: 20,
      cellHeight: 40) == (20, 4))
}

@Test func aNewWindowOpensWithTheRememberedGridCutDownToWhatTheScreenHolds() {
  // WIN-3. Cells of 8 by 16 points; a screen with room for 1440 by 800 points of content.
  let screen = (width: 1440.0, height: 800.0)
  func opening(_ columns: Int, _ rows: Int) -> (columns: Int, rows: Int) {
    GridSize.opening((columns, rows), cellWidth: 8, cellHeight: 16, available: screen)
  }
  // It fits: used as it is.
  #expect(opening(120, 40) == (120, 40))
  #expect(opening(180, 50) == (180, 50))
  // Too wide, too tall, both: each dimension on its own.
  #expect(opening(300, 40) == (180, 40))
  #expect(opening(120, 90) == (120, 50))
  #expect(opening(300, 90) == (180, 50))
  // Never fewer than 20 by 4, whatever the screen or the record.
  #expect(
    GridSize.opening((300, 90), cellWidth: 100, cellHeight: 300, available: screen) == (20, 4))
  #expect(opening(3, 1) == (20, 4))
  // A fraction of a cell left over is not a cell.
  #expect(
    GridSize.opening((300, 90), cellWidth: 7.5, cellHeight: 15.5, available: (1444, 801))
      == (192, 51))
  // With no screen to go by, the record is used.
  #expect(GridSize.opening((300, 90), cellWidth: 8, cellHeight: 16, available: nil) == (300, 90))
}
