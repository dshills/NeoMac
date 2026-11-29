import Foundation
import MsgPack
import Synchronization
import os

/// Why a session ended.
public enum CloseReason: Sendable, Equatable {
  /// The server closed the stream.
  case eof
  /// The stream was not valid MessagePack-RPC (SPEC.md RPC-5).
  case invalidData
  /// The server exceeded the named limit (SPEC.md RPC-8).
  case limitExceeded(String)
  /// `close()` was called on this side.
  case localClose
}

/// An error response from the server to a request.
public struct RPCError: Error, Sendable, Equatable, CustomStringConvertible {
  public let method: String
  /// The error exactly as the server sent it. Neovim sends `[type, message]`.
  public let value: MsgPackValue

  public init(method: String, value: MsgPackValue) {
    self.method = method
    self.value = value
  }

  public var message: String {
    if let text = value.stringValue { return text }
    if let parts = value.arrayValue, parts.count == 2, let text = parts[1].stringValue {
      return text
    }
    return value.description
  }

  public var description: String { "\(method): \(message)" }
}

public enum RPCSessionError: Error, Sendable, Equatable {
  /// The session ended before the response arrived, or had already ended.
  case closed(CloseReason)
  /// No response to the request for `method` arrived within the time the caller allowed.
  /// A response that arrives later is ignored.
  case timedOut(method: String)
}

/// The answer to a request the server sent.
public enum RPCReply: Sendable, Equatable {
  case result(MsgPackValue)
  case error(String)
}

/// One MessagePack-RPC connection to a Neovim server.
///
/// A dedicated thread reads and decodes the stream and runs every handler (plan decision
/// A2). Handlers must not block waiting for a response on the same session: the thread that
/// would deliver the response is the one they are running on (A5). Outgoing messages are
/// encoded by the caller and written in order by a serial queue (A4).
///
/// The reader thread keeps the session alive until the stream ends, so a session that is
/// no longer wanted must be closed.
public final class RPCSession: Sendable {
  public struct Handlers: Sendable {
    /// Called for each notification. `params` is positioned at the parameter array, which
    /// the handler may read with the cursor calls or ignore. Throwing a
    /// `MsgPackError.limitExceeded` closes the session with that limit; any other error
    /// closes it as invalid data.
    public var onNotification:
      (@Sendable (_ method: String, _ params: inout MsgPackReader) throws -> Void)?
    /// Called for each request from the server. Returning nil answers
    /// `Unknown method: <name>` (SPEC.md RPC-2).
    public var onRequest: (@Sendable (_ method: String, _ params: [MsgPackValue]) -> RPCReply?)?
    /// Called exactly once, after every pending request has failed.
    public var onClose: (@Sendable (CloseReason) -> Void)?
    /// Called on the reader thread each time bytes have been read from the server, before
    /// any message they complete is handled. For timing: a handler that notes the time
    /// here has, when a notification arrives, the time its last byte was read.
    public var onRead: (@Sendable () -> Void)?

    public init(
      onNotification: (
        @Sendable (_ method: String, _ params: inout MsgPackReader) throws -> Void
      )? = nil,
      onRequest: (@Sendable (_ method: String, _ params: [MsgPackValue]) -> RPCReply?)? = nil,
      onClose: (@Sendable (CloseReason) -> Void)? = nil
    ) {
      self.onNotification = onNotification
      self.onRequest = onRequest
      self.onClose = onClose
    }
  }

  /// Writes a line to the unified log under the `rpc` category.
  public static let defaultLog: @Sendable (String) -> Void = { message in
    logger.error("\(message, privacy: .public)")
  }

  private static let logger = Logger(subsystem: "com.dshills.neomac", category: "rpc")

  private enum Pending: Sendable {
    /// `succeed` is given a reader positioned at the result; `fail` the error to throw.
    case awaited(
      method: String,
      succeed: @Sendable (inout MsgPackReader) -> Void,
      fail: @Sendable (any Error) -> Void)
    /// Sent with `send`: nothing waits for the response.
    case unawaited(method: String)
  }

  private struct State: Sendable {
    var nextID: UInt32 = 0
    var pending: [UInt32: Pending] = [:]
    var started = false
    var localCloseRequested = false
    var closeReason: CloseReason?
  }

  private let transport: any Transport
  private let handlers: Handlers
  private let limits: MsgPackLimits
  private let log: @Sendable (String) -> Void
  private let writeQueue = DispatchQueue(
    label: "com.dshills.neomac.rpc.write", qos: .userInteractive)
  private let state = Mutex(State())

  public init(
    transport: any Transport,
    handlers: Handlers = Handlers(),
    limits: MsgPackLimits = .standard,
    log: @escaping @Sendable (String) -> Void = RPCSession.defaultLog
  ) {
    self.transport = transport
    self.handlers = handlers
    self.limits = limits
    self.log = log
  }

  /// Starts the reader thread. Requests may be made before this; their responses are read
  /// once it runs.
  public func start() {
    let shouldStart = state.withLock { state in
      guard !state.started, !state.localCloseRequested else { return false }
      state.started = true
      return true
    }
    guard shouldStart else { return }
    let thread = Thread { [self] in readLoop() }
    thread.name = "NeoMac RPC reader"
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// Sends a request and returns its result. Throws `RPCError` when the server answers with
  /// an error, `RPCSessionError.closed` when the session ends first, and
  /// `RPCSessionError.timedOut` when `timeout` is given and passes first.
  public func request(
    _ method: String, _ params: [MsgPackValue] = [], timeout: Duration? = nil
  ) async throws -> MsgPackValue {
    try await request(method, params, timeout: timeout) { try $0.readValue() }
  }

  /// Sends a request and decodes its result with `decode`, which runs on the reader thread
  /// with a cursor positioned at the result. This avoids building a value tree for a large
  /// result of which little is needed. An error thrown by `decode` is thrown to the caller
  /// and does not end the session.
  public func request<Result: Sendable>(
    _ method: String, _ params: [MsgPackValue] = [], timeout: Duration? = nil,
    decode: @escaping @Sendable (inout MsgPackReader) throws -> Result
  ) async throws -> Result {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Result, any Error>) in
      let outcome: Swift.Result<UInt32, RPCSessionError> = state.withLock { state in
        if let reason = state.closeReason { return .failure(.closed(reason)) }
        if state.localCloseRequested { return .failure(.closed(.localClose)) }
        let id = Self.allocateID(&state)
        state.pending[id] = .awaited(
          method: method,
          succeed: { reader in
            do {
              continuation.resume(returning: try decode(&reader))
            } catch {
              continuation.resume(throwing: error)
            }
          },
          fail: { continuation.resume(throwing: $0) })
        return .success(id)
      }
      switch outcome {
      case .failure(let error):
        continuation.resume(throwing: error)
      case .success(let id):
        enqueue(Self.encodeRequest(id: id, method: method, params: params))
        if let timeout { scheduleTimeout(id: id, after: timeout) }
      }
    }
  }

  /// Fails the request with `id` if it is still waiting when `timeout` has passed.
  private func scheduleTimeout(id: UInt32, after timeout: Duration) {
    let nanoseconds =
      timeout.components.seconds * 1_000_000_000
      + timeout.components.attoseconds / 1_000_000_000
    DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(nanoseconds))) {
      [self] in
      let pending = state.withLock { $0.pending.removeValue(forKey: id) }
      if case .awaited(let method, _, let fail) = pending {
        fail(RPCSessionError.timedOut(method: method))
      }
    }
  }

  /// Sends a request that nothing waits for, as input is sent (SPEC.md RPC-4). A successful
  /// response is discarded, an error response is logged with the method name (RPC-7), and
  /// the request is never sent again.
  ///
  /// - Parameter onWritten: called on the write queue when the request's bytes have been
  ///   written to the connection; not called if they could not be. For timing how long
  ///   input takes to leave (SPEC.md PERF-2).
  public func send(
    _ method: String, _ params: [MsgPackValue] = [], onWritten: (@Sendable () -> Void)? = nil
  ) {
    let id: UInt32? = state.withLock { state in
      guard state.closeReason == nil, !state.localCloseRequested else { return nil }
      let id = Self.allocateID(&state)
      state.pending[id] = .unawaited(method: method)
      return id
    }
    guard let id else { return }
    enqueue(Self.encodeRequest(id: id, method: method, params: params), onWritten: onWritten)
  }

  /// Ends the session. Pending requests fail with `.closed(.localClose)`.
  public func close() {
    enum Action { case none, wakeReader, finishHere }
    let action: Action = state.withLock { state in
      guard state.closeReason == nil, !state.localCloseRequested else { return .none }
      state.localCloseRequested = true
      return state.started ? .wakeReader : .finishHere
    }
    switch action {
    case .none: return
    case .wakeReader: transport.close()  // the reader thread sees end of stream and finishes
    case .finishHere: finish(.localClose)
    }
  }

  // MARK: - Reading

  private func readLoop() {
    var decoder = StreamDecoder(limits: limits)
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65536, alignment: 1)
    defer { buffer.deallocate() }
    var reason = CloseReason.eof

    reading: while true {
      let count: Int
      do {
        count = try transport.read(into: buffer)
      } catch {
        log("RPC read failed: \(error)")
        break
      }
      if count == 0 { break }
      handlers.onRead?()
      decoder.feed(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
      do {
        while var message = try decoder.nextMessage() {
          try dispatch(&message)
        }
      } catch MsgPackError.limitExceeded(let name) {
        reason = .limitExceeded(name)
        break reading
      } catch {
        reason = .invalidData
        break reading
      }
    }
    finish(reason)
  }

  /// Handles one complete message: `[0, id, method, params]` is a request,
  /// `[1, id, error, result]` a response and `[2, method, params]` a notification.
  private func dispatch(_ message: inout MsgPackReader) throws {
    let count = try message.readArrayHeader()
    guard count >= 3 else { throw MsgPackError.invalid }
    switch try message.readInt() {
    case 0:
      guard count == 4 else { throw MsgPackError.invalid }
      let id = try readMessageID(&message)
      let method = try message.readString()
      guard case .array(let params) = try message.readValue() else { throw MsgPackError.invalid }
      let reply = handlers.onRequest?(method, params) ?? .error("Unknown method: \(method)")
      enqueue(Self.encodeResponse(id: id, reply: reply))
    case 1:
      guard count == 4 else { throw MsgPackError.invalid }
      let id = try readMessageID(&message)
      let error = try message.readValue()
      resolve(id: id, error: error, result: &message)
    case 2:
      guard count == 3 else { throw MsgPackError.invalid }
      let method = try message.readString()
      guard try message.peekKind() == .array else { throw MsgPackError.invalid }
      try handlers.onNotification?(method, &message)
    default:
      throw MsgPackError.invalid
    }
  }

  private func readMessageID(_ message: inout MsgPackReader) throws -> UInt32 {
    guard let id = UInt32(exactly: try message.readInt()) else { throw MsgPackError.invalid }
    return id
  }

  /// Completes the request `id`. `result` is positioned at the response's result value.
  private func resolve(id: UInt32, error: MsgPackValue, result: inout MsgPackReader) {
    let pending = state.withLock { $0.pending.removeValue(forKey: id) }
    switch pending {
    case .awaited(let method, let succeed, let fail):
      if error.isNil {
        succeed(&result)
      } else {
        fail(RPCError(method: method, value: error))
      }
    case .unawaited(let method):
      if !error.isNil {
        log("\(method) failed: \(RPCError(method: method, value: error).message)")
      }
    case nil:
      log("Ignored a response to unknown request id \(id)")
    }
  }

  /// Runs once, when the stream has ended for any reason.
  private func finish(_ observed: CloseReason) {
    let (reason, pending) = state.withLock { state -> (CloseReason, [Pending]) in
      let reason = state.localCloseRequested ? CloseReason.localClose : observed
      state.closeReason = reason
      let pending = Array(state.pending.values)
      state.pending.removeAll()
      return (reason, pending)
    }
    transport.close()
    for case .awaited(_, _, let fail) in pending {
      fail(RPCSessionError.closed(reason))
    }
    handlers.onClose?(reason)
  }

  // MARK: - Writing

  private func enqueue(_ bytes: [UInt8], onWritten: (@Sendable () -> Void)? = nil) {
    writeQueue.async { [transport, log] in
      do {
        try transport.write(bytes)
        onWritten?()
      } catch TransportError.closed {
        // The session is ending; whoever was waiting is told by `finish`.
      } catch {
        // A message that could not be written is never sent again (SPEC.md RPC-4,
        // KEY-10). The connection is of no more use: closing it ends the read in
        // progress, and the session finishes as it does when the server closes the
        // channel.
        log("RPC write failed: \(error)")
        transport.close()
      }
    }
  }

  private static func allocateID(_ state: inout State) -> UInt32 {
    var id = state.nextID
    while state.pending[id] != nil { id &+= 1 }
    state.nextID = id &+ 1
    return id
  }

  private static func encodeRequest(id: UInt32, method: String, params: [MsgPackValue]) -> [UInt8] {
    var encoder = MsgPackEncoder()
    encoder.encodeArrayHeader(4)
    encoder.encodeUInt(0)
    encoder.encodeUInt(UInt64(id))
    encoder.encodeString(method)
    encoder.encodeArrayHeader(params.count)
    for param in params { encoder.encode(param) }
    return encoder.bytes
  }

  private static func encodeResponse(id: UInt32, reply: RPCReply) -> [UInt8] {
    var encoder = MsgPackEncoder()
    encoder.encodeArrayHeader(4)
    encoder.encodeUInt(1)
    encoder.encodeUInt(UInt64(id))
    switch reply {
    case .result(let value):
      encoder.encodeNil()
      encoder.encode(value)
    case .error(let message):
      // Neovim reports a string error to the caller as is.
      encoder.encodeString(message)
      encoder.encodeNil()
    }
    return encoder.bytes
  }
}
