import Darwin
import Foundation

/// What the `neomac` tool does, apart from finding and launching the app, which it is
/// given as closures so this can be run in tests (SPEC.md CLI-3 to CLI-8, CLI-11).
public struct CLIClient: Sendable {
  public var socketPath: String
  /// Launches the app. Returns nil when that was started, or why it could not be.
  public var launchApp: @Sendable () -> String?
  /// The app's version, for `--version`.
  public var appVersion: @Sendable () -> String
  /// How long the app has to accept the request, from when the tool started (CLI-4).
  public var acceptTimeout: Duration
  public var retryInterval: Duration
  public var standardOutput: @Sendable (String) -> Void
  public var standardError: @Sendable (String) -> Void

  public init(
    socketPath: String = CLISocket.defaultPath,
    launchApp: @escaping @Sendable () -> String?,
    appVersion: @escaping @Sendable () -> String,
    acceptTimeout: Duration = .seconds(10), retryInterval: Duration = .milliseconds(100),
    standardOutput: @escaping @Sendable (String) -> Void = { print($0) },
    standardError: @escaping @Sendable (String) -> Void = {
      FileHandle.standardError.write(Data(($0 + "\n").utf8))
    }
  ) {
    self.socketPath = socketPath
    self.launchApp = launchApp
    self.appVersion = appVersion
    self.acceptTimeout = acceptTimeout
    self.retryInterval = retryInterval
    self.standardOutput = standardOutput
    self.standardError = standardError
  }

  /// Runs the tool on what the process was started with, as bytes (CLI-10): an
  /// environment entry that is not valid UTF-8 is left out and named, and an argument
  /// or a working directory that is not stops the tool before it reaches the app.
  /// - Parameters:
  ///   - started: when the tool started; the accept deadline counts from here.
  /// - Returns: the exit status.
  public func run(input: CLIInput, started: ContinuousClock.Instant = .now) -> Int32 {
    let environment = CLIInput.environment(from: input.environment)
    return run(
      arguments: input.arguments.map(CLIInput.decoded), cwd: CLIInput.decoded(input.cwd),
      environment: environment.entries, leftOut: environment.leftOut,
      sameAsEarlier: environment.sameAsEarlier,
      unsendable: input.unsendable, started: started)
  }

  /// Runs the tool.
  /// - Parameters:
  ///   - arguments: the arguments after the program name.
  ///   - leftOut: the names of environment variables that are not valid UTF-8.
  ///   - sameAsEarlier: the names of those that an earlier one's name, the same text in
  ///     other bytes, keeps out of the request.
  ///   - unsendable: why no request can be made from what the tool was given, if so.
  ///   - started: when the tool started; the accept deadline counts from here.
  /// - Returns: the exit status.
  public func run(
    arguments: [String], cwd: String, environment: [String: String],
    leftOut: [String] = [], sameAsEarlier: [String] = [], unsendable: String? = nil,
    started: ContinuousClock.Instant = .now
  ) -> Int32 {
    let command = CLICommand.parse(arguments)
    switch command {
    case .help:
      standardOutput(CLICommand.helpText)
      return CLIExitStatus.success
    case .version:
      standardOutput("NeoMac \(appVersion())")
      return CLIExitStatus.success
    case .usageError(let message):
      standardError("neomac: \(message)")
      standardError(CLICommand.synopsis)
      return CLIExitStatus.usage
    case .open, .connect:
      break
    }
    // Help, the version and a usage error come first, whatever else is wrong (CLI-8).
    if let unsendable {
      standardError("neomac: \(unsendable)")
      return CLIExitStatus.usage
    }
    guard let request = CLIRequest.make(for: command, cwd: cwd, env: environment) else {
      return CLIExitStatus.usage
    }
    // Only a spawned server is given the environment, so only then is the loss told.
    if request.action == .open, !leftOut.isEmpty {
      standardError(
        "neomac: left out of Neovim's environment, not being valid UTF-8: "
          + leftOut.joined(separator: ", "))
    }
    if request.action == .open, !sameAsEarlier.isEmpty {
      standardError(
        "neomac: left out of Neovim's environment, an earlier variable having the same "
          + "name in other bytes: " + sameAsEarlier.joined(separator: ", "))
    }
    let deadline = started + acceptTimeout

    // Reach the app, launching it if it is not there (CLI-4).
    var descriptor = try? CLISocket.connect(path: socketPath)
    if descriptor == nil {
      if let problem = launchApp() {
        standardError("neomac: \(problem)")
        return CLIExitStatus.unavailable
      }
      while descriptor == nil, ContinuousClock.now < deadline {
        Thread.sleep(forTimeInterval: Self.seconds(retryInterval))
        descriptor = try? CLISocket.connect(path: socketPath)
      }
    }
    guard let descriptor else { return notAccepted() }
    defer { close(descriptor) }

    guard CLISocket.write(CLIFrame.encode(request.encoded()), to: descriptor) else {
      standardError("neomac: NeoMac closed the connection before accepting the request")
      return CLIExitStatus.unavailable
    }

    var reader = CLIFrameReader()
    // The first reply: accepted or rejected, within the deadline.
    switch nextReply(from: descriptor, reader: &reader, deadline: deadline) {
    case .reply(.accepted):
      break
    case .reply(.rejected(let version, let message)):
      if version != cliProtocolVersion {
        standardError(
          "neomac: NeoMac refused the request: \(message) "
            + "(this tool speaks protocol \(cliProtocolVersion), the app protocol \(version))")
      } else {
        standardError("neomac: NeoMac refused the request: \(message)")
      }
      return CLIExitStatus.unavailable
    case .reply(.closed):
      standardError("neomac: unexpected reply from NeoMac")
      return CLIExitStatus.unavailable
    case .unreadable:
      standardError("neomac: NeoMac sent a reply this tool does not understand")
      return CLIExitStatus.unavailable
    case .end:
      standardError("neomac: NeoMac closed the connection before accepting the request")
      return CLIExitStatus.unavailable
    case .timedOut:
      return notAccepted()
    }
    guard request.wait else { return CLIExitStatus.success }

    // Then, for --wait, the window closing: however long that takes (CLI-5).
    switch nextReply(from: descriptor, reader: &reader, deadline: nil) {
    case .reply(.closed(let status)):
      return status
    case .reply, .unreadable:
      standardError("neomac: NeoMac sent a reply this tool does not understand")
      return CLIExitStatus.unavailable
    case .end, .timedOut:
      standardError("neomac: NeoMac went away before the window closed")
      return CLIExitStatus.unavailable
    }
  }

  private func notAccepted() -> Int32 {
    let seconds = Self.seconds(acceptTimeout).formatted()
    standardError("neomac: NeoMac did not accept the request within \(seconds) seconds")
    return CLIExitStatus.unavailable
  }

  private enum Next {
    case reply(CLIReply)
    case unreadable
    case end
    case timedOut
  }

  private func nextReply(
    from descriptor: Int32, reader: inout CLIFrameReader, deadline: ContinuousClock.Instant?
  ) -> Next {
    while true {
      do {
        if let payload = try reader.next() {
          guard let reply = CLIReply.decode(payload) else { return .unreadable }
          return .reply(reply)
        }
      } catch {
        return .unreadable
      }
      switch CLISocket.read(from: descriptor, deadline: deadline) {
      case .data(let bytes): reader.feed(bytes)
      case .end: return reader.hasPartialFrame ? .unreadable : .end
      case .timedOut: return .timedOut
      }
    }
  }

  private static func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
  }
}
