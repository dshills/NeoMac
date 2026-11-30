import MsgPack
import NvimRPC
import NvimTestSupport
import Testing

/// A session over an in-memory transport, with everything it reports recorded.
private struct Harness {
  let transport = InMemoryTransport()
  let closeReasons = Locked<[CloseReason]>([])
  let notifications = Locked<[MsgPackValue]>([])
  let logs = Locked<[String]>([])
  let session: RPCSession

  init(
    limits: MsgPackLimits = .standard,
    onRequest: (@Sendable (String, [MsgPackValue]) -> RPCReply?)? = nil,
    onNotification: (@Sendable (String, inout MsgPackReader) throws -> Void)? = nil
  ) {
    let closeReasons = closeReasons
    let notifications = notifications
    let logs = logs
    let recordNotification: @Sendable (String, inout MsgPackReader) throws -> Void = {
      method, params in
      let value = try params.readValue()
      notifications.update { $0.append([.string(method), value]) }
    }
    session = RPCSession(
      transport: transport,
      handlers: RPCSession.Handlers(
        onNotification: onNotification ?? recordNotification,
        onRequest: onRequest,
        onClose: { reason in closeReasons.update { $0.append(reason) } }),
      limits: limits,
      log: { message in logs.update { $0.append(message) } })
  }

  /// Waits for the request for `method` to be written and returns its id.
  func id(for method: String) async throws -> MsgPackValue {
    let transport = transport
    #expect(await eventually { transport.requestID(for: method) != nil })
    return try #require(transport.requestID(for: method))
  }

  func closed() async -> Bool {
    let closeReasons = closeReasons
    return await eventually { !closeReasons.value.isEmpty }
  }
}

@Test func responsesDeliveredInReverseOrderResolveTheRightRequests() async throws {
  let harness = Harness()
  harness.session.start()
  let first = Task { [session = harness.session] in try await session.request("first", [1]) }
  let second = Task { [session = harness.session] in try await session.request("second", ["two"]) }
  let firstID = try await harness.id(for: "first")
  let secondID = try await harness.id(for: "second")
  #expect(firstID != secondID)

  harness.transport.deliver([1, secondID, nil, "second result"])
  harness.transport.deliver([1, firstID, nil, "first result"])
  #expect(try await first.value == "first result")
  #expect(try await second.value == "second result")

  #expect(
    harness.transport.writtenMessages.contains([0, firstID, "first", [1]])
      && harness.transport.writtenMessages.contains([0, secondID, "second", ["two"]]))
  harness.session.close()
}

@Test func aRequestForAnUnknownMethodIsAnsweredWithAnError() async throws {
  // SPEC.md RPC-2.
  let harness = Harness()
  harness.session.start()
  harness.transport.deliver([0, 7, "nope", [1, 2]])
  let transport = harness.transport
  #expect(await eventually { !transport.writtenMessages.isEmpty })
  #expect(transport.writtenMessages == [[1, 7, "Unknown method: nope", nil]])
  harness.session.close()
}

@Test func aRegisteredRequestHandlerSuppliesTheAnswer() async throws {
  // SPEC.md RPC-2: every request is answered.
  let harness = Harness(onRequest: { method, params in
    switch method {
    case "sum": return .result(.int(Int64(params.compactMap(\.intValue).reduce(0, +))))
    case "fail": return .error("no good")
    default: return nil
    }
  })
  harness.session.start()
  harness.transport.deliver([0, 1, "sum", [2, 3]])
  harness.transport.deliver([0, 2, "fail", []])
  harness.transport.deliver([0, 3, "other", []])
  let transport = harness.transport
  #expect(await eventually { transport.writtenMessages.count == 3 })
  #expect(
    transport.writtenMessages == [
      [1, 1, nil, 5],
      [1, 2, "no good", nil],
      [1, 3, "Unknown method: other", nil],
    ])
  harness.session.close()
}

@Test func aNotificationIsDeliveredWhileARequestIsPending() async throws {
  // SPEC.md RPC-3.
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in try await session.request("slow") }
  let id = try await harness.id(for: "slow")

  harness.transport.deliver([2, "ping", [1, "two"]])
  let notifications = harness.notifications
  #expect(await eventually { !notifications.value.isEmpty })
  #expect(notifications.value == [["ping", [1, "two"]]])

  // The request is answered only now, after the notification was handled.
  harness.transport.deliver([1, id, nil, true])
  #expect(try await result.value == true)
  harness.session.close()
}

@Test func anErrorResponseThrowsWithTheServersMessage() async throws {
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in
    try await session.request("nvim_command", ["bogus"])
  }
  let id = try await harness.id(for: "nvim_command")
  harness.transport.deliver([1, id, [0, "Not an editor command: bogus"], nil])
  do {
    _ = try await result.value
    Issue.record("the request should have thrown")
  } catch let error as RPCError {
    #expect(error.method == "nvim_command")
    #expect(error.message == "Not an editor command: bogus")
    #expect(error.value == [0, "Not an editor command: bogus"])
  }
  // The session is still usable.
  #expect(harness.closeReasons.value.isEmpty)
  harness.session.close()
}

@Test func theReservedByteClosesALiveSessionAsInvalidData() async throws {
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in try await session.request("pending") }
  _ = try await harness.id(for: "pending")

  harness.transport.deliver([0xc1])
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.invalidData])
  await #expect(throws: RPCSessionError.closed(.invalidData)) { try await result.value }
  #expect(harness.transport.isClosed)

  // Nothing more is accepted afterwards.
  await #expect(throws: RPCSessionError.closed(.invalidData)) {
    try await harness.session.request("later")
  }
}

@Test func aWriteThatFailsEndsTheSessionAsTheServerClosingTheChannelDoes() async throws {
  // RPC-4: the message is not sent again, the connection is closed, and the channel
  // counts as closed by the server.
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in try await session.request("pending") }
  _ = try await harness.id(for: "pending")
  let writtenBefore = harness.transport.writeCount

  harness.transport.failWrites()
  harness.session.send("nvim_input", ["x"])
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.eof])
  #expect(harness.transport.isClosed)
  #expect(harness.transport.writeCount == writtenBefore)
  await #expect(throws: RPCSessionError.closed(.eof)) { try await result.value }
}

@Test(arguments: [
  MsgPackValue.int(5),  // not an array
  [],  // too short
  [2, "method"],  // too short
  [3, 1, 2],  // unknown message type
  ["x", 1, 2],  // type is not an integer
  [1, 1, nil],  // a response needs four elements
  [0, 1, "method"],  // a request needs four elements
  [2, "method", [], 1],  // a notification needs three
  [2, 5, []],  // method is not a string
  [2, "method", 5],  // parameters are not an array
  [0, 1, "method", 5],  // parameters are not an array
  [0, -1, "method", []],  // id out of range
  [1, 4_294_967_296, nil, nil],  // id out of range
  [1, "id", nil, nil],  // id is not an integer
])
func aMalformedFrameClosesTheSessionAsInvalidData(frame: MsgPackValue) async {
  let harness = Harness()
  harness.session.start()
  harness.transport.deliver(frame)
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.invalidData])
}

@Test func exceedingALimitClosesTheSessionNamingTheLimit() async {
  let tooLong = Harness(limits: MsgPackLimits(maxMessageBytes: 64))
  tooLong.session.start()
  tooLong.transport.deliver(.binary([UInt8](repeating: 0, count: 100)))
  #expect(await tooLong.closed())
  #expect(tooLong.closeReasons.value == [.limitExceeded("message size")])

  let tooDeep = Harness()
  tooDeep.session.start()
  tooDeep.transport.deliver([UInt8](repeating: 0x91, count: 65))
  #expect(await tooDeep.closed())
  #expect(tooDeep.closeReasons.value == [.limitExceeded("nesting depth")])

  let tooBig = Harness()
  tooBig.session.start()
  tooBig.transport.deliver([0xdb, 0x04, 0x00, 0x00, 0x01])
  #expect(await tooBig.closed())
  #expect(tooBig.closeReasons.value == [.limitExceeded("string size")])
}

@Test func aNotificationHandlerCanCloseTheSessionForALimit() async {
  let harness = Harness(onNotification: { _, _ in
    throw MsgPackError.limitExceeded("grid size")
  })
  harness.session.start()
  harness.transport.deliver([2, "redraw", []])
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.limitExceeded("grid size")])
}

@Test func endOfStreamFailsPendingRequests() async throws {
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in try await session.request("pending") }
  _ = try await harness.id(for: "pending")
  harness.transport.deliverEndOfStream()
  await #expect(throws: RPCSessionError.closed(.eof)) { try await result.value }
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.eof])
}

@Test func closingLocallyReportsOnceAndFailsPendingRequests() async throws {
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in try await session.request("pending") }
  _ = try await harness.id(for: "pending")
  harness.session.close()
  harness.session.close()
  await #expect(throws: RPCSessionError.closed(.localClose)) { try await result.value }
  #expect(await harness.closed())
  try await Task.sleep(for: .milliseconds(50))
  #expect(harness.closeReasons.value == [.localClose])
  await #expect(throws: RPCSessionError.closed(.localClose)) {
    try await harness.session.request("later")
  }
}

@Test func closingBeforeStartingStillReportsOnce() async {
  let harness = Harness()
  harness.session.close()
  harness.session.start()
  #expect(await harness.closed())
  try? await Task.sleep(for: .milliseconds(50))
  #expect(harness.closeReasons.value == [.localClose])
  #expect(harness.transport.isClosed)
}

@Test func unawaitedRequestsOfDifferentMethodsAreWrittenInTheOrderTheyWereSent() async throws {
  // KEY-10: a key, a paste from the menu, a key, a command from the menu, a key.
  let harness = Harness()
  harness.session.start()
  let sent: [(String, [MsgPackValue])] = [
    ("nvim_input", ["a"]), ("nvim_paste", ["pasted", true, -1]), ("nvim_input", ["b"]),
    ("nvim_exec_lua", ["vim.cmd(...)", ["write"]]), ("nvim_input", ["c"]),
  ]
  for (method, params) in sent {
    harness.session.send(method, params)
  }
  let transport = harness.transport
  #expect(await eventually { transport.writtenMessages.count == sent.count })
  let messages = transport.writtenMessages
  #expect(messages.count == sent.count)
  let written = messages.compactMap { message -> [MsgPackValue]? in
    guard case .array(let fields) = message, fields.count == 4 else { return nil }
    return [fields[2], fields[3]]
  }
  #expect(written == sent.map { [.string($0.0), .array($0.1)] })
}

@Test func anUnawaitedRequestThatFailsIsLoggedOnceAndNeverResent() async throws {
  let harness = Harness()
  harness.session.start()
  harness.session.send("nvim_input", ["x"])
  let id = try await harness.id(for: "nvim_input")
  #expect(harness.transport.writtenMessages == [[0, id, "nvim_input", ["x"]]])

  harness.transport.deliver([1, id, [1, "Invalid key"], nil])
  let logs = harness.logs
  #expect(await eventually { !logs.value.isEmpty })

  // Give a wrong implementation time to resend or log again.
  try await Task.sleep(for: .milliseconds(100))
  #expect(logs.value.count == 1)
  #expect(logs.value[0].contains("nvim_input"))
  #expect(logs.value[0].contains("Invalid key"))
  #expect(harness.transport.writeCount == 1)
  #expect(harness.closeReasons.value.isEmpty)
  harness.session.close()
}

@Test func anUnawaitedRequestThatSucceedsIsSilent() async throws {
  // SPEC.md RPC-4: input is sent this way, with no wait for any response.
  let harness = Harness()
  harness.session.start()
  harness.session.send("nvim_input", ["x"])
  let inputID = try await harness.id(for: "nvim_input")
  harness.transport.deliver([1, inputID, nil, 1])

  // A second, awaited request proves the first response has been processed.
  let marker = Task { [session = harness.session] in try await session.request("marker") }
  let markerID = try await harness.id(for: "marker")
  harness.transport.deliver([1, markerID, nil, nil])
  #expect(try await marker.value == nil)
  #expect(harness.logs.value.isEmpty)
  harness.session.close()
}

@Test func aResponseToAnUnknownRequestIsLoggedAndIgnored() async throws {
  let harness = Harness()
  harness.session.start()
  harness.transport.deliver([1, 999, nil, nil])
  let logs = harness.logs
  #expect(await eventually { !logs.value.isEmpty })
  #expect(logs.value.count == 1)
  #expect(logs.value[0].contains("999"))
  #expect(harness.closeReasons.value.isEmpty)
  harness.session.close()
}

@Test func nothingIsSentAfterTheSessionHasClosed() async {
  let harness = Harness()
  harness.session.start()
  harness.session.close()
  #expect(await harness.closed())
  harness.session.send("nvim_input", ["x"])
  try? await Task.sleep(for: .milliseconds(50))
  #expect(harness.transport.writeCount == 0)
}

// SPEC.md PERF-2, PERF-3: the two hooks the timing of input and of frames hangs on.

@Test func theSessionSaysWhenItHasReadAndWhenARequestHasBeenWritten() async throws {
  let transport = InMemoryTransport()
  let reads = Locked(0)
  let order = Locked<[String]>([])
  var handlers = RPCSession.Handlers(onNotification: { method, _ in
    order.update { $0.append("handled \(method)") }
  })
  handlers.onRead = {
    reads.update { $0 += 1 }
    order.update { $0.append("read") }
  }
  let session = RPCSession(transport: transport, handlers: handlers)
  session.start()

  // The read is announced before the message it completes is handled.
  transport.deliver([2, "redraw", []])
  #expect(await eventually { order.value == ["read", "handled redraw"] })
  #expect(reads.value == 1)

  // A request that nothing waits for reports when its bytes have gone.
  let written = Locked(false)
  session.send("nvim_input", ["x"], onWritten: { written.update { $0 = true } })
  #expect(await eventually { written.value })
  #expect(transport.writtenMessages.last?[2] == "nvim_input")

  // After the session has closed nothing is written, and nothing is reported written.
  session.close()
  let late = Locked(false)
  session.send("nvim_input", ["y"], onWritten: { late.update { $0 = true } })
  try await Task.sleep(for: .milliseconds(50))
  #expect(!late.value)
}

// MARK: RPC-5: a message cut short is not invalid data

@Test func aMessageCutShortByTheEndOfTheStreamIsAnOrdinaryClose() async throws {
  let harness = Harness()
  harness.session.start()
  let result = Task { [session = harness.session] in try await session.request("pending") }
  _ = try await harness.id(for: "pending")

  // A whole notification, then the start of the response and no more of it.
  harness.transport.deliver([2, "whole", [1]])
  let partial: [UInt8] = [0x94, 0x01]
  harness.transport.deliver(partial)
  harness.transport.deliverEndOfStream()

  await #expect(throws: RPCSessionError.closed(.eof)) { try await result.value }
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.eof])
  // What arrived whole was acted on; the half message was not, and resolved nothing.
  #expect(harness.notifications.value == [["whole", [1]]])
}

// MARK: RPC-7: a result of false is not a failure

@Test func anUnawaitedRequestAnsweredWithFalseIsSilentAndIsNotSentAgain() async throws {
  // nvim_paste answers false when Neovim cancelled the paste.
  let harness = Harness()
  harness.session.start()
  harness.session.send("nvim_paste", ["text", true, -1])
  let pasteID = try await harness.id(for: "nvim_paste")
  harness.transport.deliver([1, pasteID, nil, false])

  let marker = Task { [session = harness.session] in try await session.request("marker") }
  let markerID = try await harness.id(for: "marker")
  harness.transport.deliver([1, markerID, nil, nil])
  #expect(try await marker.value == nil)
  #expect(harness.logs.value.isEmpty)
  #expect(harness.closeReasons.value.isEmpty)
  let methods = harness.transport.writtenMessages.compactMap { $0.arrayValue?[2].stringValue }
  #expect(methods == ["nvim_paste", "marker"])
  harness.session.close()
}

// MARK: RPC-8: a message is read whole as MessagePack before anything in it is acted on

@Test func aLimitLaterInAMessageIsFoundBeforeTheMessageIsActedOn() async {
  // The handler would call the notification invalid, but it is never reached: the same
  // message nests deeper than the limit further on.
  let harness = Harness(onNotification: { _, _ in throw MsgPackError.invalid })
  harness.session.start()
  // [2, "redraw", [nil, [[[... 70 levels ...]]]]]
  var bytes: [UInt8] = [0x93, 0x02, 0xa6] + Array("redraw".utf8) + [0x92, 0xc0]
  bytes += [UInt8](repeating: 0x91, count: 70) + [0xc0]
  harness.transport.deliver(bytes)
  #expect(await harness.closed())
  #expect(harness.closeReasons.value == [.limitExceeded("nesting depth")])

  // Without the nesting, the same handler is reached and the message is invalid data.
  let plain = Harness(onNotification: { _, _ in throw MsgPackError.invalid })
  plain.session.start()
  plain.transport.deliver([2, "redraw", [nil, nil]])
  #expect(await plain.closed())
  #expect(plain.closeReasons.value == [.invalidData])
}
