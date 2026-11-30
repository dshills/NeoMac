import Darwin
import Foundation
import NvimRPC
import NvimTestSupport
import Testing

private let plainEnvironment = ["PATH": "/usr/bin:/bin"]

/// Reads from `transport` until end of stream.
private func readAll(_ transport: FDTransport) throws -> [UInt8] {
  var collected: [UInt8] = []
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 1)
  defer { buffer.deallocate() }
  while true {
    let count = try transport.read(into: buffer)
    if count == 0 { return collected }
    collected.append(contentsOf: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
  }
}

private func readExactly(_ transport: FDTransport, _ wanted: Int) throws -> [UInt8] {
  var collected: [UInt8] = []
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 1)
  defer { buffer.deallocate() }
  while collected.count < wanted {
    let count = try transport.read(into: buffer)
    if count == 0 { break }
    collected.append(contentsOf: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
  }
  return collected
}

@Test func aSpawnedChildTalksOverItsStandardStreams() async throws {
  // SPEC.md RPC-1: standard input and output.
  let (transport, child) = try spawn(
    executable: "/bin/cat", arguments: [], environment: plainEnvironment, cwd: nil)
  try transport.write([1, 2, 3, 0xc1, 0xff])
  #expect(try readExactly(transport, 5) == [1, 2, 3, 0xc1, 0xff])
  #expect(child.exitStatus == nil)

  // Closing the transport closes the child's standard input, which ends cat.
  transport.close()
  #expect(await child.waitForExit() == .exited(code: 0))
  #expect(child.exitStatus == .exited(code: 0))
}

@Test func aChildsExitCodeAndStandardErrorAreKept() async throws {
  let (_, child) = try spawn(
    executable: "/bin/sh", arguments: ["-c", "echo oops >&2; exit 3"],
    environment: plainEnvironment, cwd: nil)
  #expect(await child.waitForExit() == .exited(code: 3))
  #expect(String(decoding: child.stderrTail, as: UTF8.self) == "oops\n")
}

@Test func onlyTheLastPartOfStandardErrorIsKept() async throws {
  let script = "head -c 6000 /dev/zero | tr '\\0' 'a' >&2; printf END >&2"
  let (_, child) = try spawn(
    executable: "/bin/sh", arguments: ["-c", script], environment: plainEnvironment, cwd: nil)
  #expect(await child.waitForExit() == .exited(code: 0))
  let tail = String(decoding: child.stderrTail, as: UTF8.self)
  #expect(tail.utf8.count == ChildProcess.stderrTailCapacity)
  #expect(tail.hasSuffix("aaaEND"))
}

@Test func terminatingAChildReportsTheSignal() async throws {
  let (_, child) = try spawn(
    executable: "/bin/sleep", arguments: ["30"], environment: plainEnvironment, cwd: nil)
  child.terminate()
  #expect(await child.waitForExit() == .signaled(signal: SIGTERM))

  let (_, second) = try spawn(
    executable: "/bin/sleep", arguments: ["30"], environment: plainEnvironment, cwd: nil)
  second.forceKill()
  #expect(await second.waitForExit() == .signaled(signal: SIGKILL))
  // Signalling a child that is gone does nothing.
  second.terminate()
}

@Test func theChildGetsTheGivenEnvironmentAndWorkingDirectory() async throws {
  let (transport, child) = try spawn(
    executable: "/bin/sh",
    arguments: ["-c", "printf '%s|%s|%s' \"$NEOMAC_TEST\" \"$HOME\" \"$(pwd)\""],
    environment: ["PATH": "/usr/bin:/bin", "NEOMAC_TEST": "a value"], cwd: "/usr")
  let output = String(decoding: try readAll(transport), as: UTF8.self)
  // HOME is empty: the environment is exactly what was passed, not this process's.
  #expect(output == "a value||/usr")
  #expect(await child.waitForExit() == .exited(code: 0))
}

@Test func theChildInheritsNoOtherDescriptors() async throws {
  // A descriptor in this process that is not marked close-on-exec.
  let leaked: Int32 = 200
  let source = open("/dev/null", O_RDONLY)
  #expect(dup2(source, leaked) == leaked)
  close(source)
  defer { close(leaked) }

  let (transport, child) = try spawn(
    executable: "/bin/sh",
    arguments: ["-c", "if [ -e /dev/fd/200 ]; then echo open; else echo closed; fi"],
    environment: plainEnvironment, cwd: nil)
  let output = String(decoding: try readAll(transport), as: UTF8.self)
  #expect(output == "closed\n")
  #expect(await child.waitForExit() == .exited(code: 0))
}

@Test func aBinaryThatCannotBeStartedReportsTheSystemError() {
  do {
    _ = try spawn(
      executable: "/nonexistent/nvim", arguments: [], environment: plainEnvironment, cwd: nil)
    Issue.record("spawn should have thrown")
  } catch let failure as POSIXFailure {
    #expect(failure.code == ENOENT)
    #expect(failure.message == "No such file or directory")
  } catch {
    Issue.record("unexpected error \(error)")
  }
}

@Test func aChildWhoseHandleWasDroppedIsStillReaped() async throws {
  let pid: pid_t = try {
    let (_, child) = try spawn(
      executable: "/bin/sleep", arguments: ["1"], environment: plainEnvironment, cwd: nil)
    return child.pid
  }()
  #expect(ChildReaper.shared.isWatching(pid: pid))
  #expect(ChildReaper.shared.childCount >= 1)

  // No zombie: once the child is gone its pid no longer names a process.
  #expect(await eventually(timeout: .seconds(10)) { kill(pid, 0) == -1 && errno == ESRCH })
  #expect(await eventually { !ChildReaper.shared.isWatching(pid: pid) })
}

// MARK: - Sockets

/// A listening socket owned by the test.
private final class Listener {
  let descriptor: Int32

  init(descriptor: Int32) {
    self.descriptor = descriptor
  }

  deinit {
    close(descriptor)
  }

  static func unix(path: String) throws -> Listener {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && listen(descriptor, 4) == 0)
    return Listener(descriptor: descriptor)
  }

  /// Listens on a free loopback port and returns it.
  static func tcp() throws -> (Listener, UInt16) {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    try #require(bound == 0 && listen(descriptor, 4) == 0)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        _ = getsockname(descriptor, $0, &length)
      }
    }
    return (Listener(descriptor: descriptor), UInt16(bigEndian: address.sin_port))
  }

  func acceptOne() -> Int32 {
    accept(descriptor, nil, nil)
  }
}

private func temporarySocketPath() -> String {
  "/tmp/neomac-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
}

/// Checks that bytes pass both ways between `transport` and the raw descriptor `peer`.
private func expectRoundTrip(_ transport: FDTransport, peer: Int32) throws {
  try transport.write(Array("ping".utf8))
  var received = [UInt8](repeating: 0, count: 4)
  #expect(read(peer, &received, 4) == 4)
  #expect(received == Array("ping".utf8))
  #expect(write(peer, "pong", 4) == 4)
  #expect(try readExactly(transport, 4) == Array("pong".utf8))
}

@Test func connectsToAUnixSocket() throws {
  // SPEC.md RPC-1: a Unix domain socket.
  let path = temporarySocketPath()
  defer { unlink(path) }
  let listener = try Listener.unix(path: path)
  let transport = try connectUnix(path: path)
  let peer = listener.acceptOne()
  defer { close(peer) }
  try expectRoundTrip(transport, peer: peer)
}

@Test func connectsToATCPPort() throws {
  // SPEC.md RPC-1: TCP.
  let (listener, port) = try Listener.tcp()
  let transport = try connectTCP(host: "127.0.0.1", port: port)
  let peer = listener.acceptOne()
  defer { close(peer) }
  try expectRoundTrip(transport, peer: peer)
}

@Test func connectingToNothingReportsTheSystemError() throws {
  #expect(throws: POSIXFailure("connect", code: ENOENT)) {
    try connectUnix(path: "/tmp/neomac-test-no-such-socket")
  }
  let longPath = "/tmp/" + String(repeating: "x", count: 200)
  #expect(throws: ConnectError.pathTooLong(longPath)) { try connectUnix(path: longPath) }

  // A port that was just free and is no longer listening.
  let port: UInt16 = try {
    let (_, port) = try Listener.tcp()
    return port
  }()
  // Refused, as a rule. With many tests opening and closing sockets at once the system
  // now and then says the connection was reset instead.
  let refused = #expect(throws: POSIXFailure.self) {
    try connectTCP(host: "127.0.0.1", port: port)
  }
  #expect(refused?.operation == "connect")
  #expect(refused?.code == ECONNREFUSED || refused?.code == ECONNRESET)
  #expect(throws: ConnectError.self) {
    try connectTCP(host: "no-such-host.invalid", port: 1)
  }
}

// MARK: - FDTransport

private func socketPair() throws -> (FDTransport, Int32) {
  var ends: [Int32] = [0, 0]
  try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
  return (try FDTransport(readFD: ends[0], writeFD: ends[0]), ends[1])
}

@Test func closingATransportUnblocksAReadInProgress() async throws {
  let (transport, peer) = try socketPair()
  defer { close(peer) }
  let result = Locked<Int?>(nil)
  let thread = Thread {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 1)
    defer { buffer.deallocate() }
    let count = (try? transport.read(into: buffer)) ?? -1
    result.update { $0 = count }
  }
  thread.start()
  try await Task.sleep(for: .milliseconds(50))
  #expect(result.value == nil)  // still blocked: nothing was sent

  transport.close()
  #expect(await eventually { result.value != nil })
  #expect(result.value == 0)
  #expect(throws: TransportError.closed) { try transport.write([1]) }
  transport.close()  // a second close is harmless
}

@Test func writingToAPeerThatHasGoneFailsInsteadOfKillingTheProcess() throws {
  let (transport, peer) = try socketPair()
  close(peer)
  #expect(throws: POSIXFailure("write", code: EPIPE)) {
    // Repeated, because a child that another test is spawning at this moment holds a
    // copy of the peer until it calls exec, and until then the write succeeds.
    for _ in 0..<5000 {
      try transport.write([0])
      usleep(1000)
    }
  }
}

@Test func aWriteLargerThanTheSocketBufferCompletes() async throws {
  let (transport, peer) = try socketPair()
  defer { close(peer) }
  let total = 4 * 1024 * 1024
  let received = Locked(0)
  let reader = Thread {
    var chunk = [UInt8](repeating: 0, count: 65536)
    while received.value < total {
      let count = read(peer, &chunk, chunk.count)
      if count <= 0 { break }
      received.update { $0 += count }
    }
  }
  reader.start()
  try transport.write([UInt8](repeating: 0x5a, count: total))
  #expect(await eventually { received.value == total })
}

@Test func theEndOfTheStreamReadsAsZero() throws {
  let (transport, peer) = try socketPair()
  #expect(write(peer, "ab", 2) == 2)
  close(peer)
  #expect(try readAll(transport) == Array("ab".utf8))
}

// MARK: PROC-10: the kept bytes of standard error as text

@Test func standardErrorIsShownAsUTF8WithACutCharacterAtTheStartDropped() {
  #expect(ChildProcess.stderrText(Array("E5108: plain".utf8)) == "E5108: plain")
  #expect(ChildProcess.stderrText([]) == "")
  // "é" is c3 a9, "한" is ed 95 9c, "😀" is f0 9f 98 80: what the limit can leave of one.
  #expect(ChildProcess.stderrText([0xa9] + Array(" rest".utf8)) == " rest")
  #expect(ChildProcess.stderrText([0x95, 0x9c] + Array("글".utf8)) == "글")
  #expect(ChildProcess.stderrText([0x9f, 0x98, 0x80] + Array("ok".utf8)) == "ok")
  // Never more than three: a fourth continuation byte is not the end of any character.
  #expect(ChildProcess.stderrText([0x80, 0x80, 0x80, 0x80, 0x41]) == "\u{FFFD}A")
  // A whole character at the start is kept.
  #expect(ChildProcess.stderrText(Array("é!".utf8)) == "é!")
  // Bytes that are not UTF-8 elsewhere become U+FFFD and the rest is still shown.
  #expect(ChildProcess.stderrText([0x41, 0xff, 0x42]) == "A\u{FFFD}B")
  // A character cut at the very end, as when the process is killed mid-write.
  #expect(ChildProcess.stderrText(Array("end ".utf8) + [0xed, 0x95]) == "end \u{FFFD}")
  #expect(ChildProcess.stderrText(Array("line 1\nline 2\n".utf8)) == "line 1\nline 2\n")
}
