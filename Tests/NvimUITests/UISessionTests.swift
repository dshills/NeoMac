import MsgPack
import NvimRPC
import NvimTestSupport
import NvimUI
import Testing

/// What the scripted server answers to one request.
private enum Answer {
  case result(MsgPackValue)
  case error(String)
  /// No answer at all.
  case silence
}

private func apiInfo(apiLevel: Int, channel: Int = 3) -> MsgPackValue {
  [
    .int(Int64(channel)),
    [
      "version": [
        "major": 0, "minor": 12, "patch": 6, "api_level": .int(Int64(apiLevel)),
        "api_compatible": 0, "prerelease": false,
      ],
      "functions": [["name": "nvim_eval", "parameters": [["String", "expr"]]]],
      "types": [:],
    ],
  ]
}

/// A session over an in-memory transport that plays a Neovim server from a script.
private struct Harness {
  let transport = InMemoryTransport()
  let updates = Locked(0)
  let session: UISession

  init(
    uiLimits: UILimits = .standard,
    script: @escaping @Sendable (_ method: String, _ params: [MsgPackValue]) -> Answer = {
      method, _ in
      method == "nvim_get_api_info" ? .result(apiInfo(apiLevel: 14)) : .result(nil)
    }
  ) {
    transport.respond { message in
      guard message[0] == 0, let id = message[1], let method = message[2]?.stringValue else {
        return []
      }
      switch script(method, message[3]?.arrayValue ?? []) {
      case .result(let value): return [[1, id, nil, value]]
      case .error(let text): return [[1, id, [0, .string(text)], nil]]
      case .silence: return []
      }
    }
    let updates = updates
    session = UISession(
      transport: transport, generation: 7, uiLimits: uiLimits, log: { _ in },
      onUpdate: { updates.update { $0 += 1 } })
    session.start()
  }

  var options: UISession.AttachOptions {
    UISession.AttachOptions(columns: 80, rows: 24, appVersion: "1.2.3")
  }

  /// The methods of the requests written so far, in order.
  var calls: [String] {
    transport.writtenMessages.compactMap { $0[2]?.stringValue }
  }

  func params(of method: String) -> [[MsgPackValue]] {
    transport.writtenMessages.filter { $0[2]?.stringValue == method }
      .map { $0[3]?.arrayValue ?? [] }
  }

  func redraw(_ batches: MsgPackValue...) {
    transport.deliver([2, "redraw", .array(batches)])
  }

  func events() -> [UIEvent] {
    session.events.drain().map(\.event)
  }
}

// MARK: - Attach (SPEC.md PROC-3, PROC-4, PLAT-5, CFG-1)

@Test func attachMakesTheCallsInTheRequiredOrder() async throws {
  let harness = Harness()
  let info = try await harness.session.attach(harness.options)
  #expect(
    info
      == APIInfo(channel: 3, version: NvimVersion(major: 0, minor: 12, patch: 6, apiLevel: 14)))
  #expect(
    harness.calls == [
      "nvim_get_api_info", "nvim_set_var", "nvim_set_var", "nvim_set_var",
      "nvim_set_client_info", "nvim_ui_attach",
    ])
  #expect(
    harness.params(of: "nvim_set_var") == [
      ["neomac", true], ["neomac_version", "1.2.3"], ["neomac_channel", 3],
    ])
  #expect(
    harness.params(of: "nvim_set_client_info") == [
      ["NeoMac", ["major": 1, "minor": 2, "patch": 3], "ui", [:], [:]]
    ])
  #expect(
    harness.params(of: "nvim_ui_attach") == [
      [80, 24, ["rgb": true, "ext_linegrid": true, "ext_multigrid": false]]
    ])
  harness.session.close()
}

@Test func attachPassesTheMultigridSetting() async throws {
  let harness = Harness()
  var options = harness.options
  options.multigrid = true
  options.columns = 100
  options.rows = 30
  try await harness.session.attach(options)
  #expect(
    harness.params(of: "nvim_ui_attach") == [
      [100, 30, ["rgb": true, "ext_linegrid": true, "ext_multigrid": true]]
    ])
  harness.session.close()
}

@Test func theAttachAsksForTheSizeAsItIsWhenItIsSent() async throws {
  // PROC-4: the calls before nvim_ui_attach take time, and what fits may change in it.
  let harness = Harness()
  let callsWhenAsked = Locked<[String]>([])
  var options = harness.options
  options.columns = 80
  options.rows = 24
  options.sizeAtAttach = {
    callsWhenAsked.update { $0 = harness.calls }
    return (columns: 132, rows: 43)
  }
  try await harness.session.attach(options)
  #expect(harness.params(of: "nvim_ui_attach").first?[0] == 132)
  #expect(harness.params(of: "nvim_ui_attach").first?[1] == 43)
  // Asked once, after every other call has been answered.
  #expect(callsWhenAsked.value.last == "nvim_set_client_info")
  #expect(!callsWhenAsked.value.contains("nvim_ui_attach"))
  harness.session.close()

  // With nothing to ask, or no answer, the size given at the start is used.
  let plain = Harness()
  var fallback = plain.options
  fallback.columns = 90
  fallback.rows = 28
  fallback.sizeAtAttach = { nil }
  try await plain.session.attach(fallback)
  #expect(plain.params(of: "nvim_ui_attach").first?[0] == 90)
  #expect(plain.params(of: "nvim_ui_attach").first?[1] == 28)
  plain.session.close()
}

@Test func theHooksRunAtTheirPlacesInTheSequence() async throws {
  let harness = Harness()
  let callsAtPreAttach = Locked<[String]>([])
  let callsAtWillSend = Locked<[String]>([])
  var options = harness.options
  options.preAttach = { rpc in
    callsAtPreAttach.update { $0 = harness.calls }
    _ = try await rpc.request("nvim_set_option_value", ["background", "dark", [:]])
  }
  options.willSendAttach = {
    callsAtWillSend.update { $0 = harness.calls }
  }
  try await harness.session.attach(options)
  // After the variables, before the client info.
  #expect(
    callsAtPreAttach.value == ["nvim_get_api_info", "nvim_set_var", "nvim_set_var", "nvim_set_var"])
  // After every other call has succeeded, before nvim_ui_attach is written.
  #expect(
    callsAtWillSend.value == [
      "nvim_get_api_info", "nvim_set_var", "nvim_set_var", "nvim_set_var",
      "nvim_set_option_value", "nvim_set_client_info",
    ])
  #expect(harness.calls.last == "nvim_ui_attach")
  harness.session.close()
}

@Test(arguments: [14, 15, 99])
func aSupportedApiLevelIsAccepted(level: Int) async throws {
  let harness = Harness { method, _ in
    method == "nvim_get_api_info" ? .result(apiInfo(apiLevel: level)) : .result(nil)
  }
  let info = try await harness.session.attach(harness.options)
  #expect(info.version.apiLevel == level)
  #expect(harness.calls.last == "nvim_ui_attach")
  harness.session.close()
}

@Test func anApiLevelBelowTheMinimumIsRejectedBeforeAnythingElseIsSent() async throws {
  let harness = Harness { method, _ in
    method == "nvim_get_api_info" ? .result(apiInfo(apiLevel: 13)) : .result(nil)
  }
  let old = NvimVersion(major: 0, minor: 12, patch: 6, apiLevel: 13)
  await #expect(throws: AttachError.unsupportedVersion(old)) {
    try await harness.session.attach(harness.options)
  }
  #expect(harness.calls == ["nvim_get_api_info"])
  #expect(!old.isSupported)
  #expect(old.description == "0.12.6")
  #expect(NvimVersion.minimumAPILevel == 14)
  harness.session.close()
}

// PROC-16: a reply to nvim_get_api_info that does not say what NeoMac needs from it.

@Test func apiInfoThatCannotBeReadFailsTheAttachNamingTheCall() async throws {
  let version: MsgPackValue = ["major": 0, "minor": 12, "patch": 6, "api_level": 14]
  let unreadable: [(String, MsgPackValue)] = [
    ("not an array", ["version": version]),
    ("one element", [3]),
    ("three elements", [3, ["version": version], nil]),
    ("the channel is not an integer", ["3", ["version": version]]),
    ("the second element is not a map", [3, "0.12.6"]),
    ("no version", [3, ["functions": []]]),
    ("the version is not a map", [3, ["version": "0.12.6"]]),
    ("no api_level", [3, ["version": ["major": 0, "minor": 12, "patch": 6]]]),
    ("api_level is not an integer", [3, ["version": ["api_level": "14"]]]),
    ("api_level is negative", [3, ["version": ["api_level": -1]]]),
    ("major is not an integer", [3, ["version": ["major": "0", "api_level": 14]]]),
  ]
  for (what, reply) in unreadable {
    let harness = Harness { method, _ in
      method == "nvim_get_api_info" ? .result(reply) : .result(nil)
    }
    do {
      try await harness.session.attach(harness.options)
      Issue.record("attached although \(what)")
    } catch AttachError.callFailed(let name, let reason) {
      #expect(name == "nvim_get_api_info", "\(what)")
      #expect(reason.hasPrefix("the response could not be read"), "\(what): \(reason)")
    } catch {
      Issue.record("\(what): \(error)")
    }
    // Nothing more was asked of that server.
    #expect(harness.calls == ["nvim_get_api_info"], "\(what)")
    harness.session.close()
  }
}

@Test func apiInfoNeedsOnlyTheChannelAndTheAPILevel() async throws {
  // No major, minor or patch: they are taken as 0. Other keys are passed over.
  let bare = Harness { method, _ in
    method == "nvim_get_api_info"
      ? .result([9, ["types": [:], "version": ["build": "x", "api_level": 14]]]) : .result(nil)
  }
  let info = try await bare.session.attach(bare.options)
  #expect(
    info == APIInfo(channel: 9, version: NvimVersion(major: 0, minor: 0, patch: 0, apiLevel: 14)))
  bare.session.close()

  // A level that can be read and is too low is PLAT-5's refusal, not this failure.
  let old = Harness { method, _ in
    method == "nvim_get_api_info" ? .result([9, ["version": ["api_level": 13]]]) : .result(nil)
  }
  await #expect(
    throws: AttachError.unsupportedVersion(
      NvimVersion(major: 0, minor: 0, patch: 0, apiLevel: 13))
  ) {
    try await old.session.attach(old.options)
  }
  old.session.close()
}

@Test func aCallThatReturnsAnErrorFailsTheAttachNamingTheCall() async throws {
  let failingVariable = Harness { method, params in
    switch method {
    case "nvim_get_api_info": return .result(apiInfo(apiLevel: 14))
    case "nvim_set_var" where params.first == "neomac_version": return .error("no such thing")
    default: return .result(nil)
    }
  }
  await #expect(
    throws: AttachError.callFailed(name: "nvim_set_var", reason: "no such thing")
  ) {
    try await failingVariable.session.attach(failingVariable.options)
  }
  // Nothing after the failed call was sent.
  #expect(failingVariable.calls == ["nvim_get_api_info", "nvim_set_var", "nvim_set_var"])
  failingVariable.session.close()

  let failingAttach = Harness { method, _ in
    switch method {
    case "nvim_get_api_info": return .result(apiInfo(apiLevel: 14))
    case "nvim_ui_attach": return .error("UI already attached to channel")
    default: return .result(nil)
    }
  }
  await #expect(
    throws: AttachError.callFailed(
      name: "nvim_ui_attach", reason: "UI already attached to channel")
  ) {
    try await failingAttach.session.attach(failingAttach.options)
  }
  failingAttach.session.close()

  let malformed = Harness { _, _ in .result("not api info") }
  await #expect(throws: AttachError.self) {
    try await malformed.session.attach(malformed.options)
  }
  #expect(malformed.calls == ["nvim_get_api_info"])
  malformed.session.close()
}

@Test func aCallThatDoesNotAnswerInTimeFailsTheAttachNamingTheCall() async throws {
  let harness = Harness { method, _ in
    switch method {
    case "nvim_get_api_info": return .result(apiInfo(apiLevel: 14))
    case "nvim_set_client_info": return .silence
    default: return .result(nil)
    }
  }
  var options = harness.options
  options.callTimeout = .milliseconds(100)
  let started = ContinuousClock.now
  await #expect(
    throws: AttachError.callFailed(
      name: "nvim_set_client_info", reason: "no response within 0.1 seconds")
  ) {
    try await harness.session.attach(options)
  }
  let elapsed = ContinuousClock.now - started
  #expect(elapsed >= .milliseconds(100))
  #expect(elapsed < .seconds(3))
  #expect(harness.calls.last == "nvim_set_client_info")
  harness.session.close()
}

@Test func thereIsNoTimeLimitOnTheAttachCallItself() async throws {
  let harness = Harness { method, _ in
    switch method {
    case "nvim_get_api_info": return .result(apiInfo(apiLevel: 14))
    case "nvim_ui_attach": return .silence
    default: return .result(nil)
    }
  }
  var options = harness.options
  options.callTimeout = .milliseconds(50)
  let finished = Locked(false)
  let attaching = Task {
    try await harness.session.attach(options)
    finished.update { $0 = true }
  }
  let transport = harness.transport
  #expect(await eventually { transport.requestID(for: "nvim_ui_attach") != nil })
  // Well past the timeout the other calls have: the user may be answering a prompt.
  try await Task.sleep(for: .milliseconds(300))
  #expect(!finished.value)

  let id = try #require(transport.requestID(for: "nvim_ui_attach"))
  transport.deliver([1, id, nil, nil])
  try await attaching.value
  #expect(finished.value)
  harness.session.close()
}

@Test func aConnectionThatClosesDuringAttachFailsTheAttach() async throws {
  let harness = Harness { _, _ in .silence }
  let attaching = Task { try await harness.session.attach(harness.options) }
  let transport = harness.transport
  #expect(await eventually { transport.requestID(for: "nvim_get_api_info") != nil })
  transport.deliverEndOfStream()
  // PROC-16: it fails at once, as the call that was awaiting its response, and says the
  // connection closed. The 5 seconds are not waited out.
  let started = ContinuousClock.now
  do {
    _ = try await attaching.value
    Issue.record("the attach went through on a closed connection")
  } catch AttachError.callFailed(let name, let reason) {
    #expect(name == "nvim_get_api_info")
    #expect(reason.hasPrefix("the connection closed"))
  }
  #expect(ContinuousClock.now - started < .seconds(2))
}

@Test func aConnectionNeoMacClosesDuringAttachFailsTheAttachSayingWhy() async throws {
  // PROC-16: invalid data, or a limit exceeded, before the attach has returned ends the
  // attach like any other close, and the reason says which it was.
  let endings: [(bytes: [UInt8], reason: String)] = [
    // 0xc1 is not a MessagePack type.
    ([0xc1], "the connection closed: invalid data received from Neovim"),
    // A message holding a string that declares 4,294,967,295 bytes.
    (
      [0x91, 0xdb, 0xff, 0xff, 0xff, 0xff],
      "the connection closed: Neovim exceeded a NeoMac limit: string size"
    ),
  ]
  for ending in endings {
    let harness = Harness { _, _ in .silence }
    let attaching = Task { try await harness.session.attach(harness.options) }
    let transport = harness.transport
    #expect(await eventually { transport.requestID(for: "nvim_get_api_info") != nil })
    transport.deliver(ending.bytes)
    do {
      _ = try await attaching.value
      Issue.record("the attach went through on a closed connection")
    } catch AttachError.callFailed(let name, let reason) {
      #expect(name == "nvim_get_api_info")
      #expect(reason.hasPrefix(ending.reason), "\(reason)")
    }
  }
}

@Test func aConnectionClosedBetweenTwoCallsFailsTheNextOneInTheSameWay() async throws {
  // Every call so far has been answered and none is awaiting a response when the
  // connection closes: the next call of the sequence is the one that fails.
  let harness = Harness()
  let transport = harness.transport
  var options = harness.options
  options.preAttach = { _ in transport.deliverEndOfStream() }
  do {
    _ = try await harness.session.attach(options)
    Issue.record("the attach went through on a closed connection")
  } catch AttachError.callFailed(let name, let reason) {
    #expect(name == "nvim_set_client_info")
    #expect(reason.hasPrefix("the connection closed"))
  }
  #expect(!harness.calls.contains("nvim_ui_attach"))
}

/// A handover gives the window a new session with a new generation and its own screen
/// model. What the new server sends while the attach is still in progress, and the news
/// that its channel closed, belong to the new session alone (plan decision A3e).
@Test func whatAReplacementServerSendsDuringItsAttachBelongsToTheNewSessionOnly() async throws {
  // The old session, with something on its screen.
  let old = Harness()
  old.redraw(
    ["grid_resize", [1, 4, 1]], ["grid_line", [1, 0, 0, [["o", 0]], false]], ["flush", []])
  let oldSession = old.session
  #expect(await eventually { oldSession.takeSnapshot() != nil })
  _ = oldSession.events.drain()

  // The new one, on its own transport, attaching to a server that never answers.
  let transport = InMemoryTransport()
  let replacement = UISession(
    transport: transport, generation: 8, log: { _ in }, onUpdate: {})
  replacement.start()
  let attaching = Task {
    try await replacement.attach(
      UISession.AttachOptions(columns: 80, rows: 24, appVersion: "1.2.3"))
  }
  #expect(await eventually { transport.requestID(for: "nvim_get_api_info") != nil })
  transport.deliver([
    2, "redraw",
    [
      ["grid_resize", [1, 4, 1]], ["grid_line", [1, 0, 0, [["n", 0]], false]],
      ["set_title", ["new"]], ["flush", []],
    ],
  ])
  transport.deliverEndOfStream()
  await #expect(throws: AttachError.self) { try await attaching.value }

  // The redraw went into the new session's model, under the new generation...
  let frame = try #require(replacement.takeSnapshot())
  #expect(frame.generation == 8)
  #expect(frame.grid(1)?.cell(row: 0, col: 0).text == "n")
  // ...as did the title and the close.
  let drained = replacement.events.drain()
  #expect(drained.map(\.event) == [.titleChanged("new"), .channelClosed(.eof)])
  #expect(drained.allSatisfy { $0.generation == 8 })
  // The old session saw none of it.
  #expect(oldSession.takeSnapshot() == nil)
  #expect(oldSession.events.drain().isEmpty)
  oldSession.close()
}

// MARK: - Frames and events

@Test func threeFlushesConsumedLateYieldTheLastFrameAndEveryEventInOrder() async throws {
  let harness = Harness()
  harness.redraw(
    ["grid_resize", [1, 4, 1]], ["grid_line", [1, 0, 0, [["a", 0]], false]],
    ["set_title", ["one"]], ["flush", []])
  harness.redraw(
    ["grid_line", [1, 0, 0, [["b", 0]], false]], ["set_title", ["two"]], ["bell", []],
    ["flush", []])
  harness.redraw(
    ["grid_line", [1, 0, 0, [["c", 0]], false]], ["set_title", ["three"]], ["flush", []])
  let session = harness.session
  #expect(await eventually { session.events.count == 4 })

  // The consumer was away for all three: it sees only the newest frame.
  let frame = try #require(session.takeSnapshot())
  #expect(frame.sequence == 3)
  #expect(frame.generation == 7)
  #expect(frame.grid(1)?.cell(row: 0, col: 0).text == "c")
  #expect(session.takeSnapshot() == nil)
  // But every event, in order, each tagged with the session's generation.
  let drained = session.events.drain()
  #expect(
    drained.map(\.event) == [
      .titleChanged("one"), .titleChanged("two"), .bell, .titleChanged("three"),
    ])
  #expect(drained.allSatisfy { $0.generation == 7 })
  #expect(harness.updates.value >= 1)
  harness.session.close()
}

// SPEC.md PERF-3: when each visible-change flush was read is kept until a frame shows it.
@Test func theReadTimeOfEveryPublishedFlushIsKeptUntilAFrameShowsIt() async throws {
  let harness = Harness()
  let before = UptimeClock.now()
  for text in ["a", "b", "c"] {
    harness.redraw(
      ["grid_resize", [1, 4, 1]], ["grid_line", [1, 0, 0, [[.string(text), 0]], false]],
      ["flush", []])
  }
  // A flush that changes nothing visible is not one a frame is drawn for.
  harness.redraw(["flush", []])
  let session = harness.session
  #expect(await eventually { session.takeSnapshot()?.sequence == 3 })
  let after = UptimeClock.now()

  // The frame drawn from flush 2 or later closes flushes 1 and 2, each once.
  let first = session.takeFlushTimes(through: 2)
  #expect(first.map(\.sequence) == [1, 2])
  #expect(first.allSatisfy { $0.readTime >= before && $0.readTime <= after })
  #expect(first[0].readTime <= first[1].readTime)
  #expect(session.takeFlushTimes(through: 2).isEmpty)
  let rest = session.takeFlushTimes(through: 99)
  #expect(rest.map(\.sequence) == [3])
  #expect(session.droppedFlushTimes == 0)
  UISession.endSignpost(for: rest[0], presentedAt: UptimeClock.now())
  harness.session.close()
}

// SPEC.md PERF-3: a notification with several flushes gives a time for each one that
// changed something to see, and all of them are timed from the one read.
@Test func everyFlushOfOneNotificationIsTimedFromTheReadThatCompletedIt() async throws {
  let harness = Harness()
  harness.redraw(
    ["grid_resize", [1, 4, 1]], ["grid_line", [1, 0, 0, [[.string("a"), 0]], false]],
    ["flush", []],
    ["grid_line", [1, 0, 0, [[.string("b"), 0]], false]], ["flush", []],
    // Nothing to see has changed since the flush before: this one is no sample.
    ["flush", []])
  let session = harness.session
  #expect(await eventually { session.takeSnapshot()?.sequence == 2 })
  let times = session.takeFlushTimes(through: 99)
  #expect(times.map(\.sequence) == [1, 2])
  #expect(times.first?.readTime == times.last?.readTime)
  for time in times { UISession.endSignpost(for: time, presentedAt: UptimeClock.now()) }
  harness.session.close()
}

@Test func flushTimesNobodyTakesAreBoundedAndTheLossIsCounted() async throws {
  let harness = Harness()
  harness.redraw(["grid_resize", [1, 4, 1]], ["flush", []])
  for index in 0..<1100 {
    harness.redraw(
      ["grid_line", [1, 0, 0, [[.string(index.isMultiple(of: 2) ? "x" : "y"), 0]], false]],
      ["flush", []])
  }
  let session = harness.session
  #expect(await eventually { session.takeSnapshot()?.sequence == 1101 })
  // The newest 1,024 are kept; the 77 before them were dropped and counted.
  #expect(session.droppedFlushTimes == 77)
  let kept = session.takeFlushTimes(through: .max)
  #expect(kept.count == 1024)
  #expect(kept.first?.sequence == 78 && kept.last?.sequence == 1101)
  harness.session.close()
}

@Test func restartFollowedByTheChannelClosingIsDrainedInThatOrder() async throws {
  let harness = Harness()
  harness.redraw(["restart", ["/tmp/new-server.sock"]])
  harness.transport.deliverEndOfStream()
  let session = harness.session
  #expect(await eventually { session.events.count == 2 })
  #expect(harness.events() == [.restart(address: "/tmp/new-server.sock"), .channelClosed(.eof)])
}

@Test func aBatchThatEndsWithoutAFlushLeavesNothingBehindButTheClose() async throws {
  let harness = Harness()
  harness.redraw(
    ["grid_resize", [1, 4, 1]], ["grid_line", [1, 0, 0, [["a", 0]], false]],
    ["set_title", ["never shown"]], ["bell", []])
  harness.transport.deliverEndOfStream()
  let session = harness.session
  #expect(await eventually { session.events.count >= 1 })
  // No title change, no bell, no frame: nothing from a state between two flushes.
  #expect(harness.events() == [.channelClosed(.eof)])
  #expect(session.takeSnapshot() == nil)
}

@Test func aConnectEventInABatchWithNoFlushIsDrained() async throws {
  let harness = Harness()
  harness.redraw(["set_title", ["staged"]], ["connect", ["127.0.0.1:6666"]])
  let session = harness.session
  #expect(await eventually { session.events.count == 1 })
  #expect(harness.events() == [.connect(address: "127.0.0.1:6666")])
  #expect(harness.updates.value >= 1)
  harness.session.close()
}

@Test func aBufferNotificationDoesNotWaitForAFlush() async throws {
  let harness = Harness()
  harness.transport.deliver([
    2, "neomac_buf",
    [["name": "/tmp/a file.txt", "modified": true, "buftype": "", "future": 1]],
  ])
  let session = harness.session
  #expect(await eventually { session.events.count == 1 })
  let expected = BufferInfo(
    nameBytes: Array("/tmp/a file.txt".utf8), isModified: true, buftype: "")
  #expect(harness.events() == [.bufferInfo(expected)])
  #expect(expected.name == "/tmp/a file.txt")

  // A malformed one is dropped; the session carries on.
  harness.transport.deliver([2, "neomac_buf", ["not a map"]])
  harness.transport.deliver([2, "neomac_buf", []])
  harness.transport.deliver([2, "some_other_notification", [1, 2, 3]])
  harness.transport.deliver([
    2, "neomac_buf", [["name": "", "modified": false, "buftype": "help"]],
  ])
  #expect(await eventually { session.events.count == 1 })
  #expect(
    harness.events() == [.bufferInfo(BufferInfo(nameBytes: [], isModified: false, buftype: "help"))]
  )
  harness.session.close()
}

@Test func aBufferReportIsAMapOfNameModifiedBuftypeAndTime() async throws {
  // WIN-6: the notification's form.
  let harness = Harness()
  let marker = UIEvent.bufferInfo(
    BufferInfo(nameBytes: [], isModified: false, buftype: "marker"))
  /// What a notification with these parameters gives. A second report always follows it,
  /// so that a report which is dropped is seen to have been dropped.
  func report(_ parameters: MsgPackValue) async -> [UIEvent] {
    harness.transport.deliver([2, "neomac_buf", parameters])
    harness.transport.deliver([2, "neomac_buf", [["buftype": "marker"]]])
    var events: [UIEvent] = []
    for _ in 0..<400 where events.last != marker {
      events += harness.events()
      if events.last != marker { try? await Task.sleep(for: .milliseconds(5)) }
    }
    #expect(events.last == marker)
    return Array(events.dropLast())
  }

  // Every key, with the time as a float and as an integer; parameters after the first
  // and keys that are not known are passed over.
  #expect(
    await report([
      ["name": "/a", "modified": true, "buftype": "", "time": 12.5, "other": [1]], "more",
    ]) == [
      .bufferInfo(
        BufferInfo(nameBytes: [0x2f, 0x61], isModified: true, buftype: "", eventTime: 12.5))
    ])
  #expect(
    await report([["time": 12]])
      == [.bufferInfo(BufferInfo(nameBytes: [], isModified: false, buftype: "", eventTime: 12))])
  // A key that is absent has its default: no name, not modified, an ordinary buffer.
  #expect(
    await report([[:]]) == [.bufferInfo(BufferInfo(nameBytes: [], isModified: false, buftype: ""))])
  // A name is bytes, and need not be UTF-8.
  #expect(
    await report([["name": .binary([0x2f, 0xff, 0x61])]])
      == [.bufferInfo(BufferInfo(nameBytes: [0x2f, 0xff, 0x61], isModified: false, buftype: ""))])
  // A value of the wrong type drops the whole report.
  #expect(await report([["name": "/a", "modified": 1]]) == [])
  #expect(await report([["name": 5]]) == [])
  #expect(await report([["buftype": true]]) == [])
  #expect(await report([["name": "/a", "time": "now"]]) == [])
  #expect(await report(["/a"]) == [])
  #expect(await report([]) == [])
  harness.session.close()
}

@Test func exceedingAModelLimitClosesTheSessionNamingTheLimit() async throws {
  let harness = Harness()
  harness.redraw(["grid_resize", [1, 5000, 10]])
  let session = harness.session
  #expect(await eventually { session.events.count == 1 })
  #expect(harness.events() == [.channelClosed(.limitExceeded("grid size"))])
  #expect(harness.transport.isClosed)
}

@Test func aMalformedRedrawClosesTheSessionAsInvalidData() async throws {
  let harness = Harness()
  harness.redraw(["grid_resize", [1, "wide", 10]])
  let session = harness.session
  #expect(await eventually { session.events.count == 1 })
  #expect(harness.events() == [.channelClosed(.invalidData)])
}

@Test func closingTheSessionIsReportedAsALocalClose() async throws {
  let harness = Harness()
  harness.session.close()
  let session = harness.session
  #expect(await eventually { session.events.count == 1 })
  #expect(harness.events() == [.channelClosed(.localClose)])
}

@Test func aStalledConsumerHoldsTheReaderBackWithoutLosingEvents() async throws {
  // A queue of four, and one notification carrying twenty events that are queued at once.
  let harness = Harness(uiLimits: UILimits(maxPendingEvents: 4))
  let batch = MsgPackValue.array(
    ["connect"] + (0..<20).map { [.string("server \($0)")] })
  harness.redraw(batch)
  let session = harness.session
  #expect(await eventually { session.events.count == 4 })
  try await Task.sleep(for: .milliseconds(50))
  #expect(session.events.count == 4)
  // The reader told the consumer there was something to drain before it waited.
  #expect(harness.updates.value >= 1)

  var drained: [UIEvent] = []
  let deadline = ContinuousClock.now + .seconds(10)
  while drained.count < 20 && ContinuousClock.now < deadline {
    drained.append(contentsOf: harness.events())
    try await Task.sleep(for: .milliseconds(1))
  }
  #expect(drained == (0..<20).map { .connect(address: "server \($0)") })
  harness.session.close()
}

@Test func aRequestCanCaptureTheScreenAsOfItsResponse() async throws {
  let harness = Harness { _, _ in .silence }
  let session = harness.session
  let capturing = Task { try await session.requestCapturingFrame("nvim_exec_lua", ["x", []]) }
  let transport = harness.transport
  #expect(await eventually { transport.requestID(for: "nvim_exec_lua") != nil })
  let id = try #require(transport.requestID(for: "nvim_exec_lua"))

  // The redraw is sent before the response, so the captured screen includes it.
  harness.redraw(
    ["grid_resize", [1, 2, 1]], ["grid_line", [1, 0, 0, [["o", 0], ["k"]], false]], ["flush", []])
  transport.deliver([1, id, nil, "done"])
  let (result, frame) = try await capturing.value
  #expect(result == "done")
  #expect(frame.sequence == 1)
  #expect(frame.grid(1)?.rows[0].map(\.text).joined() == "ok")
  harness.session.close()
}
