import Darwin
import Foundation
import NvimTestSupport
import Testing

@testable import NvimRPC

// MARK: - Addresses (PROC-17)

@Test func aSocketPathIsMadeAbsoluteWithSymbolicLinksResolved() throws {
  let directory = NSTemporaryDirectory() + "neomac-test-\(UUID().uuidString)"
  try FileManager.default.createDirectory(
    atPath: directory + "/real", withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: directory) }
  try FileManager.default.createSymbolicLink(
    atPath: directory + "/link", withDestinationPath: directory + "/real")
  let real = URL(fileURLWithPath: directory + "/real").resolvingSymlinksInPath().path

  // The same socket through a link, through "..", and directly.
  let direct = ServerAddress.unix(path: directory + "/real/nvim.sock").normalized()
  #expect(direct == .unix(path: real + "/nvim.sock"))
  #expect(ServerAddress.unix(path: directory + "/link/nvim.sock").normalized() == direct)
  #expect(ServerAddress.unix(path: directory + "/real/../real/./nvim.sock").normalized() == direct)

  // A relative path is taken from the base given: the home directory for the app.
  #expect(
    ServerAddress.unix(path: "real/nvim.sock").normalized(relativeTo: directory) == direct)
  #expect(
    ServerAddress.unix(path: "sockets/nvim.sock").normalized()
      == ServerAddress.unix(path: NSHomeDirectory() + "/sockets/nvim.sock").normalized())
  #expect(
    ServerAddress.unix(path: "~/nvim.sock").normalized()
      == ServerAddress.unix(path: NSHomeDirectory() + "/nvim.sock").normalized())
  // A different socket in the same directory is a different address.
  #expect(ServerAddress.unix(path: directory + "/real/other.sock").normalized() != direct)
}

@Test func aHostIsComparedInLowerCase() {
  #expect(
    ServerAddress.tcp(host: "LocalHost", port: 6666).normalized()
      == ServerAddress.tcp(host: "localhost", port: 6666).normalized())
  #expect(
    ServerAddress.tcp(host: "localhost", port: 6666).normalized()
      != ServerAddress.tcp(host: "localhost", port: 6667).normalized())
  // The check is by address only: two names for one machine are two addresses.
  #expect(
    ServerAddress.tcp(host: "localhost", port: 6666).normalized()
      != ServerAddress.tcp(host: "127.0.0.1", port: 6666).normalized())
  #expect(ServerAddress.tcp(host: "example.com", port: 80).text == "example.com:80")
  #expect(ServerAddress.tcp(host: "::1", port: 80).text == "[::1]:80")
  #expect(ServerAddress.unix(path: "/tmp/x.sock").text == "/tmp/x.sock")
}

// MARK: - Ownership and how an attachment ends (PROC-11, PROC-12, CLI-5)

@Test func aSpawnedServerIsQuitOnCloseAndItsExitIsItsStatus() {
  let endpoint = Endpoint.spawned
  #expect(endpoint.owned)
  #expect(endpoint.closeAction == .quitServer)
  #expect(endpoint.address == nil)
  #expect(AttachmentEnd.childEnded(.exited(code: 0)).cliStatus == 0)
  #expect(AttachmentEnd.childEnded(.exited(code: 3)).cliStatus == 3)
  // Killed by a signal: 128 plus the signal number.
  #expect(AttachmentEnd.childEnded(.signaled(signal: SIGSEGV)).cliStatus == 139)
  #expect(AttachmentEnd.childEnded(.signaled(signal: SIGTERM)).cliStatus == 143)
  #expect(AttachmentEnd.failure.cliStatus == 70)
  #expect(AttachmentEnd.other.cliStatus == 0)
}

@Test func afterRestartTheReplacementIsStillOwnedButIsNotAChild() {
  let address = ServerAddress.unix(path: "/tmp/new.sock")
  let endpoint = Endpoint.spawned.afterRestart(to: address)
  // NeoMac's to quit, so closing asks it to quit...
  #expect(endpoint.owned)
  #expect(endpoint.closeAction == .quitServer)
  // ...but Neovim started it, so its exit status cannot be seen: status 0.
  #expect(endpoint.connection == .address(address))
  #expect(endpoint.address == address)
}

@Test func afterConnectTheServerIsNotOwned() {
  let address = ServerAddress.tcp(host: "localhost", port: 7777)
  let endpoint = Endpoint.spawned.afterConnect(to: address)
  #expect(!endpoint.owned)
  #expect(endpoint.closeAction == .detach)
  #expect(endpoint.address == address)
  // Even through a later restart it stays not owned.
  let later = endpoint.afterRestart(to: .unix(path: "/tmp/again.sock"))
  #expect(!later.owned)
  #expect(later.closeAction == .detach)
}

@Test func anExternalServerIsDetachedFromNotQuit() {
  let endpoint = Endpoint.external(.unix(path: "/tmp/ext.sock"))
  #expect(!endpoint.owned)
  #expect(endpoint.closeAction == .detach)
  // Restarting an external server does not make its replacement NeoMac's.
  #expect(endpoint.afterRestart(to: .unix(path: "/tmp/ext2.sock")).closeAction == .detach)
}

// MARK: - Connecting with a deadline

/// How many file descriptors this process has open.
private func openDescriptorCount() -> Int {
  (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
}

@Test func connectingReturnsATransportWhenTheServerIsThere() async throws {
  let path = "/tmp/neomac-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
  defer { unlink(path) }
  let listener = socket(AF_UNIX, SOCK_STREAM, 0)
  defer { close(listener) }
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
  let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  try #require(bound == 0 && listen(listener, 4) == 0)
  let transport = try await connect(to: .unix(path: path), timeout: .seconds(2))
  transport.close()
}

@Test func connectingToNothingFailsWithTheSystemError() async {
  await #expect(throws: POSIXFailure("connect", code: ENOENT)) {
    try await connect(to: .unix(path: "/tmp/neomac-test-no-such-socket"), timeout: .seconds(2))
  }
}

@Test func retryingKeepsTryingUntilTheServerAppears() async throws {
  // The socket does not exist when the first attempts are made, as after `:restart`.
  let path = "/tmp/neomac-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
  defer { unlink(path) }
  let listener = Locked<Int32>(-1)
  let starter = Task {
    try await Task.sleep(for: .milliseconds(250))
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    _ = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    _ = listen(descriptor, 4)
    listener.update { $0 = descriptor }
  }
  let started = ContinuousClock.now
  let transport = try await connect(
    to: .unix(path: path), timeout: .seconds(5), retryInterval: .milliseconds(50))
  #expect(ContinuousClock.now - started >= .milliseconds(200))
  transport.close()
  try await starter.value
  close(listener.value)

  // With retrying, an address nothing ever listens on fails only at the deadline.
  let before = ContinuousClock.now
  await #expect(throws: (any Error).self) {
    try await connect(
      to: .unix(path: "/tmp/neomac-test-never"), timeout: .milliseconds(400),
      retryInterval: .milliseconds(50))
  }
  let elapsed = ContinuousClock.now - before
  #expect(elapsed >= .milliseconds(300) && elapsed < .seconds(3))
}

@Test func anAttemptThatTakesTooLongTimesOutAtTheDeadlineAndItsLateResultIsClosed() async throws {
  // The attempt succeeds, but only after the caller's deadline.
  var ends: [Int32] = [0, 0]
  try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
  let ours = ends[0]
  let peer = ends[1]
  defer { close(peer) }
  let finished = Locked(false)

  let started = ContinuousClock.now
  await #expect(throws: ConnectError.timedOut) {
    try await raceConnect(timeout: .milliseconds(150)) { _ in
      Thread.sleep(forTimeInterval: 0.5)
      defer { finished.update { $0 = true } }
      return try FDTransport(readFD: ours, writeFD: ours)
    }
  }
  let elapsed = ContinuousClock.now - started
  // The caller was told at the deadline, not when the attempt finished.
  #expect(elapsed >= .milliseconds(150) && elapsed < .milliseconds(450))

  // The connection made late is closed, not left open for anyone to attach to: the
  // other end reads end of file.
  #expect(await eventually { finished.value })
  _ = fcntl(peer, F_SETFL, fcntl(peer, F_GETFL) | O_NONBLOCK)
  #expect(
    await eventually {
      var byte: UInt8 = 0
      return read(peer, &byte, 1) == 0
    })
}

@Test func aConnectionThatCannotBeMadeInTimeLeaksNoDescriptors() async throws {
  // An address that does not answer: each attempt can only time out. Other tests open
  // and close descriptors of their own while this runs, so one attempt's descriptor
  // cannot be told from theirs; twenty attempts' worth can.
  let attempts = 20
  let before = openDescriptorCount()
  let started = ContinuousClock.now
  for _ in 0..<attempts {
    await #expect(throws: (any Error).self) {
      try await connect(to: .tcp(host: "10.255.255.1", port: 9), timeout: .milliseconds(100))
    }
  }
  #expect(ContinuousClock.now - started < .seconds(10))
  // Each attempt's own thread gives up at the same deadline and closes its socket. Had
  // each left one open there would be twenty more than before.
  #expect(await eventually { openDescriptorCount() < before + attempts / 2 })
}

@Test func cancellingTheCallerEndsTheWaitAtOnce() async throws {
  let task = Task {
    try await raceConnect(timeout: .seconds(30)) { _ in
      Thread.sleep(forTimeInterval: 0.4)
      throw POSIXFailure("connect", code: ECONNREFUSED)
    }
  }
  try await Task.sleep(for: .milliseconds(50))
  let started = ContinuousClock.now
  task.cancel()
  await #expect(throws: ConnectError.cancelled) { try await task.value }
  #expect(ContinuousClock.now - started < .milliseconds(300))
}

// MARK: - What a closing channel means (PROC-6, PROC-8)

@Test func aChannelClosingAfterARestartAnnouncementIsFollowed() {
  var tracker = HandoverTracker(endpoint: .spawned)
  #expect(tracker.channelClosedByServer() == .childEnded)

  _ = tracker.restartAnnounced(address: "/tmp/neomac-test-new.sock")
  #expect(tracker.announcedRestart == "/tmp/neomac-test-new.sock")
  let address = ServerAddress.unix(path: "/tmp/neomac-test-new.sock").normalized()
  #expect(tracker.channelClosedByServer() == .restart(to: address))
  // The replacement is owned, at that address, and no restart is pending any more.
  #expect(tracker.endpoint == Endpoint(connection: .address(address), owned: true))
  #expect(tracker.announcedRestart == nil)
  // When it goes, it goes as an external server does: the window just closes.
  #expect(tracker.channelClosedByServer() == .externalEnded)
}

@Test func aRelativeAddressInAHandoverIsTakenFromWhereTheServerWasStarted() {
  // PROC-7: as Neovim's own terminal UI takes it from the directory it was started in.
  var spawned = HandoverTracker(endpoint: .spawned, relativeTo: "/tmp/neomac-test-project")
  let expected = ServerAddress.unix(path: "/tmp/neomac-test-project/other.sock").normalized()
  #expect(spawned.connectRequested(address: "other.sock") == expected)
  #expect(spawned.endpoint == Endpoint(connection: .address(expected), owned: false))

  var restarting = HandoverTracker(endpoint: .spawned, relativeTo: "/tmp/neomac-test-project")
  _ = restarting.restartAnnounced(address: "sub/new.sock")
  let restarted = ServerAddress.unix(path: "/tmp/neomac-test-project/sub/new.sock").normalized()
  #expect(restarting.channelClosedByServer() == .restart(to: restarted))

  // An absolute path and a TCP address are what they say, whatever the directory.
  #expect(
    spawned.connectRequested(address: "/tmp/neomac-test-abs.sock")
      == ServerAddress.unix(path: "/tmp/neomac-test-abs.sock").normalized())
  #expect(
    spawned.connectRequested(address: "Example.org:6666")
      == .tcp(host: "example.org", port: 6666))

  // A window opened on a server that was already running: the home directory.
  let address = ServerAddress.unix(path: "/tmp/neomac-test-external.sock").normalized()
  var external = HandoverTracker(endpoint: .external(address))
  #expect(
    external.connectRequested(address: "other.sock")
      == ServerAddress.unix(path: NSHomeDirectory() + "/other.sock").normalized())
}

@Test func aRestartTheServerDidNotGoThroughWithIsForgotten() {
  var tracker = HandoverTracker(endpoint: .spawned)
  let first = tracker.restartAnnounced(address: "/tmp/first.sock")
  tracker.exitCancelled(serial: first)
  #expect(tracker.announcedRestart == nil)
  // The user quits later: that is an ordinary exit, not a restart.
  #expect(tracker.channelClosedByServer() == .childEnded)
  #expect(tracker.endpoint == .spawned)
}

@Test func withdrawingAnOldAnnouncementLeavesANewerOneStanding() {
  var tracker = HandoverTracker(endpoint: .spawned)
  let first = tracker.restartAnnounced(address: "/tmp/first.sock")
  let second = tracker.restartAnnounced(address: "/tmp/second.sock")
  #expect(first != second)
  // The answer about the first restart arrives after the second was announced.
  tracker.exitCancelled(serial: first)
  #expect(tracker.announcedRestart == "/tmp/second.sock")
  #expect(
    tracker.channelClosedByServer()
      == .restart(to: ServerAddress.unix(path: "/tmp/second.sock").normalized()))
}

@Test func aConnectMovesTheWindowToAServerItDoesNotOwn() {
  // SPEC.md PROC-1: one server at a time, and none after a failed handover.
  var tracker = HandoverTracker(endpoint: .spawned)
  _ = tracker.restartAnnounced(address: "/tmp/stale.sock")
  let address = tracker.connectRequested(address: "LocalHost:6666")
  #expect(address == .tcp(host: "localhost", port: 6666))
  #expect(tracker.endpoint == Endpoint(connection: .address(address), owned: false))
  #expect(tracker.endpoint.closeAction == .detach)
  // The stale restart went with the old server.
  #expect(tracker.announcedRestart == nil)
  #expect(tracker.channelClosedByServer() == .externalEnded)

  // A restart of a server that is not owned leaves it not owned.
  _ = tracker.restartAnnounced(address: "/tmp/again.sock")
  _ = tracker.channelClosedByServer()
  #expect(!tracker.endpoint.owned)

  tracker.detached()
  #expect(tracker.endpoint.connection == .none)
  #expect(tracker.channelClosedByServer() == .nothing)
}

/// Answers each `nvim_get_vvar` request with the next of `answers`: a string result, or
/// nil for an error.
private func answeringExitReason(_ answers: [String?]) -> InMemoryTransport {
  let transport = InMemoryTransport()
  // Requests are answered one at a time, on the session's writing thread.
  let answered = Locked(0)
  transport.respond { message in
    guard message[0] == 0, message[2] == "nvim_get_vvar", let id = message[1] else { return [] }
    let index = answered.value
    answered.update { $0 += 1 }
    guard index < answers.count else { return [] }
    if let text = answers[index] { return [[1, id, nil, .string(text)]] }
    return [[1, id, [0, "Key not found: exitreason"], nil]]
  }
  return transport
}

@Test func exitWasCancelledAsksUntilTheServerSaysItIsNotExiting() async throws {
  // Still exiting twice over, so it is asked again each time; then not exiting.
  let transport = answeringExitReason(["restart", "restart!", ""])
  let session = RPCSession(transport: transport)
  session.start()
  #expect(await session.exitWasCancelled(pollInterval: .milliseconds(5)))
  let asked = transport.writtenMessages.filter { $0[2] == "nvim_get_vvar" }
  #expect(asked.count == 3)
  #expect(asked.first?[3] == ["exitreason"])
  session.close()
}

@Test func exitWasCancelledIsFalseWhenTheChannelClosesOrTheServerCannotSay() async throws {
  // A Neovim without v:exitreason: nothing can be concluded.
  let unknown = RPCSession(transport: answeringExitReason([nil]))
  unknown.start()
  #expect(await unknown.exitWasCancelled(pollInterval: .milliseconds(5)) == false)
  unknown.close()

  // The server goes on to exit: the question is never answered.
  let transport = answeringExitReason(["restart"])
  let session = RPCSession(transport: transport)
  session.start()
  let answer = Task { await session.exitWasCancelled(pollInterval: .milliseconds(5)) }
  #expect(await eventually { transport.writtenMessages.count >= 2 })
  transport.deliverEndOfStream()
  #expect(await answer.value == false)
}

@Test func aFailedConnectionIsDescribedWithTheSystemsText() {
  #expect(
    ConnectError.text(for: POSIXFailure("connect", code: ECONNREFUSED)) == "Connection refused")
  #expect(
    ConnectError.text(for: POSIXFailure("connect", code: ENOENT)) == "No such file or directory")
  #expect(ConnectError.text(for: ConnectError.timedOut) == "The connection timed out")
  #expect(
    ConnectError.text(for: ConnectError.resolution(host: "nowhere.invalid", message: "unknown"))
      == "Cannot resolve nowhere.invalid: unknown")
}

// MARK: PROC-9, PROC-10: a server left running after NeoMac closed the connection

@Test func theFailureSheetNamesTheAddressOfAServerThatIsLeftRunning() {
  // NeoMac's own child is ended when the sheet is closed: there is nothing to name.
  #expect(Endpoint.spawned.leftRunningNote == nil)
  // An external server, and the replacement of a spawned one after `:restart`, are not
  // NeoMac's processes: they are left running where they were reached.
  let socket = ServerAddress.unix(path: "/tmp/nvim.sock")
  #expect(Endpoint.external(socket).leftRunningNote == "Neovim is still running at /tmp/nvim.sock.")
  #expect(
    Endpoint.spawned.afterRestart(to: socket).leftRunningNote
      == "Neovim is still running at /tmp/nvim.sock.")
  let tcp = ServerAddress.tcp(host: "localhost", port: 6666)
  #expect(
    Endpoint.spawned.afterConnect(to: tcp).leftRunningNote
      == "Neovim is still running at localhost:6666.")
  // Attached to nothing: nothing to say.
  #expect(Endpoint(connection: .none, owned: true).leftRunningNote == nil)
}
