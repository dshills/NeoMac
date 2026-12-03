import Darwin
import Foundation
import Synchronization

/// The environment of the user's login shell, which a server started from the Dock or
/// Finder is given in place of the sparse one such an app has (SPEC.md ENV-1 to ENV-3).
public enum LoginEnvironment {
  /// What a capture produced.
  public struct Capture: Sendable, Equatable {
    /// The environment to use: the shell's, or the app's own when the capture failed.
    public var environment: [String: String]
    /// False when the shell failed, took too long, or printed no `PATH` (ENV-3).
    public var succeeded: Bool

    public init(environment: [String: String], succeeded: Bool) {
      self.environment = environment
      self.succeeded = succeeded
    }
  }

  /// The login shell in the user's account record, or `/bin/zsh` when it has none.
  public static var loginShell: String {
    guard let record = getpwuid(getuid()), let shell = record.pointee.pw_shell else {
      return "/bin/zsh"
    }
    let path = String(cString: shell)
    return path.isEmpty ? "/bin/zsh" : path
  }

  /// Parses the output of `env -0`: `NAME=value` records separated by NUL. A record
  /// whose name is not `[A-Za-z_][A-Za-z0-9_]*`, or that has no `=`, is ignored; so is
  /// whatever a startup file printed before the first record, along with that record.
  public static func parse(_ output: Data) -> [String: String] {
    var environment: [String: String] = [:]
    for record in output.split(separator: 0, omittingEmptySubsequences: true) {
      guard let equals = record.firstIndex(of: UInt8(ascii: "=")) else { continue }
      let name = record[record.startIndex..<equals]
      guard isName(name) else { continue }
      let value = record[record.index(after: equals)...]
      environment[String(decoding: name, as: UTF8.self)] = String(decoding: value, as: UTF8.self)
    }
    return environment
  }

  private static func isName(_ bytes: Data.SubSequence) -> Bool {
    guard let first = bytes.first else { return false }
    func isLetter(_ byte: UInt8) -> Bool {
      (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
        || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || byte == UInt8(ascii: "_")
    }
    func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }
    return isLetter(first) && bytes.dropFirst().allSatisfy { isLetter($0) || isDigit($0) }
  }

  /// Runs `<shell> -l -i -c '/usr/bin/env -0'` and reads the environment it prints.
  ///
  /// The shell gets `/dev/null` as standard input and a session of its own, so a startup
  /// file that asks something gets no answer and cannot reach a terminal. After
  /// `timeout` the shell and anything it started are killed.
  ///
  /// - Parameter processEnvironment: the app's own environment: what the shell is
  ///   started with, and what is used when the capture fails.
  public static func capture(
    shell: String = loginShell, timeout: Duration = .seconds(5),
    processEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) async -> Capture {
    let failure = Capture(environment: processEnvironment, succeeded: false)
    guard let run = ShellRun(shell: shell, environment: processEnvironment) else {
      return failure
    }
    let status = await run.waitForExit(timeout: timeout)
    guard let status else {
      run.kill()
      return failure
    }
    let output = await run.output()
    let exitedCleanly = (status & 0x7F) == 0 && ((status >> 8) & 0xFF) == 0
    let environment = parse(output)
    guard exitedCleanly, environment["PATH"] != nil else { return failure }
    return Capture(environment: environment, succeeded: true)
  }
}

/// One run of the shell: the process, and the threads that collect its output and its
/// exit status.
private final class ShellRun: Sendable {
  private struct State {
    var output = Data()
    var outputEnded = false
    var status: Int32?
    var exitWaiters: [CheckedContinuation<Int32?, Never>] = []
    var outputWaiters: [CheckedContinuation<Void, Never>] = []
  }

  private let pid: pid_t
  private let state = Mutex(State())

  init?(shell: String, environment: [String: String]) {
    var pipeEnds: [Int32] = [0, 0]
    guard pipe(&pipeEnds) == 0 else { return nil }
    let readEnd = pipeEnds[0]
    let writeEnd = pipeEnds[1]

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, writeEnd, STDOUT_FILENO)
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Its own session: no controlling terminal, and one process group to kill. Every
    // descriptor but the three above is closed in the child.
    // Signals are as a shell started at login would find them: none ignored or blocked,
    // whatever the app has done with its own.
    var defaults = sigset_t()
    sigfillset(&defaults)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    var unblocked = sigset_t()
    sigemptyset(&unblocked)
    posix_spawnattr_setsigmask(&attributes, &unblocked)
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
          | POSIX_SPAWN_SETSIGMASK))

    let arguments = [shell, "-l", "-i", "-c", "/usr/bin/env -0"]
    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
    argv.append(nil)
    var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
    envp.append(nil)
    defer {
      for pointer in argv { free(pointer) }
      for pointer in envp { free(pointer) }
    }

    var child: pid_t = 0
    let result = posix_spawn(&child, shell, &actions, &attributes, argv, envp)
    close(writeEnd)
    guard result == 0 else {
      close(readEnd)
      return nil
    }
    pid = child
    let childPID = child

    let reader = Thread { [self] in
      var buffer = [UInt8](repeating: 0, count: 65536)
      while true {
        let count = read(readEnd, &buffer, buffer.count)
        if count > 0 {
          state.withLock { $0.output.append(contentsOf: buffer[0..<count]) }
        } else if count == 0 || errno != EINTR {
          break
        }
      }
      close(readEnd)
      let waiters = state.withLock { state in
        state.outputEnded = true
        defer { state.outputWaiters = [] }
        return state.outputWaiters
      }
      for waiter in waiters { waiter.resume() }
    }
    reader.name = "NeoMac login shell output"
    reader.start()

    let waiter = Thread { [self] in
      var status: Int32 = 0
      while waitpid(childPID, &status, 0) < 0 && errno == EINTR {}
      let waiters = state.withLock { state in
        state.status = status
        defer { state.exitWaiters = [] }
        return state.exitWaiters
      }
      for waiter in waiters { waiter.resume(returning: status) }
    }
    waiter.name = "NeoMac login shell exit"
    waiter.start()
  }

  /// The shell's wait status, or nil if it has not exited within `timeout`.
  func waitForExit(timeout: Duration) async -> Int32? {
    let timer = Task { [self] in
      do {
        try await Task.sleep(for: timeout)
      } catch {
        return
      }
      let waiters = state.withLock { state in
        defer { state.exitWaiters = [] }
        return state.exitWaiters
      }
      for waiter in waiters { waiter.resume(returning: nil) }
    }
    defer { timer.cancel() }
    return await withCheckedContinuation { continuation in
      let known: Int32? = state.withLock { state in
        if let status = state.status { return status }
        state.exitWaiters.append(continuation)
        return nil
      }
      if let known { continuation.resume(returning: known) }
    }
  }

  /// What the shell wrote. The shell has exited, so its output normally ends at once;
  /// something it left running with the pipe open is not waited for beyond a moment.
  func output() async -> Data {
    let timer = Task { [self] in
      try? await Task.sleep(for: .milliseconds(200))
      let waiters = state.withLock { state in
        defer { state.outputWaiters = [] }
        return state.outputWaiters
      }
      for waiter in waiters { waiter.resume() }
    }
    defer { timer.cancel() }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ended = state.withLock { state in
        if state.outputEnded { return true }
        state.outputWaiters.append(continuation)
        return false
      }
      if ended { continuation.resume() }
    }
    return state.withLock { $0.output }
  }

  /// Kills the shell and everything in its session's process group.
  func kill() {
    Darwin.kill(-pid, SIGKILL)
    Darwin.kill(pid, SIGKILL)
  }
}

/// The login environment as a value that is worked out at most once, and only when
/// something needs it (SPEC.md ENV-2, ENV-4).
///
/// The app starts it at launch unless the `neomac` tool launched the app; a window the
/// tool creates brings its own environment and never asks. So a session in which every
/// window comes from the tool never runs the shell.
public final class LoginEnvironmentSource: Sendable {
  public typealias Run = @Sendable () async -> LoginEnvironment.Capture

  private struct State {
    var task: Task<LoginEnvironment.Capture, Never>?
    /// What the capture gave, once it has finished.
    var result: LoginEnvironment.Capture?
    var warningGiven = false
  }

  private let run: Run
  private let state = Mutex(State())

  /// - Parameter run: what performs the capture. Tests supply their own.
  public init(run: @escaping Run = { await LoginEnvironment.capture() }) {
    self.run = run
  }

  /// Whether the capture has been started.
  public var hasStarted: Bool { state.withLock { $0.task != nil } }

  /// Starts the capture if it has not been started. Returns at once.
  public func start() {
    _ = task()
  }

  /// The capture's result, starting it if need be and waiting for it. The wait is
  /// bounded by the capture's own time limit.
  public func capture() async -> LoginEnvironment.Capture {
    await task().value
  }

  private func task() -> Task<LoginEnvironment.Capture, Never> {
    state.withLock { state in
      if let task = state.task { return task }
      let run = run
      let task = Task {
        // Holds the source until the capture has finished, which its time limit bounds.
        let result = await run()
        self.record(result)
        return result
      }
      state.task = task
      return task
    }
  }

  private func record(_ result: LoginEnvironment.Capture) {
    state.withLock { $0.result = result }
  }

  /// Where a window comes from, which decides its server's environment (ENV-1).
  public enum Origin: Sendable {
    /// Created by the `neomac` tool, which passes its own environment along.
    case commandLine(environment: [String: String])
    /// Anything else: the Dock, Finder, a menu.
    case app
  }

  /// The environment for a new window's server.
  public func environment(for origin: Origin) async -> [String: String] {
    switch origin {
    case .commandLine(let environment): return environment
    case .app: return await capture().environment
    }
  }

  /// True once, when the capture has finished and failed: the window asking then shows a
  /// warning (ENV-3). False while the capture has not finished or was never started, when
  /// it succeeded, and every time after the first true.
  ///
  /// Only a window whose server was started with the app's own environment because the
  /// capture failed is told: one from the `neomac` tool brought its own environment, did
  /// not depend on the capture, and is never the one to show the warning, even when it
  /// is the first window to open.
  ///
  /// It does not wait. A window from the app has waited for the capture already, in
  /// `environment(for:)`, before its server was started; so a window that asks when its
  /// attach returns is answered then and there, and of two such windows the one whose
  /// attach returns first shows the warning.
  public func takeWarning(forWindowFrom origin: Origin = .app) -> Bool {
    if case .commandLine = origin { return false }
    return state.withLock { state in
      guard let result = state.result, !result.succeeded, !state.warningGiven else {
        return false
      }
      state.warningGiven = true
      return true
    }
  }

  /// The text of the ENV-3 warning.
  public static let warningText =
    "NeoMac could not load the environment of your login shell; "
    + "Neovim was started with the app's own environment."
}
