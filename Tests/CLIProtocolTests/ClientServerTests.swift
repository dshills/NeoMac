import Darwin
import Foundation
import Synchronization
import Testing

@testable import CLIProtocol

// SPEC.md CLI-3 to CLI-5, CLI-8, CLI-9, CLI-11, CLI-12: the tool's side run against the
// app's side, with a stand-in for the part of the app that makes windows.

/// A socket in a directory of its own, removed afterwards.
private final class Place: Sendable {
  let directory: String
  var socket: String { directory + "/cli.sock" }

  init() {
    // Short: a socket path has little room.
    directory = "/tmp/neomac-test-\(UUID().uuidString.prefix(8))"
  }

  deinit {
    try? FileManager.default.removeItem(atPath: directory)
  }
}

/// What a run of the tool printed and returned.
private struct Outcome {
  var status: Int32
  var output: [String]
  var errors: [String]
  var launches: Int
}

/// Runs the tool's logic, off the test's own thread because it blocks.
private func runTool(
  _ arguments: [String], socket: String, acceptTimeout: Duration = .seconds(5),
  cwd: String = "/work", environment: [String: String] = ["PATH": "/caller/bin"],
  launch: @escaping @Sendable () -> String? = { "the app is not to be launched in this test" }
) async -> Outcome {
  let output = Mutex<[String]>([])
  let errors = Mutex<[String]>([])
  let launches = Atomic<Int>(0)
  let client = CLIClient(
    socketPath: socket,
    launchApp: {
      launches.add(1, ordering: .relaxed)
      return launch()
    },
    appVersion: { "9.8.7" }, acceptTimeout: acceptTimeout, retryInterval: .milliseconds(20),
    standardOutput: { line in output.withLock { $0.append(line) } },
    standardError: { line in errors.withLock { $0.append(line) } })
  let status = await Task.detached {
    client.run(arguments: arguments, cwd: cwd, environment: environment)
  }.value
  return Outcome(
    status: status, output: output.withLock { $0 }, errors: errors.withLock { $0 },
    launches: launches.load(ordering: .relaxed))
}

/// The requests a server's handler was given.
private final class Received: Sendable {
  private let requests = Mutex<[CLIRequest]>([])
  func add(_ request: CLIRequest) { requests.withLock { $0.append(request) } }
  var all: [CLIRequest] { requests.withLock { $0 } }
}

private func server(
  at place: Place, received: Received = Received(),
  _ answer: @escaping @Sendable (CLIRequest, CLIConnection) -> Void
) throws -> CLIServer {
  let server = try CLIServer(path: place.socket) { request, connection in
    received.add(request)
    answer(request, connection)
  }
  server.start()
  return server
}

// MARK: - The tool against the app's side

@Test func anAcceptedRequestWithoutWaitExitsWithZero() async throws {
  let place = Place()
  let received = Received()
  let listening = try server(at: place, received: received) { _, connection in
    connection.send(.accepted)
    connection.close()
  }
  defer { listening.stop() }
  let outcome = await runTool(["notes.txt", "/abs/b", "--", "-R"], socket: place.socket)
  #expect(outcome.status == 0)
  #expect(outcome.errors.isEmpty)
  #expect(outcome.launches == 0)
  // What the app was asked: the caller's directory and environment, and absolute paths.
  #expect(
    received.all == [
      CLIRequest(
        action: .open, wait: false, cwd: "/work", env: ["PATH": "/caller/bin"],
        files: ["/work/notes.txt", "/abs/b"], nvimArguments: ["-R"])
    ])
}

@Test func withWaitTheToolExitsWithTheStatusTheWindowClosedWith() async throws {
  let place = Place()
  let listening = try server(at: place) { request, connection in
    #expect(request.wait)
    connection.send(.accepted)
    Thread.sleep(forTimeInterval: 0.15)
    connection.send(.closed(status: 3))
    connection.close()
  }
  defer { listening.stop() }
  let started = ContinuousClock.now
  let outcome = await runTool(["--wait", "file"], socket: place.socket)
  #expect(outcome.status == 3)
  #expect(ContinuousClock.now - started >= .milliseconds(140))

  // The wait has no time limit: it outlasts the limit on being accepted.
  let slow = Place()
  let patient = try server(at: slow) { _, connection in
    connection.send(.accepted)
    Thread.sleep(forTimeInterval: 0.6)
    connection.send(.closed(status: 139))
    connection.close()
  }
  defer { patient.stop() }
  let waited = await runTool(["-w"], socket: slow.socket, acceptTimeout: .milliseconds(300))
  #expect(waited.status == 139)
}

@Test func aConnectRequestCarriesTheAddress() async throws {
  let place = Place()
  let received = Received()
  let listening = try server(at: place, received: received) { _, connection in
    connection.send(.accepted)
    connection.close()
  }
  defer { listening.stop() }
  #expect(await runTool(["--server", "nvim.sock"], socket: place.socket).status == 0)
  #expect(await runTool(["--server=localhost:6666"], socket: place.socket).status == 0)
  #expect(received.all.map(\.server) == ["/work/nvim.sock", "localhost:6666"])
  #expect(received.all.allSatisfy { $0.action == .connect && !$0.wait && $0.files.isEmpty })
}

@Test func aRejectionIsPrintedAndExitsWith69() async throws {
  let place = Place()
  let listening = try server(at: place) { _, connection in
    connection.send(.rejected(protocolVersion: 1, message: "Neovim cannot be started"))
    connection.close()
  }
  defer { listening.stop() }
  let outcome = await runTool(["file"], socket: place.socket)
  #expect(outcome.status == 69)
  #expect(outcome.errors == ["neomac: NeoMac refused the request: Neovim cannot be started"])
}

@Test func aRejectionFromAnotherProtocolVersionNamesBothVersions() async throws {
  let place = Place()
  let listening = try server(at: place) { _, connection in
    connection.send(.rejected(protocolVersion: 2, message: "different versions"))
    connection.close()
  }
  defer { listening.stop() }
  let outcome = await runTool(["file"], socket: place.socket)
  #expect(outcome.status == 69)
  let message = try #require(outcome.errors.first)
  #expect(message.contains("different versions"))
  #expect(message.contains("protocol 1") && message.contains("protocol 2"))
}

@Test func theConnectionClosingBeforeAcceptedExitsWith69() async throws {
  let place = Place()
  let listening = try server(at: place) { _, connection in connection.close() }
  defer { listening.stop() }
  let outcome = await runTool(["file"], socket: place.socket)
  #expect(outcome.status == 69)
  #expect(outcome.errors == ["neomac: NeoMac closed the connection before accepting the request"])
}

@Test func theConnectionClosingWhileWaitingExitsWith69() async throws {
  let place = Place()
  let listening = try server(at: place) { _, connection in
    connection.send(.accepted)
    Thread.sleep(forTimeInterval: 0.05)
    connection.close()
  }
  defer { listening.stop() }
  let outcome = await runTool(["--wait", "file"], socket: place.socket)
  #expect(outcome.status == 69)
  #expect(outcome.errors == ["neomac: NeoMac went away before the window closed"])
  // Without --wait the same server is a success: accepted is all that was wanted.
  #expect(await runTool(["file"], socket: place.socket).status == 0)
}

@Test(arguments: ["nonsense", "{\"type\":\"maybe\"}", "{\"type\":\"closed\",\"status\":\"x\"}"])
func aReplyTheToolCannotReadExitsWith69(reply: String) async throws {
  let place = Place()
  let listening = try server(at: place) { _, connection in
    connection.sendFrame(Data(reply.utf8))
    connection.close()
  }
  defer { listening.stop() }
  let outcome = await runTool(["file"], socket: place.socket)
  #expect(outcome.status == 69)
  #expect(outcome.errors == ["neomac: NeoMac sent a reply this tool does not understand"])
}

@Test func anUnreadableReplyWhileWaitingExitsWith69() async throws {
  let place = Place()
  let listening = try server(at: place) { _, connection in
    connection.send(.accepted)
    connection.sendFrame(Data("{\"type\":\"accepted\"".utf8))
    connection.close()
  }
  defer { listening.stop() }
  #expect(await runTool(["-w"], socket: place.socket).status == 69)
}

@Test func anAppThatNeverAnswersIsGivenUpOnAtTheDeadline() async throws {
  let place = Place()
  let kept = Mutex<[CLIConnection]>([])
  let listening = try server(at: place) { _, connection in
    kept.withLock { $0.append(connection) }  // held open, never answered
  }
  defer { listening.stop() }
  let started = ContinuousClock.now
  let outcome = await runTool(["file"], socket: place.socket, acceptTimeout: .milliseconds(400))
  let elapsed = ContinuousClock.now - started
  #expect(outcome.status == 69)
  #expect(outcome.errors == ["neomac: NeoMac did not accept the request within 0.4 seconds"])
  #expect(elapsed >= .milliseconds(380) && elapsed < .seconds(3))
  kept.withLock { held in for connection in held { connection.close() } }
}

@Test func whenTheAppIsNotRunningItIsLaunchedOnceAndThenReached() async throws {
  let place = Place()
  let started = Mutex<CLIServer?>(nil)
  let outcome = await runTool(
    ["file"], socket: place.socket,
    launch: {
      // The app takes a moment to come up and open its socket.
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
        let server = try? CLIServer(path: place.socket) { _, connection in
          connection.send(.accepted)
          connection.close()
        }
        server?.start()
        started.withLock { $0 = server }
      }
      return nil
    })
  #expect(outcome.status == 0)
  #expect(outcome.launches == 1)
  started.withLock { $0?.stop() }
}

@Test func anAppThatCannotBeLaunchedOrNeverComesUpExitsWith69() async {
  let place = Place()
  let failed = await runTool(["file"], socket: place.socket, launch: { "NeoMac.app was not found" })
  #expect(failed.status == 69)
  #expect(failed.errors == ["neomac: NeoMac.app was not found"])
  #expect(failed.launches == 1)

  let started = ContinuousClock.now
  let absent = await runTool(
    ["file"], socket: place.socket, acceptTimeout: .milliseconds(300), launch: { nil })
  #expect(absent.status == 69)
  #expect(absent.errors == ["neomac: NeoMac did not accept the request within 0.3 seconds"])
  #expect(ContinuousClock.now - started >= .milliseconds(280))
}

@Test func helpVersionAndUsageErrorsNeverTouchTheApp() async {
  let place = Place()
  let help = await runTool(["--help"], socket: place.socket)
  #expect(help.status == 0 && help.errors.isEmpty && help.launches == 0)
  #expect(help.output.first?.hasPrefix(CLICommand.synopsis) == true)

  let version = await runTool(["-V"], socket: place.socket)
  #expect(version.status == 0 && version.launches == 0)
  #expect(version.output == ["NeoMac 9.8.7"])

  let usage = await runTool(["--server", "/tmp/s", "file"], socket: place.socket)
  #expect(usage.status == 64 && usage.output.isEmpty && usage.launches == 0)
  #expect(
    usage.errors
      == ["neomac: --server cannot be combined with files", CLICommand.synopsis])
}

// MARK: - The app's side against anything that connects

/// Connects, writes `bytes`, optionally closes, and returns the reply frame if one comes.
private func exchange(_ bytes: Data, with socket: String, thenClose: Bool = false) throws
  -> CLIReply?
{
  let descriptor = try CLISocket.connect(path: socket)
  defer { close(descriptor) }
  #expect(bytes.isEmpty || CLISocket.write(bytes, to: descriptor))
  if thenClose {
    shutdown(descriptor, SHUT_WR)
  }
  var reader = CLIFrameReader()
  let deadline = ContinuousClock.now + .seconds(3)
  while true {
    if let payload = try reader.next() { return CLIReply.decode(payload) }
    switch CLISocket.read(from: descriptor, deadline: deadline) {
    case .data(let data): reader.feed(data)
    case .end, .timedOut: return nil
    }
  }
}

@Test func theSocketIsCreatedPrivateReplacingWhatWasThere() throws {
  let place = Place()
  // A stale file where the socket goes.
  try FileManager.default.createDirectory(
    atPath: place.directory, withIntermediateDirectories: true)
  #expect(FileManager.default.createFile(atPath: place.socket, contents: Data("stale".utf8)))
  let listening = try CLIServer(path: place.socket) { _, connection in connection.close() }
  var information = stat()
  #expect(stat(place.socket, &information) == 0)
  #expect(information.st_mode & S_IFMT == S_IFSOCK)
  #expect(information.st_mode & 0o777 == 0o600)
  listening.stop()
  #expect(!FileManager.default.fileExists(atPath: place.socket))

  let nested = Place()
  let deep = nested.directory + "/a/b/cli.sock"
  let other = try CLIServer(path: deep) { _, connection in connection.close() }
  #expect(FileManager.default.fileExists(atPath: deep))
  other.stop()
}

@Test func aSocketThatCannotBeCreatedIsReportedWithTheSystemsText() {
  #expect(throws: CLISocket.Failure.self) {
    _ = try CLIServer(path: "/dev/null/neomac/cli.sock") { _, _ in }
  }
  let long = "/tmp/" + String(repeating: "x", count: 200) + "/cli.sock"
  do {
    _ = try CLIServer(path: long) { _, _ in }
    Issue.record("a path this long cannot be a socket")
  } catch let failure as CLISocket.Failure {
    #expect(failure.message == "File name too long")
  } catch {
    Issue.record("unexpected error \(error)")
  }
}

@Test func aRequestThatIsNotValidIsRejectedWithTheReasonAndNoWindow() throws {
  let place = Place()
  let received = Received()
  let listening = try server(at: place, received: received) { _, connection in
    connection.send(.accepted)
    connection.close()
  }
  defer { listening.stop() }

  func rejection(_ payload: Data) throws -> String? {
    guard case .rejected(let version, let message)? = try exchange(payload, with: place.socket)
    else { return nil }
    #expect(version == cliProtocolVersion)
    return message
  }
  #expect(
    try rejection(CLIFrame.encode(Data("not json".utf8))) == "the request is not a JSON object")
  #expect(
    try rejection(CLIFrame.encode(Data("{\"protocol\":1}".utf8)))?.contains("\"action\"") == true)
  let other = try #require(try rejection(CLIFrame.encode(Data("{\"protocol\":2}".utf8))))
  #expect(other.contains("protocol 2") && other.contains("protocol 1"))
  var relative = CLIRequest(action: .open, cwd: "/work")
  relative.files = ["relative.txt"]
  #expect(
    try rejection(CLIFrame.encode(relative.encoded()))
      == "the file path \"relative.txt\" is not absolute")
  // A frame announcing more than the limit is refused without reading it.
  #expect(
    try rejection(Data([1, 0, 0, 1]))?.contains("longer than 16777216 bytes") == true)
  #expect(received.all.isEmpty)

  // A valid one still gets through afterwards.
  let valid = CLIRequest(action: .open, cwd: "/work", files: ["/work/a"])
  #expect(try exchange(CLIFrame.encode(valid.encoded()), with: place.socket) == .accepted)
  #expect(received.all == [valid])
}

@Test func aConnectionThatClosesBeforeAWholeRequestIsDiscarded() async throws {
  let place = Place()
  let received = Received()
  let listening = try server(at: place, received: received) { _, connection in
    connection.send(.accepted)
    connection.close()
  }
  defer { listening.stop() }
  let whole = CLIFrame.encode(CLIRequest(action: .open, cwd: "/work").encoded())
  // Nothing at all, half a length, and half a payload.
  for prefix in [0, 2, whole.count - 3] {
    #expect(try exchange(whole.prefix(prefix), with: place.socket, thenClose: true) == nil)
  }
  try await Task.sleep(for: .milliseconds(100))
  #expect(received.all.isEmpty)
  // The server is none the worse for it.
  #expect(try exchange(whole, with: place.socket) == .accepted)
}

@Test func aToolThatGoesAwayAfterBeingAcceptedChangesNothingForTheApp() async throws {
  // CLI-12: the reply for the window closing is written to nobody, and that is all.
  let place = Place()
  let sentClosed = Atomic<Int>(0)
  let listening = try server(at: place) { request, connection in
    connection.send(.accepted)
    guard request.wait else {
      connection.close()
      return
    }
    // The window closes some time after the tool has gone.
    Thread.sleep(forTimeInterval: 0.2)
    connection.send(.closed(status: 3))
    connection.send(.closed(status: 3))
    connection.close()
    sentClosed.add(1, ordering: .relaxed)
  }
  defer { listening.stop() }

  let waiting = CLIFrame.encode(CLIRequest(action: .open, wait: true, cwd: "/work").encoded())
  // `exchange` closes its end as soon as it has read the first reply.
  #expect(try exchange(waiting, with: place.socket) == .accepted)
  for _ in 0..<200 where sentClosed.load(ordering: .relaxed) == 0 {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(sentClosed.load(ordering: .relaxed) == 1)

  // The app's side is none the worse for it.
  let plain = CLIFrame.encode(CLIRequest(action: .open, cwd: "/work").encoded())
  #expect(try exchange(plain, with: place.socket) == .accepted)
}

// MARK: - The built tool itself

/// The `neomac` executable the package builds. It is in the build's products directory,
/// which is found from where this test code itself was loaded from.
private func builtTool() throws -> URL {
  var information = Dl_info()
  try #require(dladdr(#dsohandle, &information) != 0, "the test bundle cannot be located")
  var directory = URL(fileURLWithPath: String(cString: information.dli_fname))
  // Up from the test bundle's executable to the directory that holds the bundle.
  while directory.path != "/" {
    let isBundle = directory.pathExtension == "xctest"
    directory.deleteLastPathComponent()
    if isBundle { break }
  }
  let tool = directory.appendingPathComponent("neomac")
  try #require(
    FileManager.default.isExecutableFile(atPath: tool.path), "no neomac tool at \(tool.path)")
  return tool
}

private func runBuiltTool(
  _ arguments: [String], socket: String, directory: String? = nil
) async throws -> (status: Int32, output: String, errors: String) {
  let process = Process()
  process.executableURL = try builtTool()
  process.arguments = arguments
  var environment = ProcessInfo.processInfo.environment
  environment["NEOMAC_CLI_SOCKET"] = socket
  environment["NEOMAC_TEST_MARK"] = "from the caller"
  process.environment = environment
  if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
  let output = Pipe()
  let errors = Pipe()
  process.standardOutput = output
  process.standardError = errors
  process.standardInput = FileHandle.nullDevice
  try process.run()
  return await Task.detached {
    let printed = output.fileHandleForReading.readDataToEndOfFile()
    let complained = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (
      process.terminationStatus, String(decoding: printed, as: UTF8.self),
      String(decoding: complained, as: UTF8.self)
    )
  }.value
}

@Test func theBuiltToolSendsItsDirectoryEnvironmentAndFilesAndExitsWithTheWindowsStatus()
  async throws
{
  let place = Place()
  let received = Received()
  let listening = try server(at: place, received: received) { _, connection in
    connection.send(.accepted)
    connection.send(.closed(status: 7))
    connection.close()
  }
  defer { listening.stop() }
  try FileManager.default.createDirectory(
    atPath: place.directory, withIntermediateDirectories: true)
  // The directory as the system names it: /tmp is a link.
  let resolved = try #require(realpath(place.directory, nil))
  defer { free(resolved) }
  let directory = String(cString: resolved)
  let result = try await runBuiltTool(
    ["--wait", "notes.txt", "--", "-u", "NONE"], socket: place.socket, directory: directory)
  #expect(result.status == 7)
  #expect(result.errors.isEmpty)
  let request = try #require(received.all.first)
  #expect(request.action == .open && request.wait)
  #expect(request.cwd == directory)
  #expect(request.files == [directory + "/notes.txt"])
  #expect(request.nvimArguments == ["-u", "NONE"])
  #expect(request.env["NEOMAC_TEST_MARK"] == "from the caller")
}

@Test func theBuiltToolPrintsHelpAndVersionAndRefusesBadUsage() async throws {
  let place = Place()
  let help = try await runBuiltTool(["--help"], socket: place.socket)
  #expect(help.status == 0)
  #expect(help.output.hasPrefix(CLICommand.synopsis))
  let version = try await runBuiltTool(["--version"], socket: place.socket)
  #expect(version.status == 0)
  #expect(version.output.hasPrefix("NeoMac "))
  let usage = try await runBuiltTool(["--wait", "--server", "/tmp/s"], socket: place.socket)
  #expect(usage.status == 64)
  #expect(usage.errors.contains("--server cannot be combined with --wait"))
  #expect(usage.output.isEmpty)
}

@Test func theBuiltToolOutsideTheAppCannotLaunchItAndSaysSo() async throws {
  // Nothing listens, and this copy of the tool is not inside NeoMac.app.
  let place = Place()
  let result = try await runBuiltTool(["file"], socket: place.socket)
  #expect(result.status == 69)
  #expect(result.errors.contains("not inside NeoMac.app"))
}

@Test(.timeLimit(.minutes(1)))
func theBuiltToolGivesUpOnASilentAppAfterTenSeconds() async throws {
  let place = Place()
  let kept = Mutex<[CLIConnection]>([])
  let listening = try server(at: place) { _, connection in
    kept.withLock { $0.append(connection) }
  }
  defer { listening.stop() }
  let started = ContinuousClock.now
  let result = try await runBuiltTool(["file"], socket: place.socket)
  let elapsed = ContinuousClock.now - started
  #expect(result.status == 69)
  #expect(result.errors.contains("did not accept the request within 10 seconds"))
  #expect(elapsed >= .seconds(9) && elapsed < .seconds(20))
  kept.withLock { held in for connection in held { connection.close() } }
}
