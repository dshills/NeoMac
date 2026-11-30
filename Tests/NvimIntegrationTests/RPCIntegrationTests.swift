import Darwin
import Foundation
import MsgPack
import NvimRPC
import NvimTestSupport
import Testing

/// Starts the vendored Neovim as an embedded server, as the app will.
func spawnEmbeddedNvim(
  handlers: RPCSession.Handlers = RPCSession.Handlers()
) throws -> (RPCSession, ChildProcess) {
  let (transport, child) = try spawn(
    executable: try VendoredNvim.executable().path,
    arguments: ["--embed", "--headless", "--clean", "-n"],
    environment: ProcessInfo.processInfo.environment, cwd: nil)
  let session = RPCSession(transport: transport, handlers: handlers)
  session.start()
  return (session, child)
}

/// A headless Neovim listening on an address, for the socket transports.
final class ListeningNvim {
  private let process = Process()

  var isRunning: Bool { process.isRunning }
  var pid: pid_t { process.processIdentifier }

  init(address: String) throws {
    process.executableURL = try VendoredNvim.executable()
    process.arguments = ["--headless", "--clean", "-n", "--listen", address]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
  }

  deinit {
    process.terminate()
  }
}

/// Retries `connect` until the server that was just started is listening.
private func connectWhenReady(_ connect: () throws -> FDTransport) async throws -> FDTransport {
  let deadline = ContinuousClock.now + .seconds(10)
  while true {
    do {
      return try connect()
    } catch {
      guard ContinuousClock.now < deadline else { throw error }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}

/// A loopback port nothing is listening on right now.
private func freePort() throws -> UInt16 {
  let descriptor = socket(AF_INET, SOCK_STREAM, 0)
  defer { close(descriptor) }
  var address = sockaddr_in()
  address.sin_family = sa_family_t(AF_INET)
  address.sin_addr.s_addr = inet_addr("127.0.0.1")
  var length = socklen_t(MemoryLayout<sockaddr_in>.size)
  let result = withUnsafeMutablePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Int32 in
      guard bind(descriptor, pointer, length) == 0 else { return -1 }
      return getsockname(descriptor, pointer, &length)
    }
  }
  try #require(result == 0)
  return UInt16(bigEndian: address.sin_port)
}

@Test(.timeLimit(.minutes(1)))
func talksToASpawnedNvimOverStandardStreams() async throws {
  let (session, child) = try spawnEmbeddedNvim()

  let info = try await session.request("nvim_get_api_info")
  let channel = try #require(info[0]?.intValue)
  #expect(channel > 0)
  let apiLevel = try #require(info[1]?["version"]?["api_level"]?.intValue)
  #expect(apiLevel >= 14)

  #expect(try await session.request("nvim_eval", ["1+1"]) == 2)

  // An error from Neovim arrives as an error, with Neovim's text.
  do {
    _ = try await session.request("nvim_command", ["NoSuchCommand"])
    Issue.record("the request should have thrown")
  } catch let error as RPCError {
    #expect(error.message.contains("NoSuchCommand"))
  }

  session.send("nvim_command", ["qa!"])
  #expect(await child.waitForExit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func talksToNvimOverAUnixSocket() async throws {
  let path = "/tmp/neomac-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
  let server = try ListeningNvim(address: path)
  defer { unlink(path) }
  let transport = try await connectWhenReady { try connectUnix(path: path) }
  let session = RPCSession(transport: transport)
  session.start()
  #expect(try await session.request("nvim_eval", ["1+1"]) == 2)
  session.close()
  withExtendedLifetime(server) {}
}

@Test(.timeLimit(.minutes(1)))
func talksToNvimOverTCP() async throws {
  let port = try freePort()
  let server = try ListeningNvim(address: "127.0.0.1:\(port)")
  let transport = try await connectWhenReady { try connectTCP(host: "127.0.0.1", port: port) }
  let session = RPCSession(transport: transport)
  session.start()
  #expect(try await session.request("nvim_eval", ["1+1"]) == 2)
  session.close()
  withExtendedLifetime(server) {}
}

@Test(.timeLimit(.minutes(1)))
func answersNvimsRequestsAndTakesItsNotificationsWhileWaitingForItsOwnResponse() async throws {
  let responseArrived = Locked(false)
  /// For each notification: its name, its parameters, and whether the request this test
  /// made had already been answered when it arrived.
  let received = Locked<[MsgPackValue]>([])
  let handlers = RPCSession.Handlers(onNotification: { method, params in
    let value = try params.readValue()
    let pending = !responseArrived.value
    received.update { $0.append([.string(method), value, .bool(pending)]) }
  })
  let (session, child) = try spawnEmbeddedNvim(handlers: handlers)
  let info = try await session.request("nvim_get_api_info")
  let channel = try #require(info[0])

  // Inside one request of ours, Neovim calls back into this client, which registers no
  // methods, and sends it a notification.
  let lua = """
    local chan = ...
    local ok, err = pcall(vim.rpcrequest, chan, "nope", 1, 2)
    vim.rpcnotify(chan, "ping", 42)
    return { ok, tostring(err) }
    """
  let result = try await session.request("nvim_exec_lua", [.string(lua), [channel]])
  responseArrived.update { $0 = true }

  #expect(result[0] == false)
  let message = try #require(result[1]?.stringValue)
  #expect(message.contains("Unknown method: nope"))
  #expect(received.value == [["ping", [42], true]])

  session.send("nvim_command", ["qa!"])
  #expect(await child.waitForExit() == .exited(code: 0))
}

@Test(.timeLimit(.minutes(1)))
func aStringFromNvimThatIsNotUTF8DoesNotEndTheSession() async throws {
  let closeReasons = Locked<[CloseReason]>([])
  let handlers = RPCSession.Handlers(onClose: { reason in
    closeReasons.update { $0.append(reason) }
  })
  let (session, child) = try spawnEmbeddedNvim(handlers: handlers)

  // Neovim strings are byte strings: this one is a lone 0xff followed by "A".
  let result = try await session.request("nvim_exec_lua", ["return '\\255A'", []])
  #expect(result == "\u{FFFD}A")
  #expect(closeReasons.value.isEmpty)
  #expect(try await session.request("nvim_eval", ["1+1"]) == 2)

  session.send("nvim_command", ["qa!"])
  #expect(await child.waitForExit() == .exited(code: 0))
  #expect(closeReasons.value == [.eof])
}

@Test(.timeLimit(.minutes(1)))
func closingTheSessionEndsAnEmbeddedNvim() async throws {
  let (session, child) = try spawnEmbeddedNvim()
  #expect(try await session.request("nvim_eval", ["1+1"]) == 2)
  // An embedded Neovim exits when its standard input closes, and reports that as a
  // failure: status 1, with nothing on standard error. A clean quit needs a quit command.
  session.close()
  #expect(await child.waitForExit() == .exited(code: 1))
  #expect(child.stderrTail.isEmpty)
}

@Test(.timeLimit(.minutes(1)))
func decodesARealApiInfoResponseSplitAtEveryByte() throws {
  // `nvim --api-info` prints the same metadata nvim_get_api_info returns. It is repeated
  // to make one response of more than a mebibyte.
  let apiInfo = try VendoredNvim.runBytes(["--api-info"])
  #expect(apiInfo.count > 10_000)
  let copies = (1 << 20) / apiInfo.count + 1
  var encoder = MsgPackEncoder()
  encoder.encodeArrayHeader(4)
  encoder.encodeUInt(1)
  encoder.encodeUInt(7)
  encoder.encodeNil()
  encoder.encodeArrayHeader(copies)
  for _ in 0..<copies { encoder.appendEncoded(apiInfo) }
  let response = encoder.bytes
  #expect(response.count > 1 << 20)

  var whole = StreamDecoder()
  whole.feed(response)
  let expected = try #require(try whole.next())
  #expect(expected[3]?.arrayValue?.count == copies)
  #expect(expected[3]?[0]?["version"]?["api_level"]?.intValue != nil)

  // One byte per feed makes every byte offset a boundary between two feeds.
  var decoder = StreamDecoder()
  var decoded: MsgPackValue?
  for (offset, byte) in response.enumerated() {
    decoder.feed(CollectionOfOne(byte))
    if let value = try decoder.next() {
      #expect(offset == response.count - 1)
      decoded = value
    }
  }
  #expect(decoded == expected)

  // And in two pieces, at a spread of offsets.
  for split in stride(from: 1, to: response.count, by: response.count / 23) {
    var halves = StreamDecoder()
    halves.feed(response[..<split])
    #expect(try halves.next() == nil)
    halves.feed(response[split...])
    #expect(try halves.next() == expected)
  }
}

// MARK: RPC-8 and PROC-9 with a real server

@Test(.timeLimit(.minutes(1)))
func aRealServerThatExceedsALimitEndsTheSessionAndThenEndsByItself() async throws {
  let closeReasons = Locked<[CloseReason]>([])
  let handlers = RPCSession.Handlers(onClose: { reason in
    closeReasons.update { $0.append(reason) }
  })
  let (session, child) = try spawnEmbeddedNvim(handlers: handlers)
  #expect(try await session.request("nvim_eval", ["1+1"]) == 2)

  // A real server cannot be made to put stray bytes on the channel: an embedded Neovim
  // points its standard output elsewhere and keeps the channel to itself. It can be made
  // to exceed a limit: here, an answer nested deeper than 64 levels.
  let nested = "local t = {} for _ = 1, 70 do t = { t } end return t"
  await #expect(throws: RPCSessionError.closed(.limitExceeded("nesting depth"))) {
    try await session.request("nvim_exec_lua", [.string(nested), []])
  }
  #expect(closeReasons.value == [.limitExceeded("nesting depth")])

  // NeoMac closes the connection, and the server ends by itself: nothing has to be
  // signalled for it to go (PROC-9).
  session.close()
  #expect(await child.waitForExit() == .exited(code: 1))
}

@Test(.timeLimit(.minutes(1)))
func anEmbeddedNvimWhoseChannelClosesKeepsUnsavedChangesInASwapFile() async throws {
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("neomac-swap-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }

  // Started with -n like every test server, so swap files are turned on here, and kept
  // in a directory of the test's own.
  let (session, child) = try spawnEmbeddedNvim()
  _ = try await session.request(
    "nvim_command", [.string("set directory=\(folder.path)// updatecount=200")])
  _ = try await session.request("nvim_command", [.string("edit \(folder.path)/notes.txt")])
  _ = try await session.request(
    "nvim_buf_set_lines", [0, 0, -1, false, ["words that were never saved"]])

  session.close()
  #expect(await child.waitForExit() == .exited(code: 1))

  let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
  #expect(!names.contains("notes.txt"))
  let swaps = names.filter { $0.hasSuffix(".swp") }
  #expect(swaps.count == 1)
  if let swap = swaps.first {
    let bytes = try Data(contentsOf: folder.appendingPathComponent(swap))
    #expect(bytes.range(of: Data("words that were never saved".utf8)) != nil)
  }
}

// MARK: RPC-7 with a real server: a paste Neovim cancels

@Test(.timeLimit(.minutes(1)))
func aPasteNeovimCancelsIsAnsweredWithFalseAndNotWithAnError() async throws {
  let (session, child) = try spawnEmbeddedNvim()
  // The paste handler declines everything.
  let decline = "_G.neomac_paste = vim.paste vim.paste = function() return false end"
  _ = try await session.request("nvim_exec_lua", [.string(decline), []])
  #expect(try await session.request("nvim_paste", ["declined text", true, -1]) == false)
  #expect(try await session.request("nvim_eval", ["getline(1)"]) == "")

  // With Neovim's own handler back, a paste is taken and answered with true.
  _ = try await session.request("nvim_exec_lua", ["vim.paste = _G.neomac_paste", []])
  #expect(try await session.request("nvim_paste", ["taken text", true, -1]) == true)
  #expect(try await session.request("nvim_eval", ["getline(1)"]) == "taken text")

  session.send("nvim_command", ["qa!"])
  #expect(await child.waitForExit() == .exited(code: 0))
}
