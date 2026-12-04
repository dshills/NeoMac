import CLIProtocol
import Darwin
import Foundation
import Synchronization
import Testing

@testable import NeoMacCore

// SPEC.md ENV-1 to ENV-4.

/// A directory of stand-in shells: scripts that play the login shell's part.
private final class StubShells {
  let directory: String

  init() throws {
    directory = NSTemporaryDirectory() + "neomac-test-shells-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(atPath: directory)
  }

  /// Writes an executable script and returns its path.
  func shell(_ name: String, _ body: String) throws -> String {
    let path = directory + "/" + name
    try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
  }

  func path(_ name: String) -> String { directory + "/" + name }

  func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
}

/// The app's own environment in these tests. The stand-in shells find `sleep` and `touch`
/// through its PATH.
private let own = ["PATH": "/usr/bin:/bin", "OWN": "yes"]

@Test func theOutputOfEnvIsParsedIntoNamesAndValues() {
  let output = Data(
    "PATH=/a:/b\0EMPTY=\0WITH_EQUALS=a=b=c\0MULTI=line one\nline two\0_x9=ok\0".utf8)
  #expect(
    LoginEnvironment.parse(output) == [
      "PATH": "/a:/b", "EMPTY": "", "WITH_EQUALS": "a=b=c", "MULTI": "line one\nline two",
      "_x9": "ok",
    ])
  #expect(LoginEnvironment.parse(Data()) == [:])
}

@Test func ofTwoRecordsWithOneNameTheLaterIsUsed() {
  // ENV-2. `env` prints each name once; a startup file that prints records of its own
  // ahead of it is how a name comes twice, and what `env` says is the later one.
  let output = Data("PATH=/printed/by/a/startup/file\0EDITOR=vi\0PATH=/real\0EDITOR=\0".utf8)
  #expect(LoginEnvironment.parse(output) == ["PATH": "/real", "EDITOR": ""])
  // A record that is ignored does not count as the later one.
  let ignored = Data("PATH=/real\0PATH\0=x\0".utf8)
  #expect(LoginEnvironment.parse(ignored) == ["PATH": "/real"])
}

@Test func recordsWhoseNameIsNotAnIdentifierAreIgnored() {
  let output = Data(
    "9LIVES=no\0BASH_FUNC_x%%=() { :; }\0has space=no\0=novalue\0NOEQUALS\0é=no\0GOOD=yes\0a-b=no\0"
      .utf8)
  #expect(LoginEnvironment.parse(output) == ["GOOD": "yes"])
}

@Test func theShellIsRunAsALoginInteractiveShellPrintingItsEnvironment() async throws {
  let stubs = try StubShells()
  let shell = try stubs.shell(
    "args",
    """
    printf '%s\\n' "$@" > "\(stubs.path("arguments"))"
    printf 'PATH=/stub/bin\\0FROM_SHELL=1\\0'
    """)
  let capture = await LoginEnvironment.capture(shell: shell, processEnvironment: own)
  #expect(capture == .init(environment: ["PATH": "/stub/bin", "FROM_SHELL": "1"], succeeded: true))
  #expect(
    try String(contentsOfFile: stubs.path("arguments"), encoding: .utf8)
      == "-l\n-i\n-c\n/usr/bin/env -0\n")
}

@Test func aRealShellGivesItsEnvironment() async {
  // /bin/sh with a home directory that has no startup files in it.
  let home = NSTemporaryDirectory() + "neomac-test-home-\(UUID().uuidString)"
  try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: home) }
  let capture = await LoginEnvironment.capture(
    shell: "/bin/sh",
    processEnvironment: ["HOME": home, "PATH": "/usr/bin:/bin", "NEOMAC_TEST_MARK": "42"])
  #expect(capture.succeeded)
  #expect(capture.environment["NEOMAC_TEST_MARK"] == "42")
  #expect(capture.environment["PATH"]?.contains("/usr/bin") == true)
}

@Test func whatAStartupFilePrintsFirstIsIgnoredWithTheRecordItRunsInto() async throws {
  let stubs = try StubShells()
  let shell = try stubs.shell(
    "banner", "echo 'Welcome back!'; printf 'FIRST=lost\\0PATH=/stub/bin\\0LAST=kept\\0'")
  let capture = await LoginEnvironment.capture(shell: shell, processEnvironment: own)
  #expect(capture.succeeded)
  #expect(capture.environment == ["PATH": "/stub/bin", "LAST": "kept"])
}

@Test func aShellThatFailsLeavesTheAppsOwnEnvironment() async throws {
  let stubs = try StubShells()
  let failing = try stubs.shell("fails", "printf 'PATH=/stub/bin\\0'; exit 1")
  #expect(
    await LoginEnvironment.capture(shell: failing, processEnvironment: own)
      == .init(environment: own, succeeded: false))
  // No PATH among what it printed is a failure too.
  let pathless = try stubs.shell("pathless", "printf 'HOME=/somewhere\\0'")
  #expect(
    await LoginEnvironment.capture(shell: pathless, processEnvironment: own)
      == .init(environment: own, succeeded: false))
  // So is a shell killed by a signal, and one that is not there.
  let killed = try stubs.shell("killed", "printf 'PATH=/stub/bin\\0'; kill -TERM $$")
  #expect(await LoginEnvironment.capture(shell: killed, processEnvironment: own).succeeded == false)
  #expect(
    await LoginEnvironment.capture(shell: stubs.path("missing"), processEnvironment: own)
      == .init(environment: own, succeeded: false))
}

@Test func aShellThatTakesTooLongIsKilledAndTheAppsOwnEnvironmentUsed() async throws {
  let stubs = try StubShells()
  let shell = try stubs.shell(
    "slow",
    """
    echo $$ > "\(stubs.path("pid"))"
    printf 'PATH=/stub/bin\\0'
    sleep 10
    """)
  let started = ContinuousClock.now
  let capture = await LoginEnvironment.capture(
    shell: shell, timeout: .milliseconds(400), processEnvironment: own)
  let elapsed = ContinuousClock.now - started
  #expect(capture == .init(environment: own, succeeded: false))
  #expect(elapsed >= .milliseconds(350) && elapsed < .seconds(5))
  // The shell is gone, not left to finish its ten seconds.
  let pid = try #require(
    pid_t(
      try String(contentsOfFile: stubs.path("pid"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)))
  var gone = false
  for _ in 0..<200 where !gone {
    gone = kill(pid, 0) != 0
    if !gone { try await Task.sleep(for: .milliseconds(10)) }
  }
  #expect(gone)
}

@Test func theShellCannotReadFromTheAppOrATerminal() async throws {
  let stubs = try StubShells()
  // A startup file that asks a question gets end-of-file, not an answer.
  let shell = try stubs.shell(
    "asks", "if read answer; then printf 'PATH=/answered\\0'; else printf 'PATH=/eof\\0'; fi")
  let capture = await LoginEnvironment.capture(shell: shell, processEnvironment: own)
  #expect(capture.environment["PATH"] == "/eof")
}

@Test func somethingTheShellLeavesRunningDoesNotHoldTheCaptureUp() async throws {
  let stubs = try StubShells()
  let shell = try stubs.shell("daemon", "printf 'PATH=/stub/bin\\0'; sleep 5 &")
  let started = ContinuousClock.now
  let capture = await LoginEnvironment.capture(shell: shell, processEnvironment: own)
  #expect(capture.succeeded)
  #expect(ContinuousClock.now - started < .seconds(3))
}

// MARK: - The capture as a value worked out once

@Test func theCaptureRunsOnceHoweverManyAskForIt() async {
  let runs = Atomic<Int>(0)
  let source = LoginEnvironmentSource {
    runs.add(1, ordering: .relaxed)
    try? await Task.sleep(for: .milliseconds(50))
    return .init(environment: ["PATH": "/login"], succeeded: true)
  }
  #expect(!source.hasStarted)
  source.start()
  source.start()
  #expect(source.hasStarted)
  async let first = source.capture()
  async let second = source.environment(for: .app)
  let results = await (first, second)
  #expect(results.0.environment == ["PATH": "/login"])
  #expect(results.1 == ["PATH": "/login"])
  #expect(runs.load(ordering: .relaxed) == 1)
  // It succeeded: no warning is due.
  #expect(source.takeWarning() == false)
}

@Test func aFailedCaptureGivesOneWarning() async {
  let source = LoginEnvironmentSource { .init(environment: ["PATH": "/own"], succeeded: false) }
  // Nothing has asked for the environment yet, so nothing has failed.
  #expect(source.takeWarning() == false)
  #expect(await source.environment(for: .app) == ["PATH": "/own"])
  #expect(source.takeWarning())
  #expect(source.takeWarning() == false)
  #expect(LoginEnvironmentSource.warningText.contains("login shell"))
}

// ENV-3: which window shows the warning.

@Test func theWarningIsForAWindowThatUsedTheAppsEnvironmentAndNeverForOneFromTheTool() async {
  let source = LoginEnvironmentSource { .init(environment: ["PATH": "/own"], succeeded: false) }
  let tool = LoginEnvironmentSource.Origin.commandLine(environment: ["PATH": "/caller"])
  // A window from the tool is open first. Nothing has been captured, and nothing is due.
  #expect(await source.environment(for: tool) == ["PATH": "/caller"])
  #expect(source.takeWarning(forWindowFrom: tool) == false)
  #expect(!source.hasStarted)

  // The capture fails for a later window from the app. A window from the tool that
  // attaches after that is still not the one to say so; the app's window is.
  #expect(await source.environment(for: .app) == ["PATH": "/own"])
  #expect(source.takeWarning(forWindowFrom: tool) == false)
  #expect(source.takeWarning(forWindowFrom: .app))
  #expect(source.takeWarning(forWindowFrom: .app) == false)
}

@Test func theWarningWaitsForAWindowToAskAndIsNotDueWhileTheCaptureRuns() async {
  let gate = AsyncStream<Void>.makeStream()
  let source = LoginEnvironmentSource {
    for await _ in gate.stream { break }
    return .init(environment: ["PATH": "/own"], succeeded: false)
  }
  // The capture is running: nothing has failed yet, and asking does not wait for it.
  source.start()
  #expect(source.takeWarning(forWindowFrom: .app) == false)
  gate.continuation.yield()
  // A window from the app has the capture's result before its server starts. If that
  // window never attaches it never asks, and the warning is still there for the next.
  _ = await source.environment(for: .app)
  _ = await source.environment(for: .app)
  #expect(source.takeWarning(forWindowFrom: .app))
  #expect(source.takeWarning(forWindowFrom: .app) == false)
}

/// ENV-4: a launch by the command-line tool, with every window from the tool, never runs
/// the login shell.
@Test func windowsFromTheCommandLineToolNeverRunTheLoginShell() async throws {
  let stubs = try StubShells()
  let shell = try stubs.shell(
    "marks", "touch \"\(stubs.path("ran"))\"; printf 'PATH=/login/bin\\0'")
  let source = LoginEnvironmentSource {
    await LoginEnvironment.capture(shell: shell, processEnvironment: own)
  }

  // What the app does at launch.
  let arguments = ["/Applications/NeoMac.app/Contents/MacOS/NeoMac", "--launched-by-cli"]
  if !LaunchArguments.isLaunchedByCLI(arguments) { source.start() }

  // Two windows from the tool, each with the tool's environment.
  #expect(
    await source.environment(for: .commandLine(environment: ["PATH": "/caller/one"]))
      == ["PATH": "/caller/one"])
  #expect(
    await source.environment(for: .commandLine(environment: ["PATH": "/caller/two"]))
      == ["PATH": "/caller/two"])
  try await Task.sleep(for: .milliseconds(200))
  #expect(!source.hasStarted)
  #expect(!stubs.exists("ran"))
  #expect(source.takeWarning() == false)

  // The first window that is not from the tool does run it.
  #expect(await source.environment(for: .app) == ["PATH": "/login/bin"])
  #expect(stubs.exists("ran"))
}

@Test func theLaunchArgumentIsRecognisedOnlyAsAnArgument() {
  #expect(LaunchArguments.isLaunchedByCLI(["NeoMac", "--launched-by-cli"]))
  #expect(LaunchArguments.isLaunchedByCLI(["NeoMac", "-x", "--launched-by-cli"]))
  #expect(!LaunchArguments.isLaunchedByCLI(["NeoMac"]))
  #expect(!LaunchArguments.isLaunchedByCLI(["--launched-by-cli"]))
  #expect(!LaunchArguments.isLaunchedByCLI([]))
  #expect(LoginEnvironment.loginShell.hasPrefix("/"))
}
