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
    case awaited(method: String, CheckedContinuation<MsgPackValue, any Error>)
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
  /// an error and `RPCSessionError.closed` when the session ends first.
  public func request(_ method: String, _ params: [MsgPackValue] = []) async throws
    -> MsgPackValue
  {
    try await withCheckedThrowingContinuation { continuation in
      let outcome: Result<UInt32, RPCSessionError> = state.withLock { state in
        if let reason = state.closeReason { return .failure(.closed(reason)) }
        if state.localCloseRequested { return .failure(.closed(.localClose)) }
        let id = Self.allocateID(&state)
        state.pending[id] = .awaited(method: method, continuation)
        return .success(id)
      }
      switch outcome {
      case .failure(let error): continuation.resume(throwing: error)
      case .success(let id): enqueue(Self.encodeRequest(id: id, method: method, params: params))
      }
    }
  }

  /// Sends a request that nothing waits for, as input is sent (SPEC.md RPC-4). A successful
  /// response is discarded, an error response is logged with the method name (RPC-7), and
  /// the request is never sent again.
  public func send(_ method: String, _ params: [MsgPackValue] = []) {
    let id: UInt32? = state.withLock { state in
      guard state.closeReason == nil, !state.localCloseRequested else { return nil }
      let id = Self.allocateID(&state)
      state.pending[id] = .unawaited(method: method)
      return id
    }
    guard let id else { return }
    enqueue(Self.encodeRequest(id: id, method: method, params: params))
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
      let result = try message.readValue()
      resolve(id: id, error: error, result: result)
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

  private func resolve(id: UInt32, error: MsgPackValue, result: MsgPackValue) {
    let pending = state.withLock { $0.pending.removeValue(forKey: id) }
    switch pending {
    case .awaited(let method, let continuation):
      if error.isNil {
        continuation.resume(returning: result)
      } else {
        continuation.resume(throwing: RPCError(method: method, value: error))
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
    for case .awaited(_, let continuation) in pending {
      continuation.resume(throwing: RPCSessionError.closed(reason))
    }
    handlers.onClose?(reason)
  }

  // MARK: - Writing

  private func enqueue(_ bytes: [UInt8]) {
    writeQueue.async { [transport, log] in
      do {
        try transport.write(bytes)
      } catch TransportError.closed {
        // The session is ending; whoever was waiting is told by `finish`.
      } catch {
        log("RPC write failed: \(error)")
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
